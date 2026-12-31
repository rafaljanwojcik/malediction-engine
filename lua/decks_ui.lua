-- DecksUI: the Decks screen (S351, stage S2 of the Decks screen build; owner's design of 2026-12-27).
--
-- Flow, every engine game but the lessons and the tutorial: pick Seekers -> DECKS (this panel) -> the loading bar
-- on the same panel -> one big START THE GAME button. The board, the HUD and the pile labels are loaded while the
-- bar shows and only revealed by Start (Setup.reveal_board, run by the setup_ready decision's callback).
--
-- One panel, two halves (Red left, Blue right). Each half: the Seeker's portrait and name, round icons with a two-line
-- label and a hover popup (S407: Box deck / Malediction Stats / Male Lab / Custom; a bot half no Custom; for the Hard
-- opponent its three STYLE icons, Base / Strategist (Male Lab) / Strategist (Malediction Stats)), a count line,
-- the card wall (DecksUI.SLOTS pre-declared slots, 8 to a row, painted by setAttribute with the Mask technique of
-- Setup.show_seeker_card), and a footer with a status line and READY. A custom deck's wall is shown only to its owner
-- online (XmlUI visibility); a hovered card is enlarged in a panel only the hovering colour sees.
--
-- Never setXml or setCustomAssets at runtime: the whole panel is declared by DecksUI.get_xml (installed by main.lua's
-- onLoad) and every change is an attribute write. A write before TTS has applied the document is lost, so every
-- element's starting state is the one the XML declares.
--
-- Every function is a field of this one table (the built script shares one budget of top-level locals). ASCII only
-- in the XML and no double hyphen inside an XML comment (there are none here).

DecksUI = {}

do
    local D = DecksUI

    D.PANEL_ID = "engineDecksPanel"
    D.CAPS = { red = "Red", blue = "Blue" }
    D.PK = { red = "player1", blue = "player2" }
    D.OTHER = { red = "blue", blue = "red" }
    ---The wall: pre-declared card slots per half, COLS to a row.
    D.SLOTS = 32
    D.COLS = 8

    -- geometry (pixels; panel 1500 x 830, two halves of 720 x 752)
    D.PANEL_W, D.PANEL_H = 1500, 830
    D.HALF_W, D.HALF_H = 720, 752
    D.HALF_X = { red = 16, blue = 764 }
    D.HALF_Y = 60
    -- S388 (owner, fourth look): a half's rows from the top (half pixels): the name row (portrait 12..74), the row
    -- header, the icon row (ring ICON_SIZE at ICON_Y; the style pills level with it), the labels (or the style's
    -- description), the custom link row, the count line, then the wall down to WALL_BOTTOM, above READY (708).
    -- (sixth look: the header touched the portrait live) the header 12 px under the portrait (it ends at 72), the
    -- ring 8 px under the header; the rows below are packed tighter so the wall keeps its 290..704 and no card shrinks
    D.ROW_HEAD_Y, D.ROW_HEAD_H = 84, 14
    D.ICON_SIZE, D.ICON_Y = 84, 106
    -- (S407 round 6, owner 2026-12-29: the bands overlapped live: the labels' two 15 px lines end about 44 px down,
    -- not 36. Round 7: top to bottom: the labels, 16 px (the connecting line's gap, D.LINK_GAP), the link's frame
    -- (D.LINK_PAD round the row), the badge row (36), 8 px, the count line (20), 4 px, the wall, whose bottom (704,
    -- above READY at 708) stays: the wall is shorter, its cards smaller)
    D.LABEL_Y, D.LABEL_H, D.LABEL_FONT = 194, 44, 15
    D.BADGE_SIZE = 36
    ---S407 round 7 (owner, 2026-12-29: "even more transparent, like barely visible, and dark grey; the line
    ---connecting it to the icon more visible and darker, it can be an outline of the entire row"): THE LINK of the
    ---badge row to its chosen icon: a barely visible dark band behind the row (D.LINK_BAND), a thin darker frame round
    ---it and a line of the same stroke from under the chosen slot's labels down to the frame's top (D.LINK_STROKE), so
    ---frame and line read as one stroke. Plain panels, none overlapping another (two translucent panels over each
    ---other show a darker seam): the fill sits inside the frame, the side strokes between the top and bottom ones, the
    ---line ends where the top stroke begins.
    D.LINK_GAP = 16
    D.LINK_PAD = 5
    D.LINK_TOP = D.LABEL_Y + D.LABEL_H + D.LINK_GAP
    D.BADGE_Y = D.LINK_TOP + D.LINK_PAD
    D.LINK_BOTTOM = D.BADGE_Y + D.BADGE_SIZE + D.LINK_PAD
    D.LINK_BAND = "#10101266"
    D.LINK_STROKE = "#0A0A0BA0"
    D.LINK_STROKE_W = 2
    ---while the pointer is over the badge row its frame and line grow thicker and lighter
    D.LINK_STROKE_HOVER = "#B4B4B8D0"
    D.LINK_STROKE_HOVER_W = 3
    D._link_hover = {}
    ---the link's parts (their ids "engineDecksLink<part>_<Cap>"): the fill, the frame's four strokes, the line
    D.LINK_PARTS = { "Band", "EdgeTop", "EdgeBottom", "EdgeLeft", "EdgeRight", "Line" }
    ---the custom link row: in the badge row's band (it takes the row's place while Custom is picked), centred in it
    D.CUSTOM_H = 28
    D.CUSTOM_Y = D.BADGE_Y + math.floor((D.BADGE_SIZE - D.CUSTOM_H) / 2)
    D.COUNT_Y, D.COUNT_H = math.max(D.BADGE_Y + D.BADGE_SIZE + 8, D.LINK_BOTTOM + 3), 20
    D.WALL_Y, D.WALL_BOTTOM = D.COUNT_Y + D.COUNT_H + 4, 704
    ---The wall: 4 rows of cards in a card's proportions (78 x 109) filling WALL_Y..WALL_BOTTOM, 8 to a row, centred.
    D.CARD_GAP = 6
    D.CARD_H = math.floor((D.WALL_BOTTOM - D.WALL_Y - 3 * D.CARD_GAP) / 4)
    D.CARD_W = math.floor(D.CARD_H * 78 / 109 + 0.5)
    D.WALL_X = math.floor((720 - (D.COLS * D.CARD_W + (D.COLS - 1) * D.CARD_GAP)) / 2)
    D.BIG_W, D.BIG_H = 330, 462
    ---S380: the VS matchup's portraits (the Seeker menu's 256 x 256 portrait assets, scaled up: soft, which suits a
    ---backdrop), their distance from the panel's side edges, their side-coloured dimming tints (S387: no VS letters).
    D.VS_SIZE, D.VS_X = 500, 30
    D.VS_TINT = { red = "#B0706888", blue = "#6E86B888" }
    ---S387: the wide matchup picture's width (it reaches 150 px past the middle: the two fades overlap), and the
    ---plate behind the bar.
    D.VS_ART_W = 900
    ---(third look) the matchup title's parts: each name's box and the "vs" box between them.
    ---(owner, fifth look: full names, "GRIZA, LINGERING WOUND") 620 px a name, was 420.
    D.VS_NAME_W, D.VS_MID_W = 620, 60
    D.VS_NAME_FONT, D.VS_NAME_FONT_MIN = 26, 18
    D.VS_PLATE = "#1410125F"
    ---(fourth look) the dark outline that keeps a text readable over the pictures without a plate.
    D.VS_OUTLINE = ' outline="#000000DD" outlineSize="2 -2"'

    -- the main menu's colours (lua/ui.lua engineLanding)
    D.COLOR = {
        panel = "#141012F5",
        frame = "#5B4F52",
        half = "#221C1E",
        disc = "#1B1517",
        gold = "#F0C85A",
        text = "#E8E0D0",
        muted = "#A09890",
        dim = "#A0989055",
        red = "#D9705F",
        blue = "#6AA8F0",
    }
    ---The coloured bottom edge of a wall card, by card type (nil type: the frame colour).
    D.EDGE = { unit = "#8A6F4A", attachment = "#6A8A5D", channel = "#5D7FA8", swift = "#8A5D9A" }

    ---S383 (owner, 2026-12-28): the pictures the icons and the section backgrounds are cut from. `image` is what an
    ---XmlUI Image's image attribute takes: a registered custom UI asset's name or an address (TTS loads either; the
    ---card walls already paint addresses). w / h: the picture's size in pixels (measured), for the crops.
    ---  logo  - the mod's own "Logo" custom UI asset (the author's splash: the Malediction mark beside the word, on a
    ---          dark 1920 x 1080 picture), by its address so no asset name of the author's is relied on;
    ---  panel - the SELECT YOUR SEEKERS panel's background (Setup.faction_assets "engineSeekerPanelArt", 1696 x 440):
    ---          the mod's card back spun into a vortex at each side, red left, blue right.
    D.ART = {
        logo = {
            image = "https://steamusercontent-a.akamaihd.net/ugc/"
                .. "16422647194032421/A568010D6F1209DDDA356917887B41EB25FB5D24/",
            w = 1920,
            h = 1080,
        },
        panel = { image = "engineSeekerPanelArt", w = 1696, h = 440 },
    }
    ---The Malediction Stats logo's address, when there is one (nil: the icon draws its stand-in letters). Fill this
    ---one constant in to give the icon its logo; nothing else changes.
    D.MSTATS_LOGO_URL = "engineMenu_mstats"
    ---S394: the Top ranked icon's picture: a custom UI asset name. Until lua/setup.lua registers it (MENU_ART +
    ---MENU_ART_KEYS "ranked", which Setup.faction_assets turns into "engineMenu_ranked"), the icon draws its glyph
    ---(D.icon_picture: an asset name no registered asset bears is not shown).
    D.RANKED_ICON_URL = "engineMenu_ranked"
    ---S407: the Male Lab icon's picture (the owner's channel icon; lua/setup.lua MENU_ART "malelab").
    D.MALELAB_ICON_URL = "engineMenu_malelab"

    ---THE ICON TABLE: every icon's look in one place. `image` is a picture (D.ART's `image` kind: an asset name or an
    ---address) shown whole; `crop` cuts a square out of a D.ART picture instead ({ art, span = the source pixels the
    ---icon shows, cx / cy = the centre, or red / blue = { cx, cy } per side colour }); neither draws `glyph`.
    ---`line1` / `line2` are the label's two lines (line2 is replaced by `off_line2` when the choice is not available).
    ---S407 (owner, 2026-12-29): no hover popup and no description line on the icons; under the row a half shows the
    ---chosen icon's credit badges (D.BADGES, D.badges_of). D.STYLES are the Hard opponent's play styles.
    D.ICONS = {
        -- the Malediction mark of the mod's logo (bounding box measured: x 456..612, y 413..644). (S407, owner's look
        -- at the live captures: "Official Box Deck" on one line; the empty second line keeps the labels aligned)
        official = {
            glyph = "M",
            image = nil,
            crop = { art = "logo", cx = 534, cy = 528, span = 250 },
            line1 = "Official Box Deck",
            line2 = "",
        },
        mstats = {
            glyph = "MS",
            image = D.MSTATS_LOGO_URL,
            line1 = "Malediction Stats",
            line2 = "community list",
            off_line2 = "no list yet",
            -- (the list's own credit is the half's hint line, under its name: not repeated here)
        },
        -- S407 (owner, 2026-12-29): the Male Lab pick, in place of Top ranked: the best community deck per Seeker
        -- (scripts/agent_bridge/malelab_decks.json; lua/data/deck_lists.lua `malelab`). Its second line credits where
        -- the pick started (D.MALELAB_LINE2, by the generated `from`); greyed while its cards are the Malediction Stats
        -- list's (a deck half only: the Hard styles differ in their advice)
        -- S421 (owner, 2026-12-31: "We didnt pick it, its just a deck we recommend"): "Recommended", then where the
        -- list started (D.MALELAB_LINE2); "community list" when that is not known
        malelab = {
            glyph = "ML",
            image = D.MALELAB_ICON_URL,
            line1 = "Recommended",
            line2 = "community list",
            off_line2 = "no list yet",
            -- (round 5: short enough for the label box, I8)
            same_line2 = "same as Stats list",
        },
        -- S394: the Seeker's top-ranked list of the malediction.gg deck listing
        -- (scripts/agent_bridge/ranked_decks.json). S407: no longer a Decks-screen option; the Deck Workshop's counter
        -- column (lua/analyser_ui.lua) still shows it, where a counter list came from
        ranked = {
            glyph = "#1",
            image = D.RANKED_ICON_URL,
            line1 = "Top ranked",
            line2 = "malediction.gg list",
            off_line2 = "no list yet",
            -- (the greyed line when the ranked list is the Malediction Stats one: the two are one option)
            same_line2 = "same as Stats list",
        },
        -- the spun logo of the Seeker panel: its vortex on the half's own colour (centres measured)
        custom = {
            glyph = "+",
            image = nil,
            crop = { art = "panel", red = { 148, 218 }, blue = { 1543, 223 }, span = 160 },
            line1 = "Custom",
            line2 = "import a deck",
        },
        -- (S384: the agent's own base play style, key "official" as the connector knows it. S407: the box deck's
        -- picture, a plain default icon)
        style_official = {
            glyph = "B",
            image = nil,
            crop = { art = "logo", cx = 534, cy = 528, span = 250 },
            line1 = "Base",
            line2 = "plays from the board",
            -- (S407: the style's name in a line of chat, AgentLink.style_label)
            label = "Base",
            -- (owner, 2026-12-29: the styles say the engine is the mod's AI connector, not Malediction Stats' work)
        },
        -- S407: the Strategist with the Seeker's first Malediction Stats list and only Malediction Stats' guidelines
        -- (the connector's style "mstats")
        style_mstats = {
            glyph = "MS",
            image = D.MSTATS_LOGO_URL,
            line1 = "Strategist",
            line2 = "Malediction Stats",
            off_line2 = "no list yet",
            label = "Strategist (Malediction Stats)",
        },
        -- S407: the Strategist (game plan, lookups, notes) with the Male Lab pick and the community advice tuned on AI
        -- vs AI games (the connector's style "malelab")
        style_malelab = {
            glyph = "ML",
            image = D.MALELAB_ICON_URL,
            line1 = "Strategist",
            -- (S421: the chat's name of the style, AgentLink.style_label: a list we recommend, not one we picked)
            line2 = "recommended list",
            off_line2 = "no list yet",
            label = "Strategist (recommended list)",
        },
        -- S419 (owner, 2026-12-30): the Hard opponent's two PLAY STYLES, chosen apart from its deck (the right part of
        -- its row, D.ROLE_ICONS.agent). Their pictures are the badge row's (lua/setup.lua MENU_ART "badge_base" /
        -- "badge_strategist"); the glyph shows while one is not registered (D.icon_picture). The Strategist plays
        -- only a deck with notes (D.has_notes): greyed with its off_line2 otherwise.
        play_base = {
            glyph = "B",
            image = "engineMenu_badge_base",
            line1 = "Base",
            line2 = "plays from the board",
        },
        play_strategist = {
            glyph = "S",
            image = "engineMenu_badge_strategist",
            line1 = "Strategist",
            line2 = "plans, keeps notes",
            off_line2 = "no notes for this deck",
        },
        -- S353: the Deck Analyser's counter deck (lua/analyser_ui.lua): the agent's own. (Owner, 2026-12-29: the
        -- Strategist's picture, the brain in a card, in place of the bare "C"; its second line says it is tuned to
        -- your deck. The Workshop writes its other second lines: stale, building.)
        counter_built = {
            glyph = "C",
            image = "engineMenu_badge_strategist",
            line1 = "Built counter",
            line2 = "made for your deck",
            off_line2 = "not built yet",
        },
        -- (owner, 2026-12-29) the Deck Workshop's counter column only: the counter Seeker's top-ranked list, shown by
        -- its source, the malediction.gg mark (lua/setup.lua MENU_ART "badge_mgg"). The Decks screen never shows it;
        -- D.ICONS.ranked keeps its own look.
        counter_mgg = {
            glyph = "#1",
            image = "engineMenu_badge_mgg",
            line1 = "malediction.gg",
            line2 = "ready-made list",
            off_line2 = "no list yet",
        },
    }
    ---S407: the Male Lab icon's second line by where its pick started (the generated list's `from`).
    ---(round 5: short enough for the label box, I8; live, "tuned from a top-ranked list" lost its last word)
    ---S421 (owner, 2026-12-31): the list's source, as the second line under "Recommended".
    D.MALELAB_LINE2 = { mstats = "Malediction Stats list", ranked = "top-ranked list" }
    ---S418 (owner, 2026-12-30): a Male Lab pick's list icon's picture by where the pick started, the key of
    ---D.MALELAB_LINE2 (2026-12-30: the SOURCE's icon, the Male Lab mark at its lower right; lua/setup.lua MENU_ART
    ---"malelab_mstats" / "malelab_mgg"). Any other source, or a picture not registered: the plain D.MALELAB_ICON_URL.
    ---Only deck-list icons follow it (D.list_icon_image); the Hard style Strategist (Male Lab) and the badges do not.
    D.MALELAB_ICON_BY_FROM = { mstats = "engineMenu_malelab_mstats", ranked = "engineMenu_malelab_mgg" }
    ---S407 round 5 (owner, 2026-12-29): THE BADGE ROW under a half's icons, for the chosen icon: groups in this order,
    ---each a short grey word then its badges (36 px pictures, "engineMenu_badge_<key>" in lua/setup.lua MENU_ART),
    ---each badge with its fixed hover text above it. A tooltip shows only when DECLARED in the XML (one written at
    ---run time by setAttribute never showed, live 2026-12-29), so every (group, badge) is its own element, declared
    ---once with its text, and the paint only switches which are active and where they stand.
    D.BADGE_GROUPS = { "deck", "advice", "tuned", "style" }
    ---(S421: "Recommended", was "Pick": a deck we recommend, not one we picked)
    D.BADGE_WORD = { deck = "Deck", advice = "Advice", tuned = "Recommended", style = "Play style" }
    D.BADGES = {
        deck = { "box", "mstats", "mgg", "custom" },
        advice = { "mstats", "sotm" },
        tuned = { "malelab" },
        style = { "base", "strategist" },
    }
    ---Each badge's hover text (one short line: a tooltip has no width or wrap attribute).
    D.BADGE_TIP = {
        deck_box = "Deck: the official box deck",
        deck_mstats = "Deck: a Malediction Stats list",
        deck_mgg = "Deck: a top-ranked list from malediction.gg",
        deck_custom = "Deck: your own list",
        advice_mstats = "Advice: Malediction Stats guides",
        advice_sotm = "Advice: Seekers of the Malediction videos",
        -- (owner, 2026-12-30: the pick is a list as published; we recommend it, we did not build or tune it)
        tuned_malelab = "Recommended by Male Lab",
        style_base = "Play style: Base - plays from the board",
        style_strategist = "Play style: Strategist - plans before the game and keeps notes",
    }
    ---A badge's letters, drawn when its picture is not a registered asset (D.image_known).
    D.BADGE_GLYPH = {
        box = "BOX",
        mstats = "MS",
        mgg = "GG",
        custom = "+",
        sotm = "SotM",
        malelab = "ML",
        base = "B",
        strategist = "S",
    }
    D.BADGE_GAP, D.BADGE_GROUP_GAP, D.BADGE_FONT = 4, 14, 12
    ---S419: the ring round a choice badge (D.badge_row `choice`), in pixels each side.
    D.BADGE_RING = 3
    ---Which icon each slot shows, by the half's role ("bot": no Custom). S394: four slots. S407: Male Lab in place of
    ---Top ranked, and (owner, 2026-12-29, final) Malediction Stats before Male Lab in every row: theirs is the
    ---original, ours is built on it; the agent's three styles (the box-deck Strategist and Top ranked styles left
    ---the menu).
    D.ROLE_ICONS = {
        human = { "official", "mstats", "malelab", "custom" },
        bot = { "official", "mstats", "malelab" },
        -- S419 (owner, 2026-12-30): the Hard opponent's deck and its play style apart: the three deck icons of a bot
        -- half, then (past the row's dividing line) the two styles. (Was its three styles, each with its deck:
        -- style_official, style_mstats, style_malelab; those ICONS stay for AgentLink.style_label.)
        agent = { "official", "mstats", "malelab", "play_base", "play_strategist" },
    }
    ---S394: the icon slots a half declares (the longest ROLE_ICONS row; S419: the Hard half's five).
    D.ICON_SLOTS = 5
    ---S419: the Hard half's row: its slot step (five slots in the half's 720 px; a deck half's is D.ICON_STEP), its
    ---labels' font (smaller, for the narrower boxes: "from Malediction Stats" at 0.5 em fits 140 px at 12 px), how
    ---many of its slots are decks (the dividing line and the PLAY STYLE header after them).
    D.AGENT_STEP = 140
    D.AGENT_LABEL_FONT = 12
    D.AGENT_DECKS = 3
    ---S419: the play a style icon stands for (a half's s.play: "base" | "strategist").
    D.PLAY_OF = { play_base = "base", play_strategist = "strategist" }
    ---The style key an agent icon stands for (a half's s.style, sent to the connector as it is: core.STYLES).
    ---S407 (owner, 2026-12-29): the option a half opens on: the first available of these (the player can switch).
    ---The Male Lab pick first; where it is greyed (the same cards as the Malediction Stats list) that list; the box
    ---deck / Base when the Seeker has neither.
    D.DEFAULT_ORDER = {
        human = { "malelab", "mstats", "official" },
        bot = { "malelab", "mstats", "official" },
        -- (S419: the deck as a deck half opens on; the style opens on the Strategist where the deck has notes)
        agent = { "malelab", "mstats", "official" },
    }
    D.STYLE_OF = {
        style_official = "official",
        style_malelab = "malelab",
        style_mstats = "mstats",
    }
    ---S407: the deck kind a style plays (D.choice_of): Base the box deck, Strategist (Male Lab) the Male Lab pick,
    ---Strategist (Malediction Stats) the Seeker's first Malediction Stats list.
    D.STYLE_KIND = { official = "official", malelab = "malelab", mstats = "community" }
    ---S407: an older caller's icon keys, taken quietly as today's ("ranked": the Male Lab pick took its place).
    D.ICON_ALIAS = { ranked = "malelab" }
    ---S400: a Deck Workshop test game's preset halves (D.preset): the line they show, the style an agent half plays a
    ---preset deck with (S407: a Malediction Stats list with the Strategist (Malediction Stats), the Male Lab pick with
    ---the Strategist (Male Lab); any other deck with the Base style), the icon shown picked, and the agent half's style
    ---line.
    D.PRESET_LINE = "Deck Workshop test game"
    D.PRESET_STYLE =
        { community = "mstats", malelab = "malelab", ranked = "official", custom = "official", official = "official" }
    D.PRESET_ICON = { community = "mstats", malelab = "malelab", custom = "custom", official = "official" }
    ---S409: the styles a preset may name for its agent half (D.preset's d.style; D.counter_style's answers).
    D.PRESET_STYLES_OK = { official = true, mstats = true, malelab = true, strategist = true }

    ---S409 (owner, 2026-12-29: "Hard on a built counter"): THE style the Hard opponent plays a Deck Workshop counter
    ---with, read by the Workshop's Play style badge (AnalyserUI.hard_style) and sent by its test game
    ---(WorkshopPlay.preset_of -> D.preset -> AgentLink at READY). `c` = AnalyserUI.counter_for_play()'s table: {
    ---kind = "community" | "ranked" | "custom", built, pick (a ready-made list that is its Seeker's Male Lab pick),
    ---base = { kind, name, pick } (a built counter's base list) }.
    ---  ready-made Malediction Stats list           -> "mstats"     (Strategist (Malediction Stats), that list)
    ---  ready-made top-ranked list, the Male Lab pick -> "malelab"  (Strategist (Male Lab pick), that list)
    ---  ready-made top-ranked list, not the pick      -> "official" (Base: no written plan for it)
    ---  built on a Malediction Stats list            -> "mstats"     (+ the built list and its counter brief)
    ---  built on a top-ranked list, the pick         -> "malelab"    (+ the built list and its counter brief)
    ---  built on a top-ranked list, not the pick     -> "strategist" (game plan, lookups and the Seeker's Base
    ---                                                  advice; + the built list and its counter brief)
    ---nil: no counter.
    ---@return string|nil
    ---S419: `c.play` "base" (the player's choice: the Workshop's Play style icons, the Decks screen's Hard half)
    ---answers "official" whatever the deck; any other `play` the table above. A ready-made Male Lab pick of the
    ---Decks screen (kind "malelab") -> "malelab".
    function D.counter_style(c)
        if type(c) ~= "table" then
            return nil
        end
        if c.play == "base" then
            return "official"
        end
        if c.kind == "malelab" and c.built ~= true then
            return "malelab"
        end
        if c.built == true then
            local b = type(c.base) == "table" and c.base or {}
            -- (S420: a Malediction Stats list that is the Male Lab pick reads our notes on those cards: "malelab")
            if b.kind == "community" and b.pick == true then
                return "malelab"
            end
            if b.kind == "community" then
                return "mstats"
            end
            if b.kind == "ranked" and b.pick == true then
                return "malelab"
            end
            return "strategist"
        end
        -- S420 (owner, 2026-12-30): a Malediction Stats list that IS the Seeker's Male Lab pick plays with our
        -- recommended notes on those very cards ("malelab"); a Stats list that is not the pick keeps "mstats"
        if c.kind == "community" and c.pick == true then
            return "malelab"
        end
        if c.kind == "community" then
            return "mstats"
        end
        if c.kind == "ranked" and c.pick == true then
            return "malelab"
        end
        return "official"
    end
    ---S419 (owner, 2026-12-30): THE RULE of which decks the Strategist plays: a deck with notes (a Malediction Stats
    ---list, the Male Lab pick, a Deck Workshop built counter). `c` as D.counter_style takes it ({ kind, built, pick,
    ---base }; its `play` is not read). The Decks screen's Hard half and the Workshop's counter column both ask it.
    ---@return boolean
    function D.has_notes(c)
        if type(c) ~= "table" then
            return false
        end
        return D.counter_style({ kind = c.kind, built = c.built, pick = c.pick, base = c.base }) ~= "official"
    end

    ---S419: the connector's style key for a Hard half's deck kind and play: "official" (Base, or a deck without
    ---notes), else the Strategist of that deck (D.counter_style: "mstats" | "malelab"). S420: `s` the half, whose
    ---Malediction Stats list may be its Male Lab pick (D.stats_is_pick: then "malelab").
    ---@return string
    function D.style_for(kind, play, s)
        if play ~= "strategist" or not D.has_notes({ kind = kind }) then
            return "official"
        end
        local pick = kind == "community" and s ~= nil and D.stats_is_pick(s)
        return D.counter_style({ kind = kind, pick = pick }) or "official"
    end

    ---S420: is a half's Malediction Stats list (its first) the very list of its Male Lab pick (by cards)?
    ---@return boolean
    function D.stats_is_pick(s)
        return D.malelab_view(s) ~= nil and D.malelab_is_community(s)
    end

    ---S419: a Hard half's play set: `play` "base" | "strategist" (a Strategist on a deck with no notes is Base, and
    ---`forced` then marks it: the next deck with notes brings the Strategist back), its connector key kept in s.style.
    function D._set_play(s, play, forced)
        if play == "strategist" and not D.has_notes({ kind = s.choice }) then
            play, forced = "base", true
        end
        s.play = play
        s.play_forced = forced == true
        s.style = D.style_for(s.choice, s.play, s)
    end

    ---S419: a Hard half's deck changed: the box deck forces Base; a deck with notes after a forced Base brings the
    ---Strategist back; the player's own Base stays.
    function D._deck_changed_play(s)
        if s.play == "strategist" or (s.play_forced and D.has_notes({ kind = s.choice })) then
            D._set_play(s, "strategist")
        else
            D._set_play(s, "base", s.play_forced)
        end
    end

    ---S407 round 5: a preset deck's "Deck" badge (D.badges_of), by its kind ("malelab": by the pick's `from`).
    D.PRESET_BADGE = { community = "mstats", ranked = "mgg", custom = "custom", official = "box" }
    ---S384: the Hard opponent's play styles, in icon order (S407: an agent half paints them in its icon slots; S419:
    ---Base and Strategist, the last two of its row, D.click_style's n).
    D.STYLES = { "play_base", "play_strategist" }
    ---Which colour's crop an icon of a part shows (the Deck Analyser's columns: yours red, the counter blue).
    D.CAP_SIDE = { Red = "red", Blue = "blue", Mine = "red", Counter = "blue" }
    ---The icon picture's window per id prefix (icon_xml: the ring's size less 14).
    D.ICON_WIN = { engineDecks = D.ICON_SIZE - 14, engineAnalyser = 38 }
    ---S383: the see-through plate over a section's background picture (the Seeker panel's PLATE is #1C171980; a
    ---little darker here, as text and card walls sit on it).
    D.COLOR.plate = "#1C1719A6"
    ---The room between a hovered card and its enlarged card (S381).
    D.BIG_GAP = 8

    ---Every seat colour TTS has: the opponent's cover over a hidden wall is visible to all but the owner.
    D.ALL_COLORS =
        { "White", "Brown", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Grey", "Black" }

    -- session memory (never saved: a reload before the decks are confirmed goes back to the main menu)
    D.stage = nil -- nil | "choose" | "loading" | "start"
    -- (S420 fix round: D.auto_start went; nothing set it since the owner's "it shouldnt happen automatically")
    D.sides = {}
    D.big_shown = {} -- viewer ("Red" | "Blue" | "All") -> true while its zoom (S386) is up
    D.zoom = {} -- S386: viewer -> { lift = { side, i }, big = { side, i } } (D.zoom_step; S390)

    -- =================================================================
    -- Small helpers
    -- =================================================================

    ---One guarded attribute write. Never throws.
    function D._set(id, attr, value)
        local ui = rawget(_G, "UI")
        if ui == nil or ui.setAttribute == nil then
            return
        end
        pcall(ui.setAttribute, id, attr, value)
    end

    ---S351 fix round (U27): the last value a REPAINT wrote per id and attribute. The repaints (D._paint: the walls,
    ---the icons, a half's head, wall and footer) write only what changed -- every write is async and goes to every
    ---client online. The screen's own state writes (panels, loading, Start) stay plain D._set writes, made every
    ---time. Cleared by D._forget whenever a screen opens, so a write TTS might have lost is always made again then.
    D._written = {}

    ---Forget what was painted: the next paint of every attribute goes out.
    function D._forget()
        D._written = {}
    end

    ---A repaint's attribute write: skipped when the attribute already holds that value. Never throws.
    function D._paint(id, attr, value)
        local ui = rawget(_G, "UI")
        if ui == nil or ui.setAttribute == nil then
            return
        end
        local key = tostring(id) .. "." .. tostring(attr)
        if D._written[key] ~= nil and D._written[key] == tostring(value) then
            return
        end
        local ok = pcall(ui.setAttribute, id, attr, value)
        D._written[key] = ok and tostring(value) or nil
    end

    ---The longest status line (two lines of the footer's text at 12 px).
    D.STATUS_MAX = 150

    ---A line fit for a status Text: no rich-text brackets (a card name from an import may carry "<size=300>"),
    ---cut to D.STATUS_MAX (U25, U29).
    function D.plain(text, max)
        text = tostring(text or ""):gsub("[<>]", "")
        max = max or D.STATUS_MAX
        if #text > max then
            text = text:sub(1, max - 3) .. "..."
        end
        return text
    end

    function D._say(msg, rgb)
        local p = rawget(_G, "printToAll")
        if p then
            pcall(p, msg, rgb or { r = 1, g = 0.8, b = 0.4 })
        end
    end

    ---The seat colour of a side ("Red" / "Blue"), from State when it names one.
    function D.color_of(side)
        local pk = D.PK[side]
        local p = State and State.players and State.players[pk]
        return (p and p.color) or D.CAPS[side]
    end

    ---Who fills a half: "agent" (the Hard opponent, a remote seat), "bot" (Easy / Normal) or "human".
    ---@param side string "red" | "blue"
    ---@return string
    function D.role_of(side)
        local pk = D.PK[side]
        if State and State.is_remote and State.is_remote(pk) then
            return "agent"
        end
        if State and State.is_bot and State.is_bot(pk) then
            return "bot"
        end
        return "human"
    end

    ---S351 fix round (U4): has a half's role changed since it was read (a seat handed to the bot, an agent seat
    ---taken over, a bot seat given back to a human)?
    function D.roles_changed()
        for _, side in ipairs({ "red", "blue" }) do
            local s = D.sides[side]
            if s and s.role ~= D.role_of(side) then
                return true
            end
        end
        return false
    end

    ---Read every half's role again. A half whose role changed starts over (not ready; a bot or agent half has no
    ---Custom, so a custom pick goes back to the box deck), and a human half is un-readied too: it now sets the other
    ---half's deck as well. Returns whether anything changed.
    ---@return boolean
    function D._refresh_roles()
        local changed = false
        for _, side in ipairs({ "red", "blue" }) do
            local s = D.sides[side]
            local now = s and D.role_of(side) or nil
            if s and now ~= s.role then
                s.role = now
                s.ready = false
                s.status = nil
                if now ~= "human" and s.choice == "custom" then
                    s.choice = "official"
                    -- N1: the custom deck had switched the Seeker: the picked one comes back with the box deck
                    if s.picked and s.seeker ~= s.picked.seeker then
                        D._put_seeker(s, s.picked.seeker, s.picked.lists)
                    end
                end
                -- (S419) a half the agent takes keeps its deck and plays it as the Strategist where it can
                if now == "agent" and not s.preset then
                    D._set_play(s, "strategist")
                end
                changed = true
            end
        end
        if changed then
            for _, side in ipairs({ "red", "blue" }) do
                local s = D.sides[side]
                if s and s.role == "human" then
                    s.ready = false
                end
            end
        end
        return changed
    end

    ---The Seeker's display name (SEEKER_LIST's), or the key.
    function D.seeker_name(key)
        if Setup and Setup.seeker_name then
            local n = Setup.seeker_name(key)
            if n then
                return n
            end
        end
        return tostring(key)
    end

    ---"Sigrith Andravos" -> "SIGRITH ANDRAVOS"; "Londriel, Spellwarden" -> "LONDRIEL".
    function D.short_upper(key)
        local name = D.seeker_name(key)
        return (name:match("^(.-),") or name):upper()
    end

    ---May `color` click in `side`'s half? Hot seat: anyone. Online: a human's half answers its own colour, a bot's
    ---or agent's half answers the other (human) seat. A scripted call (no colour) always may.
    function D.can_click(side, color)
        if color == nil or State == nil or State.hot_seat ~= false then
            return true
        end
        local s = D.sides[side]
        local role = s and s.role or D.role_of(side)
        if role == "human" then
            return color == D.color_of(side)
        end
        return color == D.color_of(D.OTHER[side])
    end

    ---The community list a half would play (the first, for now), or nil.
    function D.community_view(s)
        return s and s.lists and s.lists.community and s.lists.community[1] or nil
    end

    ---S394: the top-ranked list a half would play (the first), or nil. (S407: not a Decks-screen choice any more.)
    function D.ranked_view(s)
        return s and s.lists and s.lists.ranked and s.lists.ranked[1] or nil
    end

    ---S394: is the half's ranked list the very list of its first community one (then the two are one option, and
    ---Top ranked is greyed: the Deck Workshop's counter column)?
    function D.ranked_is_community(s)
        return D.same_cards(D.ranked_view(s), D.community_view(s))
    end

    ---S407: do two list views hold the very same cards (by name and count)? False when either is missing.
    function D.same_cards(a, b)
        if not (a and b and a.cards and b.cards) then
            return false
        end
        for name, n in pairs(a.cards) do
            if b.cards[name] ~= n then
                return false
            end
        end
        for name in pairs(b.cards) do
            if a.cards[name] == nil then
                return false
            end
        end
        return true
    end

    ---S407 (owner, 2026-12-29): is a half's Male Lab pick the very list of its first Malediction Stats one? Then the
    ---deck icon is greyed (the same deck twice is one option); compared by cards, so the day our tuning changes a card
    ---it is offered again. (The Hard styles stay apart: their advice differs.)
    function D.malelab_is_community(s)
        return D.same_cards(D.malelab_view(s), D.community_view(s))
    end

    ---S407: the Male Lab pick a half would play, or nil (no pick for its Seeker in the data).
    function D.malelab_view(s)
        return s and s.lists and s.lists.malelab and s.lists.malelab[1] or nil
    end

    ---The lists an icon of a half offers: the half's own, or (U18) after a custom deck switched the Seeker, the
    ---picked Seeker's (a list icon brings the picked Seeker back). An agent half has no custom deck.
    function D._offer_view(s, icon)
        if
            (icon == "mstats" or icon == "malelab" or icon == "ranked")
            and s.choice == "custom"
            and s.picked
            and s.picked.seeker ~= s.seeker
        then
            return { lists = s.picked.lists }
        end
        return s
    end

    ---The second label line of a greyed icon, when it is not the icon's off_line2 (S394: Top ranked that is the
    ---Malediction Stats list; since S407 only the Deck Workshop's counter column shows Top ranked).
    function D.off_line2(s, icon)
        if icon == "ranked" and s then
            local view = D._offer_view(s, icon)
            if D.ranked_view(view) and D.ranked_is_community(view) then
                return D.ICONS[icon].same_line2
            end
        end
        -- (S407) the Male Lab pick that is the Malediction Stats list
        if icon == "malelab" and s then
            local view = D._offer_view(s, icon)
            if D.malelab_view(view) and D.malelab_is_community(view) then
                return D.ICONS[icon].same_line2
            end
        end
        return nil
    end

    ---S407: an available icon's second line where it is the half's own: Male Lab's credits where its pick started
    ---(D.MALELAB_LINE2 by the generated `from`). Nil: the icon's line2.
    function D.on_line2(s, icon)
        if icon == "malelab" and s then
            local from = D.malelab_from(s, icon)
            return from and D.MALELAB_LINE2[from] or nil
        end
        return nil
    end

    ---S418: where the Male Lab pick a half's Male Lab icon offers started (the generated `from`: "mstats" | "ranked"),
    ---or nil. The one source of the icon's second line (D.on_line2) and its picture (D.list_icon_image).
    ---@return string|nil
    function D.malelab_from(s, icon)
        local mv = s and D.malelab_view(D._offer_view(s, icon or "malelab")) or nil
        return mv and mv.from or nil
    end

    ---S418: the picture a deck-list icon of a half shows in place of its own (nil: its own). Only the Male Lab deck
    ---icon has one, by where its pick started.
    ---@return string|nil
    function D.list_icon_image(s, icon)
        if icon ~= "malelab" or not s then
            return nil
        end
        local from = D.malelab_from(s, icon)
        return from and D.MALELAB_ICON_BY_FROM[from] or nil
    end

    ---S407 round 5: the badges a half shows under its row for an icon, in row order: { { group, key }... }. The
    ---Male Lab deck's badge and the Male Lab advice's badges follow the generated data (the pick's `from`,
    ---`malelab_advice_keys`); a Workshop preset's deck badge follows its own kind.
    ---@return table[]
    function D.badges_of(s, icon)
        local mv = s and D.malelab_view(D._offer_view(s, icon)) or nil
        local ml_deck = (mv and mv.from == "ranked") and "mgg" or "mstats"
        local deck = ({
            official = "box",
            mstats = "mstats",
            malelab = ml_deck,
            custom = "custom",
            ranked = "mgg",
            style_official = "box",
            style_mstats = "mstats",
            style_malelab = ml_deck,
        })[icon]
        if s and s.preset then
            deck = (s.preset.kind == "malelab") and ml_deck or D.PRESET_BADGE[s.preset.kind] or deck
        end
        local out = {}
        if deck then
            out[#out + 1] = { "deck", deck }
        end
        if icon == "style_mstats" then
            out[#out + 1] = { "advice", "mstats" }
        elseif icon == "style_malelab" then
            for _, c in ipairs((s and s.lists and s.lists.malelab_advice_keys) or {}) do
                out[#out + 1] = { "advice", c }
            end
        end
        if icon == "malelab" or icon == "style_malelab" then
            out[#out + 1] = { "tuned", "malelab" }
        end
        if icon == "style_official" then
            out[#out + 1] = { "style", "base" }
        elseif icon == "style_mstats" or icon == "style_malelab" or icon == "style_strategist" then
            -- (S409: a Workshop built counter on a top-ranked list that is not the pick plays the plain Strategist)
            out[#out + 1] = { "style", "strategist" }
        end
        return out
    end

    ---S407 round 5: a group word's width in the badge row (bold, about 0.6 em a character). (`words`: another row's
    ---group words, D.badge_row; default the Decks screen's.)
    function D.badge_word_w(group, words)
        -- (live 2026-12-31: "Recommended" wrapped in the 0.6 em box; the long word gets its measured room)
        local word = (words or D.BADGE_WORD)[group]
        return math.max(math.ceil(#word * D.BADGE_FONT * 0.6) + 2, (word == "Recommended") and 98 or 0)
    end

    ---(owner, 2026-12-29) a badge row's description, the Decks screen's by default: `o` overrides any of { prefix (id
    ---stem), y (the row's top in its parent), x (its left), w (the width it is centred in, or starts at x when `left`),
    ---size (a badge's side), groups, badges, tips, words, glyphs, images (badge key -> asset name; default
    ---"engineMenu_badge_<key>"), hover (the Decks link's hover handlers) }. The Deck Workshop's counter column draws
    ---its own row with it (lua/analyser_ui.lua).
    ---@return table
    function D.badge_row(o)
        o = o or {}
        local r = {
            prefix = "engineDecks",
            y = D.BADGE_Y,
            x = 0,
            w = D.HALF_W,
            size = D.BADGE_SIZE,
            groups = D.BADGE_GROUPS,
            badges = D.BADGES,
            tips = D.BADGE_TIP,
            words = D.BADGE_WORD,
            glyphs = D.BADGE_GLYPH,
            images = {},
            hover = true,
            left = false,
            -- (S419) a group whose badges are a CHOICE: group -> the click handler's stem (the badge key appended);
            -- its badges are drawn inset in a ring the paint colours (gold: the one chosen). `inert` badge keys of
            -- such a group take no click; `dim` badge keys show their picture greyed.
            choice = {},
            inert = {},
            dim = {},
        }
        for k, v in pairs(o) do
            r[k] = v
        end
        return r
    end

    ---Is the icon available in this half (a greyed icon is inert)? (S407: "ranked" is the Deck Workshop's counter
    ---column's icon, no Decks-screen half offers it.)
    function D.icon_available(s, icon)
        if icon == "mstats" or icon == "style_mstats" then
            -- (U18) after a custom deck switched the Seeker, Malediction Stats goes back to the picked Seeker's list
            return D.community_view(D._offer_view(s, icon)) ~= nil
        end
        if icon == "malelab" then
            -- (S407) greyed while it is the Malediction Stats list (a deck half: the same deck twice)
            local view = D._offer_view(s, icon)
            return D.malelab_view(view) ~= nil and not D.malelab_is_community(view)
        end
        if icon == "style_malelab" then
            -- (S407) the Hard style is offered even then: its advice differs from the Malediction Stats style's
            return D.malelab_view(s) ~= nil
        end
        if icon == "ranked" then
            local view = D._offer_view(s, icon)
            return D.ranked_view(view) ~= nil and not D.ranked_is_community(view)
        end
        if icon == "custom" then
            return s.role == "human"
        end
        -- (S419) the Strategist plays only a deck with notes; Base any deck
        if icon == "play_strategist" then
            return D.has_notes({ kind = s.choice })
        end
        return D.ICONS[icon] ~= nil
    end

    ---The icon that shows as picked in a half.
    ---(S419: a Hard half's deck icon, as on a deck half; its style icon is D.play_picked's.)
    function D.picked_icon(s)
        if s.choice == "community" then
            return "mstats"
        end
        return s.choice or "official"
    end

    ---S419: is a style icon (D.PLAY_OF) the play a Hard half's style is?
    function D.play_picked(s, icon)
        local play = (s.style == nil or s.style == "official") and "base" or "strategist"
        return D.PLAY_OF[icon] ~= nil and D.PLAY_OF[icon] == play
    end

    ---What a half will play: { seeker, kind, name, cards, faces, style }.
    ---@param side string
    ---@return table|nil
    function D.choice_of(side)
        local s = D.sides[side]
        if not s then
            return nil
        end
        -- (S400) a Deck Workshop test game's half plays its preset deck, whatever the icons would pick
        if s.preset then
            local p = s.preset
            local pstyle, counter = nil, nil
            if s.role == "agent" then
                pstyle = s.style or "official"
                -- (S409) the built counter's base list, use lines and why-lines, for the agent's /setup only
                counter = p.counter
            end
            return {
                seeker = s.seeker,
                kind = p.kind,
                name = p.name,
                cards = p.cards,
                faces = p.faces,
                style = pstyle,
                counter = counter,
            }
        end
        local kind = s.choice
        local style = nil
        if s.role == "agent" then
            -- (S419) the deck chosen, played with the style chosen (D.style_for: the connector's key)
            style = D.style_for(kind, s.play, s)
        end
        local out = { seeker = s.seeker, style = style }
        local cv = D.community_view(s)
        local mv = D.malelab_view(s)
        if kind == "community" and cv then
            out.kind, out.name, out.cards = "community", cv.name, cv.cards
        elseif kind == "malelab" and mv then
            out.kind, out.name, out.cards = "malelab", mv.name, mv.cards
        elseif kind == "custom" and s.custom then
            out.kind, out.name, out.cards, out.faces =
                "custom", s.custom.name or "Custom", s.custom.cards, s.custom.faces
        else
            local ov = s.lists and s.lists.official
            out.kind, out.name, out.cards = "official", "Official", ov and ov.cards or nil
        end
        return out
    end

    ---The wall entries a half shows now (DeckBuild.entries order).
    function D.entries_of(side)
        local c = D.choice_of(side)
        if not c then
            return {}
        end
        if D.sides[side].preset then
            return D.sides[side].preset.entries
        end
        if c.kind == "custom" then
            return (DeckBuild and DeckBuild.entries) and DeckBuild.entries(c.cards, c.faces) or {}
        end
        local s = D.sides[side]
        local view = (c.kind == "community") and D.community_view(s)
            or (c.kind == "malelab") and D.malelab_view(s)
            or (s.lists and s.lists.official)
        return (view and view.entries) or {}
    end

    -- =================================================================
    -- The XML (installed once by main.lua's onLoad)
    -- =================================================================

    ---S355: the icons' spacing, which is also each label's width. 170, not 140: at 12 px a character is about
    ---6 px, and "plans ahead, uses lookups" (25 characters, 150 px) was cut in a 140 px box.
    ---S388: 210 (was 170), for the larger icons and their 15 px labels.
    ---S394: 170 (was 210), for four icons: the four label boxes take 680 of the half's 720. The longest label line a
    ---deck half shows is "the deck from the box" (S407; 21 characters, about 158 px at 15 px).
    D.ICON_STEP = 170

    ---Slot n's left edge (its label box's; the ring is centred in it) in a row of `count` slots (default
    ---the deck half's four) centred on the half. (S419: `step` the slot step, default D.ICON_STEP; the Hard half's
    ---D.AGENT_STEP.)
    function D._icon_x(n, count, step)
        -- (S419: the default is the deck half's four-slot row; ICON_SLOTS counts the Hard half's fifth slot too)
        count = count or #D.ROLE_ICONS.human
        step = step or D.ICON_STEP
        return math.floor((D.HALF_W - count * step) / 2) + (n - 1) * step
    end

    ---S419: a role's icon row: { count, step, font } (the Hard half: five narrower slots, a smaller label font).
    ---@return table
    function D.row_of(role)
        local count = #(D.ROLE_ICONS[role] or {})
        if role == "agent" then
            return { count = count, step = D.AGENT_STEP, font = D.AGENT_LABEL_FONT }
        end
        return { count = count, step = D.ICON_STEP, font = D.LABEL_FONT }
    end

    ---S419: the Hard half's dividing line, between its deck icons and its styles: { x, y, w, h } in half pixels.
    ---@return table
    function D.row_sep_rect()
        local x = D._icon_x(D.AGENT_DECKS + 1, #D.ROLE_ICONS.agent, D.AGENT_STEP) - 1
        return { x = x, y = D.ROW_HEAD_Y, w = 2, h = D.LABEL_Y + D.LABEL_H - D.ROW_HEAD_Y }
    end

    ---Slot i's upper left in its half, for the card size `sz` (D.card_size_for; default the 4-row size).
    function D._slot_xy(i, sz)
        sz = sz or D.card_size_for(D.SLOTS)
        local cols = sz.cols or D.COLS
        local col = (i - 1) % cols
        local row = math.floor((i - 1) / cols)
        return sz.x + col * (sz.w + D.CARD_GAP), D.WALL_Y + row * (sz.h + D.CARD_GAP)
    end

    ---S389 (owner, fourth look follow-up): the wall's card size for a deck of n distinct cards: { w, h, x (the
    ---wall's left edge in the half), rows }. Up to 3 rows (24): the largest card in a card's proportions (78 x 109)
    ---that fits 8 to a row inside the half (14 px each side) and 3 rows in WALL_Y..WALL_BOTTOM; 4 rows: CARD_W x
    ---CARD_H (S388). The wall's top is WALL_Y either way, so the two halves stay level.
    ---(sixth look) Three sizes: up to 18 distinct cards six to a row (3 rows), 19..24 eight to a row (3 rows), 25..32
    ---eight to a row (4 rows, S388's CARD_W x CARD_H). `cols` is in the result.
    ---@return table
    function D.card_size_for(n)
        n = tonumber(n) or 0
        if n > 3 * D.COLS then
            return { w = D.CARD_W, h = D.CARD_H, x = D.WALL_X, rows = 4, cols = D.COLS }
        end
        return D._largest_card(n <= 18 and 6 or D.COLS, 3)
    end

    ---The largest card in a card's proportions with `cols` to a row inside the half (14 px each side) and `rows`
    ---rows in WALL_Y..WALL_BOTTOM, centred: { w, h, x, rows, cols }.
    function D._largest_card(cols, rows)
        local g = D.CARD_GAP
        local function h_of(w)
            return math.floor(w * 109 / 78 + 0.5)
        end
        local w = math.floor((D.HALF_W - 28 - (cols - 1) * g) / cols)
        while w > 1 and rows * h_of(w) + (rows - 1) * g > D.WALL_BOTTOM - D.WALL_Y do
            w = w - 1
        end
        local x = math.floor((D.HALF_W - (cols * w + (cols - 1) * g)) / 2)
        return { w = w, h = h_of(w), x = x, rows = rows, cols = cols }
    end

    ---S389: the card size a half's wall is painted at now (the 4-row size before its first paint).
    function D.card_size(side)
        local s = D.sides[side]
        return (s and s.size) or D.card_size_for(D.SLOTS)
    end

    -- =================================================================
    -- Shared parts (S353: the Deck Analyser, lua/analyser_ui.lua, draws its walls, icons and enlarged card with
    -- these, under its own id prefix). `prefix` is the id stem ("engineDecks", "engineAnalyser"), `cap` the part's
    -- name in its ids ("Red", "Mine", ...).
    -- =================================================================

    ---One icon: ring, disc, picture, glyph, the click button and the two-line label. o = { prefix, cap, n, x, y
    ---(ring's upper left), size (ring), font (glyph), label_x, label_y, label_w, label_h, label_font, handler,
    ---icon (an ICONS key), picked }. (S407: no hover popups; the description line under the row says what the chosen
    ---icon is. Live, 2026-12-29, a tooltip written by setAttribute after the panel was built never showed.)
    function D.icon_xml(xml, o)
        local C = D.COLOR
        local f = string.format
        local icon = D.ICONS[o.icon]
        local id = o.cap .. "_" .. o.n
        local s = o.size
        -- (S419: `hidden` declares the slot hidden: the Hard half's fifth slot, which no other half shows)
        local hid = o.hidden and ' active="false"' or ""
        xml[#xml + 1] = f(
            '<Panel id="%sIconRing_%s"%s rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d"'
                .. ' color="%s">',
            o.prefix,
            id,
            hid,
            o.x,
            o.y,
            s,
            s,
            o.picked and C.gold or C.frame
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            s - 6,
            s - 6,
            C.disc
        )
        -- (S383) the picture in a square window, so a crop of a larger picture shows only its part (Mask technique)
        xml[#xml + 1] = f(
            '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                .. ' showMaskGraphic="false">',
            s - 14,
            s - 14
        )
        xml[#xml + 1] = f(
            '<Image id="%sIconImg_%s" active="false" raycastTarget="false"'
                .. ' image="engineSeekerTile_custom" preserveAspect="true" rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" />',
            o.prefix,
            id,
            s - 14,
            s - 14
        )
        xml[#xml + 1] = "</Mask>"
        xml[#xml + 1] = f(
            '<Text id="%sIconGlyph_%s" raycastTarget="false" text="%s"'
                .. ' rectAlignment="MiddleCenter" width="%d" height="%d" fontSize="%d" fontStyle="Bold"'
                .. ' color="%s" alignment="MiddleCenter" />',
            o.prefix,
            id,
            icon.glyph,
            s - 6,
            s - 6,
            o.font,
            o.picked and C.gold or C.muted
        )
        xml[#xml + 1] = f(
            '<Button id="%sIcon_%s" onClick="%s" text=""'
                .. ' rectAlignment="MiddleCenter" width="%d" height="%d"'
                .. ' colors="#00000000|#FFFFFF22|#FFFFFF44|#00000000" />',
            o.prefix,
            id,
            o.handler,
            s,
            s
        )
        xml[#xml + 1] = "</Panel>"
        xml[#xml + 1] = f(
            '<Text id="%sIconLabel_%s"%s raycastTarget="false" text="%s&#xA;%s"'
                .. ' rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d" fontSize="%d"'
                .. ' color="%s" alignment="UpperCenter" />',
            o.prefix,
            id,
            hid,
            icon.line1,
            icon.line2,
            o.label_x,
            o.label_y,
            o.label_w,
            o.label_h,
            o.label_font,
            o.picked and C.gold or C.muted
        )
    end

    ---S383: what an icon's picture window shows: { image, w, h, offset } (the Image's attributes inside a `win` x
    ---`win` Mask), or nil when the icon has no picture (its glyph shows). `side` "red" | "blue" picks a per-colour
    ---crop.
    ---@return table|nil
    function D.icon_picture(icon, side, win)
        if icon.crop then
            local c = icon.crop
            local art = D.ART[c.art]
            local cx, cy = c.cx, c.cy
            if c[side] then
                cx, cy = c[side][1], c[side][2]
            end
            local k = win / c.span
            local function r(v)
                return math.floor(v + 0.5)
            end
            return {
                image = art.image,
                w = tostring(r(art.w * k)),
                h = tostring(r(art.h * k)),
                offset = string.format("%d %d", r(win / 2 - cx * k), r(cy * k - win / 2)),
            }
        end
        if icon.image and D.image_known(icon.image) then
            return { image = icon.image, w = tostring(win), h = tostring(win), offset = "0 0" }
        end
        return nil
    end

    ---S394: may an icon show this picture? An address always; a custom UI asset name only when Setup registers an
    ---asset of that name (Setup.faction_assets; without Setup to ask, yes, as before). Never throws.
    ---@param image string
    ---@return boolean
    function D.image_known(image)
        if type(image) ~= "string" or image == "" then
            return false
        end
        if image:find("://", 1, true) then
            return true
        end
        local setup = rawget(_G, "Setup")
        if type(setup) ~= "table" or type(setup.faction_assets) ~= "function" then
            return true
        end
        local ok, rows = pcall(setup.faction_assets)
        if not ok or type(rows) ~= "table" then
            return true
        end
        for _, row in ipairs(rows) do
            if type(row) == "table" and row.name == image then
                return true
            end
        end
        return false
    end

    ---S383 (owner, 2026-12-28): a section's background, as the SELECT YOUR SEEKERS panel draws each side: its
    ---picture (D.ART.panel, the vortex of the side's colour, scaled to the section's height without stretching:
    ---Red's from the picture's left edge, Blue's from its right) under a see-through plate. A w x h section,
    ---centred in the element it is written into; nothing in it takes the pointer. (Third look: the vortex is centred
    ---on the section, D.section_art_geom.)
    ---The vortex centres in D.ART.panel (measured), by side colour.
    D.VORTEX = { red = { 148, 218 }, blue = { 1543, 223 } }

    ---(owner, third look) Where a section's picture goes: unstretched, scaled up until it covers the whole w x h
    ---section with the vortex of the side's colour on the section's centre; the rest overflows and the Mask cuts it.
    ---Returns { x, y, w, h }: the Image's offsetXY (UpperLeft: x right, y up) and size.
    ---@return table
    function D.section_art_geom(side, w, h)
        local art = D.ART.panel
        local c = D.VORTEX[side] or D.VORTEX.red
        local k = math.max(h / art.h, (w / 2) / math.min(c[1], art.w - c[1]), (h / 2) / math.min(c[2], art.h - c[2]))
        local function r(v)
            return math.floor(v + 0.5)
        end
        return { x = r(w / 2 - c[1] * k), y = r(c[2] * k - h / 2), w = r(art.w * k), h = r(art.h * k) }
    end

    function D.section_art_xml(xml, side, w, h)
        local f = string.format
        local art = D.ART.panel
        local g = D.section_art_geom(side, w, h)
        xml[#xml + 1] = f(
            '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                .. ' showMaskGraphic="false">',
            w,
            h
        )
        xml[#xml + 1] = f(
            '<Image raycastTarget="false" image="%s" rectAlignment="UpperLeft" offsetXY="%d %d" width="%d"'
                .. ' height="%d" />',
            art.image,
            g.x,
            g.y,
            g.w,
            g.h
        )
        xml[#xml + 1] = "</Mask>"
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            w,
            h,
            D.COLOR.plate
        )
    end

    ---S383: THE wait card (the Decks screen's LOAD, the Deck Workshop's LOAD, the connector's pairing): a small
    ---centred card shown while TTS 2.0 holds a request for the host's Permissions prompt, with its title, the
    ---instruction, a note and one button back. o = { id, title, line, note, back_text, back_handler }; its parts are
    ---<id>Title, <id>Line, <id>Note and <id>Back. Declared hidden. ASCII texts only.
    ---S410: 260 high (was 220), the note four lines (was two): it says why the permission is asked and what goes
    ---where.
    D.WAIT_CARD_W, D.WAIT_CARD_H = 560, 260
    function D.wait_card_xml(xml, o)
        local C = D.COLOR
        local f = string.format
        xml[#xml + 1] = f(
            '<Panel id="%s" active="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s">',
            o.id,
            D.WAIT_CARD_W,
            D.WAIT_CARD_H,
            C.frame
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            D.WAIT_CARD_W - 4,
            D.WAIT_CARD_H - 4,
            C.panel
        )
        xml[#xml + 1] = f(
            '<Text id="%sTitle" raycastTarget="false" text="%s"'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -16" width="520" height="34" fontSize="22"'
                .. ' fontStyle="Bold" color="%s" alignment="MiddleCenter" />',
            o.id,
            o.title,
            C.gold
        )
        xml[#xml + 1] = f(
            '<Text id="%sLine" raycastTarget="false" text="%s"'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -58" width="520" height="48" fontSize="16" color="%s"'
                .. ' alignment="MiddleCenter" horizontalOverflow="Wrap" />',
            o.id,
            o.line,
            C.text
        )
        xml[#xml + 1] = f(
            '<Text id="%sNote" raycastTarget="false" text="%s"'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -110" width="520" height="80" fontSize="13" color="%s"'
                .. ' alignment="MiddleCenter" horizontalOverflow="Wrap" />',
            o.id,
            o.note,
            C.muted
        )
        xml[#xml + 1] = f(
            '<Button id="%sBack" onClick="%s" text="%s"'
                .. ' rectAlignment="LowerCenter" offsetXY="0 18" width="200" height="40" fontSize="16"'
                .. ' fontStyle="Bold" textColor="#1A1410" colors="%s|#FFD97A|#C9A23A|#F0C85A66" />',
            o.id,
            o.back_handler,
            o.back_text,
            C.gold
        )
        xml[#xml + 1] = "</Panel>"
    end

    ---S381: where an enlarged card (w x h, its frame included) goes beside a hovered card `card` = { x, y, w, h }
    ---inside `area` = { l, r, t, b } (panel pixels from the upper left): to the card's right when that fits, else to
    ---its left, level with the card's top and kept inside the area's height; it never covers the card itself. When
    ---neither side fits, below the card (else above it), kept inside the area's width.
    ---@return number x
    ---@return number y
    function D.big_offset(card, area, w, h)
        local gap = D.BIG_GAP
        local x = nil
        if card.x + card.w + gap + w <= area.r then
            x = card.x + card.w + gap
        elseif card.x - gap - w >= area.l then
            x = card.x - gap - w
        end
        if x then
            return x, math.max(area.t, math.min(card.y, area.b - h))
        end
        x = math.max(area.l, math.min(card.x, area.r - w))
        local below = card.y + card.h + gap
        if below + h <= area.b then
            return x, below
        end
        return x, math.max(area.t, card.y - gap - h)
    end

    ---Paint one icon: `key` an ICONS key (nil: the slot is hidden), `on` available (greyed when not), `picked`.
    ---(S394: `off_text`, when given, is a greyed icon's second line in place of its off_line2. S407: the popups are
    ---declared in the XML, D.icon_xml; nothing here writes a tooltip. S418: `image`, when given, is the picture in
    ---place of the icon's own, where it is registered (D.image_known): the Male Lab pick's by its source.)
    function D.paint_icon_slot(prefix, cap, n, key, on, picked, off_text, on_text, image)
        local C = D.COLOR
        local id = cap .. "_" .. n
        local ring = prefix .. "IconRing_" .. id
        local label = prefix .. "IconLabel_" .. id
        if not key then
            D._paint(ring, "active", "false")
            D._paint(label, "active", "false")
            return
        end
        local icon = D.ICONS[key]
        local tint = picked and C.gold or (on and C.muted or C.dim)
        D._paint(ring, "active", "true")
        D._paint(label, "active", "true")
        D._paint(ring, "color", picked and C.gold or C.frame)
        local img = prefix .. "IconImg_" .. id
        local glyph = prefix .. "IconGlyph_" .. id
        local side, win = D.CAP_SIDE[cap] or "red", D.ICON_WIN[prefix] or 46
        local pic = nil
        if image and not icon.crop then
            pic = D.icon_picture({ glyph = icon.glyph, image = image }, side, win)
        end
        pic = pic or D.icon_picture(icon, side, win)
        if pic then
            D._paint(img, "image", pic.image)
            D._paint(img, "width", pic.w)
            D._paint(img, "height", pic.h)
            D._paint(img, "offsetXY", pic.offset)
            D._paint(img, "color", on and "#FFFFFFFF" or "#FFFFFF55")
            D._paint(img, "active", "true")
            D._paint(glyph, "active", "false")
        else
            D._paint(img, "active", "false")
            D._paint(glyph, "text", icon.glyph)
            D._paint(glyph, "color", tint)
            D._paint(glyph, "active", "true")
        end
        -- (S407: `on_text`, when given, is an available icon's second line in place of its line2)
        local line2 = (not on and (off_text or icon.off_line2)) or (on and on_text) or icon.line2
        D._paint(label, "text", icon.line1 .. "\n" .. line2)
        D._paint(label, "color", tint)
    end

    ---A wall's pre-declared card slots (declared hidden). o = { prefix, cap, slots, cols, x, y (first slot's upper
    ---left), w, h, gap, hover, hover_end, click (handler names; S386: a click zooms the card full size) }.
    function D.wall_slots_xml(xml, o)
        local C = D.COLOR
        local f = string.format
        for i = 1, o.slots do
            local col = (i - 1) % o.cols
            local row = math.floor((i - 1) / o.cols)
            local x, y = o.x + col * (o.w + o.gap), o.y + row * (o.h + o.gap)
            local id = o.cap .. "_" .. i
            xml[#xml + 1] = f(
                '<Panel id="%sCard_%s" active="false" onMouseEnter="%s"'
                    .. ' onMouseExit="%s" onClick="%s" rectAlignment="UpperLeft" offsetXY="%d -%d"'
                    .. ' width="%d" height="%d" color="#2A2224">',
                o.prefix,
                id,
                o.hover,
                o.hover_end,
                o.click,
                x,
                y,
                o.w,
                o.h
            )
            -- (S389: the Mask has an id, as a Decks half resizes its cards by the rows its deck needs)
            xml[#xml + 1] = f(
                '<Mask id="%sCardMask_%s" raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d"'
                    .. ' color="#FFFFFF" showMaskGraphic="false">',
                o.prefix,
                id,
                o.w,
                o.h
            )
            xml[#xml + 1] = f(
                '<Image id="%sCardImg_%s" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
                o.prefix,
                id,
                o.w,
                o.h
            )
            xml[#xml + 1] = "</Mask>"
            xml[#xml + 1] = f(
                '<Panel id="%sCardEdge_%s" raycastTarget="false" rectAlignment="LowerCenter" width="%d"'
                    .. ' height="4" color="%s" />',
                o.prefix,
                id,
                o.w,
                C.frame
            )
            xml[#xml + 1] = '<Panel raycastTarget="false" rectAlignment="UpperRight" offsetXY="-2 -2" width="20"'
                .. ' height="17" color="#141012CC">'
            xml[#xml + 1] = f(
                '<Text id="%sCardN_%s" raycastTarget="false" text="" fontSize="12" fontStyle="Bold"'
                    .. ' color="%s" alignment="MiddleCenter" />',
                o.prefix,
                id,
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
            xml[#xml + 1] = "</Panel>"
        end
    end

    ---Paint a wall's slots from `entries` (DeckBuild.entries rows); slots past the entries are hidden.
    function D.paint_wall_slots(prefix, cap, entries, slots, w, h)
        for i = 1, slots do
            local e = entries[i]
            local id = cap .. "_" .. i
            local slot = prefix .. "Card_" .. id
            if e then
                local face = e.face
                    or { url = (DeckBuild and DeckBuild.CARD_BACK_URL) or "", cols = 1, rows = 1, cell = 0 }
                local iw, ih, off = D.mask_attrs(face, w, h)
                local img = prefix .. "CardImg_" .. id
                D._paint(img, "image", face.url)
                D._paint(img, "width", iw)
                D._paint(img, "height", ih)
                D._paint(img, "offsetXY", off)
                D._paint(prefix .. "CardEdge_" .. id, "color", D.EDGE[e.card_type] or D.COLOR.frame)
                D._paint(prefix .. "CardN_" .. id, "text", tostring(e.count or 1))
                D._paint(slot, "active", "true")
            else
                D._paint(slot, "active", "false")
            end
        end
    end

    ---One viewer's enlarged card panel (declared hidden). `viewer` "Red" | "Blue" restricts it to that colour; "All"
    ---is seen by everyone (hot seat).
    function D.big_panel_xml(xml, prefix, viewer, w, h)
        local f = string.format
        local vis = (viewer == "All") and "" or f(' visibility="%s"', viewer)
        xml[#xml + 1] = f(
            '<Panel id="%sBig_%s" active="false" raycastTarget="false"%s rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" color="%s">',
            prefix,
            viewer,
            vis,
            w + 6,
            h + 6,
            D.COLOR.gold
        )
        xml[#xml + 1] = f(
            '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                .. ' showMaskGraphic="false">',
            w,
            h
        )
        xml[#xml + 1] = f(
            '<Image id="%sBigImg_%s" raycastTarget="false" image="engineSeekerTile_custom"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
            prefix,
            viewer,
            w,
            h
        )
        xml[#xml + 1] = "</Mask>"
        -- S390 (owner, 2026-12-28): the full-size card stays open until a click on itself (this see-through cover),
        -- and carries two arrows on its edges that step through the same wall (a mod cannot read the arrow keys)
        local on = "on" .. (prefix:gsub("^engine", ""))
        xml[#xml + 1] = f(
            '<Button id="%sBigClose_%s" onClick="%sBigClose" text="" tooltip="Close" rectAlignment="MiddleCenter"'
                .. ' width="%d" height="%d" colors="#00000000|#00000000|#00000000|#00000000" />',
            prefix,
            viewer,
            on,
            w + 6,
            h + 6
        )
        for _, a in ipairs({
            { "Prev", "&lt;", "MiddleLeft", 3, "Previous card" },
            { "Next", "&gt;", "MiddleRight", -3, "Next card" },
        }) do
            xml[#xml + 1] = f(
                '<Button id="%sBig%s_%s" onClick="%sBig%s" text="%s" tooltip="%s" rectAlignment="%s" offsetXY="%d 0"'
                    .. ' width="%d" height="%d" fontSize="30" fontStyle="Bold" textColor="%s"'
                    .. ' colors="#141012E6|#2A2416F2|#3A3020F2|#14101266" />',
                prefix,
                a[1],
                viewer,
                on,
                a[1],
                a[2],
                a[5],
                a[3],
                a[4],
                D.ARROW_W,
                D.ARROW_H,
                D.COLOR.gold
            )
        end
        xml[#xml + 1] = "</Panel>"
    end

    ---S390: the arrows' size (pixels) on the full-size card's left and right edges, inside its 3 px frame.
    D.ARROW_W, D.ARROW_H = 34, 60

    ---S390: where the arrows are, in panel pixels from the screen panel's upper left, for a full-size card placed at
    ---(bx, by) (its frame's upper left, as D.big_xy / AnalyserUI.big_xy give): { prev = rect, next = rect }.
    function D.arrow_rects(bx, by)
        local fw, fh = D.BIG_W + 6, D.BIG_H + 6
        local y = by + math.floor(fh / 2 - D.ARROW_H / 2)
        return {
            prev = { x = bx + 3, y = y, w = D.ARROW_W, h = D.ARROW_H },
            next = { x = bx + fw - 3 - D.ARROW_W, y = y, w = D.ARROW_W, h = D.ARROW_H },
        }
    end

    ---Show `face` in a viewer's enlarged card panel at `offset` ("x -y" from the panel's upper left).
    function D.show_big_card(prefix, viewer, face, w, h, offset)
        local iw, ih, off = D.mask_attrs(face, w, h)
        local img = prefix .. "BigImg_" .. viewer
        D._set(img, "image", face.url)
        D._set(img, "width", iw)
        D._set(img, "height", ih)
        D._set(img, "offsetXY", off)
        D._set(prefix .. "Big_" .. viewer, "offsetXY", offset)
        D._set(prefix .. "Big_" .. viewer, "active", "true")
    end

    ---S386: the hovered card's first zoom step: it grows by LIFT_SCALE in place, drawn over its neighbours, with a
    ---small drawn magnifier on it (a click on the card shows the full-size card).
    D.LIFT_SCALE = 1.5
    ---The magnifier's size and picture (a round badge with a magnifying glass).
    D.MAG = 26
    D.MAG_URL = "engineMenu_zoom"

    ---One viewer's lift panel and magnifier (declared hidden; `viewer` as D.big_panel_xml). `w` x `h`: the lifted
    ---card, its 3 px frame not included.
    function D.lift_panel_xml(xml, prefix, viewer, w, h)
        local f = string.format
        local C = D.COLOR
        local vis = (viewer == "All") and "" or f(' visibility="%s"', viewer)
        xml[#xml + 1] = f(
            '<Panel id="%sLift_%s" active="false" raycastTarget="false"%s rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" color="%s">',
            prefix,
            viewer,
            vis,
            w + 6,
            h + 6,
            C.gold
        )
        xml[#xml + 1] = f(
            '<Mask id="%sLiftMask_%s" raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d"'
                .. ' color="#FFFFFF" showMaskGraphic="false">',
            prefix,
            viewer,
            w,
            h
        )
        xml[#xml + 1] = f(
            '<Image id="%sLiftImg_%s" raycastTarget="false" image="engineSeekerTile_custom"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
            prefix,
            viewer,
            w,
            h
        )
        xml[#xml + 1] = "</Mask>"
        xml[#xml + 1] = "</Panel>"
        -- the magnifier: one picture (a round dark badge with a gold magnifying glass)
        local m = D.MAG
        xml[#xml + 1] = f(
            '<Panel id="%sMag_%s" active="false" raycastTarget="false"%s rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" color="#00000000">',
            prefix,
            viewer,
            vis,
            m,
            m
        )
        xml[#xml + 1] = f(
            '<Image raycastTarget="false" image="%s" preserveAspect="true" rectAlignment="MiddleCenter"'
                .. ' width="%d" height="%d" />',
            D.MAG_URL,
            m,
            m
        )
        xml[#xml + 1] = "</Panel>"
    end

    ---Show `face` lifted at `rect` (= { x, y, w, h }, the frame included; panel pixels) with the magnifier at (mx, my).
    function D.show_lift(prefix, viewer, face, rect, mx, my)
        local iw, ih, off = D.mask_attrs(face, rect.w - 6, rect.h - 6)
        local img = prefix .. "LiftImg_" .. viewer
        D._set(img, "image", face.url)
        D._set(img, "width", iw)
        D._set(img, "height", ih)
        D._set(img, "offsetXY", off)
        -- (S389) sized for the card it lifts (a Decks half's cards change size with its deck's rows)
        D._set(prefix .. "LiftMask_" .. viewer, "width", tostring(rect.w - 6))
        D._set(prefix .. "LiftMask_" .. viewer, "height", tostring(rect.h - 6))
        D._set(prefix .. "Lift_" .. viewer, "width", tostring(rect.w))
        D._set(prefix .. "Lift_" .. viewer, "height", tostring(rect.h))
        D._set(prefix .. "Lift_" .. viewer, "offsetXY", string.format("%d -%d", rect.x, rect.y))
        D._set(prefix .. "Lift_" .. viewer, "active", "true")
        D._set(prefix .. "Mag_" .. viewer, "offsetXY", string.format("%d -%d", mx, my))
        D._set(prefix .. "Mag_" .. viewer, "active", "true")
    end

    ---Take the lift and its magnifier down.
    function D.hide_lift(prefix, viewer)
        D._set(prefix .. "Lift_" .. viewer, "active", "false")
        D._set(prefix .. "Mag_" .. viewer, "active", "false")
    end

    ---S386: the lift's rectangle (frame included) for a card rectangle: LIFT_SCALE times the card, centred on it,
    ---kept inside [l, r] x [t, b].
    function D.lift_of(card, l, r, t, b)
        local w = math.floor(card.w * D.LIFT_SCALE + 0.5) + 6
        local h = math.floor(card.h * D.LIFT_SCALE + 0.5) + 6
        local x = math.floor(card.x + card.w / 2 - w / 2 + 0.5)
        local y = math.floor(card.y + card.h / 2 - h / 2 + 0.5)
        x = math.max(l, math.min(x, r - w))
        y = math.max(t, math.min(y, b - h))
        return { x = x, y = y, w = w, h = h }
    end

    ---S386: the magnifier's place: inside the top-right corner of the LIFTED card's rectangle (owner, 2026-12-28;
    ---it was the small card's corner, which put it mid-picture). It is a mark only: it takes no pointer.
    function D.mag_of(lift)
        return lift.x + lift.w - D.MAG - 7, lift.y + 7
    end

    ---S386: THE two-step zoom, for a screen's state `z` (z.zoom: viewer -> { lift = { side, i } | nil, big =
    ---{ side, i } | nil }; S390: the lift and the full-size card are kept apart) and its places `at` (= { prefix,
    ---lift = fn(side, i), mag = fn(side, i), big = fn(side, i), count = fn(side), entry = fn(side, j) }).
    ---`step`: "enter" lifts the card; "leave" drops that card's lift (S390: the full-size card stays); "click" shows
    ---the card full size (switching from another), or on the card already full size closes it back to the lift;
    ---"prev" / "next" (S390: the arrows) show the previous / next card of the full-size card's wall, wrapping, placed
    ---as a click on that card would; "big_close" (S390: a click on the full-size card) closes it. `ok`: the screen
    ---allows a zoom of that side now (refused, every part of the viewer's zoom goes). `e`: the entry of (side, i)
    ---("enter" / "click"). Returns whether something was shown (or, for "big_close", closed).
    function D.zoom_step(z, at, viewer, side, i, e, step, ok)
        z.zoom = z.zoom or {}
        local cur = z.zoom[viewer] or {}
        local p = at.prefix
        local function same(r)
            return r ~= nil and r.side == side and r.i == i
        end
        local function drop_lift()
            D.hide_lift(p, viewer)
            cur.lift = nil
        end
        local function drop_big()
            D._set(p .. "Big_" .. viewer, "active", "false")
            cur.big = nil
        end
        local function keep()
            z.zoom[viewer] = (cur.lift or cur.big) and cur or nil
        end
        local function lift(s2, j, face)
            local mx, my = at.mag(s2, j)
            D.show_lift(p, viewer, face, at.lift(s2, j), mx, my)
            cur.lift = { side = s2, i = j }
        end
        ---`anchor`: the slot whose place the card takes (a step keeps the place of the card that was clicked, so
        ---the arrows stay under the pointer; owner, 2026-12-28).
        local function big(s2, j, face, anchor)
            -- the lift steps aside
            drop_lift()
            anchor = anchor or j
            local x, y = at.big(s2, anchor)
            D.show_big_card(p, viewer, face, D.BIG_W, D.BIG_H, string.format("%d -%d", x, y))
            cur.big = { side = s2, i = j, anchor = anchor }
        end
        if step == "leave" then
            -- a late leave of a card the pointer has already left for another changes nothing
            if same(cur.lift) then
                drop_lift()
            end
            keep()
            return false
        end
        if step == "big_close" then
            if not cur.big then
                return false
            end
            drop_big()
            keep()
            return true
        end
        if step == "prev" or step == "next" then
            local b = cur.big
            if not b then
                return false
            end
            if not ok then
                drop_lift()
                drop_big()
                keep()
                return false
            end
            local n = at.count(b.side)
            local j = (n > 0) and ((b.i - 1 + ((step == "next") and 1 or -1)) % n + 1) or nil
            local e2 = j and at.entry(b.side, j)
            if not (e2 and e2.face) then
                drop_big()
                keep()
                return false
            end
            big(b.side, j, e2.face, b.anchor or b.i)
            keep()
            return true
        end
        if not ok or not e or not e.face then
            if cur.lift or cur.big then
                drop_lift()
                drop_big()
            end
            z.zoom[viewer] = nil
            return false
        end
        if step == "enter" then
            -- the card already shown full size is not lifted as well
            if not same(cur.big) then
                lift(side, i, e.face)
            end
            keep()
            return true
        end
        -- a click: the full-size card beside the card (the lift steps aside), or, on that card again, back to the lift
        if same(cur.big) then
            drop_big()
            lift(side, i, e.face)
        else
            big(side, i, e.face)
        end
        keep()
        return true
    end

    ---S390: do two walls show the same cards (by name, count and picture)? A repaint that rebuilds the same deck's
    ---rows (a custom deck's are built anew each time) is no change of deck.
    function D.same_entries(a, b)
        if a == b then
            return true
        end
        if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then
            return false
        end
        for k = 1, #a do
            local x, y = a[k], b[k]
            local fx, fy = x.face or {}, y.face or {}
            if x.name ~= y.name or x.count ~= y.count or fx.url ~= fy.url or fx.cell ~= fy.cell then
                return false
            end
        end
        return true
    end

    ---S390: a side's deck changed: every viewer's lift and full-size card of that side go (the other side's stay).
    function D.zoom_drop_side(z, prefix, side)
        for viewer, cur in pairs(z.zoom or {}) do
            if cur.lift and cur.lift.side == side then
                D.hide_lift(prefix, viewer)
                cur.lift = nil
            end
            if cur.big and cur.big.side == side then
                D._set(prefix .. "Big_" .. viewer, "active", "false")
                cur.big = nil
            end
            if not (cur.lift or cur.big) then
                z.zoom[viewer] = nil
                if z.big_shown then
                    z.big_shown[viewer] = nil
                end
            end
        end
    end

    ---An imported deck (DeckBuild.parse_import's result) checked for use: nil when it may be used, else the line
    ---that says why not (already cut to fit a status line).
    ---@return string|nil
    function D.import_refusal(res, why)
        local function refuse(text)
            -- (cut so the whole line fits the status line's two lines: D.STATUS_MAX)
            return "Custom deck refused: " .. D.plain(text or "the deck could not be read", D.STATUS_MAX - 21)
        end
        if type(res) ~= "table" then
            return refuse(why)
        end
        if type(res.unknown) == "table" and #res.unknown > 0 then
            return refuse("cards the engine does not know: " .. table.concat(res.unknown, ", "))
        end
        local ok, problem = DeckBuild.check(res.cards)
        if not ok then
            return refuse(problem)
        end
        if not res.seeker_key then
            return refuse("its Seeker (" .. tostring(res.seeker_name) .. ") has no box in the mod")
        end
        return nil
    end

    ---One half's XML.
    function D._half_xml(xml, side)
        local cap = D.CAPS[side]
        local C = D.COLOR
        local add = function(s)
            xml[#xml + 1] = s
        end
        local f = string.format
        add(
            f(
                '<Panel id="engineDecksHalf_%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d"'
                    .. ' color="%s">',
                cap,
                D.HALF_X[side],
                D.HALF_Y,
                D.HALF_W,
                D.HALF_H,
                C.frame
            )
        )
        -- (S383) the Seeker panel's background: the vortex of this half's colour under a see-through plate
        add(
            f(
                '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
                D.HALF_W - 2,
                D.HALF_H - 2,
                C.half
            )
        )
        D.section_art_xml(xml, side, D.HALF_W - 2, D.HALF_H - 2)
        add(
            f(
                '<Panel raycastTarget="false" rectAlignment="UpperCenter" width="%d" height="3" color="%s" />',
                D.HALF_W,
                (side == "red") and C.red or C.blue
            )
        )
        -- head: portrait, name, hint
        add(
            f(
                '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="14 -12" width="60" height="60"'
                    .. ' color="%s">',
                (side == "red") and C.red or C.blue
            )
        )
        add(
            f(
                '<Image id="engineDecksPortrait_%s" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' rectAlignment="MiddleCenter" width="56" height="56" />',
                cap
            )
        )
        add("</Panel>")
        add(
            f(
                '<Text id="engineDecksName_%s" raycastTarget="false" text="%s" rectAlignment="UpperLeft"'
                    .. ' offsetXY="88 -14" width="610" height="30" fontSize="20" fontStyle="Bold" color="%s"'
                    .. ' alignment="MiddleLeft" />',
                cap,
                cap:upper(),
                (side == "red") and C.red or C.blue
            )
        )
        add(
            f(
                '<Text id="engineDecksHint_%s" raycastTarget="false" text="choose your deck" rectAlignment="UpperLeft"'
                    .. ' offsetXY="88 -46" width="610" height="22" fontSize="14" color="%s" alignment="MiddleLeft" />',
                cap,
                C.muted
            )
        )
        -- the icons (S394: four; a bot or agent half's three are moved to the middle when painted, D._paint_icon)
        local first = D.ROLE_ICONS.human
        for n = 1, D.ICON_SLOTS do
            -- (S419: the fifth slot, the Hard half's only, is declared where that row puts it)
            local row = first[n] and D.row_of("human") or D.row_of("agent")
            local bx = D._icon_x(n, row.count, row.step)
            D.icon_xml(xml, {
                prefix = "engineDecks",
                cap = cap,
                n = n,
                x = bx + math.floor((row.step - D.ICON_SIZE) / 2),
                y = D.ICON_Y,
                size = D.ICON_SIZE,
                font = 30,
                label_x = bx,
                label_y = D.LABEL_Y,
                label_w = row.step,
                label_h = D.LABEL_H,
                label_font = row.font,
                handler = "onDecksIcon_" .. cap .. "_" .. n,
                -- (S419: the fifth slot is the Hard half's only, declared hidden with its last icon)
                icon = first[n] or D.ROLE_ICONS.agent[n],
                hidden = first[n] == nil,
                picked = n == 1,
            })
        end
        -- S384: the row's header ("DECK" over the deck icons; S419: "OPPONENT DECK" over the Hard half's decks)
        add(
            f(
                '<Text id="engineDecksRowHead_%s" raycastTarget="false" text="DECK" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -%d" width="692" height="%d" fontSize="12" fontStyle="Bold" color="%s"'
                    .. ' alignment="MiddleLeft" />',
                cap,
                D.ROW_HEAD_Y,
                D.ROW_HEAD_H,
                C.gold
            )
        )
        -- S419 (owner, 2026-12-30): the Hard half's row is split by a thin line, its styles headed "PLAY STYLE"
        -- (declared hidden; D._paint_styles shows them on an agent half only)
        local sep = D.row_sep_rect()
        add(
            f(
                '<Panel id="engineDecksRowSep_%s" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                    .. ' offsetXY="%d -%d" width="%d" height="%d" color="%s" />',
                cap,
                sep.x,
                sep.y,
                sep.w,
                sep.h,
                C.frame
            )
        )
        add(
            f(
                '<Text id="engineDecksRowHead2_%s" active="false" raycastTarget="false" text="PLAY STYLE"'
                    .. ' rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d" fontSize="12"'
                    .. ' fontStyle="Bold" color="%s" alignment="MiddleLeft" />',
                cap,
                sep.x + 12,
                D.ROW_HEAD_Y,
                D.HALF_W - sep.x - 26,
                D.ROW_HEAD_H,
                C.gold
            )
        )
        -- S407 round 7: the link of the badge row to its icon (D.LINK_*), declared in the half BEFORE the badge row and
        -- the custom link row, so those draw over it at full brightness (it takes no pointer)
        for _, part in ipairs(D.LINK_PARTS) do
            add(
                f(
                    '<Panel id="engineDecksLink%s_%s" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                        .. ' offsetXY="0 0" width="2" height="2" color="%s" />',
                    part,
                    cap,
                    (part == "Band") and D.LINK_BAND or D.LINK_STROKE
                )
            )
        end
        -- S407 round 5: the badge row (every half), under the labels and above the count line: a word per group and
        -- a badge per (group, badge), each declared once with its hover text (D.BADGES)
        D._badges_xml(xml, cap)
        -- the custom deck's link row (shown when Custom is picked; online only to the half's own colour)
        add(
            f(
                '<Panel id="engineDecksCustom_%s" active="false" rectAlignment="UpperLeft" offsetXY="14 -%d"'
                    .. ' width="692" height="%d" color="#00000000">',
                cap,
                D.CUSTOM_Y,
                D.CUSTOM_H
            )
        )
        add(f(
            '<InputField id="engineDecksUrl_%s" onValueChanged="onDecksUrl_%s" rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="560" height="28" fontSize="13" characterLimit="400"'
                -- (S355: a capital first letter; TTS cuts an italic lower-case p at the left edge, trims spaces)
                .. ' placeholder="Paste the deck builder JSON URL, then LOAD"'
                .. ' colors="#1B1517|#241D20|#241D20|#1B1517"'
                .. ' textColor="%s" />',
            cap,
            cap,
            C.text
        ))
        add(
            f(
                '<Button id="engineDecksLoadUrl_%s" onClick="onDecksLoadUrl_%s" text="LOAD" rectAlignment="UpperLeft"'
                    .. ' offsetXY="570 0" width="122" height="28" fontSize="14" fontStyle="Bold" textColor="#1A1410"'
                    .. ' colors="%s|#FFD97A|#C9A23A|#F0C85A66" />',
                cap,
                cap,
                C.gold
            )
        )
        add("</Panel>")
        -- count line
        add(
            f(
                '<Text id="engineDecksCount_%s" raycastTarget="false" text="" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -%d" width="692" height="%d" fontSize="13" color="%s" alignment="MiddleLeft" />',
                cap,
                D.COUNT_Y,
                D.COUNT_H,
                C.muted
            )
        )
        -- the wall
        add(
            f(
                '<Panel id="engineDecksWall_%s" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                    .. ' color="#00000000" raycastTarget="false">',
                cap,
                D.HALF_W,
                D.HALF_H
            )
        )
        D.wall_slots_xml(xml, {
            prefix = "engineDecks",
            cap = cap,
            slots = D.SLOTS,
            cols = D.COLS,
            x = D.WALL_X,
            y = D.WALL_Y,
            w = D.CARD_W,
            h = D.CARD_H,
            gap = D.CARD_GAP,
            hover = "onDecksCardHover_" .. cap,
            hover_end = "onDecksCardHoverEnd_" .. cap,
            click = "onDecksCardClick_" .. cap,
        })
        add("</Panel>")
        -- the cover the opponent sees over a custom deck's wall (online)
        add(
            f(
                '<Panel id="engineDecksHidden_%s" active="false" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                    .. ' height="%d" color="#1B1517">',
                cap,
                D.WALL_X,
                D.WALL_Y,
                D.COLS * D.CARD_W + (D.COLS - 1) * D.CARD_GAP,
                4 * D.CARD_H + 3 * D.CARD_GAP
            )
        )
        add(
            f(
                '<Text raycastTarget="false" text="Custom deck&#xA;its cards are hidden" fontSize="20" color="%s"'
                    .. ' alignment="MiddleCenter" />',
                C.muted
            )
        )
        add("</Panel>")
        -- footer
        add(
            f(
                '<Text id="engineDecksStatus_%s" raycastTarget="false" text="" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -708" width="530" height="34" fontSize="12" color="%s" alignment="MiddleLeft"'
                    .. ' horizontalOverflow="Wrap" verticalOverflow="Truncate" />',
                cap,
                C.muted
            )
        )
        add(
            f(
                '<Button id="engineDecksReady_%s" onClick="onDecksReady%s" text="READY" rectAlignment="UpperLeft"'
                    .. ' offsetXY="560 -708" width="146" height="34" fontSize="15" fontStyle="Bold"'
                    .. ' textColor="#1A1410" colors="%s|#FFD97A|#C9A23A|#F0C85A66" />',
                cap,
                cap,
                C.gold
            )
        )
        add("</Panel>")
    end

    ---S407 round 5: a half's badge row (declared hidden; D._paint_badges places and shows its parts). (`o`: another
    ---row, D.badge_row's overrides; nil: the Decks half's.)
    function D._badges_xml(xml, cap, o)
        local C = D.COLOR
        local f = string.format
        local r = D.badge_row(o)
        local sz = r.size
        local pre = r.prefix
        local hover = r.hover
                and f(' onMouseEnter="onDecksLinkHover_%s" onMouseExit="onDecksLinkHoverEnd_%s"', cap, cap)
            or ""
        xml[#xml + 1] = f(
            '<Panel id="%sBadges_%s" active="false"%s rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" color="#00000000">',
            pre,
            cap,
            hover,
            r.x,
            r.y,
            r.w,
            sz
        )
        for _, g in ipairs(r.groups) do
            xml[#xml + 1] = f(
                '<Text id="%sBadgeWord_%s_%s" active="false" raycastTarget="false" text="%s"'
                    .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" fontSize="%d" fontStyle="Bold"'
                    .. ' color="%s" alignment="MiddleLeft" />',
                pre,
                cap,
                g,
                r.words[g],
                D.badge_word_w(g, r.words),
                sz,
                D.BADGE_FONT,
                C.muted
            )
            local stem = r.choice[g]
            for _, k in ipairs(r.badges[g]) do
                local id = cap .. "_" .. g .. "_" .. k
                -- (S419: a choice group's badge: its click, and its picture inset in the ring)
                local click = (stem and not r.inert[k]) and f(' onClick="%s%s"', stem, k) or ""
                local inner = stem and (sz - 2 * D.BADGE_RING) or sz
                xml[#xml + 1] = f(
                    '<Panel id="%sBadge_%s" active="false"%s tooltip="%s" tooltipPosition="Above"'
                        .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" color="%s">',
                    pre,
                    id,
                    click,
                    r.tips[g .. "_" .. k],
                    sz,
                    sz,
                    stem and C.frame or C.disc
                )
                if stem then
                    xml[#xml + 1] = f(
                        '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d"'
                            .. ' color="%s" />',
                        inner,
                        inner,
                        C.disc
                    )
                end
                local image = r.images[k] or ("engineMenu_badge_" .. k)
                if D.image_known(image) then
                    xml[#xml + 1] = f(
                        '<Image id="%sBadgeImg_%s" raycastTarget="false" image="%s" preserveAspect="true"'
                            .. ' rectAlignment="MiddleCenter" width="%d" height="%d"%s />',
                        pre,
                        id,
                        image,
                        inner,
                        inner,
                        r.dim[k] and ' color="#FFFFFF55"' or ""
                    )
                else
                    xml[#xml + 1] = f(
                        '<Text id="%sBadgeGlyph_%s" raycastTarget="false" text="%s" fontSize="11"'
                            .. ' fontStyle="Bold" color="%s" alignment="MiddleCenter" />',
                        pre,
                        id,
                        r.glyphs[k],
                        r.dim[k] and C.dim or C.text
                    )
                end
                xml[#xml + 1] = "</Panel>"
            end
        end
        xml[#xml + 1] = "</Panel>"
    end

    ---One viewer's enlarged card. `visibility` restricts it to that colour ("All": everyone, for hot seat).
    function D._big_xml(xml, viewer)
        D.big_panel_xml(xml, "engineDecks", viewer, D.BIG_W, D.BIG_H)
    end

    ---The whole panel's XML: hidden until DecksUI.open. ASCII only.
    ---@return string
    function D.get_xml()
        local C = D.COLOR
        local f = string.format
        local xml = {}
        xml[#xml + 1] = f(
            '<Panel id="engineDecksPanel" active="false" rectAlignment="MiddleCenter" offsetXY="0 20" width="%d"'
                .. ' height="%d" color="%s">',
            D.PANEL_W,
            D.PANEL_H,
            C.frame
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            D.PANEL_W - 4,
            D.PANEL_H - 4,
            C.panel
        )
        xml[#xml + 1] = f(
            '<Text id="engineDecksTitle" raycastTarget="false" text="DECKS" rectAlignment="UpperCenter"'
                .. ' offsetXY="0 -12" width="1300" height="40" fontSize="26" fontStyle="Bold" color="%s"'
                .. ' alignment="MiddleCenter" />',
            C.gold
        )
        xml[#xml + 1] = f(
            '<Panel id="engineDecksHalves" rectAlignment="MiddleCenter" width="%d" height="%d" color="#00000000">',
            D.PANEL_W,
            D.PANEL_H
        )
        D._half_xml(xml, "red")
        D._half_xml(xml, "blue")
        xml[#xml + 1] = "</Panel>"
        -- the loading state: the bar, its line, START THE GAME
        xml[#xml + 1] = f(
            '<Panel id="engineDecksLoad" active="false" rectAlignment="MiddleCenter" width="%d" height="%d"'
                .. ' color="#00000000">',
            D.PANEL_W,
            D.PANEL_H
        )
        -- S380: the VS matchup behind the bar: the two Seekers' portraits (Red left, Blue right), large and dimmed
        -- by a tint of their side's colour (S387: the VS letters are gone). Declared first, so the bar and Start draw
        -- over it.
        for _, side in ipairs({ "red", "blue" }) do
            xml[#xml + 1] = f(
                '<Image id="engineDecksVsImg_%s" active="false" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' preserveAspect="true" rectAlignment="%s" offsetXY="%d -20" width="%d" height="%d"'
                    .. ' color="%s" />',
                D.CAPS[side],
                (side == "red") and "MiddleLeft" or "MiddleRight",
                (side == "red") and D.VS_X or -D.VS_X,
                D.VS_SIZE,
                D.VS_SIZE,
                D.VS_TINT[side]
            )
        end
        -- S387: the wide matchup pictures (Setup.VS_ART), each over its side at full height, fading toward and past
        -- the middle so the two blend; a side without one shows its portrait above instead
        for _, side in ipairs({ "red", "blue" }) do
            xml[#xml + 1] = f(
                '<Image id="engineDecksVsArt_%s" active="false" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' rectAlignment="%s" offsetXY="0 0" width="%d" height="%d" color="#FFFFFFFF" />',
                D.CAPS[side],
                (side == "red") and "MiddleLeft" or "MiddleRight",
                D.VS_ART_W,
                D.PANEL_H
            )
        end
        -- (owner, third look) the matchup title over the pictures: "<RED>  vs  <BLUE>" with the vs on the centre line
        -- (the panel's own title, declared before the pictures, steps aside meanwhile); fourth look: no plate, a dark
        -- outline keeps it readable
        for _, side in ipairs({ "red", "blue" }) do
            xml[#xml + 1] = f(
                '<Text id="engineDecksVsName_%s" raycastTarget="false" text="" rectAlignment="UpperCenter"'
                    .. ' offsetXY="%d -13" width="%d" height="40" fontSize="26" fontStyle="Bold" color="%s"'
                    .. ' alignment="%s"%s />',
                D.CAPS[side],
                ((side == "red") and -1 or 1) * (D.VS_MID_W / 2 + D.VS_NAME_W / 2),
                D.VS_NAME_W,
                (side == "red") and D.COLOR.red or D.COLOR.blue,
                (side == "red") and "MiddleRight" or "MiddleLeft",
                D.VS_OUTLINE
            )
        end
        xml[#xml + 1] = f(
            '<Text id="engineDecksVsMid" raycastTarget="false" text="vs" rectAlignment="UpperCenter"'
                .. ' offsetXY="0 -13" width="%d" height="40" fontSize="22" fontStyle="Bold" color="%s"'
                .. ' alignment="MiddleCenter"%s />',
            D.VS_MID_W,
            D.COLOR.gold,
            D.VS_OUTLINE
        )
        -- S387: a see-through plate behind the bar, its line, Start and its note, only as large as they need (fourth
        -- look: a faint tint; the two lines on it carry the dark outline)
        xml[#xml + 1] = f(
            '<Panel id="engineDecksLoadPlate" raycastTarget="false" rectAlignment="UpperCenter" offsetXY="0 -310"'
                .. ' width="680" height="244" color="%s" />',
            D.VS_PLATE
        )
        xml[#xml + 1] = '<ProgressBar id="engineDecksLoadBar" percentage="0" color="#1B1517" fillImageColor="'
            .. C.gold
            .. '" percentageTextFormat="0" textColor="#FFFFFF" fontSize="16" rectAlignment="UpperCenter"'
            .. ' offsetXY="0 -330" width="620" height="28" />'
        xml[#xml + 1] = f(
            '<Text id="engineDecksLoadHint" raycastTarget="false" text="Unpacking the decks..."'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -368" width="1000" height="28" fontSize="16" color="%s"'
                .. ' alignment="MiddleCenter"%s />',
            C.muted,
            D.VS_OUTLINE
        )
        xml[#xml + 1] = f(
            '<Button id="engineDecksStartBtn" active="false" onClick="onDecksStart" text="START THE GAME"'
                .. ' rectAlignment="UpperCenter" offsetXY="0 -430" width="400" height="76" fontSize="28"'
                .. ' fontStyle="Bold" textColor="#1A1410" colors="%s|#FFD97A|#C9A23A|#F0C85A66" />',
            C.gold
        )
        xml[#xml + 1] = f(
            '<Text id="engineDecksStartNote" active="false" raycastTarget="false"'
                .. ' text="either player may start; the board appears after the click" rectAlignment="UpperCenter"'
                .. ' offsetXY="0 -514" width="1000" height="24" fontSize="14" color="%s" alignment="MiddleCenter"%s />',
            C.muted,
            D.VS_OUTLINE
        )
        xml[#xml + 1] = "</Panel>"
        -- (S386) the lifted card and its magnifier, one per viewer, over the walls and under the full-size card
        for _, viewer in ipairs({ "Red", "Blue", "All" }) do
            D.lift_panel_xml(
                xml,
                "engineDecks",
                viewer,
                math.floor(D.CARD_W * D.LIFT_SCALE + 0.5),
                math.floor(D.CARD_H * D.LIFT_SCALE + 0.5)
            )
        end
        -- the enlarged card, one per viewer
        D._big_xml(xml, "Red")
        D._big_xml(xml, "Blue")
        D._big_xml(xml, "All")
        xml[#xml + 1] = "</Panel>"
        D._wait_xml(xml)
        -- S383: the connector pairing's wait card (AgentLink.wait_xml, built by D.wait_card_xml): installed here
        -- because main.lua installs this document, beside every other wait card; nothing when AgentLink is absent
        local link = rawget(_G, "AgentLink")
        if type(link) == "table" and type(link.wait_xml) == "function" then
            local ok, card = pcall(link.wait_xml)
            if ok and type(card) == "string" then
                xml[#xml + 1] = card
            end
        end
        return table.concat(xml, "\n")
    end

    ---S355: the card a LOAD shows while TTS 2.0 holds its request for the Permissions prompt (D._show_wait). Beside
    ---the Decks panel, not inside it (it shows while that panel is hidden); small and centred, so the bottom left of
    ---the screen, where TTS draws its Permissions panel UNDER the mod's XmlUI, stays free. For everyone: the prompt
    ---is on the host's screen whoever pressed LOAD.
    ---(S383: one builder, D.wait_card_xml, for this card, the Deck Workshop's and the connector pairing's.)
    ---S410 (owner, 2026-12-30: "It should be transparent"): the card says what is asked, why, and what is sent where.
    ---It shows only while the deck builder's permission is pending (DeckBuild.probe found no answer), on opening a
    ---link import as well as after a LOAD.
    ---S410 (owner, "Drop the host"): the line names the host only in an online game; solo it is the player's own
    ---prompt. Decided each time a card is shown (D.wait_line), for the Decks, Workshop and connector cards alike.
    D.WAIT_LINE_SOLO = "Open Permissions (bottom left) and click Allow for This Mod."
    D.WAIT_LINE_ONLINE = "The host: open Permissions (bottom left) and click Allow for This Mod."
    ---S410: is anyone else connected (more than one player in the game, or a table already found online)? Never
    ---throws: Player is userdata in the game, so no type() test.
    ---@return boolean
    function D.others_connected()
        if State and State.hot_seat == false then
            return true
        end
        local n = 0
        pcall(function()
            local list = Player.getPlayers()
            n = #list
        end)
        return n > 1
    end
    ---S410: the card's line for now: the host named only when others are connected.
    ---@return string
    function D.wait_line()
        return D.others_connected() and D.WAIT_LINE_ONLINE or D.WAIT_LINE_SOLO
    end
    D.WAIT_TEXT = {
        title = "Permission needed",
        line = D.WAIT_LINE_SOLO,
        note = "Tabletop Simulator asks before a mod first connects to an address. This connection goes to"
            .. " malediction.gg (the official deck builder) only: one check that sends nothing, then the deck link"
            .. " you paste, to read that deck's card list. Nothing else is sent.",
    }
    ---S410: the card's note for a link to another address than the deck builder's (the LOAD reads any http(s) link):
    ---it names that address. Only letters, digits, dots and dashes of it are shown.
    ---@param host string|nil
    ---@return string
    function D.wait_note(host)
        if host == nil or host == (DeckBuild and DeckBuild.PROBE_HOST) then
            return D.WAIT_TEXT.note
        end
        local shown = tostring(host):gsub("[^%w%.%-]", ""):sub(1, 60)
        return "Tabletop Simulator asks before a mod first connects to an address. This connection goes to "
            .. shown
            .. " (the address in the link you pasted) only: the link itself, to read that deck's card list."
            .. " Nothing else is sent."
    end
    function D._wait_xml(xml)
        D.wait_card_xml(xml, {
            id = "engineDecksWait",
            title = D.WAIT_TEXT.title,
            line = D.WAIT_TEXT.line,
            note = D.WAIT_TEXT.note,
            back_text = "Back to decks",
            back_handler = "onDecksWaitBack",
        })
    end

    -- =================================================================
    -- Painting
    -- =================================================================

    ---Paint one icon slot of a half (S407: an agent half's slots show its three styles; S419: its three decks, then
    ---its two styles).
    function D._paint_icon(side, n)
        local s = D.sides[side]
        local key = D.ROLE_ICONS[s.role][n]
        local style_icon = key ~= nil and D.PLAY_OF[key] ~= nil
        if key and s.locked and s.preset then
            -- (S400) a locked half: its deck's icon (S419: and an agent half's style icon) picked, the others greyed
            -- with their own labels (inert: D.choose)
            local picked
            if style_icon then
                picked = D.play_picked(s, key)
            else
                picked = D.PRESET_ICON[s.preset.kind] == key
            end
            D.paint_icon_slot(
                "engineDecks",
                D.CAPS[side],
                n,
                key,
                picked,
                picked,
                D.ICONS[key].line2,
                nil,
                D.list_icon_image(s, key)
            )
        else
            local picked
            if style_icon then
                picked = D.play_picked(s, key)
            else
                picked = key and D.picked_icon(s) == key
            end
            D.paint_icon_slot(
                "engineDecks",
                D.CAPS[side],
                n,
                key,
                key and D.icon_available(s, key),
                picked,
                key and D.off_line2(s, key),
                key and D.on_line2(s, key),
                key and D.list_icon_image(s, key)
            )
        end
        -- (S394) the row of this half's icons centred on the half: a bot or agent half's three sit in the middle
        -- (S419: the Hard half's five at its own step, its labels in narrower boxes at a smaller font)
        if key then
            local id = D.CAPS[side] .. "_" .. n
            local row = D.row_of(s.role)
            local bx = D._icon_x(n, row.count, row.step)
            D._paint(
                "engineDecksIconRing_" .. id,
                "offsetXY",
                string.format("%d -%d", bx + math.floor((row.step - D.ICON_SIZE) / 2), D.ICON_Y)
            )
            local label = "engineDecksIconLabel_" .. id
            D._paint(label, "offsetXY", string.format("%d -%d", bx, D.LABEL_Y))
            D._paint(label, "width", tostring(row.step))
            D._paint(label, "fontSize", tostring(row.font))
        end
    end

    ---The count line: "30 cards | Units 17 | Channel 9 | Swift 4" (Items when there are any). `slots`: the wall's
    ---size (default D.SLOTS), for the "more not shown" tail.
    function D.count_line(entries, hidden, slots)
        slots = slots or D.SLOTS
        local total, by = 0, { unit = 0, attachment = 0, channel = 0, swift = 0 }
        for _, e in ipairs(entries) do
            total = total + (e.count or 0)
            if by[e.card_type] then
                by[e.card_type] = by[e.card_type] + (e.count or 0)
            end
        end
        if hidden then
            return total .. " cards | custom deck"
        end
        local parts = { total .. " cards", "Units " .. by.unit }
        if by.attachment > 0 then
            parts[#parts + 1] = "Items " .. by.attachment
        end
        parts[#parts + 1] = "Channel " .. by.channel
        parts[#parts + 1] = "Swift " .. by.swift
        local line = table.concat(parts, " | ")
        if #entries > slots then
            line = line .. " | " .. (#entries - slots) .. " more not shown"
        end
        return line
    end

    ---Where the sheet must sit behind a w x h window so the card's cell shows: image size and offsetXY.
    function D.mask_attrs(face, w, h)
        local cols = math.max(1, tonumber(face.cols) or 1)
        local rows = math.max(1, tonumber(face.rows) or 1)
        local cell = tonumber(face.cell) or 0
        local col = cell % cols
        local row = math.floor(cell / cols)
        return tostring(cols * w), tostring(rows * h), string.format("%d %d", -col * w, row * h)
    end

    ---Paint a half's wall from its entries.
    function D._paint_wall(side)
        local s = D.sides[side]
        local cap = D.CAPS[side]
        local entries = D.entries_of(side)
        -- (S390) a full-size card stays open after its card is left, so a new deck on this side closes it
        if not D.same_entries(s.entries, entries) then
            D.zoom_drop_side(D, "engineDecks", side)
        end
        s.entries = entries
        -- S389: the card size by the rows this deck needs; every slot's place and size, and the cover's
        local sz = D.card_size_for(#entries)
        s.size = sz
        for i = 1, D.SLOTS do
            local x, y = D._slot_xy(i, sz)
            local id = cap .. "_" .. i
            D._paint("engineDecksCard_" .. id, "offsetXY", string.format("%d -%d", x, y))
            D._paint("engineDecksCard_" .. id, "width", tostring(sz.w))
            D._paint("engineDecksCard_" .. id, "height", tostring(sz.h))
            D._paint("engineDecksCardMask_" .. id, "width", tostring(sz.w))
            D._paint("engineDecksCardMask_" .. id, "height", tostring(sz.h))
            D._paint("engineDecksCardEdge_" .. id, "width", tostring(sz.w))
        end
        local hid = "engineDecksHidden_" .. cap
        D._paint(hid, "offsetXY", string.format("%d -%d", sz.x, D.WALL_Y))
        D._paint(hid, "width", tostring(sz.cols * sz.w + (sz.cols - 1) * D.CARD_GAP))
        D._paint(hid, "height", tostring(sz.rows * sz.h + (sz.rows - 1) * D.CARD_GAP))
        D.paint_wall_slots("engineDecks", cap, entries, D.SLOTS, sz.w, sz.h)
        -- a custom deck's wall: online only its owner sees it; the others see the cover
        local private = (D.choice_of(side) or {}).kind == "custom" and State and State.hot_seat == false
        local owner = D.color_of(side)
        D._paint("engineDecksWall_" .. cap, "visibility", private and owner or "")
        if private then
            local others = {}
            for _, c in ipairs(D.ALL_COLORS) do
                if c ~= owner then
                    others[#others + 1] = c
                end
            end
            D._paint("engineDecksHidden_" .. cap, "visibility", table.concat(others, "|"))
            D._paint("engineDecksHidden_" .. cap, "active", "true")
            D._paint("engineDecksCount_" .. cap, "text", D.count_line(entries, true))
        else
            D._paint("engineDecksHidden_" .. cap, "active", "false")
            D._paint("engineDecksHidden_" .. cap, "visibility", "")
            D._paint("engineDecksCount_" .. cap, "text", D.count_line(entries, false))
        end
    end

    ---The name over a half: "RED - SIGRITH ANDRAVOS", "YOU - ...", "EASY BOT - ...", "HARD OPPONENT - ...".
    function D.title_of(side)
        local s = D.sides[side]
        local who
        if s.role == "agent" then
            who = "HARD OPPONENT"
        elseif s.role == "bot" then
            local word = (Bot and Bot.level_word) and Bot.level_word(D.PK[side]) or "Normal"
            who = tostring(word):upper() .. " BOT"
        else
            local other = D.sides[D.OTHER[side]]
            who = (other and other.role ~= "human") and "YOU" or D.color_of(side):upper()
        end
        return who .. " - " .. D.short_upper(s.seeker)
    end

    ---A list's source credit as the hint line shows it: at most 90 characters. S394: a longer one first drops its
    ---closing "(read ...)" date, then says "malediction.gg:" for "malediction.gg ranked decks:", so a ranked list
    ---keeps its win rate and game count; a cut never splits a UTF-8
    ---character (a list's name may carry one: "MUIE" with an accent).
    function D.source_line(source, max)
        local src = tostring(source)
        max = max or 90
        if #src > max then
            src = src:gsub("%s*%(read [^)]*%)%s*$", "")
        end
        if #src > max then
            src = src:gsub("^malediction%.gg ranked decks: ", "malediction.gg: ")
        end
        if #src > max then
            local cut = max - 3
            while cut > 0 and (src:byte(cut + 1) or 0) >= 0x80 and (src:byte(cut + 1) or 0) < 0xC0 do
                cut = cut - 1
            end
            src = src:sub(1, cut) .. "..."
        end
        return src
    end

    function D.hint_of(side)
        local s = D.sides[side]
        if s.preset then
            return D.PRESET_LINE
        end
        if s.role == "agent" then
            return "choose its deck and play style - styles are not harder levels"
        end
        local kind = D.choice_of(side).kind
        local cv = (kind == "community") and D.community_view(s) or (kind == "malelab") and D.malelab_view(s) or nil
        if cv and cv.source then
            return D.source_line(cv.source)
        end
        return (s.role == "bot") and "choose its deck" or "choose your deck"
    end

    ---The footer: status line and READY.
    function D._paint_footer(side)
        local s = D.sides[side]
        local cap = D.CAPS[side]
        local ready = "engineDecksReady_" .. cap
        if s.role ~= "human" then
            D._paint(ready, "active", "false")
            local set_by = s.locked and "set in the Deck Workshop" or ("set by " .. D.color_of(D.OTHER[side]))
            D._paint("engineDecksStatus_" .. cap, "text", D.plain(s.status or set_by))
            return
        end
        D._paint(ready, "active", "true")
        if s.ready then
            D._paint(ready, "text", "UNDO READY")
            D._paint(ready, "colors", "#4A4446|#5A5456|#3A3436|#4A444666")
            D._paint(ready, "textColor", D.COLOR.text)
        else
            D._paint(ready, "text", "READY")
            D._paint(ready, "colors", D.COLOR.gold .. "|#FFD97A|#C9A23A|#F0C85A66")
            D._paint(ready, "textColor", "#1A1410")
        end
        local who = D.color_of(side)
        local line = who .. (s.ready and " is ready" or " is choosing")
        if s.locked and not s.ready then
            line = "Your deck from the Deck Workshop: press READY"
        end
        D._paint("engineDecksStatus_" .. cap, "text", D.plain(s.status or line))
    end

    ---S384: a half's row header; S407 round 5: and its badge row for the chosen icon (D._paint_badges). (S407: the
    ---styles themselves are the half's icons, D._paint_icon.)
    function D._paint_styles(side)
        local s = D.sides[side]
        local cap = D.CAPS[side]
        local agent = s.role == "agent"
        -- (S419: the Hard half's row split: its decks, the line, its styles)
        D._paint("engineDecksRowHead_" .. cap, "text", agent and "OPPONENT DECK" or "DECK")
        if agent then
            local sep = D.row_sep_rect()
            D._paint("engineDecksRowSep_" .. cap, "offsetXY", string.format("%d -%d", sep.x, sep.y))
            D._paint("engineDecksRowHead2_" .. cap, "offsetXY", string.format("%d -%d", sep.x + 12, D.ROW_HEAD_Y))
        end
        D._paint("engineDecksRowHead2_" .. cap, "active", agent and "true" or "false")
        D._paint("engineDecksRowSep_" .. cap, "active", agent and "true" or "false")
        -- (the custom link row, shown while a human half picks Custom, takes the badge row's place)
        local link_row = s.role == "human" and s.choice == "custom" and not s.locked
        local items = {}
        if agent then
            items = D.agent_badges(s)
        elseif not link_row then
            items = D.badges_of(s, D.picked_icon(s))
        end
        D._paint_badges(side, items)
        D._paint_link(side, (#items > 0) or link_row)
    end

    ---S419: a Hard half's badges: its deck's (D.badges_of; no Play style group, the style has its own icons) and,
    ---with the Strategist, the advice that style reads (Malediction Stats' guides; the Male Lab pick's advice).
    ---@return table[]
    function D.agent_badges(s)
        local out = {}
        for _, it in ipairs(D.badges_of(s, D.picked_icon(s))) do
            if it[1] ~= "style" then
                out[#out + 1] = it
            end
        end
        if s.style == "mstats" then
            out[#out + 1] = { "advice", "mstats" }
        elseif s.style == "malelab" then
            for _, c in ipairs((s.lists and s.lists.malelab_advice_keys) or {}) do
                out[#out + 1] = { "advice", c }
            end
        end
        -- (S420 fix round) the pick's badge is about the DECK: a Stats list that is the Male Lab pick carries it with
        -- Base and Strategist alike (the Male Lab deck icon's own, D.badges_of, does already)
        if s.choice == "community" and not s.preset and D.stats_is_pick(s) then
            out[#out + 1] = { "tuned", "malelab" }
        end
        return out
    end

    ---S407 round 6: the chosen icon's slot in a half's row (nil: no icon of the row is chosen).
    function D.chosen_slot(s)
        local picked = D.picked_icon(s)
        for n, key in ipairs(D.ROLE_ICONS[s.role] or {}) do
            if key == picked then
                return n
            end
        end
        return nil
    end

    ---S407 round 7: the link's rectangles for a half's row of `count` icons with slot `n` chosen: { part = { x, y, w,
    ---h } } in half pixels (D.LINK_PARTS). None overlaps another.
    ---@return table
    function D.link_rects(count, n, t, step)
        -- (S419: `step` the row's slot step, default D.ICON_STEP: the Hard half's is D.AGENT_STEP)
        step = step or D.ICON_STEP
        local left, width = D._icon_x(1, count, step), count * step
        local top, bottom = D.LINK_TOP, D.LINK_BOTTOM
        t = t or D.LINK_STROKE_W
        -- the line starts just under the second label line's text (the label box is taller than its text)
        local ltop = D.LABEL_Y + D.LABEL_H - 9
        return {
            Band = { left + t, top + t, width - 2 * t, bottom - top - 2 * t },
            EdgeTop = { left, top, width, t },
            EdgeBottom = { left, bottom - t, width, t },
            EdgeLeft = { left, top + t, t, bottom - top - 2 * t },
            EdgeRight = { left + width - t, top + t, t, bottom - top - 2 * t },
            Line = { D._icon_x(n, count, step) + math.floor((step - t) / 2), ltop, t, top - ltop },
        }
    end

    ---S407 round 7: paint the link of a half's badge row (or the custom link row) to its chosen icon. `shown`: the
    ---row (or the link row) is up. Hidden with no chosen icon in the row.
    function D._paint_link(side, shown)
        local s = D.sides and D.sides[side]
        if not s then
            return -- (a pointer event after the panel closed)
        end
        local cap = D.CAPS[side]
        local n = shown and D.chosen_slot(s) or nil
        local hover = D._link_hover[side] == true
        local row = D.row_of(s.role)
        local rects = n and D.link_rects(row.count, n, hover and D.LINK_STROKE_HOVER_W or nil, row.step) or nil
        for _, part in ipairs(D.LINK_PARTS) do
            local id = "engineDecksLink" .. part .. "_" .. cap
            local r = rects and rects[part]
            if r then
                D._paint(id, "offsetXY", string.format("%d -%d", r[1], r[2]))
                D._paint(id, "width", tostring(r[3]))
                D._paint(id, "height", tostring(r[4]))
                if part ~= "Band" then
                    D._paint(id, "color", hover and D.LINK_STROKE_HOVER or D.LINK_STROKE)
                end
            end
            D._paint(id, "active", r and "true" or "false")
        end
    end

    ---S407 round 5: show a half's badges (`items` from D.badges_of): each group's word then its badges, the row
    ---centred on the half; every other part of the row hidden; the row itself hidden when there is none.
    ---(`o`: another row, D.badge_row's overrides, with `cap` its id part; nil: the Decks half's.)
    function D._paint_badges(side, items, o)
        local r = D.badge_row(o)
        local cap = (o and o.cap) or D.CAPS[side]
        local pre = r.prefix
        local on, by_group, chosen = {}, {}, {}
        for _, it in ipairs(items) do
            by_group[it[1]] = by_group[it[1]] or {}
            table.insert(by_group[it[1]], it[2])
            -- (S419: an item's third field marks the chosen badge of a choice group)
            chosen[it[1] .. "_" .. it[2]] = it[3] == true
        end
        -- the row's width, then the parts from its left edge
        local w, first = 0, true
        for _, g in ipairs(r.groups) do
            local ks = by_group[g]
            if ks then
                w = w + (first and 0 or D.BADGE_GROUP_GAP) + D.badge_word_w(g, r.words) + #ks * (D.BADGE_GAP + r.size)
                first = false
            end
        end
        local x = r.left and 0 or math.floor((r.w - w) / 2)
        first = true
        for _, g in ipairs(r.groups) do
            local ks = by_group[g]
            if ks then
                x = x + (first and 0 or D.BADGE_GROUP_GAP)
                first = false
                local wid = pre .. "BadgeWord_" .. cap .. "_" .. g
                D._paint(wid, "offsetXY", string.format("%d 0", x))
                on[wid] = true
                x = x + D.badge_word_w(g, r.words)
                for _, k in ipairs(ks) do
                    x = x + D.BADGE_GAP
                    local bid = pre .. "Badge_" .. cap .. "_" .. g .. "_" .. k
                    D._paint(bid, "offsetXY", string.format("%d 0", x))
                    if r.choice[g] then
                        D._paint(bid, "color", chosen[g .. "_" .. k] and D.COLOR.gold or D.COLOR.frame)
                    end
                    on[bid] = true
                    x = x + r.size
                end
            end
        end
        for _, g in ipairs(r.groups) do
            local wid = pre .. "BadgeWord_" .. cap .. "_" .. g
            D._paint(wid, "active", on[wid] and "true" or "false")
            for _, k in ipairs(r.badges[g]) do
                local bid = pre .. "Badge_" .. cap .. "_" .. g .. "_" .. k
                D._paint(bid, "active", on[bid] and "true" or "false")
            end
        end
        D._paint(pre .. "Badges_" .. cap, "active", (#items > 0) and "true" or "false")
    end

    ---Paint a whole half.
    function D.paint_side(side)
        local s = D.sides[side]
        if not s then
            return
        end
        local cap = D.CAPS[side]
        D._paint("engineDecksPortrait_" .. cap, "image", "engineSeekerPortrait_" .. tostring(s.seeker))
        D._paint("engineDecksName_" .. cap, "text", D.title_of(side))
        D._paint("engineDecksHint_" .. cap, "text", D.hint_of(side))
        for n = 1, D.ICON_SLOTS do
            D._paint_icon(side, n)
        end
        D._paint_styles(side)
        local custom_row = "engineDecksCustom_" .. cap
        if s.role == "human" and s.choice == "custom" and not s.locked then
            D._paint(custom_row, "visibility", (State and State.hot_seat == false) and D.color_of(side) or "")
            D._paint(custom_row, "active", "true")
        else
            D._paint(custom_row, "active", "false")
        end
        D._paint_wall(side)
        D._paint_footer(side)
    end

    ---The seat map or the roster changed (lua/ui.lua's seat callbacks and the bot-seat toggle; Bot.set_seat):
    ---repaint both halves while they are on screen, so a custom wall and its link row follow hot seat <-> online.
    ---S351 fix round (U4): the roles are read again first (D._refresh_roles), and a change that leaves no human
    ---half to press Ready confirms the decks at once, as D.open does.
    ---@return boolean repainted
    function D.repaint()
        if D.stage ~= "choose" then
            return false
        end
        local changed = D._refresh_roles()
        for _, side in ipairs({ "red", "blue" }) do
            if D.sides[side] then
                D.paint_side(side)
            end
        end
        if changed and D.all_ready() then
            D.confirm()
        end
        return true
    end

    ---A click on a stale role map repaints first (U4: a seat that changed hands while nobody repainted).
    function D._fresh()
        if D.stage == "choose" and D.roles_changed() then
            D.repaint()
        end
        return D.stage == "choose"
    end

    -- =================================================================
    -- The choose stage
    -- =================================================================

    ---Seconds a LOAD waits for the deck builder before it says the deck could not be read (U23).
    D.FETCH_TIMEOUT_S = 20
    ---S355: Tabletop Simulator 2.0 holds a mod's first request to a new destination (malediction.gg) until the HOST
    ---allows it in the game's own Permissions panel (bottom left), and the request's callback does not run meanwhile.
    ---TTS draws that panel UNDER the mod's XmlUI, so the Decks panel covers its Allow buttons: a LOAD with no reply
    ---after PERMISSION_HINT_S seconds takes the panel down and shows the small wait card (engineDecksWait) instead.
    ---(The pairing panel's AgentLink.PERMISSION_HINT_S handles the same TTS behaviour.)
    ---S410: 1.5 s (was 3), and only while the address has not answered (DeckBuild.host_answered): an address that
    ---has answered once is allowed, and a slow reply from it is no permission matter (no card; its timeout counts).
    D.PERMISSION_HINT_S = 1.5
    ---The timeout's status line. (Shorter than one line more of text: it must fit the status line's D.STATUS_MAX.)
    ---S410: it counts only once the address has answered (the permission is given), so it is a real failure.
    D.TIMEOUT_LINE = "The deck builder did not answer in "
        .. D.FETCH_TIMEOUT_S
        .. " s. Check the link and your connection, then press LOAD again."
    ---The LOAD whose wait card is up (its token), or nil. S410: D.PROBE_TOKEN while the card is up for the probe.
    D._wait_for = nil
    ---S410: the token of the card shown for the probe (a link import opened while the permission is pending).
    D.PROBE_TOKEN = { probe = true }
    ---S410: the probe card's timer generation (a newer open, a close or a reset makes an older timer do nothing),
    ---and whether "Back to decks" put the probe card away on this screen (it is not shown again until D.open).
    D._probe_gen = 0
    D._probe_backed = false

    ---Show the wait card for a LOAD (token): the Decks panel and the enlarged card go. For everyone. S410: the note
    ---names the address the token waits for.
    function D._show_wait(token)
        D._hide_big()
        D._wait_for = token
        D._set("engineDecksWaitLine", "text", D.wait_line())
        D._set("engineDecksWaitNote", "text", D.wait_note(token and token.host or nil))
        D._set("engineDecksPanel", "active", "false")
        D._set("engineDecksWait", "active", "true")
    end

    ---S410: a link import was opened (Custom picked on a human half, or a LOAD): the probe goes out once per load;
    ---while it has not answered after PERMISSION_HINT_S the Decks panel steps aside for the wait card, which goes by
    ---itself when the answer comes (D._on_host_answer). Back to decks puts it away for this screen.
    ---@return string "answered" | "pending"
    function D._probe_open()
        D._listen()
        local st = (DeckBuild and DeckBuild.probe) and DeckBuild.probe() or "answered"
        if st ~= "pending" or D._probe_backed then
            return st
        end
        D._probe_gen = D._probe_gen + 1
        local g = D._probe_gen
        local wait = rawget(_G, "Wait")
        if wait and wait.time then
            wait.time(function()
                if
                    g == D._probe_gen
                    and D.stage == "choose"
                    and D._wait_for == nil
                    and not D._probe_backed
                    and DeckBuild.host_pending(DeckBuild.PROBE_HOST)
                then
                    D._show_wait(D.PROBE_TOKEN)
                end
            end, D.PERMISSION_HINT_S)
        end
        return st
    end

    ---S410: arm a LOAD's timeout (its address has answered: a missing reply is now a real failure).
    function D._arm_timeout(side, token)
        token.owed = nil
        local wait = rawget(_G, "Wait")
        if not (wait and wait.condition) then
            return
        end
        wait.condition(
            function() end,
            function()
                return D._load[side] ~= token
            end,
            D.FETCH_TIMEOUT_S,
            function()
                if D._load[side] == token and D.sides[side] == token.side and D.stage == "choose" then
                    D._load[side] = nil
                    D._end_wait(token)
                    D.say_status(side, D.TIMEOUT_LINE)
                end
            end
        )
    end

    ---S410: an address answered (DeckBuild.answer_listeners): the permission is given. The card shown for it goes
    ---and the Decks panel is back; a LOAD still waiting on it keeps waiting for its own reply (it continues by itself,
    ---no second press), and its timeout starts now.
    function D._on_host_answer(host)
        local up = D._wait_for
        if up ~= nil and (up == D.PROBE_TOKEN and host == DeckBuild.PROBE_HOST or up.host == host) then
            D._end_wait(up)
        end
        for _, side in ipairs({ "red", "blue" }) do
            local t = D._load and D._load[side]
            if t and t.owed and t.host == host then
                D._arm_timeout(side, t)
            end
        end
    end
    ---S410: hear DeckBuild's answers (once; called again by each probe and LOAD, whatever the module order).
    function D._listen()
        if DeckBuild and DeckBuild.answer_listeners then
            DeckBuild.answer_listeners.decks = D._on_host_answer
        end
    end
    D._listen()

    ---Take the wait card down (the caller shows or hides the Decks panel). Nothing to do when it is not up.
    ---@return boolean was_up
    function D._clear_wait()
        if D._wait_for == nil then
            return false
        end
        D._wait_for = nil
        D._set("engineDecksWait", "active", "false")
        return true
    end

    ---A LOAD ended (its reply, its timeout, a new LOAD): its wait card, if up, goes and the Decks panel is back.
    ---A card another LOAD put up stays.
    function D._end_wait(token)
        if token ~= nil and D._wait_for ~= token then
            return
        end
        if D._clear_wait() then
            D._set("engineDecksPanel", "active", "true")
        end
    end

    ---"Back to decks": the card goes and the panel is back at once; the request keeps waiting and may still answer.
    ---Online only a seat's colour may (a spectator may not); a scripted call (no colour) and hot seat always may.
    ---@return boolean back
    function D.wait_back(color)
        if color ~= nil and State and State.hot_seat == false then
            if color ~= D.color_of("red") and color ~= D.color_of("blue") then
                return false
            end
        end
        if D._wait_for == nil then
            return false
        end
        -- (S410) the probe's card is not shown again on this screen (a LOAD's card still is)
        if D._wait_for == D.PROBE_TOKEN then
            D._probe_backed = true
        end
        D._end_wait(nil)
        return true
    end
    ---Seconds Start waits for the connector to take the Hard opponent's style before it is offered anyway (U8).
    D.STYLE_WAIT_S = 20

    ---Open the Decks screen for the picked Seekers. A half with no human (bot, agent) is set by the human; with no
    ---human at all (bot against bot) the decks are confirmed at once with their defaults.
    ---@param selection table { red = key, blue = key }
    ---@return boolean opened
    function D.open(selection)
        selection = selection or {}
        D._forget()
        D._clear_wait()
        -- (S410) a probe timer of an earlier screen does nothing; the probe card may show again
        D._probe_gen = D._probe_gen + 1
        D._probe_backed = false
        D.sides = {}
        D.big_shown = {}
        D.zoom = {}
        D._load = {}
        D.style_sent = nil
        D._style_gave_up = false
        D._style_told = false
        D._link_hover = {} -- (a hidden panel sends no pointer exit)
        for _, side in ipairs({ "red", "blue" }) do
            local key = selection[side]
            local lists = (DeckBuild and DeckBuild.lists_for) and DeckBuild.lists_for(key) or nil
            D.sides[side] = {
                seeker = key,
                lists = lists,
                -- (U18) the Seeker picked on the Seeker panel: a custom deck of another Seeker switches the half, a
                -- pick of another icon afterwards brings this one back
                picked = { seeker = key, lists = lists },
                role = D.role_of(side),
                choice = "official",
                style = "official",
                ready = false,
                url = "",
                status = nil,
            }
        end
        -- (S407) every half opens on the option we recommend (D.DEFAULT_ORDER): the first one available
        for _, side in ipairs({ "red", "blue" }) do
            local sd = D.sides[side]
            for _, key in ipairs(D.DEFAULT_ORDER[sd.role] or {}) do
                if D.icon_available(sd, key) then
                    sd.choice = (key == "mstats") and "community" or key
                    break
                end
            end
            -- (S419) the Hard half: its deck as a deck half opens on, played as the Strategist where it has notes
            if sd.role == "agent" then
                D._set_play(sd, "strategist")
            end
        end
        D.stage = "choose"
        D._set("engineDecksTitle", "text", "DECKS")
        D._set("engineDecksTitle", "active", "true")
        D._set("engineDecksLoad", "active", "false")
        D._set("engineDecksStartBtn", "active", "false")
        D._set("engineDecksStartNote", "active", "false")
        D._set("engineDecksHalves", "active", "true")
        for _, side in ipairs({ "red", "blue" }) do
            D.paint_side(side)
        end
        D._set(D.PANEL_ID, "active", "true")
        if D.all_ready() then
            D.confirm()
        end
        return true
    end

    ---S400: a Deck Workshop test game (lua/workshop_play.lua): both halves of the open screen take the decks chosen in
    ---the Workshop and are locked (no icon, style pill or link changes them; READY / UNDO READY stays), with the line
    ---"Deck Workshop test game". `p` = { red = d, blue = d }, d = { seeker, kind = "custom" | "community" | "ranked" |
    ---"malelab" | "official", name, cards, faces, built, style, counter }. A half's Seeker becomes the deck's; an agent
    ---half plays the preset's `style` when it names one (S409: D.counter_style's, D.PRESET_STYLES_OK), else a
    ---Malediction Stats list with the Strategist (Malediction Stats), the Male Lab pick with the Strategist (Male Lab)
    ---and any other deck with the Base style (D.PRESET_STYLE). S409: `counter` (a built counter's { base, uses, why })
    ---goes to the connector with the deck at READY. Nothing is ready: the
    ---player presses READY, and D.confirm runs as for any game. The next D.open or D.reset forgets the preset.
    ---(S420 fix round: `p.auto` went: the Workshop's test game ends on START THE GAME, as any game.)
    ---@return boolean set
    ---@return string|nil why
    function D.preset(p)
        if D.stage ~= "choose" or type(p) ~= "table" then
            return false, "the Decks screen is not open"
        end
        for _, side in ipairs({ "red", "blue" }) do
            local d = p[side]
            if not D.sides[side] or type(d) ~= "table" or type(d.seeker) ~= "string" or type(d.cards) ~= "table" then
                return false, "no deck for " .. D.CAPS[side]
            end
        end
        for _, side in ipairs({ "red", "blue" }) do
            local s, d = D.sides[side], p[side]
            local kind = d.kind
            if kind ~= "community" and kind ~= "ranked" and kind ~= "malelab" and kind ~= "custom" then
                kind = "official"
            end
            if s.seeker ~= d.seeker then
                D._put_seeker(s, d.seeker, (DeckBuild and DeckBuild.lists_for) and DeckBuild.lists_for(d.seeker) or nil)
            end
            s.picked = { seeker = s.seeker, lists = s.lists }
            local cards = (DeckBuild and DeckBuild.copy_cards) and DeckBuild.copy_cards(d.cards) or d.cards
            local faces = type(d.faces) == "table" and d.faces or {}
            s.preset = {
                kind = kind,
                name = tostring(d.name or ((kind == "custom") and "Custom" or kind)),
                cards = cards,
                faces = faces,
                built = d.built == true,
                counter = (d.built == true and type(d.counter) == "table") and d.counter or nil,
                entries = (DeckBuild and DeckBuild.entries) and DeckBuild.entries(cards, faces) or {},
            }
            s.locked = true
            s.choice = kind
            s.custom = (kind == "custom") and { cards = cards, faces = faces, name = s.preset.name, seeker = s.seeker }
                or nil
            s.style = (type(d.style) == "string" and D.PRESET_STYLES_OK[d.style]) and d.style or D.PRESET_STYLE[kind]
            -- (S419) its play, as the Hard half's style icons show it (the key itself goes to the connector)
            s.play = (s.style == "official") and "base" or "strategist"
            s.play_forced = false
            s.ready = false
            s.status = nil
        end
        for _, side in ipairs({ "red", "blue" }) do
            D.paint_side(side)
        end
        return true, nil
    end

    ---Any choice changed: the half is not ready any more.
    function D._changed(side)
        local s = D.sides[side]
        s.ready = false
        s.status = nil
        -- a bot / agent half's change un-readies the human who set it (only that half's footer changes: U27)
        if s.role ~= "human" then
            local o = D.sides[D.OTHER[side]]
            if o and o.role == "human" then
                o.ready = false
                o.status = nil
                D._paint_footer(D.OTHER[side])
            end
        end
        D.paint_side(side)
    end

    ---Put a half on a Seeker (the picked one, or a custom deck's): its name, portrait and lists follow.
    function D._put_seeker(s, key, lists)
        s.seeker = key
        s.lists = lists
    end

    ---Pick an icon by its key (official | mstats | malelab | custom; S419 a Hard half: play_base | play_strategist;
    ---S407: an older caller's "ranked" is taken as "malelab", D.ICON_ALIAS). No colour check (the click handler makes
    ---it). An unavailable icon changes nothing.
    ---S351 fix round (U18): Official or Malediction Stats after a custom deck switched the Seeker brings the picked
    ---Seeker back (and says so); Custom again brings the custom deck's Seeker back.
    ---@return boolean changed
    function D.choose(side, key)
        local s = D.sides[side]
        -- (S400) a Deck Workshop test game's halves are locked: the decks were chosen in the Workshop
        if not D._fresh() or not s or s.locked then
            return false
        end
        key = D.ICON_ALIAS[key] or key
        local allowed = false
        for _, k in ipairs(D.ROLE_ICONS[s.role]) do
            if k == key then
                allowed = true
            end
        end
        if not allowed or not D.icon_available(s, key) then
            return false
        end
        local back = nil
        if s.role ~= "agent" and s.picked and key ~= "custom" and s.seeker ~= s.picked.seeker then
            back = s.picked
        end
        local to_custom = nil
        if key == "custom" and s.custom and s.custom.seeker and s.custom.seeker ~= s.seeker then
            to_custom = s.custom
        end
        if D.PLAY_OF[key] then
            -- (S419) a Hard half's style: the player's own choice (a Base chosen here stays through deck changes)
            D._set_play(s, D.PLAY_OF[key])
        elseif key == "mstats" then
            s.choice = "community"
        else
            s.choice = key
        end
        if s.role == "agent" and not D.PLAY_OF[key] then
            -- (S419) its deck: the box deck forces Base, a deck with notes after that brings the Strategist back
            D._deck_changed_play(s)
        end
        if back then
            D._put_seeker(s, back.seeker, back.lists)
        elseif to_custom then
            D._put_seeker(s, to_custom.seeker, to_custom.lists)
        end
        D._changed(side)
        if back then
            D.say_status(side, "Seeker back to " .. D.seeker_name(back.seeker))
        elseif to_custom then
            D.say_status(side, "Custom deck: Seeker switched to " .. D.seeker_name(to_custom.seeker))
        end
        -- (S410) the link import is open: find out now whether the deck builder's permission is pending
        if key == "custom" and s.role == "human" then
            D._probe_open()
        end
        return true
    end

    ---An icon click: slot n of a half, by colour.
    function D.click_icon(side, n, color)
        if not D._fresh() then
            return false
        end
        local s = D.sides[side]
        if not s or not D.can_click(side, color) then
            return false
        end
        local key = D.ROLE_ICONS[s.role][n]
        if not key then
            return false
        end
        return D.choose(side, key)
    end

    ---S384: a style click: style n of an agent half, by colour (the human's colour online, anyone hot seat). (S407:
    ---the styles are the half's icons, so this is click_icon on an agent half; kept for drivers. S419: n 1 Base, 2
    ---Strategist, D.STYLES.)
    ---@return boolean changed
    function D.click_style(side, n, color)
        if not D._fresh() then
            return false
        end
        local s = D.sides[side]
        local key = D.STYLES[n]
        if not s or s.role ~= "agent" or not key or not D.can_click(side, color) then
            return false
        end
        return D.choose(side, key)
    end

    ---The link typed into a half's custom row.
    function D.set_url(side, value, color)
        D._fresh()
        local s = D.sides[side]
        if s and not s.locked and D.can_click(side, color) then
            s.url = tostring(value or "")
        end
    end

    ---A half's status line (s.status overrides the default until the next change).
    function D.say_status(side, text)
        local s = D.sides[side]
        if not s then
            return
        end
        s.status = text
        D._set("engineDecksStatus_" .. D.CAPS[side], "text", D.plain(text))
    end

    ---LOAD: fetch the deck builder's JSON for a half's link. S351 fix round (U23): each LOAD is its own request
    ---(a slower reply to an earlier LOAD changes nothing), and one with no reply in D.FETCH_TIMEOUT_S says so.
    ---@return boolean asked
    function D.load_url(side, color, url)
        if not D._fresh() then
            return false
        end
        local s = D.sides[side]
        if not s or s.locked or s.role ~= "human" or not D.can_click(side, color) then
            return false
        end
        if url ~= nil then
            s.url = tostring(url)
        end
        if not (DeckBuild and DeckBuild.fetch_import) then
            return false
        end
        -- (S355) a new LOAD takes down a wait card still up
        D._end_wait(nil)
        D.say_status(side, "Reading the deck...")
        D._load = D._load or {}
        -- (S410) the link's address; the deck builder's probe goes out first if it has not yet (once per load)
        local host = DeckBuild.host_of and DeckBuild.host_of(s.url) or nil
        if DeckBuild.probe and host == DeckBuild.PROBE_HOST then
            D._listen()
            DeckBuild.probe()
        end
        local token = { side = s, owner = color, host = host }
        D._load[side] = token
        local function current()
            return D._load[side] == token and D.sides[side] == s and D.stage == "choose"
        end
        local function answered()
            return not DeckBuild.host_answered or DeckBuild.host_answered(host)
        end
        local ok = DeckBuild.fetch_import(s.url, function(res, why)
            -- a reply after another LOAD, after the screen moved on (or a new game) changes nothing
            if not current() then
                return
            end
            D._load[side] = nil
            D._end_wait(token)
            D.apply_import(side, res, why)
        end)
        if ok == true and D._load[side] == token then
            if answered() then
                -- (S410) the address is allowed: a missing reply is a real failure after FETCH_TIMEOUT_S
                D._arm_timeout(side, token)
            else
                -- (S410) its permission may be pending: no timeout counts until the address answers
                -- (D._on_host_answer arms it then), and the request continues by itself when it is allowed
                token.owed = true
                if DeckBuild.host_pending and DeckBuild.host_pending(host) then
                    -- the probe already found it pending: the card at once
                    D._show_wait(token)
                else
                    local wait = rawget(_G, "Wait")
                    if wait and wait.time then
                        -- (S355) no reply yet: TTS 2.0 may be holding it for the host's Permissions prompt
                        wait.time(function()
                            if current() and not answered() then
                                D._show_wait(token)
                            end
                        end, D.PERMISSION_HINT_S)
                    end
                end
            end
        end
        return ok == true
    end

    ---Say why an import was refused. Online the reason names cards of a private deck (U19): the status line, which
    ---every colour sees, says only that it was refused, and the reason goes to the half's own colour in chat.
    function D._say_refusal(side, refusal)
        if State and State.hot_seat == false then
            local owner = D.color_of(side)
            D.say_status(side, "Custom deck refused: the reason is in " .. owner .. "'s chat.")
            local tell = (rawget(_G, "Bridge") and Bridge.tell) or nil
            if tell then
                pcall(tell, owner, "[Decks] " .. D.plain(refusal, 400), { r = 1, g = 0.7, b = 0.4 })
            end
            return
        end
        D.say_status(side, refusal)
    end

    ---Use an imported deck (DeckBuild.parse_import's result) for a half, or say why not.
    ---@return boolean used
    function D.apply_import(side, res, why)
        local s = D.sides[side]
        if not s then
            return false
        end
        local refusal = D.import_refusal(res, why)
        if refusal then
            D._say_refusal(side, refusal)
            return false
        end
        local switched = res.seeker_key ~= s.seeker
        local lists = s.lists
        if switched then
            lists = DeckBuild.lists_for(res.seeker_key)
            D._put_seeker(s, res.seeker_key, lists)
        end
        s.custom = {
            cards = DeckBuild.copy_cards(res.cards),
            faces = res.faces or {},
            name = "Custom",
            seeker = res.seeker_key,
            lists = lists,
        }
        s.choice = "custom"
        D._changed(side)
        D.say_status(
            side,
            "Custom deck loaded: "
                .. DeckBuild.total(res.cards)
                .. " cards"
                .. (
                    (res.seeker_key ~= (s.picked and s.picked.seeker))
                        and (". Seeker switched to " .. D.seeker_name(res.seeker_key))
                    or ""
                )
        )
        return true
    end

    ---READY / UNDO READY of a human half.
    function D.click_ready(side, color)
        if not D._fresh() then
            return false
        end
        local s = D.sides[side]
        if not s or s.role ~= "human" or not D.can_click(side, color) then
            return false
        end
        if s.choice == "custom" and not s.custom then
            D.say_status(side, "Load a custom deck first, or pick another icon.")
            return false
        end
        s.ready = not s.ready
        s.status = nil
        D._paint_footer(side)
        if D.all_ready() then
            D.confirm()
        end
        return true
    end

    ---Every human half is ready (true when there is no human half).
    function D.all_ready()
        for _, side in ipairs({ "red", "blue" }) do
            local s = D.sides[side]
            if s and s.role == "human" and not s.ready then
                return false
            end
        end
        return true
    end

    ---The programmatic driver (onConfirmDecks): every human half Ready with its current choice; the decks are
    ---confirmed. A custom pick with no deck loaded falls back to Official.
    ---@return boolean confirmed
    function D.confirm_all()
        if not D._fresh() then
            return false
        end
        for _, side in ipairs({ "red", "blue" }) do
            local s = D.sides[side]
            if s and s.role == "human" then
                -- (a custom pick with no deck loaded plays Official: D.choice_of)
                s.ready = true
            end
        end
        return D.confirm()
    end

    ---Every half is set: tell the Hard connector its style, then Setup.confirm_decks; the panel goes to loading.
    ---Only an AGENT half posts a style (an Easy / Normal bot half has none to post). The hook's answer is kept
    ---(D.style_sent): false means the style did not go out (U8).
    ---@return boolean confirmed
    function D.confirm()
        if D.stage ~= "choose" then
            return false
        end
        local choices = { red = D.choice_of("red"), blue = D.choice_of("blue") }
        D.style_sent = nil
        D._style_gave_up = false
        for _, side in ipairs({ "red", "blue" }) do
            local s = D.sides[side]
            local c = choices[side]
            if s and s.role == "agent" and AgentLink and AgentLink.on_hard_style_ready then
                local deck = { kind = c.kind, name = c.name }
                if type(c.counter) == "table" then
                    -- (S409) the Deck Workshop's built counter: its real list, base list, use lines and why-lines
                    deck.built = true
                    deck.cards = c.cards
                    deck.base = c.counter.base
                    deck.uses = c.counter.uses
                    deck.why = c.counter.why
                end
                local called, sent = pcall(AgentLink.on_hard_style_ready, c.style, c.seeker, deck)
                D.style_sent = called and sent ~= false
            end
        end
        D.stage = "loading"
        D.show_loading(choices.red and choices.red.seeker, choices.blue and choices.blue.seeker)
        local ok, why = true, nil
        if Setup and Setup.confirm_decks then
            local called, r1, r2 = pcall(Setup.confirm_decks, choices)
            if not called then
                ok, why = false, r1
            else
                ok, why = r1, r2
            end
        end
        if ok == false then
            D.stage = "choose"
            D._set("engineDecksLoad", "active", "false")
            D._set("engineDecksHalves", "active", "true")
            D._set("engineDecksTitle", "text", "DECKS")
            D._set("engineDecksTitle", "active", "true")
            for _, side in ipairs({ "red", "blue" }) do
                local s = D.sides[side]
                if s then
                    s.ready = false
                    s.status = "The decks could not be set up: " .. tostring(why)
                    D.paint_side(side)
                end
            end
            return false
        end
        return true
    end

    -- =================================================================
    -- Loading and Start
    -- =================================================================

    ---S380: the VS picture of a Seeker: its Seeker menu portrait (a registered asset, Setup.faction_assets), or nil
    ---for a key that has none.
    ---@return string|nil
    function D.vs_image(key)
        if type(key) ~= "string" or not (Setup and Setup.faction_assets) then
            return nil
        end
        local name = "engineSeekerPortrait_" .. key
        local ok, assets = pcall(Setup.faction_assets)
        for _, a in ipairs(ok and assets or {}) do
            if a.name == name then
                return name
            end
        end
        return nil
    end

    ---(fifth look) A Seeker's name on the loading card: its full menu name, upper case ("GRIZA, LINGERING WOUND").
    ---@return string
    function D.vs_name(key)
        if key == nil then
            return "?"
        end
        return D.seeker_name(key):upper()
    end

    ---The font size that keeps `name` on one line in its VS_NAME_W box (an upper-case bold character taken as 0.7
    ---em wide): VS_NAME_FONT, smaller only when needed, never below VS_NAME_FONT_MIN.
    ---@return integer
    function D.vs_name_font(name)
        local need = math.floor(D.VS_NAME_W / (math.max(1, #tostring(name)) * 0.7))
        return math.max(D.VS_NAME_FONT_MIN, math.min(D.VS_NAME_FONT, need))
    end

    ---S387: a Seeker's wide matchup picture for a side (its registered asset engineSeekerVs_<key>_<side>), or nil.
    ---@return string|nil
    function D.vs_art(key, side)
        if type(key) ~= "string" or (side ~= "red" and side ~= "blue") or not (Setup and Setup.faction_assets) then
            return nil
        end
        local name = "engineSeekerVs_" .. key .. "_" .. side
        local ok, assets = pcall(Setup.faction_assets)
        for _, a in ipairs(ok and assets or {}) do
            if a.name == name then
                return name
            end
        end
        return nil
    end

    ---The panel's loading state: "<Seeker> vs <Seeker>", the bar at 0, Start hidden.
    function D.show_loading(red_key, blue_key)
        D._hide_big()
        D._clear_wait()
        D._set("engineDecksHalves", "active", "false")
        D._set("engineDecksTitle", "text", D.short_upper(red_key or "?") .. "  vs  " .. D.short_upper(blue_key or "?"))
        -- (third look) the title over the pictures takes its place while loading
        D._set("engineDecksTitle", "active", "false")
        -- (fifth look) the Seekers' full names, a smaller font only for a name that would not fit its box
        for side, key in pairs({ red = red_key or false, blue = blue_key or false }) do
            local name = D.vs_name(key or nil)
            D._set("engineDecksVsName_" .. D.CAPS[side], "text", name)
            D._set("engineDecksVsName_" .. D.CAPS[side], "fontSize", tostring(D.vs_name_font(name)))
        end
        -- S380 / S387: the matchup: a side's wide picture when it has one, else its portrait (a Seeker with
        -- neither: that side stays empty)
        for side, key in pairs({ red = red_key or false, blue = blue_key or false }) do
            local cap = D.CAPS[side]
            local img = "engineDecksVsImg_" .. cap
            local art = "engineDecksVsArt_" .. cap
            local wide = D.vs_art(key or nil, side)
            local name = (not wide) and D.vs_image(key or nil) or nil
            if wide then
                D._set(art, "image", wide)
                D._set(art, "active", "true")
            else
                D._set(art, "active", "false")
            end
            if name then
                D._set(img, "image", name)
                D._set(img, "active", "true")
            else
                D._set(img, "active", "false")
            end
        end
        D._set("engineDecksLoadBar", "percentage", "0")
        D._set("engineDecksLoadHint", "text", "Unpacking the decks...")
        D._set("engineDecksStartBtn", "active", "false")
        D._set("engineDecksStartNote", "active", "false")
        D._set("engineDecksLoad", "active", "true")
        D._set(D.PANEL_ID, "active", "true")
    end

    ---Where the Hard opponent's style stands (U8): "none" (no agent seat, or nothing to wait for), "pending" (the
    ---connector has not answered /setup yet), "ok", or "failed". Reads AgentLink.setup_settled() when it exists
    ---(the connector group's side); without it, a hook that answered false reads "failed".
    ---@return string state
    ---@return string|nil why
    function D.style_state()
        local agent = State and State.is_remote and (State.is_remote("player1") or State.is_remote("player2"))
        if not agent then
            return "none"
        end
        local link = rawget(_G, "AgentLink")
        if type(link) == "table" and link.setup_settled then
            local ok, st, why = pcall(link.setup_settled)
            if ok and (st == "pending" or st == "ok" or st == "failed" or st == "none") then
                return st, why
            end
        end
        if D.style_sent == false then
            return "failed", "the style was not sent"
        end
        return "none"
    end

    ---Is Start held for the connector's answer on the style?
    function D.style_holds_start()
        return D.style_state() == "pending" and not D._style_gave_up
    end

    ---Wait (once) for the style to settle, then show Start again; past D.STYLE_WAIT_S Start is offered anyway.
    function D._wait_style()
        if D._style_waiting then
            return
        end
        local wait = rawget(_G, "Wait")
        if not (wait and wait.condition) then
            D._style_gave_up = true
            return
        end
        D._style_waiting = true
        -- (N3) the wait is also the HUD's Start prompt's, after the failsafe took the panel down (stage nil)
        local on_hud = D.stage ~= "start"
        wait.condition(
            function()
                D._style_waiting = false
                if not D.show_start() then
                    D._reshow_hud_start()
                end
            end,
            function()
                if on_hud then
                    return D.style_state() ~= "pending"
                end
                return D.stage ~= "start" or D.style_state() ~= "pending"
            end,
            D.STYLE_WAIT_S,
            function()
                D._style_waiting = false
                D._style_gave_up = true
                if not D.show_start() then
                    D._reshow_hud_start()
                end
            end
        )
    end

    ---N3: paint the HUD's Start prompt again (the setup_ready still up, the Decks panel gone): the style wait ended.
    function D._reshow_hud_start()
        local d = State and State.pending_decision
        local ui = rawget(_G, "UI_Decision")
        if d and d.type == "setup_ready" and type(ui) == "table" and ui.show then
            pcall(ui.show, d)
        end
    end

    ---Loading is complete (the setup_ready decision is up): the bar full and the big START THE GAME button. Against
    ---the Hard opponent Start waits until the connector has taken its style (Phases.start_game reads the plan
    ---switch its reply sets); if it never answers, Start comes anyway with a line that says so.
    ---@return boolean shown false when the panel is not loading (a late call after a timeout, a new game)
    function D.show_start()
        if D.stage ~= "loading" and D.stage ~= "start" then
            return false
        end
        D.stage = "start"
        D._set("engineDecksLoadBar", "percentage", "100")
        if D.style_holds_start() then
            D._set("engineDecksLoadHint", "text", "The table is ready. Waiting for the connector to take the style...")
            D._set("engineDecksStartBtn", "active", "false")
            D._set("engineDecksStartNote", "active", "false")
            D._wait_style()
            if not D._style_gave_up then
                return true
            end
        end
        local hint = "The table is ready."
        local link = rawget(_G, "AgentLink")
        if type(link) == "table" and link.planning_wanted and link.planning_wanted() then
            hint = "The table is ready. After Start the agent prepares its game plan."
        end
        local st, why = D.style_state()
        if st == "failed" or st == "pending" then
            hint = "The connector did not take the opponent's style: the agent plays as the connector was started."
            if not D._style_told then
                D._style_told = true
                D._say(
                    "[Decks] The opponent's style did not reach the connector"
                        .. (why and (": " .. D.plain(why, 120)) or "")
                        .. "."
                )
            end
        end
        D._set("engineDecksLoadHint", "text", hint)
        D._set("engineDecksStartBtn", "active", "true")
        D._set("engineDecksStartNote", "active", "true")
        return true
    end

    ---After a reload between Ready and Start: the panel comes back at its Start state (main.lua's restore).
    function D.reopen_at_start()
        local p = State and State.players or {}
        local r = p.player1 and p.player1.deck_source
        local b = p.player2 and p.player2.deck_source
        D._forget()
        D.sides = {}
        D.stage = "loading"
        D.show_loading(r and r.seeker, b and b.seeker)
        return D.show_start()
    end

    ---What the failsafe says beside lua/loading.lua's own line: where the way on is (U26). N2: the ONE line of the
    ---Decks failsafe -- Setup._decks_load_timed_out raises Start the Game on the HUD right after this, so the line says
    ---Start is there now (Setup prints its own line only when there is no Decks screen).
    D.TIMEOUT_WAY_ON = "[Decks] A deck took too long to set up. Check that each player's deck and models are on the"
        .. " table, then press Start the Game on the HUD. If the game does not go on, PLAY AGAIN goes back to the menu."

    ---The loading session ran out of time (lua/loading.lua's failsafe). Loading that did finish (setup_ready is up)
    ---shows Start as usual. Else the screen is unlocked as the old overlay did -- the panel goes and the board
    ---shows -- and chat says where the way on is: a late setup_ready then shows the HUD's Start the Game prompt
    ---(lua/ui.lua _show_setup_ready), and PLAY AGAIN is on screen.
    function D.on_load_timeout()
        local d = State and State.pending_decision
        if d and d.type == "setup_ready" and D.show_start() then
            return
        end
        if Setup and Setup.reveal_board then
            pcall(Setup.reveal_board)
        else
            D.close()
        end
        D._say(D.TIMEOUT_WAY_ON)
    end

    ---START THE GAME: answers the setup_ready decision; its callback reveals the board and starts. Either PLAYER may
    ---start: online a colour that is neither seat's (a spectator) is refused (U17); a scripted call (no colour)
    ---always may. Held while the connector has not taken the Hard style (U8).
    ---@return boolean started
    function D.click_start(color)
        local d = State and State.pending_decision
        if not d or d.type ~= "setup_ready" then
            return false
        end
        if color ~= nil and State.hot_seat == false and color ~= D.color_of("red") and color ~= D.color_of("blue") then
            return false
        end
        if D.style_holds_start() then
            return false
        end
        if UI_Decision and UI_Decision.resolve then
            UI_Decision.resolve("start_game")
        else
            State.resolve_decision("start_game")
        end
        return true
    end

    ---Take the panel down (Start, a new game).
    function D.close()
        D._hide_big()
        D._clear_wait()
        -- (S410) a probe timer still armed does nothing
        D._probe_gen = D._probe_gen + 1
        D.stage = nil
        D._set(D.PANEL_ID, "active", "false")
    end

    ---A new game (Setup.reset_logical_state): forget the halves, take the panel down.
    function D.reset()
        D.sides = {}
        D._load = {}
        D.style_sent = nil
        D._style_gave_up = false
        D._style_told = false
        D.close()
        D._forget()
    end

    -- =================================================================
    -- The enlarged card
    -- =================================================================

    ---Take every viewer's zoom down (the lift, its magnifier and the full-size card).
    function D._hide_big()
        for viewer in pairs(D.zoom or {}) do
            D.hide_lift("engineDecks", viewer)
            D._set("engineDecksBig_" .. viewer, "active", "false")
        end
        D.zoom = {}
        D.big_shown = {}
    end

    ---The enlarge panel a colour's hover uses: "All" in hot seat, the colour's own online (nil for a spectator).
    function D.viewer_of(color)
        if State == nil or State.hot_seat ~= false then
            return "All"
        end
        if color == "Red" or color == "Blue" then
            return color
        end
        return nil
    end

    ---S386: the Decks screen's places for D.zoom_step.
    D.ZOOM_AT = {
        prefix = "engineDecks",
        lift = function(side, i)
            return D.lift_rect(side, i)
        end,
        mag = function(side, i)
            return D.mag_xy(side, i)
        end,
        big = function(side, i)
            return D.big_xy(side, i)
        end,
        -- (S390) the cards the arrows step through: the wall's painted slots
        count = function(side)
            local s = D.sides[side]
            return math.min(#((s and s.entries) or {}), D.SLOTS)
        end,
        entry = function(side, j)
            local s = D.sides[side]
            return s and s.entries and s.entries[j]
        end,
    }

    ---S390: an event on a viewer's full-size card: "prev" / "next" (its arrows) or "big_close" (a click on it).
    function D._big(step, color)
        local viewer = D.viewer_of(color)
        local cur = viewer and D.zoom[viewer]
        if not (cur and cur.big) then
            return false
        end
        local ok = D.stage == "choose" and D._wait_for == nil
        local done = D.zoom_step(D, D.ZOOM_AT, viewer, cur.big.side, nil, nil, step, ok)
        D.big_shown[viewer] = (D.zoom[viewer] ~= nil) or nil
        return done
    end

    ---S390: the full-size card's "<": the previous card of its wall (the last from the first).
    function D.big_prev(color)
        return D._big("prev", color)
    end

    ---S390: the full-size card's ">": the next card of its wall (the first from the last).
    function D.big_next(color)
        return D._big("next", color)
    end

    ---S390: a click on the full-size card closes it.
    function D.big_close(color)
        return D._big("big_close", color)
    end

    ---One zoom event on a wall card (D.zoom_step). id: "engineDecksCard_<Cap>_<i>".
    function D._zoom(side, id, color, step)
        local viewer = D.viewer_of(color)
        if not viewer then
            return false
        end
        local s = D.sides[side]
        local i = tonumber(tostring(id or ""):match("^engineDecksCard_%a+_(%d+)$"))
        local e = s and i and s.entries and s.entries[i]
        -- (S355: none while the wait card is up)
        local ok = D.stage == "choose" and D._wait_for == nil
        local shown = D.zoom_step(D, D.ZOOM_AT, viewer, side, i, e, step, ok)
        D.big_shown[viewer] = (D.zoom[viewer] ~= nil) or nil
        return shown
    end

    ---The pointer entered or left a wall card (S386: entering lifts it a little; S390: leaving drops the lift only).
    function D.hover(side, id, entered, color)
        return D._zoom(side, id, color, entered and "enter" or "leave")
    end

    ---S386: a click on a wall card: its full-size card beside it (S390: switching from another), or back to the lift.
    function D.click_card(side, id, color)
        return D._zoom(side, id, color, "click")
    end

    ---S386: slot i's lift (frame included), kept inside its half and the panel.
    function D.lift_rect(side, i)
        return D.lift_of(D.card_rect(side, i), D.HALF_X[side], D.HALF_X[side] + D.HALF_W, 8, D.PANEL_H - 8)
    end

    ---S386: slot i's magnifier place.
    function D.mag_xy(side, i)
        return D.mag_of(D.lift_rect(side, i))
    end

    ---S381: wall slot i of a half as a rectangle in panel pixels from the upper left: { x, y, w, h }.
    function D.card_rect(side, i)
        -- (S389) at the size the half is painted at
        local sz = D.card_size(side)
        local sx, sy = D._slot_xy(i, sz)
        return { x = D.HALF_X[side] + sx, y = D.HALF_Y + sy, w = sz.w, h = sz.h }
    end

    ---S381: where slot i's enlarged card goes: beside it on its own half (D.big_offset), inside the panel.
    ---@return number x
    ---@return number y
    function D.big_xy(side, i)
        return D.big_offset(
            D.card_rect(side, i),
            { l = D.HALF_X[side], r = D.HALF_X[side] + D.HALF_W, t = 8, b = D.PANEL_H - 8 },
            D.BIG_W + 6,
            D.BIG_H + 6
        )
    end
end

-- =================================================================
-- XmlUI handlers (TTS calls an onClick as (player, value, id))
-- =================================================================

for _, side in ipairs({ "red", "blue" }) do
    local cap = DecksUI.CAPS[side]
    for n = 1, DecksUI.ICON_SLOTS do
        _G["onDecksIcon_" .. cap .. "_" .. n] = function(player)
            DecksUI.click_icon(side, n, player and player.color or nil)
        end
    end

    _G["onDecksCardHover_" .. cap] = function(player, _, id)
        DecksUI.hover(side, id, true, player and player.color or nil)
    end
    _G["onDecksCardHoverEnd_" .. cap] = function(player, _, id)
        DecksUI.hover(side, id, false, player and player.color or nil)
    end
    _G["onDecksCardClick_" .. cap] = function(player, _, id)
        DecksUI.click_card(side, id, player and player.color or nil)
    end
    _G["onDecksUrl_" .. cap] = function(player, value)
        DecksUI.set_url(side, value, player and player.color or nil)
    end
    _G["onDecksLoadUrl_" .. cap] = function(player)
        DecksUI.load_url(side, player and player.color or nil)
    end
end

---S390: the full-size card's arrows and the click on it (each colour's own card: DecksUI.viewer_of).
for _, side in ipairs({ "red", "blue" }) do
    local cap = DecksUI.CAPS[side]
    _G["onDecksLinkHover_" .. cap] = function()
        DecksUI._link_hover[side] = true
        DecksUI._paint_link(side, true)
    end
    _G["onDecksLinkHoverEnd_" .. cap] = function()
        DecksUI._link_hover[side] = nil
        DecksUI._paint_link(side, true)
    end
end

_G.onDecksBigPrev = function(player)
    DecksUI.big_prev(player and player.color or nil)
end

_G.onDecksBigNext = function(player)
    DecksUI.big_next(player and player.color or nil)
end

_G.onDecksBigClose = function(player)
    DecksUI.big_close(player and player.color or nil)
end

function onDecksReadyRed(player)
    DecksUI.click_ready("red", player and player.color or nil)
end

function onDecksReadyBlue(player)
    DecksUI.click_ready("blue", player and player.color or nil)
end

function onDecksStart(player)
    DecksUI.click_start(player and player.color or nil)
end

---S355: the wait card's "Back to decks". (Set through _G, as the per-half handlers above are, so it needs no
---.luacheckrc entry.)
_G.onDecksWaitBack = function(player)
    DecksUI.wait_back(player and player.color or nil)
end

---The programmatic driver for test drivers and the bot harness: every human half Ready with its current choice.
function onConfirmDecks()
    return DecksUI.confirm_all()
end
