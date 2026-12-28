-- AnalyserUI: the Deck Analyser screen (S353, stage S4 of the Decks screen build; owner's design of 2026-12-27).
--
-- (S383, owner 2026-12-28: players see this screen as the "Deck Workshop"; the code keeps its Analyser names.)
-- Flow: the main menu's "Deck Analyser" card (lua/ui.lua onLandingAnalyser) -> the connector pairing panel
-- (AgentLink.open_panel("analysis"); paired, AgentLink opens this screen and starts no game; already paired this
-- session, the panel is skipped) -> this screen. BACK returns to the main menu.
--
-- One panel, three columns in the Decks screen's look: YOUR DECK (S391, owner 2026-12-28: only your own deck, loaded
-- from its malediction.gg link; the Seeker is the loaded deck's. Two ways side by side: "Import by link", the real
-- link row, and "Build here", a MOCK of building a deck in the Workshop -- a Seeker row that only marks a pick and one
-- row of empty card outlines per card rank -- that changes nothing; then the count line and the card wall),
-- ANALYSIS (what can honestly be read from your list now: cards by type and the echo curve; then placeholder sections
-- and three buttons that only say "not built yet"), COUNTER DECK (a Seeker chosen by AnalyserUI.counter_for, its
-- icons Built counter (greyed, inert) / Malediction Stats / Official, its wall). Before a deck is loaded each column
-- shows one line saying so, and the counter's icons and the three buttons are inert. A wall card lifts on hover and
-- shows full size on a click (DecksUI.zoom_step; S390: with arrows to step through its wall). No connector route for
-- the analysis yet.
--
-- The walls, icons, enlarged card and the custom import check are DecksUI's (lua/decks_ui.lua "Shared parts"),
-- drawn here under the id prefix "engineAnalyser". Never setXml or setCustomAssets at runtime: the panel is declared
-- by AnalyserUI.get_xml (installed by main.lua's onLoad) and every change is an attribute write. A menu-time screen:
-- no colour gate (as the landing menu's cards) -- except that a custom deck is private to the player who loaded it,
-- exactly as on the Decks screen (session owner, S353 fix round): online its wall, its link row and the analysis
-- numbers are shown to that colour only (the others see a cover), a refusal's reason goes to that colour's chat, and
-- only that colour may change your deck's column while it holds the custom deck. Every function is a field of this
-- one table (the built script shares one budget of top-level locals). ASCII only in the XML; no double hyphen inside
-- an XML comment.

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
    ---The counter column's three icons (DecksUI.ICONS keys). (S391: your column has none: only your own deck.)
    A.ICONS = {
        counter = { "counter_built", "mstats", "official" },
    }
    ---S391: your column's two ways to a deck, side by side (A.set_mode): the real link import and the build mock.
    A.MODES = { "link", "build" }
    A.MODE_TEXT = { link = "Import by link", build = "Build here (preview)" }
    A.TYPES = {
        { key = "unit", label = "Units" },
        { key = "attachment", label = "Items" },
        { key = "channel", label = "Channel" },
        { key = "swift", label = "Swift" },
    }
    ---Echo curve buckets: 0, 1, 2, 3, 4, 5 and 6+ (an X cost reads 0, as DeckBuild.entries sorts it).
    A.CURVE = 7
    A.ACTIONS = { "PLAY A TEST GAME", "Apply changes", "Build another counter" }

    -- geometry (pixels; the Decks screen's panel size, three columns)
    A.PANEL_W, A.PANEL_H = 1500, 830
    A.COL_Y, A.COL_H = 60, 752
    A.COL_X = { mine = 16, mid = 490, counter = 1024 }
    A.COL_W = { mine = 460, mid = 520, counter = 460 }
    A.SLOTS, A.COLS = 35, 7
    A.CARD_W, A.CARD_H, A.CARD_GAP = 56, 78, 5
    A.WALL_X, A.WALL_Y = 19, 264
    A.TILE, A.TILE_GAP, A.TILE_Y = 33, 3, 74
    ---S391: your column's rows under the head: the two ways (MODE_Y), the link row (LINK_Y, where the icons were) and
    ---its status line (STATUS_Y), above the count line (238) and the wall (WALL_Y). The mock's Seeker row is at
    ---LINK_Y too, its preview line, heading and count under it, then a row of outlines per card rank from BUILD_Y.
    A.MODE_Y, A.MODE_W, A.MODE_H = 74, 212, 32
    A.LINK_Y, A.STATUS_Y = 118, 152
    A.BUILD_Y, A.BUILD_ROW = 252, 112
    A.TRACK_W = 300
    A.BAR_W, A.BAR_STEP, A.BAR_MAX = 50, 64, 80
    ---S381: the enlarged card goes beside the hovered card on its column's half of the panel (A.big_xy).

    -- session memory (never saved: a reload shows the main menu)
    A.is_open = false
    A.sides = {}
    A.big_shown = {}
    A.zoom = {} -- S386: viewer -> { lift, big } (DecksUI.zoom_step)
    A.mode = "link" -- S391: "link" | "build" (your column's way to a deck; a new open starts on "link")
    A.build_pick = nil -- S391: the mock's marked Seeker (a key), or nil; nothing reads it but the mock's paint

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
    A.PERMISSION_HINT_S = DecksUI.PERMISSION_HINT_S or 3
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

    ---The first community list of a column, or nil (DecksUI's rule).
    function A.community_view(s)
        return DecksUI.community_view(s)
    end

    ---The colour your custom deck is private to: online, while your column shows a custom deck loaded by a colour;
    ---nil otherwise (hot seat, a box or community list, a scripted load with no colour).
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

    ---THE COUNTER RULE (for now, until the counter is built): the next Seeker after `key` in A.SEEKERS (wrapping)
    ---that has a Malediction Stats list; none has one: the next Seeker. Never `key` itself.
    ---@param key string
    ---@return string
    function A.counter_for(key)
        local n = #A.SEEKERS
        local at = 1
        for i, k in ipairs(A.SEEKERS) do
            if k == key then
                at = i
            end
        end
        for step = 1, n - 1 do
            local k = A.SEEKERS[(at + step - 1) % n + 1]
            if A.community_view({ lists = A._lists(k) }) then
                return k
            end
        end
        return A.SEEKERS[at % n + 1]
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

    ---The counter deck follows the rule for your Seeker `key`, on its Malediction Stats list when it has one.
    function A._set_counter(key)
        local ck = A.counter_for(key)
        A.sides.counter = A._new_side(ck, "official")
        if A.community_view(A.sides.counter) then
            A.sides.counter.choice = "community"
        end
    end

    ---What a column shows now: { seeker, kind, name, source, cards, entries }. S391: your column before a load is
    ---kind "none" (no entries); the counter column before a load is nil.
    function A.choice_of(side)
        local s = A.sides[side]
        if not s then
            return nil
        end
        if side == "mine" and not s.custom then
            return { seeker = nil, kind = "none", name = "", entries = {} }
        end
        local cv = A.community_view(s)
        if s.choice == "community" and cv then
            return {
                seeker = s.seeker,
                kind = "community",
                name = cv.name,
                source = cv.source,
                cards = cv.cards,
                entries = cv.entries or {},
            }
        end
        if s.choice == "custom" and s.custom then
            return {
                seeker = s.seeker,
                kind = "custom",
                name = "Custom",
                cards = s.custom.cards,
                -- (S390: built once at the import, so a repaint keeps the same rows and an open zoom stays)
                entries = s.custom.entries or {},
            }
        end
        local ov = s.lists and s.lists.official
        return {
            seeker = s.seeker,
            kind = "official",
            name = "Official",
            cards = ov and ov.cards or nil,
            entries = ov and ov.entries or {},
        }
    end

    ---Is an icon available in a column (a greyed icon is inert)? The built counter is not built yet. S391: only the
    ---counter column has icons, and they are inert until your deck is loaded.
    function A.icon_available(side, key)
        local s = A.sides[side]
        if side ~= "counter" or not s or not A.loaded() then
            return false
        end
        if key == "mstats" then
            return A.community_view(s) ~= nil
        end
        if key == "counter_built" then
            return false
        end
        return key == "official"
    end

    function A.picked_icon(side)
        local c = A.choice_of(side)
        if c and c.kind == "community" then
            return "mstats"
        end
        if A.sides[side] and A.sides[side].choice == "custom" then
            return "custom"
        end
        return "official"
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
            -- the link row, where the icons were (S391: the one way your deck comes in)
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
            A._build_xml(xml)
        else
            A._text(xml, {
                id = "engineAnalyserRule",
                text = "Chosen for now: the next Seeker after yours that has a Malediction Stats list.",
                x = 14,
                y = A.TILE_Y,
                w = 432,
                h = A.TILE,
                color = C.muted,
                wrap = true,
            })
            -- the three icons
            for n = 1, 3 do
                local ix = 20 + (n - 1) * 140
                DecksUI.icon_xml(xml, {
                    prefix = A.PREFIX,
                    cap = cap,
                    n = n,
                    x = ix + 44,
                    y = 116,
                    size = 52,
                    font = 19,
                    label_x = ix,
                    label_y = 172,
                    label_w = 140,
                    label_h = 30,
                    label_font = 11,
                    handler = "onAnalyserIcon_" .. cap .. "_" .. n,
                    icon = A.ICONS[side][n],
                    picked = n == 2,
                })
            end
        end
        A._text(xml, { id = "engineAnalyserCount_" .. cap, x = 14, y = 238, w = 432, h = 20, color = C.muted })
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
            y = A.WALL_Y,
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
            A.WALL_Y,
            wall_w,
            wall_h
        )
        xml[#xml + 1] = f(
            '<Text raycastTarget="false" text="%s" fontSize="16" color="%s" alignment="MiddleCenter"'
                .. ' horizontalOverflow="Wrap" />',
            (side == "mine") and "Paste your malediction.gg deck link and press LOAD"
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
                A.WALL_Y,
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
            -- (S356: 56 high, three lines, so the Decks screen's timeout line fits the 432 width)
            A._text(xml, {
                id = "engineAnalyserStatus_" .. cap,
                x = 14,
                y = 692,
                w = 432,
                h = 56,
                color = C.muted,
                wrap = true,
            })
        end
        xml[#xml + 1] = "</Panel>"
    end

    ---S391: the card ranks a deck is assembled from, with their copy limits (DeckBuild.COPY_LIMIT, the rules' 2.6),
    ---for the build mock's rows: { { key, label } } in the order basic, elite, unique.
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

    ---S391 (owner, 2026-12-28): the "Build here" MOCK, declared hidden: the Seeker row (a click only marks a pick:
    ---A.pick_build_seeker), the preview line, the heading and the count line, then one row of empty card outlines
    ---with a "+" per card rank. Nothing in it but the Seeker buttons takes the pointer, and those start nothing.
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
            text = "Preview: building a deck here comes in a later version",
            x = 14,
            y = A.LINK_Y + A.TILE + 6,
            w = 432,
            h = 22,
            size = 13,
            bold = true,
            color = C.gold,
        })
        A._text(xml, {
            id = "engineAnalyserBuildHead",
            text = "Cards this Seeker may use",
            x = 14,
            y = A.LINK_Y + A.TILE + 32,
            w = 300,
            h = 20,
            size = 12,
            bold = true,
            color = C.text,
        })
        A._text(xml, {
            id = "engineAnalyserBuildCount",
            text = "0 / " .. ((DeckBuild and DeckBuild.DECK_SIZE_MIN) or 30) .. " cards",
            x = 316,
            y = A.LINK_Y + A.TILE + 32,
            w = 130,
            h = 20,
            size = 12,
            color = C.muted,
            align = "MiddleRight",
        })
        -- one row per rank: its label, then ONE empty outline at the wall's card size, in the place right after the
        -- row's cards (owner, 2026-12-28: it moves right as the row fills); the mock holds no card, so it is first
        for k, r in ipairs(A.build_ranks()) do
            local y = A.BUILD_Y + (k - 1) * A.BUILD_ROW
            A._text(
                xml,
                { text = r.label, x = A.WALL_X, y = y, w = 420, h = 18, size = 12, bold = true, color = C.gold }
            )
            for c = 1, 1 do
                xml[#xml + 1] = f(
                    '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d"'
                        .. ' color="#1B151799" outline="%s" outlineSize="2 2">',
                    A.WALL_X + (c - 1) * (A.CARD_W + A.CARD_GAP),
                    y + 22,
                    A.CARD_W,
                    A.CARD_H,
                    C.frame
                )
                xml[#xml + 1] = f(
                    '<Text raycastTarget="false" text="+" fontSize="30" fontStyle="Bold" color="%s"'
                        .. ' alignment="MiddleCenter" />',
                    C.muted
                )
                xml[#xml + 1] = "</Panel>"
            end
        end
        xml[#xml + 1] = "</Panel>"
    end

    ---A section heading of the analysis column.
    function A._heading(xml, text, y)
        A._text(
            xml,
            { text = text, x = 16, y = y, w = 488, h = 18, size = 12, bold = true, color = DecksUI.COLOR.gold }
        )
    end

    ---The analysis column: the deck's numbers, then the placeholder sections and the three buttons.
    function A._mid_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        A._column_open(xml, "engineAnalyserCol_Mid", "mid", C.gold)
        A._text(xml, { text = "ANALYSIS", x = 16, y = 12, w = 488, h = 26, size = 17, bold = true, color = C.gold })
        A._text(xml, {
            id = "engineAnalyserMidSub",
            text = "written by the agent through the connector: not built yet; the numbers below are your list's",
            x = 16,
            y = 38,
            w = 488,
            h = 20,
            size = 11,
            color = C.muted,
        })
        -- the numbers read from your deck: one panel, so a private custom deck's numbers are its owner's only
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNumbers" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            A.COL_W.mid,
            A.COL_H
        )
        A._text(xml, { id = "engineAnalyserDeckLine", x = 16, y = 62, w = 488, h = 22, size = 13, color = C.text })
        -- cards by type
        A._heading(xml, "CARDS BY TYPE", 92)
        for k, t in ipairs(A.TYPES) do
            local y = 114 + (k - 1) * 24
            A._text(xml, { text = t.label, x = 16, y = y, w = 100, h = 20, size = 12 })
            xml[#xml + 1] = f(
                '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="120 -%d" width="%d" height="10"'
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
                x = 430,
                y = y,
                w = 74,
                h = 20,
                size = 12,
                color = C.gold,
            })
        end
        -- the echo curve
        A._heading(xml, "ECHO CURVE (cards per echo cost)", 216)
        local chart_w = (A.CURVE - 1) * A.BAR_STEP + A.BAR_W
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="%d -238" width="%d" height="120"'
                .. ' color="#00000000">',
            math.floor((A.COL_W.mid - chart_w) / 2),
            chart_w
        )
        for i = 1, A.CURVE do
            local x = (i - 1) * A.BAR_STEP
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserBar_%d" active="false" raycastTarget="false" rectAlignment="LowerLeft"'
                    .. ' offsetXY="%d 20" width="%d" height="0" color="%s" />',
                i,
                x,
                A.BAR_W,
                C.gold
            )
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserBarN_%d" raycastTarget="false" text="" rectAlignment="LowerLeft"'
                    .. ' offsetXY="%d 20" width="%d" height="16" fontSize="11" color="%s" alignment="MiddleCenter" />',
                i,
                x,
                A.BAR_W,
                C.text
            )
            xml[#xml + 1] = f(
                '<Text raycastTarget="false" text="%s" rectAlignment="LowerLeft" offsetXY="%d 0" width="%d"'
                    .. ' height="18" fontSize="11" color="%s" alignment="MiddleCenter" />',
                (i == A.CURVE) and ((i - 1) .. "+") or tostring(i - 1),
                x,
                A.BAR_W,
                C.muted
            )
        end
        xml[#xml + 1] = "</Panel>"
        xml[#xml + 1] = "</Panel>"
        -- what the other colours see instead of a private custom deck's numbers (online)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNumbersHidden" active="false" rectAlignment="UpperLeft" offsetXY="16 -62"'
                .. ' width="488" height="296" color="#1B1517">'
        )
        A._text(xml, {
            text = "A custom deck: its numbers are shown to the player who loaded it",
            x = 0,
            y = 0,
            w = 488,
            h = 296,
            size = 14,
            color = C.muted,
            align = "MiddleCenter",
            wrap = true,
        })
        xml[#xml + 1] = "</Panel>"
        -- S391: the one line before your deck is loaded (instead of the numbers and the placeholders)
        xml[#xml + 1] = '<Panel id="engineAnalyserMidEmpty" active="false" raycastTarget="false"'
            .. ' rectAlignment="UpperLeft" offsetXY="16 -62" width="488" height="540" color="#00000000">'
        xml[#xml + 1] = f(
            '<Text raycastTarget="false" text="Load your deck to see its analysis" fontSize="16" color="%s"'
                .. ' alignment="MiddleCenter" horizontalOverflow="Wrap" />',
            C.text
        )
        xml[#xml + 1] = "</Panel>"
        -- placeholder sections (the agent's analysis, not built yet; S391: one panel, hidden before a load)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNotes" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            A.COL_W.mid,
            A.COL_H
        )
        local sections = {
            {
                "WHAT IT DOES WELL",
                "Placeholder: holds husks with durable units",
                "Placeholder: heals through small hits",
            },
            {
                "WHERE IT IS OPEN",
                "Placeholder: slow to answer a round-2 charge",
                "Placeholder: few ways to stop a channel spell",
            },
            {
                "SUGGESTED CHANGES",
                "Placeholder: out 2 flagged units, in 2 faster blockers",
                "Placeholder: out 1 flagged spell, in 1 swift answer",
            },
        }
        for k, sec in ipairs(sections) do
            local y = 372 + (k - 1) * 62
            A._heading(xml, sec[1], y)
            A._text(xml, { text = sec[2], x = 26, y = y + 20, w = 478, h = 18, size = 12 })
            A._text(xml, { text = sec[3], x = 26, y = y + 38, w = 478, h = 18, size = 12 })
        end
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="16 -560" width="488" height="56"'
                .. ' color="#171318">'
        )
        xml[#xml + 1] =
            f('<Panel raycastTarget="false" rectAlignment="MiddleLeft" width="3" height="56" color="%s" />', C.blue)
        xml[#xml + 1] = "</Panel>"
        A._text(xml, {
            text = "Placeholder: the agent's short comment on the matchup against the counter deck.",
            x = 28,
            y = 560,
            w = 470,
            h = 56,
            size = 12,
            color = C.muted,
            wrap = true,
        })
        xml[#xml + 1] = "</Panel>"
        -- the three buttons (not built yet; S391: inert until your deck is loaded, A._paint_actions)
        local buttons = { { 16, 184, true }, { 210, 140, false }, { 360, 144, false } }
        for n, b in ipairs(buttons) do
            xml[#xml + 1] = f(
                '<Button id="engineAnalyserAction_%d" onClick="onAnalyserAction_%d" text="%s" rectAlignment="UpperLeft"'
                    .. ' offsetXY="%d -628" width="%d" height="36" fontSize="13" fontStyle="Bold" textColor="%s"'
                    .. ' colors="%s" />',
                n,
                n,
                A.ACTIONS[n],
                b[1],
                b[2],
                b[3] and "#1A1410" or C.text,
                b[3] and (C.gold .. "|#FFD97A|#C9A23A|#F0C85A66") or "#4A4446|#5A5456|#3A3436|#4A444666"
            )
        end
        A._text(xml, {
            id = "engineAnalyserStatus",
            x = 16,
            y = 676,
            w = 488,
            h = 40,
            color = C.muted,
            wrap = true,
        })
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

    function A._hint_of(side)
        local c = A.choice_of(side)
        if c.kind == "none" then
            return "your own deck, by its malediction.gg link"
        end
        if c.kind == "community" and c.source then
            local src = tostring(c.source)
            if #src > 70 then
                src = src:sub(1, 67) .. "..."
            end
            return src
        end
        if c.kind == "custom" then
            return "custom deck, imported"
        end
        return "box deck"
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
            A._paint("engineAnalyserRule", "active", "false")
            for n = 1, 3 do
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, A.ICONS.counter[n], false, false)
            end
            A._paint("engineAnalyserStatus_" .. cap, "text", "")
        end
        DecksUI.paint_wall_slots(A.PREFIX, cap, {}, A.SLOTS, A.CARD_W, A.CARD_H)
        A._paint("engineAnalyserCount_" .. cap, "text", "")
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
            if A.mode == "build" then
                -- (the mock is painted by A._paint_mode; the real column's parts are only hidden, never changed)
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
            A._paint("engineAnalyserRule", "active", "true")
            local picked = A.picked_icon(side)
            for n = 1, 3 do
                local key = A.ICONS[side][n]
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, key, A.icon_available(side, key), picked == key)
            end
        end
        A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerPortrait_" .. tostring(s.seeker))
        A._paint(
            "engineAnalyserName_" .. cap,
            "text",
            ((side == "mine") and "YOUR DECK - " or "COUNTER DECK - ") .. DecksUI.short_upper(s.seeker)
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

    ---S391: your column's way (A.mode): the two buttons, and the real parts or the mock shown.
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
        if build then
            -- (a mock: nothing is ever added, so the count stays at nought)
            A._paint(
                "engineAnalyserBuildCount",
                "text",
                "0 / " .. ((DeckBuild and DeckBuild.DECK_SIZE_MIN) or 30) .. " cards"
            )
            for i, key in ipairs(A.SEEKERS) do
                A._paint("engineAnalyserSeekerRing_" .. i, "color", (key == A.build_pick) and C.gold or C.frame)
            end
            A._paint(
                "engineAnalyserBuildHead",
                "text",
                A.build_pick and ("Cards " .. DecksUI.seeker_name(A.build_pick) .. " may use")
                    or "Cards this Seeker may use"
            )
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

    ---S391: the three buttons: as before once your deck is loaded, greyed and inert until then.
    function A._paint_actions()
        local C = DecksUI.COLOR
        local on = A.loaded()
        for n = 1, #A.ACTIONS do
            local id = "engineAnalyserAction_" .. n
            local colors, text
            if not on then
                colors, text = "#2A2426|#2A2426|#2A2426|#2A2426", C.dim
            elseif n == 1 then
                colors, text = C.gold .. "|#FFD97A|#C9A23A|#F0C85A66", "#1A1410"
            else
                colors, text = "#4A4446|#5A5456|#3A3436|#4A444666", C.text
            end
            A._paint(id, "colors", colors)
            A._paint(id, "textColor", text)
            A._paint(id, "interactable", on and "true" or "false")
        end
    end

    ---The analysis column from your deck's list (S391: one line until your deck is loaded).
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
            "Your deck: " .. DecksUI.seeker_name(c.seeker) .. ", " .. tostring(c.name) .. ", " .. st.total .. " cards"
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
            A._paint("engineAnalyserBarN_" .. i, "offsetXY", string.format("%d %d", x, 20 + h))
        end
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

    ---Show the analyser over the main menu (which steps aside). The session's last deck is kept (S391: none loaded
    ---yet, the empty state); it opens on the link import.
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
        DecksUI._forget()
        A._set("engineAnalyserStatus", "text", "")
        A.paint()
        if UI_Engine and UI_Engine.menu_set_attr then
            UI_Engine.menu_set_attr("engineLanding", "active", "false")
        end
        A._set(A.PANEL_ID, "active", "true")
        return true
    end

    ---Take the analyser down. `keep_menu`: the main menu is not brought back (a menu change of its own,
    ---UI_Engine.set_vs_bot_menu, is under way); else it comes back on its home page.
    function A.close(keep_menu)
        A._hide_big()
        A._clear_wait()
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

    -- =================================================================
    -- Choices
    -- =================================================================

    ---S391: your column's way to a deck: "link" (the real link import) or "build" (the mock). The mock only hides
    ---the real parts while it shows; switching back shows them as they were. Another colour may not switch while your
    ---deck is private to you (A.may_change).
    ---@return boolean changed
    function A.set_mode(mode, color)
        if not A.is_open or not A.MODE_TEXT[mode] or not A.may_change(color) then
            return false
        end
        if mode == "build" then
            -- (your wall goes: its zooms with it)
            DecksUI.zoom_drop_side(A, A.PREFIX, "mine")
        end
        A.mode = mode
        A._paint_side("mine")
        return true
    end

    ---S391: the mock's Seeker row: a click only marks the Seeker picked (nothing else reads it).
    ---@return boolean marked
    function A.pick_build_seeker(i, color)
        local key = A.SEEKERS[i]
        if not A.is_open or A.mode ~= "build" or not key or not A.may_change(color) then
            return false
        end
        A.build_pick = key
        A._paint_mode()
        return true
    end

    ---Pick an icon by its key in the counter column (S391: your column has none). An unavailable or foreign icon
    ---changes nothing, nor does any icon before your deck is loaded. (`_color`: the clicking colour; the counter
    ---column is everyone's.)
    ---@return boolean changed
    function A.choose(side, key, _color)
        local s = A.sides[side]
        -- (S391: your column has no icons: only your own deck, by its link)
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
        s.choice = (key == "mstats") and "community" or key
        s.status = nil
        A._paint_side(side)
        return true
    end

    ---An icon click: slot n of a column. The built counter only says it is not built yet.
    function A.click_icon(side, n, color)
        local key = A.ICONS[side] and A.ICONS[side][n]
        -- (S391: inert until your deck is loaded)
        if not A.is_open or not key or not A.loaded() then
            return false
        end
        if key == "counter_built" then
            A.say_status(side, "Built counter: not built yet. For now the counter is a Malediction Stats list.")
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
        A._set("engineAnalyserStatus_" .. A.CAPS[side], "text", DecksUI.plain(text))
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
        local token = { side = s, owner = color }
        A._load = token
        local function current()
            return A._load == token and A.sides.mine == s and A.is_open
        end
        local ok = DeckBuild.fetch_import(s.url, function(res, why)
            -- (S356) this LOAD's card goes in every case (a no-op when the card is another LOAD's or down)
            A._end_wait(token)
            -- a reply after another LOAD, after another Seeker was picked (or the screen closed) changes nothing
            if not current() then
                return
            end
            A._load = nil
            A.apply_import(res, why, color)
        end)
        if ok == true and A._load == token then
            local wait = rawget(_G, "Wait")
            if wait and wait.time then
                -- (S356) no reply yet: TTS 2.0 may be holding it for the host's Permissions prompt
                wait.time(function()
                    if current() then
                        A._show_wait(token)
                    end
                end, A.PERMISSION_HINT_S)
            end
            if wait and wait.condition then
                wait.condition(
                    function() end,
                    function()
                        return A._load ~= token
                    end,
                    A.FETCH_TIMEOUT_S,
                    function()
                        A._end_wait(token)
                        if current() then
                            A._load = nil
                            A.say_status("mine", DecksUI.TIMEOUT_LINE)
                        end
                    end
                )
            end
        end
        return ok == true
    end

    -- =================================================================
    -- S356: the wait card (the Decks screen's, DecksUI._show_wait and its kin)
    -- =================================================================

    ---Show the wait card for a LOAD (token): the analyser panel and the enlarged card go. For everyone.
    function A._show_wait(token)
        A._hide_big()
        A._wait_for = token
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
        A._end_wait(nil)
        return true
    end

    ---Use an imported deck as yours (DecksUI.import_refusal decides), or say why not. The Seeker is the deck's: a
    ---deck of another Seeker switches it (and says so), and the counter follows. `owner`: the colour that loaded it
    ---(online the deck is private to it; nil for a scripted load). Online a refusal's reason, which names the deck's
    ---cards, goes to the owner's chat and the status line only says it was refused.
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
        local new_seeker = res.seeker_key ~= s.seeker
        s.seeker = res.seeker_key
        s.lists = A._lists(res.seeker_key)
        local cards = DeckBuild.copy_cards(res.cards)
        local faces = res.faces or {}
        s.custom = {
            cards = cards,
            faces = faces,
            owner = owner,
            entries = (DeckBuild and DeckBuild.entries) and DeckBuild.entries(cards, faces) or {},
        }
        s.choice = "custom"
        if new_seeker or not A.sides.counter then
            A._set_counter(res.seeker_key)
        end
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

    ---One of the three analysis buttons: not built yet, says so.
    function A.action(n)
        local label = A.ACTIONS[n]
        -- (S391: inert until your deck is loaded)
        if not A.is_open or not label or not A.loaded() then
            return false
        end
        local text = label .. ": not built yet."
        A._set("engineAnalyserStatus", "text", text)
        return text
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

    ---S386: the Workshop's places for DecksUI.zoom_step.
    A.ZOOM_AT = {
        prefix = "engineAnalyser",
        lift = function(side, i)
            return A.lift_rect(side, i)
        end,
        mag = function(side, i)
            return DecksUI.mag_of(A.lift_rect(side, i))
        end,
        big = function(side, i)
            return A.big_xy(side, i)
        end,
        -- (S390) the cards the arrows step through: the wall's painted slots
        count = function(side)
            local s = A.sides[side]
            return math.min(#((s and s.entries) or {}), A.SLOTS)
        end,
        entry = function(side, j)
            local s = A.sides[side]
            return s and s.entries and s.entries[j]
        end,
    }

    ---May `color` zoom a card of `side` now? Not under the wait card, not a private deck's cards for another colour,
    ---not your wall while the build mock hides it (S391).
    function A._zoom_ok(side, color)
        local hidden = side == "mine" and A.private_owner() ~= nil and color ~= A.private_owner()
        -- (S356: none while the wait card is up)
        return A.is_open and not hidden and A._wait_for == nil and not (side == "mine" and A.mode == "build")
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

    ---One zoom event on a wall card (DecksUI.zoom_step). id: "engineAnalyserCard_<Cap>_<i>". To the hovering
    ---colour only online (DecksUI.viewer_of); a private custom deck's cards zoom for its owner only.
    function A._zoom(side, id, color, step)
        local viewer = DecksUI.viewer_of(color)
        if not viewer then
            return false
        end
        local s = A.sides[side]
        local i = tonumber(tostring(id or ""):match("^engineAnalyserCard_%a+_(%d+)$"))
        local e = s and i and s.entries and s.entries[i]
        local shown = DecksUI.zoom_step(A, A.ZOOM_AT, viewer, side, i, e, step, A._zoom_ok(side, color))
        A.big_shown[viewer] = (A.zoom[viewer] ~= nil) or nil
        return shown
    end

    ---The pointer entered or left a wall card (S386: entering lifts it a little; S390: leaving drops the lift only).
    function A.hover(side, id, entered, color)
        return A._zoom(side, id, color, entered and "enter" or "leave")
    end

    ---S386: a click on a wall card: its full-size card beside it (A.big_xy), or back to the lift.
    function A.click_card(side, id, color)
        return A._zoom(side, id, color, "click")
    end

    ---S386: slot i's lift (frame included), kept inside its column and the panel.
    function A.lift_rect(side, i)
        return DecksUI.lift_of(A.card_rect(side, i), A.COL_X[side], A.COL_X[side] + A.COL_W[side], 8, A.PANEL_H - 8)
    end

    ---S381: wall slot i of a column as a rectangle in panel pixels from the upper left: { x, y, w, h }.
    function A.card_rect(side, i)
        local col = (i - 1) % A.COLS
        local row = math.floor((i - 1) / A.COLS)
        return {
            x = A.COL_X[side] + A.WALL_X + col * (A.CARD_W + A.CARD_GAP),
            y = A.COL_Y + A.WALL_Y + row * (A.CARD_H + A.CARD_GAP),
            w = A.CARD_W,
            h = A.CARD_H,
        }
    end

    ---S381: where slot i's enlarged card goes: beside it, on the panel's half its column is on (yours the left, the
    ---counter's the right: over the middle column when that is where the room is), never over the card itself.
    ---@return number x
    ---@return number y
    function A.big_xy(side, i)
        local half = A.PANEL_W / 2
        local area = (side == "mine") and { l = 8, r = half, t = 8, b = A.PANEL_H - 8 }
            or { l = half, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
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

---S391: the build mock's Seeker row (a click only marks the pick) and the two ways to your deck.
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
    _G["onAnalyserAction_" .. n] = function()
        AnalyserUI.action(n)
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
