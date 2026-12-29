-- S394 (owner, 2026-12-28): a fourth deck option on the Decks screen, "Top ranked": the Seeker's top-ranked public
-- list of the malediction.gg Play Network deck listing (scripts/agent_bridge/ranked_decks.json, read 2026-12-28; win
-- rate weighted by the number of games). The generator (scripts/gen_deck_lists.py) emits it per Seeker as `ranked`
-- beside `community`; DeckBuild.lists_for gives it as views of kind "ranked"; the Decks screen offers it as a round
-- icon between Malediction Stats and Custom (human halves; a bot half's third icon) and as a fourth play style for the
-- Hard opponent (the ranked deck with the Base advice). Where a Seeker's ranked list is the very list of its first
-- Malediction Stats one, the two are one option: the Top ranked icon is greyed for it.
-- AMENDED S407 (owner, 2026-12-29): the Male Lab pick took Top ranked's place on the Decks screen (deck icon and Hard
-- style; spec/s407_male_lab_spec.lua). The ranked lists stay in the data for the Deck Workshop's counter pick, whose
-- column still shows the Top ranked icon (greyed where it is the Malediction Stats list); a kind "ranked" from an
-- older caller or the Workshop still builds. The Decks-screen tests of the icon and the style left with them.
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

local D = DecksUI
local KEYS = {
    "sigrith",
    "auric",
    "thundersteps",
    "ingor",
    "vorendal",
    "morrida",
    "griza",
    "jonru",
    "nartak",
    "polinore",
    "londriel",
    "liena",
}

local sent, unpacked

local function record()
    rawset(UI, "setAttribute", function() end)
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function tag_of(xml, kind, id)
    return xml:match("<" .. kind .. ' id="' .. id .. '"[^>]*>')
end

local function box(tag)
    local x, y = attr(tag, "offsetXY"):match("^(%-?%d+) %-(%d+)$")
    return { x = tonumber(x), y = tonumber(y), w = tonumber(attr(tag, "width")), h = tonumber(attr(tag, "height")) }
end

local function same(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

local function total(cards)
    local n = 0
    for _, c in pairs(cards) do
        n = n + c
    end
    return n
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    _G.printToAll = function() end
    unpacked = {}
    Setup.unpack_deck_box = function(guid, color, on_complete, _, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, opts = opts, done = on_complete }
    end
    Setup.lay_out_imported_standees = function(_, on_done)
        if on_done then
            on_done({})
        end
        return {}
    end
    sent = {}
    rawset(_G, "AgentLink", {
        on_hard_style_ready = function(style, seeker, deck)
            sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
    })
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    D.reset()
    record()
end)

after_each(function()
    D.reset()
    rawset(_G, "AgentLink", nil)
    _tts_mock.restore()
end)

describe("S394 R: the ranked lists (lua/data/deck_lists.lua)", function()
    it("R1. every Seeker has one ranked list: a name, a title, a malediction.gg source and a legal deck", function()
        for _, key in ipairs(KEYS) do
            local r = DECK_LISTS[key].ranked
            assert.is_table(r, key)
            assert.are.equal(1, #r, key)
            local l = r[1]
            assert.is_true(type(l.name) == "string" and l.name ~= "", key)
            assert.is_true(type(l.title) == "string" and l.title ~= "", key)
            assert.truthy(l.source:find("malediction.gg ranked decks", 1, true), key)
            assert.truthy(l.source:find(l.title, 1, true), key .. ": the source names the list")
            local n = total(l.cards)
            assert.is_true(n >= 30 and n <= 39, key .. " " .. n)
            local ok, why = DeckBuild.check(l.cards)
            assert.is_true(ok, key .. ": " .. tostring(why))
            for name in pairs(l.cards) do
                assert.is_table(CARD_SPAWN_DB[name], key .. ": " .. name)
            end
        end
        assert.are.equal("muie", DECK_LISTS.sigrith.ranked[1].name)
    end)

    it("R2. DeckBuild.lists_for gives them as fresh views of kind ranked", function()
        local lists = DeckBuild.lists_for("sigrith")
        local v = lists.ranked[1]
        assert.are.equal("ranked", v.kind)
        assert.are.equal("muie", v.name)
        assert.are.equal(DECK_LISTS.sigrith.ranked[1].title, v.title)
        assert.are.equal(DECK_LISTS.sigrith.ranked[1].source, v.source)
        assert.are.equal(total(DECK_LISTS.sigrith.ranked[1].cards), v.total)
        assert.is_true(#v.entries > 0)
        local name = next(v.cards)
        v.cards[name] = 99
        assert.are_not.equal(99, DECK_LISTS.sigrith.ranked[1].cards[name])
    end)

    it("R3. the generator refuses a bad ranked list loudly (no source, no name, a bad card, an unknown key)", function()
        local driver = table.concat({
            "import json, sys, copy",
            "sys.path.insert(0, 'scripts')",
            "import gen_deck_lists as g",
            "from gen_seeker_decks import read_seeker_list",
            "db = g.load_card_db()",
            "keys = [r['key'] for r in read_seeker_list(g.SETUP_LUA)]",
            "tags = json.load(open(g.TAGS_JSON, encoding='utf-8'))",
            "comm = json.load(open(g.COMMUNITY_JSON, encoding='utf-8'))",
            "base = json.load(open(g.RANKED_JSON, encoding='utf-8'))",
            "def run(tag, change):",
            "    r = copy.deepcopy(base); change(r)",
            "    try:",
            "        out = g.build(keys, tags, comm, db, r); print(tag, 'PASSED', len(out))",
            "    except g.DeckListError as e:",
            "        print(tag, 'REFUSED', e)",
            "def first(r, k): return next(iter(r[k].values()))",
            "run('good', lambda r: None)",
            "run('nosource', lambda r: first(r, 'sigrith').pop('source'))",
            "run('noname', lambda r: first(r, 'sigrith').pop('name'))",
            "run('badcard', lambda r: first(r, 'auric')['cards'].update({'No Such Card': 1}))",
            "run('unknownkey', lambda r: r.update({'nobody': {}}))",
        }, "\n")
        local dir = os.getenv("TEMP") or os.getenv("TMP") or "."
        local path = dir .. package.config:sub(1, 1) .. string.format("s394_gen_%d.py", math.random(1, 1e9))
        local f = assert(io.open(path, "wb"))
        f:write(driver)
        f:close()
        local ph = assert(io.popen('python "' .. path .. '" 2>&1'))
        local out = ph:read("a")
        ph:close()
        os.remove(path)
        assert.truthy(out:find("good PASSED 12", 1, true), out)
        assert.truthy(out:find("nosource REFUSED[^\n]*ranked sigrith/muie[^\n]*source"), out)
        assert.truthy(out:find("noname REFUSED[^\n]*ranked sigrith/muie[^\n]*name"), out)
        assert.truthy(out:find("badcard REFUSED[^\n]*No Such Card"), out)
        assert.truthy(out:find("unknownkey REFUSED[^\n]*ranked_decks.json[^\n]*nobody"), out)
    end)

    it("R4. today only Griza's ranked list is the very list of its first Malediction Stats one", function()
        local dups = {}
        for _, key in ipairs(KEYS) do
            local c = DECK_LISTS[key].community[1]
            if c and same(c.cards, DECK_LISTS[key].ranked[1].cards) then
                dups[#dups + 1] = key
            end
        end
        assert.are.same({ "griza" }, dups)
    end)
end)

describe("S394 I: the Top ranked icon (AMENDED S407: the Deck Workshop's counter column only)", function()
    it("I1. no Decks-screen half offers it; the Workshop's icon keeps its label and picture", function()
        for _, role in ipairs({ "human", "bot", "agent" }) do
            for _, key in ipairs(D.ROLE_ICONS[role]) do
                assert.are_not.equal("ranked", key)
                assert.are_not.equal("style_ranked", key)
            end
        end
        assert.are.equal("Top ranked", D.ICONS.ranked.line1)
        assert.are.equal("malediction.gg list", D.ICONS.ranked.line2)
        assert.are.equal("engineMenu_ranked", D.RANKED_ICON_URL)
        assert.are.equal(D.RANKED_ICON_URL, D.ICONS.ranked.image)
    end)

    it("I2. four rings per half, centred on the half, labels apart, between the name row and the wall", function()
        local xml = D.get_xml()
        for _, cap in ipairs({ "Red", "Blue" }) do
            local prev_right, sum = 0, 0
            for n = 1, 4 do
                local ring = box(tag_of(xml, "Panel", "engineDecksIconRing_" .. cap .. "_" .. n))
                local label = box(tag_of(xml, "Text", "engineDecksIconLabel_" .. cap .. "_" .. n))
                assert.is_true(label.x >= prev_right, cap .. n .. " overlaps")
                assert.is_true(label.x >= 0 and label.x + label.w <= D.HALF_W, cap .. n .. " leaves the half")
                prev_right = label.x + label.w
                assert.are.equal(label.x + label.w / 2, ring.x + ring.w / 2, cap .. n)
                assert.is_true(ring.y >= 74 + 14)
                assert.is_true(label.y + label.h <= D.WALL_Y)
                sum = sum + ring.x + ring.w / 2
                assert.are.equal("function", type(_G["onDecksIcon_" .. cap .. "_" .. n]))
            end
            assert.are.equal(D.HALF_W / 2, sum / 4, cap .. ": the row is not centred")
        end
    end)

    it("I5. a long source keeps its numbers on the hint line: the read date goes first", function()
        local src = DECK_LISTS.thundersteps.ranked[1].source
        assert.is_true(#src > 90)
        local hint = D.source_line(src)
        assert.is_true(#hint <= 90, hint)
        assert.truthy(hint:find("over 7 games", 1, true), hint)
        -- a cut never splits a two-byte character
        local s = string.rep("a", 86) .. "\195\137" .. string.rep("b", 10)
        assert.are.equal(string.rep("a", 86) .. "...", D.source_line(s))
    end)

    it("I6. Griza: the ranked list is the Malediction Stats one, so the Workshop's icon is greyed", function()
        D.open({ red = "griza", blue = "thundersteps" })
        assert.is_false(D.icon_available(D.sides.red, "ranked"))
        assert.are.equal("same as Stats list", D.off_line2(D.sides.red, "ranked"))
        -- Thundersteps' differs: offered
        assert.is_true(D.icon_available(D.sides.blue, "ranked"))
        assert.is_nil(D.off_line2(D.sides.blue, "ranked"))
    end)
end)

describe("S394 S: Setup plays the ranked list", function()
    it("S1. a confirm of kind ranked (an older caller, the Workshop) records it and builds the list", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        local rl = DeckBuild.lists_for("sigrith").ranked[1]
        local bx = DeckBuild.lists_for("thundersteps").official
        assert.is_true(Setup.confirm_decks({
            red = { seeker = "sigrith", kind = "ranked", name = rl.name, cards = rl.cards },
            blue = { seeker = "thundersteps", kind = "official", name = "Official", cards = bx.cards },
        }))
        assert.are.same(
            { kind = "ranked", name = rl.name, seeker = "sigrith", cards = rl.cards },
            State.players.player1.deck_source
        )
        assert.are.same(rl.cards, unpacked[1].opts.cards)
    end)
end)
