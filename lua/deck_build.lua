-- DeckBuild: the decks a seat may play besides its Seeker's box deck (S350, the Decks screen).
--
-- A seat picks its Seeker's box deck, a community list or the Male Lab pick (S407; lua/data/deck_lists.lua, generated
-- by scripts/gen_deck_lists.py) or a deck imported from the official deck builder (Custom). (The top-ranked lists stay
-- in the data for the Deck Workshop's counter pick.) The Seeker's
-- box is unpacked as always (Seeker, Legacy, terrain, models); for a list other than the box's, its 30-card Deck is
-- then replaced by ONE Deck spawned with spawnObjectData from CARD_SPAWN_DB (lua/data/card_spawn_db.lua: the card's
-- own CardID and sprite sheet, so the deck scan, Setup.populate_decks_from_table, reads each card back by its
-- CardID). A card the
-- spawn DB lacks but the card data knows (CARD_DB gained a card before scripts/gen_card_spawn_db.py was run again) is
-- spawned from the deck builder's own picture and read back by its Nickname: Config.map_card_id ignores the CardID of
-- a card whose face is on the deck builder's host, and the fallback CardIDs (DeckBuild.FALLBACK_SHEET_BASE up) name no
-- card of CARD_ID_MAP. A card the card DATA lacks never gets here: the engine has no rules for it, and the Decks
-- screen refuses such an import (DecksUI.import_refusal).
--
-- Every card of a built deck carries its own GUID, as a box deck's do: the engine takes a card out of a deck by the
-- GUID of its ContainedObjects row (Bridge.draw_card, the by-name takes, the top-two reorders) and skips a row with
-- none (S350 fix round, U5).
--
-- Every function is a field of this one table (the built script shares one budget of top-level locals).

DeckBuild = {}

-- The deck-building rules (docs/reference/game_rules.md 2.6 and 18), as scripts/bot_match/game.lua
-- Game.check_deck_list and scripts/gen_deck_lists.py apply them.
DeckBuild.DECK_SIZE_MIN, DeckBuild.DECK_SIZE_MAX = 30, 50
DeckBuild.COPY_LIMIT = { basic = 3, elite = 2, unique = 1 }
-- The deck card types, in the order a card wall shows them.
DeckBuild.TYPE_ORDER = { unit = 1, attachment = 2, channel = 3, swift = 4 }
-- The mod's card back (the back of every box deck card): an imported card gets it too, so the deck reads as one.
DeckBuild.CARD_BACK_URL =
    "https://steamusercontent-a.akamaihd.net/ugc/16244519569383138953/5364759D0EAB0DF7999F00B450E613BAD06086BB/"
-- The first sheet number an imported picture gets (its CardID is sheet * 100); above every CardID the engine maps.
DeckBuild.FALLBACK_SHEET_BASE = 9900
-- Every card GUID this session's built decks have handed out (both seats, every game): two built decks never share a
-- card GUID, so the engine's GUID-keyed tables (Bridge._card_owners, Bridge._in_flight_take_guids) keep the seats
-- apart. Session memory: a reload starts it empty, and a GUID a live object holds is skipped anyway.
DeckBuild._used_guids = {}

---A fresh card GUID: six lower-case hex digits, the shape TTS gives every object. Never one in `taken`, one this
---session's built decks already use, or one a live object holds.
---@param taken table { [guid] = true } the GUIDs of the deck being built (filled in here)
---@return string
function DeckBuild.new_guid(taken)
    local function free(g, ask_world)
        if taken[g] or DeckBuild._used_guids[g] then
            return false
        end
        local find = ask_world and rawget(_G, "getObjectFromGUID") or nil
        if find then
            local ok, obj = pcall(find, g)
            if ok and obj ~= nil then
                return false
            end
        end
        return true
    end
    local g = nil
    for _ = 1, 64 do
        g = string.format("%06x", math.random(0, 16777215))
        if free(g, true) then
            break
        end
        g = nil
    end
    if g == nil then
        -- (64 random draws all held: walk a counter, at most 256 steps against the world; past that a world that
        -- answers every GUID, as no real table does, is not asked any more. Always ends: the deck holds 50 at most.)
        local n = 0
        repeat
            n = n + 1
            g = string.format("%06x", (0xd00000 + n) % 16777216)
        until free(g, n <= 256)
    end
    taken[g] = true
    DeckBuild._used_guids[g] = true
    return g
end

---A copy of a { [name] = copies } table.
---@param cards table|nil
---@return table
function DeckBuild.copy_cards(cards)
    local out = {}
    for name, n in pairs(cards or {}) do
        out[name] = n
    end
    return out
end

---The number of cards of a { [name] = copies } table (a copy count that is not a number counts 0).
---@param cards table|nil
---@return integer
function DeckBuild.total(cards)
    local n = 0
    for _, c in pairs(cards or {}) do
        if type(c) == "number" then
            n = n + c
        end
    end
    return n
end

---Where a card's picture is: its CARD_SPAWN_DB sprite sheet, else the imported picture `faces[name]`.
---`cell` is the card's place on the sheet (0-based, left to right then top to bottom: CardID % 100).
---@param name string
---@param faces table|nil { [name] = picture URL } (DeckBuild.parse_import's faces)
---@return table|nil { url, back, cols, rows, cell }
function DeckBuild.face_of(name, faces)
    local row = type(CARD_SPAWN_DB) == "table" and CARD_SPAWN_DB[name] or nil
    if type(row) == "table" then
        return {
            url = row.face_url,
            back = row.back_url,
            cols = row.num_width,
            rows = row.num_height,
            cell = row.card_id % 100,
        }
    end
    local url = type(faces) == "table" and faces[name] or nil
    if type(url) == "string" and url ~= "" then
        return { url = url, back = DeckBuild.CARD_BACK_URL, cols = 1, rows = 1, cell = 0 }
    end
    return nil
end

---A list's cards as the card wall shows them: units, attachments, channel spells, swift spells, then by printed echo
---cost (an X cost reads 0), then by name. A card CARD_DB does not know comes last (card_type nil).
---@param cards table { [name] = copies }
---@param faces table|nil { [name] = picture URL } for cards the spawn DB lacks
---@return table[] { name, count, card_type, echo_cost, face } (face nil when the card has no picture)
function DeckBuild.entries(cards, faces)
    local out = {}
    for name, n in pairs(cards or {}) do
        local cd = type(CARD_DB) == "table" and CARD_DB[name] or nil
        out[#out + 1] = {
            name = name,
            count = n,
            card_type = cd and cd.card_type or nil,
            echo_cost = (Config and Config.printed_echo_cost) and Config.printed_echo_cost(name) or 0,
            face = DeckBuild.face_of(name, faces),
        }
    end
    table.sort(out, function(a, b)
        local ta = DeckBuild.TYPE_ORDER[a.card_type] or 99
        local tb = DeckBuild.TYPE_ORDER[b.card_type] or 99
        if ta ~= tb then
            return ta < tb
        end
        if a.echo_cost ~= b.echo_cost then
            return a.echo_cost < b.echo_cost
        end
        return a.name < b.name
    end)
    return out
end

---One list as the Decks screen paints it (`title`: a ranked list's own name on the listing; nil for the others).
---@return table { kind, name, title, source, cards, total, entries }
function DeckBuild._list_view(kind, name, source, cards, title)
    local own = DeckBuild.copy_cards(cards)
    return {
        kind = kind,
        name = name,
        title = title,
        source = source,
        cards = own,
        total = DeckBuild.total(own),
        entries = DeckBuild.entries(own),
    }
end

---What the Decks screen needs to paint a Seeker's half: its box list, its community lists (the first the default),
---its top-ranked lists (S394; S407: the Deck Workshop's counter pick reads them) and its Male Lab pick (S407: one
---list), each with its cards in wall order. Every table is a fresh copy.
---@param seeker_key string a SEEKER_LIST key ("thundersteps")
---@return table|nil { key, seeker, legacy, official = view, community = { view... }, ranked = { view... },
---  malelab = { view }, malelab_advice, malelab_advice_keys }; nil: no lists for that key. A view is
---  { kind = "official"|"community"|"ranked"|"malelab", name, title (a ranked or Male Lab list's title), from (a
---  Male Lab list's file: "mstats" | "ranked"), credit (S407: a community or Male Lab list's credit as a player reads
---  it), source (nil for the box), cards = { [name] = copies }, total,
---  entries = DeckBuild.entries(cards) }. The box view is named "Official".
function DeckBuild.lists_for(seeker_key)
    local box = type(DECK_LISTS) == "table" and seeker_key ~= nil and DECK_LISTS[seeker_key] or nil
    if type(box) ~= "table" then
        return nil
    end
    local out = {
        key = seeker_key,
        seeker = box.seeker,
        legacy = box.legacy,
        official = DeckBuild._list_view("official", "Official", nil, box.official and box.official.cards),
        community = {},
        ranked = {},
        malelab = {},
        -- (S407) the public creators of the Male Lab advice for this Seeker (generated from COMMUNITY_PLAN.json)
        malelab_advice = box.malelab_advice,
        -- (S407 round 5) the same creators as badge keys ({ "mstats", "sotm" }), for the Decks screen's badge row
        malelab_advice_keys = box.malelab_advice_keys,
    }
    for i, l in ipairs(box.community or {}) do
        out.community[i] = DeckBuild._list_view("community", l.name, l.source, l.cards)
        out.community[i].credit = l.credit
    end
    for i, l in ipairs(box.ranked or {}) do
        out.ranked[i] = DeckBuild._list_view("ranked", l.name, l.source, l.cards, l.title)
    end
    for i, l in ipairs(box.malelab or {}) do
        out.malelab[i] = DeckBuild._list_view("malelab", l.name, l.source, l.cards, l.title)
        out.malelab[i].from = l.from
        out.malelab[i].credit = l.credit
    end
    return out
end

---The Seeker key of a Seeker card's name, or of a Legacy card's name (the deck builder may list a box's Legacy card
---where the Seeker goes: "Liena, Who Dreams" for the liena box, whose Seeker card is Kar-Mamok).
---@param name string|nil
---@return string|nil key
function DeckBuild.seeker_key_of(name)
    if type(name) ~= "string" or type(DECK_LISTS) ~= "table" then
        return nil
    end
    for key, box in pairs(DECK_LISTS) do
        if box.seeker == name then
            return key
        end
    end
    for key, box in pairs(DECK_LISTS) do
        if box.legacy == name then
            return key
        end
    end
    return nil
end

---Is `cards` a legal deck by the card data? 30 to 50 cards, every name a deck card CARD_DB knows (unit, attachment,
---channel, swift), copies by rank (basic 3, elite 2, unique 1). The faction rule is not checked (as
---Game.check_deck_list: the card data records one faction per card and none of a Seeker's second sigil).
---@param cards table|nil { [name] = copies }
---@return boolean ok
---@return string|nil why every problem, joined by "; "
function DeckBuild.check(cards)
    if type(cards) ~= "table" then
        return false, "a deck needs its cards: { [card name] = copies }"
    end
    local names = {}
    for name in pairs(cards) do
        names[#names + 1] = name
    end
    table.sort(names, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local bad, total = {}, 0
    for _, name in ipairs(names) do
        local n = cards[name]
        local cd = type(name) == "string" and type(CARD_DB) == "table" and CARD_DB[name] or nil
        if type(n) ~= "number" or n < 1 or n % 1 ~= 0 then
            bad[#bad + 1] = tostring(name) .. ": copies must be a whole number of 1 or more, not " .. tostring(n)
        else
            total = total + n
            if not cd then
                bad[#bad + 1] = "unknown card " .. string.format("%q", tostring(name)) .. " (not in the card data)"
            elseif not DeckBuild.TYPE_ORDER[cd.card_type] then
                bad[#bad + 1] = name .. " is a " .. tostring(cd.card_type) .. " card, not a deck card"
            else
                local cap = DeckBuild.COPY_LIMIT[cd.rank]
                if not cap then
                    bad[#bad + 1] = name .. " has no rank the copy limits know (" .. tostring(cd.rank) .. ")"
                elseif n > cap then
                    bad[#bad + 1] = name .. ": " .. n .. " copies, a " .. cd.rank .. " card allows " .. cap
                end
            end
        end
    end
    if total < DeckBuild.DECK_SIZE_MIN or total > DeckBuild.DECK_SIZE_MAX then
        bad[#bad + 1] = "the list holds "
            .. total
            .. " cards; a deck holds "
            .. DeckBuild.DECK_SIZE_MIN
            .. " to "
            .. DeckBuild.DECK_SIZE_MAX
    end
    if #bad > 0 then
        return false, table.concat(bad, "; ")
    end
    return true, nil
end

---An { x, y, z } from a TTS vector or a { 1, 2, 3 } array; nil fields read `dflt`.
function DeckBuild._xyz(v, dflt)
    if type(v) ~= "table" and type(v) ~= "userdata" then
        return dflt, dflt, dflt
    end
    local x = v.x or v[1] or dflt
    local y = v.y or v[2] or dflt
    local z = v.z or v[3] or dflt
    return x, y, z
end

function DeckBuild._sheet(face_url, back_url, cols, rows)
    return {
        FaceURL = face_url,
        BackURL = back_url,
        NumWidth = cols,
        NumHeight = rows,
        BackIsHidden = true,
        UniqueBack = false,
        Type = 0,
    }
end

---The spawnObjectData `data` of ONE Deck holding `cards`, in wall order (shuffle it after the spawn). Each card is a
---"Card" with Nickname = its name, its CARD_SPAWN_DB CardID, its own CustomDeck entry and its own GUID (the shape of a
---box deck's cards in the mod file); a card the spawn DB lacks uses `opts.faces[name]` on a 1x1 sheet of its own
---picture.
---@param cards table { [name] = copies }
---@param opts table|nil { faces = { [name] = url }, position = vec, rotation = vec, scale = vec, nickname = string }
---@return table|nil data
---@return string|nil why (nil data): the cards with no picture, or an empty list
function DeckBuild.deck_object_data(cards, opts)
    opts = opts or {}
    local ordered = DeckBuild.entries(cards, opts.faces)
    if #ordered == 0 then
        return nil, "the deck has no cards"
    end
    local custom_deck, deck_ids, contained, missing = {}, {}, {}, {}
    local fallback_keys, fallback_n = {}, 0
    local guids = {}
    for _, e in ipairs(ordered) do
        local row = type(CARD_SPAWN_DB) == "table" and CARD_SPAWN_DB[e.name] or nil
        local key, card_id, face, back, cols, rows = nil, nil, nil, nil, nil, nil
        if type(row) == "table" then
            key = tostring(row.sheet_key or row.sheet_id)
            card_id = row.card_id
            face, back, cols, rows = row.face_url, row.back_url, row.num_width, row.num_height
        elseif e.face then
            face, back, cols, rows = e.face.url, DeckBuild.CARD_BACK_URL, 1, 1
            if not fallback_keys[face] then
                fallback_keys[face] = tostring(DeckBuild.FALLBACK_SHEET_BASE + fallback_n)
                fallback_n = fallback_n + 1
            end
            key = fallback_keys[face]
            card_id = tonumber(key) * 100
        else
            missing[#missing + 1] = e.name
        end
        if key then
            local have = custom_deck[key]
            if have and have.FaceURL ~= face then
                return nil, "two pictures share sheet " .. key .. " (" .. e.name .. ")"
            end
            custom_deck[key] = DeckBuild._sheet(face, back, cols, rows)
            local n = type(e.count) == "number" and math.floor(e.count) or 0
            for _ = 1, n do
                deck_ids[#deck_ids + 1] = card_id
                contained[#contained + 1] = {
                    Name = "Card",
                    GUID = DeckBuild.new_guid(guids),
                    Nickname = e.name,
                    CardID = card_id,
                    CustomDeck = { [key] = DeckBuild._sheet(face, back, cols, rows) },
                    Transform = {
                        posX = 0,
                        posY = 0,
                        posZ = 0,
                        rotX = 0,
                        rotY = 180,
                        rotZ = 180,
                        scaleX = 1,
                        scaleY = 1,
                        scaleZ = 1,
                    },
                    HideWhenFaceDown = true,
                    Hands = true,
                    SidewaysCard = false,
                }
            end
        end
    end
    if #missing > 0 then
        return nil, "no card picture for: " .. table.concat(missing, ", ")
    end
    if #contained == 0 then
        return nil, "the deck has no cards"
    end
    local px, py, pz = DeckBuild._xyz(opts.position, 0)
    local rx, ry, rz = DeckBuild._xyz(opts.rotation, 0)
    local sx, sy, sz = DeckBuild._xyz(opts.scale, 1)
    return {
        Name = "Deck",
        Nickname = opts.nickname or "",
        Transform = {
            posX = px,
            posY = py,
            posZ = pz,
            rotX = rx,
            rotY = ry,
            rotZ = rz,
            scaleX = sx,
            scaleY = sy,
            scaleZ = sz,
        },
        HideWhenFaceDown = true,
        Hands = false,
        SidewaysCard = false,
        DeckIDs = deck_ids,
        CustomDeck = custom_deck,
        ContainedObjects = contained,
    },
        nil
end

---Replace a seat's unpacked box Deck by one built from `cards`, at the same place, rotation and scale. For the setup
---stage: call it where Setup.unpack_deck_box has put the box's Deck (after its Seeker and Legacy were taken out).
---S350 fix round (U20): the new deck is SPAWNED FIRST and the box deck is destroyed only once spawnObjectData has
---handed back the new object; a spawn that throws or gives nothing leaves the box deck where it is. So on_done(nil,
---why) always means "the box deck is still there to play". A game reset before the spawn lands destroys the new deck
---and calls nothing.
---@param player_key string "player1" | "player2" (named in messages; the caller records the deck source)
---@param cards table { [name] = copies }
---@param on_done function|nil on_done(deck_obj) once the new Deck exists (shuffled unless opts.shuffle == false);
---  on_done(nil, why) when nothing was spawned (the box deck is untouched); called at most once
---@param opts table { deck = the box Deck object | deck_guid = its GUID, faces = { [name] = url }, shuffle = bool }
---@return boolean ok
---@return string|nil why
function DeckBuild.replace_box_deck(player_key, cards, on_done, opts)
    opts = opts or {}
    local told = false
    local function tell(obj, why)
        if told then
            return
        end
        told = true
        if on_done then
            on_done(obj, why)
        end
    end
    local function fail(why)
        why = tostring(player_key) .. ": " .. why
        tell(nil, why)
        return false, why
    end
    local old = opts.deck
    if old == nil and type(opts.deck_guid) == "string" then
        old = getObjectFromGUID(opts.deck_guid)
    end
    if old == nil then
        return fail("no box deck to replace")
    end
    local ok_t, pos, rot, scale = pcall(function()
        return old.getPosition(), old.getRotation(), old.getScale()
    end)
    if not ok_t or pos == nil then
        return fail("the box deck is gone")
    end
    local data, why = DeckBuild.deck_object_data(cards, {
        faces = opts.faces,
        position = pos,
        rotation = rot,
        scale = scale,
    })
    if not data then
        return fail(why)
    end
    local px, py, pz = DeckBuild._xyz(pos, 0)
    local rx, ry, rz = DeckBuild._xyz(rot, 0)
    local same_game = (State and State.epoch_gate) and State.epoch_gate() or function()
        return true
    end
    -- spawnObjectData returns the new object at once and calls back when it has loaded; a callback may also come
    -- inside the call (as in the specs' fakes), or with no object (then the returned handle is the deck)
    local handle = nil
    local in_call = true
    local seen = false
    local early = nil -- an object a callback inside the call handed over
    local held_nil = false -- a callback inside the call with no object: settled once the call has returned
    local function landed(obj)
        if seen then
            return
        end
        if obj == nil and in_call then
            held_nil = true
            return
        end
        seen = true
        obj = obj or handle
        if not same_game() then
            if obj then
                pcall(function()
                    obj.destruct()
                end)
            end
            return
        end
        if not obj then
            tell(nil, tostring(player_key) .. ": the built deck did not appear")
            return
        end
        if opts.shuffle ~= false then
            pcall(function()
                obj.shuffle()
            end)
        end
        tell(obj)
    end
    local ok_spawn, made = pcall(spawnObjectData, {
        data = data,
        position = { x = px, y = py, z = pz },
        rotation = { x = rx, y = ry, z = rz },
        callback_function = function(obj)
            if in_call and obj ~= nil then
                early = obj
            end
            landed(obj)
        end,
    })
    in_call = false
    handle = (ok_spawn and made) or early
    if handle == nil then
        seen = true -- a late callback changes nothing: the box deck is kept and played
        return fail(ok_spawn and "the built deck could not be spawned" or ("the spawn failed: " .. tostring(made)))
    end
    if same_game() then
        pcall(function()
            old.destruct()
        end)
    end
    if held_nil then
        landed(nil)
    end
    return true, nil
end

---The card copies of one deck builder entry: a copies field when it has one, else 1 (the builder lists each copy).
function DeckBuild._copies_of(entry)
    for _, f in ipairs({ "quantity", "count", "copies", "amount", "qty" }) do
        local n = tonumber(entry[f])
        if n and n >= 1 then
            return math.floor(n)
        end
    end
    return 1
end

---The first word of a deck builder entry's cardType ({ "unit" } or "unit"), lower case.
function DeckBuild._word_of(entry)
    local t = entry.cardType
    if type(t) == "table" then
        t = t[1]
    end
    return type(t) == "string" and t:lower() or nil
end

---Read the official deck builder's JSON (the reply of its "JSON URL", the shape the mod's New Importer reads,
---mod_extracts/new_importer_script.lua): data.decks[1] the main deck, [2] the Seeker, [3] the Legacy, [4] the terrain,
---[5] the sideboard (left out). One entry per card copy, or a copies field; name, imageUrl, cardType.
---@param json_text string
---@return table|nil { seeker_name, seeker_key (nil: no box for that Seeker), legacy_name, cards = { [name] = copies },
---  unknown = { names CARD_DB does not know, sorted }, faces = { [name] = imageUrl } (main deck cards) }
---@return string|nil why (nil result)
function DeckBuild.parse_import(json_text)
    local ok, doc = pcall(function()
        return JSON.decode(json_text)
    end)
    if not ok or type(doc) ~= "table" then
        return nil, "the deck builder's reply is not JSON"
    end
    local data = type(doc.data) == "table" and doc.data or doc
    local decks = data.decks
    if type(decks) ~= "table" or type(decks[1]) ~= "table" then
        return nil, "the reply holds no deck (is the link the deck builder's JSON URL?)"
    end
    local res = { cards = {}, unknown = {}, faces = {} }
    local unknown_seen = {}
    for i = 1, 4 do
        local list = decks[i]
        if type(list) == "table" then
            for _, entry in ipairs(list) do
                local name = type(entry) == "table" and entry.name or nil
                if type(name) == "string" then
                    -- the card data's names are ASCII: a typographic apostrophe reads as "'"
                    name = name:match("^%s*(.-)%s*$"):gsub("\226\128\153", "'"):gsub("\226\128\152", "'")
                end
                if type(name) == "string" and name ~= "" then
                    local cd = type(CARD_DB) == "table" and CARD_DB[name] or nil
                    local kind = cd and cd.card_type or nil
                    local word = DeckBuild._word_of(entry)
                    if kind == "seeker" or (i == 2 and kind == nil and word ~= "legacy") then
                        res.seeker_name = res.seeker_name or name
                    elseif kind == "legacy" or word == "legacy" then
                        res.legacy_name = res.legacy_name or name
                        if i == 2 then
                            -- a Legacy card in the Seeker slot (the liena box: "Liena, Who Dreams")
                            res.seeker_name = res.seeker_name or name
                        end
                    elseif kind == "terrain" or word == "terrain" then -- luacheck: ignore 542
                        -- the box's terrain is used
                    elseif i == 1 then
                        res.cards[name] = (res.cards[name] or 0) + DeckBuild._copies_of(entry)
                        if type(entry.imageUrl) == "string" and entry.imageUrl ~= "" then
                            res.faces[name] = entry.imageUrl
                        end
                        if not cd and not unknown_seen[name] then
                            unknown_seen[name] = true
                            res.unknown[#res.unknown + 1] = name
                        end
                    end
                end
            end
        end
    end
    if next(res.cards) == nil then
        return nil, "the deck is empty"
    end
    table.sort(res.unknown)
    res.seeker_key = DeckBuild.seeker_key_of(res.seeker_name) or DeckBuild.seeker_key_of(res.legacy_name)
    return res, nil
end

-- S410 (owner, 2026-12-30): Tabletop Simulator 2.0 holds a mod's first request to each address until the host clicks
-- "Allow for This Mod" in the game's own Permissions panel, and the request's callback does not run meanwhile. The
-- mod cannot read that permission; it can only see that a request has not answered. So the Decks screen and the Deck
-- Workshop send one small GET to the deck builder (DeckBuild.PROBE_URL: the deck API with no deck code, so nothing of
-- the player's) as soon as a link import is opened, and read "no answer yet" as "the permission is pending". Any
-- answer (an error or a 404 included) proves the address is allowed. Session memory, never saved: one probe per
-- address per load, and an address that has answered once is never asked about again.
DeckBuild.PROBE_HOST = "malediction.gg"
DeckBuild.PROBE_URL = "https://malediction.gg/wp-json/malediction/v1/deck"
---Addresses that have answered a request this load ([host] = true).
DeckBuild._answered = {}
---The probe is out and has not answered ([host] = true): sent once, never again this load.
DeckBuild._probe_out = {}
---Who wants to hear that an address answered ([name] = fn(host)); a screen registers itself once, by name.
DeckBuild.answer_listeners = {}

---The address (host name, lower case) of an http(s) link, or nil.
---@param url any
---@return string|nil
function DeckBuild.host_of(url)
    if type(url) ~= "string" then
        return nil
    end
    local h = url:match("^%s*[Hh][Tt][Tt][Pp][Ss]?://([^/%s:%?#@]+)")
    return h and h:lower() or nil
end

---Has `host` answered a request this load (its permission is not pending)?
---@return boolean
function DeckBuild.host_answered(host)
    return host ~= nil and DeckBuild._answered[host] == true
end

---Is the probe to `host` out without an answer (the permission is known to be pending)?
---@return boolean
function DeckBuild.host_pending(host)
    return host ~= nil and DeckBuild._probe_out[host] == true and not DeckBuild.host_answered(host)
end

---A request to `host` has answered (any answer): remembered, and every listener hears it once. Never throws.
function DeckBuild.mark_answered(host)
    if host == nil or DeckBuild._answered[host] then
        return
    end
    DeckBuild._answered[host] = true
    DeckBuild._probe_out[host] = nil
    local names = {}
    for name in pairs(DeckBuild.answer_listeners) do
        names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
        local fn = DeckBuild.answer_listeners[name]
        if type(fn) == "function" then
            pcall(fn, host)
        end
    end
end

---Send the probe to the deck builder unless it has answered or is already out. Without a web API (no
---WebRequest.get) nothing can be held: the address counts as answered.
---@return string "answered" | "pending"
function DeckBuild.probe()
    local host = DeckBuild.PROBE_HOST
    if DeckBuild.host_answered(host) then
        return "answered"
    end
    if DeckBuild._probe_out[host] then
        return "pending"
    end
    local wr = rawget(_G, "WebRequest")
    local get = wr ~= nil and wr.get or nil
    if get == nil then
        DeckBuild.mark_answered(host)
        return "answered"
    end
    DeckBuild._probe_out[host] = true
    local ok = pcall(get, DeckBuild.PROBE_URL, function()
        DeckBuild.mark_answered(host)
    end)
    if not ok then
        -- (the request could not even be made: nothing is held, nothing to wait for)
        DeckBuild.mark_answered(host)
    end
    return DeckBuild.host_answered(host) and "answered" or "pending"
end

---For specs and a reload: forget which addresses answered and that a probe went out.
function DeckBuild.forget_hosts()
    DeckBuild._answered = {}
    DeckBuild._probe_out = {}
end

---Fetch a deck from the official deck builder's "JSON URL" and read it (DeckBuild.parse_import). Asynchronous.
---@param url string the link the player pasted (spaces around it are dropped)
---@param cb function cb(result) or cb(nil, why); called once
---@return boolean asked false when `url` is no http(s) link (cb has been called with the reason)
---@return string|nil why
function DeckBuild.fetch_import(url, cb)
    local link = type(url) == "string" and url:match("^%s*(.-)%s*$") or ""
    if not link:match("^https?://%S+$") then
        local why = "not a link: paste the deck builder's JSON URL"
        if cb then
            cb(nil, why)
        end
        return false, why
    end
    local host = DeckBuild.host_of(link)
    WebRequest.get(link, function(req)
        local res, why = nil, nil
        local read_ok = pcall(function()
            local code = tonumber(req.response_code) or 0
            if req.is_error or code >= 400 or code == 0 then
                why = "the deck builder did not answer ("
                    .. (code > 0 and tostring(code) or tostring(req.error or "no connection"))
                    .. ")"
                return
            end
            res, why = DeckBuild.parse_import(req.text)
        end)
        if not read_ok then
            res, why = nil, "the deck builder's reply could not be read"
        end
        local okcb, err = true, nil
        if cb then
            okcb, err = pcall(cb, res, why)
        end
        -- (S410) any answer, after its own LOAD has taken it: this address is allowed
        DeckBuild.mark_answered(host)
        if not okcb then
            error(err, 0)
        end
    end)
    return true, nil
end
