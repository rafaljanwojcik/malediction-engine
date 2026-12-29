-- S397 (Deck Workshop, stage B): the deterministic deck analysis (lua/workshop_analysis.lua). Shaped on the real
-- data: the shipped lists of lua/data/deck_lists.lua, the frozen facts of lua/data/workshop_data.lua and the real
-- CARD_DB. The deck tags are held equal to scripts/gen_workshop_data.py's frozen_deck_tags (run in Python here) for
-- every shipped list; the types and echo curve to AnalyserUI.stats; a class count to the printed card text.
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
require("lua.deck_build")
require("lua.decks_ui")
require("lua.analyser_ui")
require("lua.data.workshop_data")
require("lua.workshop_analysis")

local W = WorkshopAnalysis

local function sorted_keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

-- Every shipped list: { key, kind, name, cards }.
local function all_lists()
    local out = {}
    for _, key in ipairs(sorted_keys(DECK_LISTS)) do
        local box = DECK_LISTS[key]
        out[#out + 1] = { key = key, kind = "official", name = key, cards = box.official.cards }
        for _, kind in ipairs({ "community", "ranked" }) do
            for _, l in ipairs(box[kind] or {}) do
                out[#out + 1] = { key = key, kind = kind, name = l.name, cards = l.cards }
            end
        end
    end
    return out
end

local function ascii(s)
    return not tostring(s):find("[\128-\255]")
end

local function check_lines(a)
    assert.is_true(#a.lines >= 1 and #a.lines <= 8, #a.lines)
    for _, l in ipairs(a.lines) do
        assert.is_true(#l <= 60, l)
        assert.is_true(ascii(l), l)
    end
    for _, part in ipairs({ "well", "open" }) do
        assert.is_true(#a.notes[part] >= 1 and #a.notes[part] <= 2, part)
        for _, l in ipairs(a.notes[part]) do
            assert.is_true(#l <= 90, l)
            assert.is_true(ascii(l), l)
        end
    end
end

-- Python's frozen_deck_tags for every shipped list, with the box's Seeker and Legacy as `extra`:
-- { ["key|kind|name"] = "tag,tag,..." (sorted) }.
local python_tags = nil
local function frozen_tags()
    if python_tags then
        return python_tags
    end
    local driver = table.concat({
        "import json, sys",
        "sys.path.insert(0, 'scripts')",
        "import gen_workshop_data as G",
        "data = G.build_data()",
        "db = G.load_card_db()",
        "boxes = json.loads(G.TAGS_JSON.read_text(encoding='utf-8'))['decks']",
        "keys = list(data['sigils'])",
        "for key, kind, name, cards, _src in G.shipped(keys, db):",
        "    extra = [n for n in boxes[key] if db[n]['card_type'] in ('seeker', 'legacy')]",
        "    tags = sorted(G.frozen_deck_tags(cards, data, extra))",
        "    print('TAGS %s|%s|%s=%s' % (key, kind, name, ','.join(tags)))",
    }, "\n")
    local dir = os.getenv("TEMP") or os.getenv("TMP") or "."
    local path = dir .. package.config:sub(1, 1) .. string.format("s397_tags_%d.py", math.random(1, 1e9))
    local f = assert(io.open(path, "wb"))
    f:write(driver)
    f:close()
    local ph = assert(io.popen('python "' .. path .. '" 2>&1'))
    local out = ph:read("a")
    ph:close()
    os.remove(path)
    python_tags = {}
    for k, v in out:gmatch("TAGS ([^=\n]+)=([^\n]*)") do
        python_tags[k] = v:gsub("%s+$", "")
    end
    assert.is_not_nil(next(python_tags), out)
    return python_tags
end

local function true_tags(tags)
    local out = {}
    for k, v in pairs(tags) do
        if v == true then
            out[#out + 1] = k
        end
    end
    table.sort(out)
    return table.concat(out, ",")
end

describe("S397 WorkshopAnalysis.analyse", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        _tts_mock.restore()
    end)

    it("reads the Thundersteps box deck: totals, types, curve, ranks, units, a class counted by hand", function()
        local cards = DECK_LISTS.thundersteps.official.cards
        local a = W.analyse("thundersteps", cards)
        assert.are.equal(30, a.total)
        local st = AnalyserUI.stats(DeckBuild.entries(cards))
        assert.are.same(st.types, a.types)
        assert.are.same(st.curve, a.curve)
        assert.are.equal(7, #a.curve)
        assert.are.equal(st.types.unit, a.units)
        -- Cabra Mauler (Knockback, 3 copies) and Thunderous Devastation ("You may push the defender", 1 copy)
        assert.are.equal(4, a.classes.forced.copies)
        assert.are.same({ "Cabra Mauler", 3 }, { a.classes.forced.cards[1][1], a.classes.forced.cards[1][2] })
        assert.are.equal("Cabra Mauler", a.classes.forced.cards[1].name)
        assert.are.equal(3, a.classes.forced.cards[1].n)
        local ranks = a.ranks.basic + a.ranks.elite + a.ranks.unique
        assert.are.equal(30, ranks)
        assert.are.equal(4, a.ranks.unique) -- Muq'Tovor, Thunderous Devastation, Unstoppable Rush, Winged Sandals
        check_lines(a)
    end)

    it("reads the Polinore community list and the Sigrith ranked list", function()
        local pol = DECK_LISTS.polinore.community[1]
        local a = W.analyse("polinore", pol.cards)
        assert.are.equal(30, a.total)
        -- Twin Flames 3, Liastrum Discharge 2, Crackling Trap 1, Liastrum Decimation 1
        assert.are.equal(7, a.classes.no_roll.copies)
        check_lines(a)

        local sig = DECK_LISTS.sigrith.ranked[1]
        local b = W.analyse("sigrith", sig.cards)
        -- Healing Light 2 ("An ally recovers 5 health"), Valcarist Priest 3 (Heal), Rites of Healing 1,
        -- Herald of Salvation 1 (Martyr's Blessing)
        assert.are.equal(7, b.classes.heal.copies)
        assert.are.equal(4, #b.classes.heal.cards)
        assert.are.equal("Valcarist Priest", b.classes.heal.cards[1][1])
        local st = AnalyserUI.stats(DeckBuild.entries(sig.cards))
        assert.are.equal(st.total, b.total)
        assert.are.same(st.curve, b.curve)
        check_lines(b)
    end)

    it("gives every shipped list the deck tags gen_workshop_data.frozen_deck_tags gives", function()
        local want = frozen_tags()
        local n = 0
        for _, l in ipairs(all_lists()) do
            local key = l.key .. "|" .. l.kind .. "|" .. l.name
            assert.is_not_nil(want[key], key)
            local a = W.analyse(l.key, l.cards)
            assert.are.equal(want[key], true_tags(a.tags), key)
            assert.is_boolean(a.tags.swarm)
            assert.is_boolean(a.tags.ranged_units)
            assert.is_boolean(a.tags.push_pull)
            check_lines(a)
            n = n + 1
        end
        assert.is_true(n >= 30, n)
    end)

    it("averages the unit cost to one decimal, as the curve reads the cost", function()
        local a = W.analyse("thundersteps", DECK_LISTS.thundersteps.official.cards)
        local sum, n = 0, 0
        for name, c in pairs(DECK_LISTS.thundersteps.official.cards) do
            if CARD_DB[name].card_type == "unit" then
                sum = sum + Config.printed_echo_cost(name) * c
                n = n + c
            end
        end
        assert.are.equal(math.floor(sum / n * 10 + 0.5) / 10, a.unit_avg_cost)
    end)

    it("does not error on an empty, a one-card or an unknown deck", function()
        for _, case in ipairs({
            { "thundersteps", {} },
            { "thundersteps", { ["Tarok Beast"] = 1 } },
            { "sigrith", { ["No Such Card"] = 2 } },
            { nil, nil },
            { "nobody", { ["Twin Flames"] = 3 } },
        }) do
            local a = W.analyse(case[1], case[2])
            assert.is_table(a)
            check_lines(a)
        end
        local e = W.analyse("thundersteps", {})
        assert.are.equal(0, e.total)
        assert.are.equal(0, e.units)
        assert.are.equal(0, e.unit_avg_cost)
    end)

    it("names the heaviest met counter rules in `open`, the shipped lists' answer named", function()
        -- the Sigrith ranked list holds 5 absorb cards (Herald 1, Knight 2, Truestone 2) and 7 healing cards
        local a = W.analyse("sigrith", DECK_LISTS.sigrith.ranked[1].cards)
        assert.is_true(W.measure(a, { tag = "damage_absorb", min = 2 }) >= 2)
        -- absorb_area (0.7) is the heaviest rule its deck meets with an answer in another Seeker's list
        assert.truthy(a.notes.open[1]:find("area%-damage"), a.notes.open[1])
        assert.are.equal(2, #a.notes.open)
    end)

    it("counts a rule open only when another Seeker's community or ranked list answers it", function()
        local own_only = 0
        for _, l in ipairs(all_lists()) do
            local a = W.analyse(l.key, l.cards)
            local listed = {}
            for _, o in ipairs(W.open_rules(a)) do
                listed[o.rule.id] = true
            end
            for _, r in ipairs(WORKSHOP_DATA.counter_rules) do
                local other, own = false, false
                for _, s in ipairs(W.shipped()) do
                    if s.kind ~= "official" and W.meets(s.core, r.counter) then
                        if s.seeker == l.key then
                            own = true
                        else
                            other = true
                        end
                    end
                end
                local want = W.meets(a, r.when) and other
                assert.are.equal(want, listed[r.id] == true, l.key .. "/" .. l.name .. " " .. r.id)
                if W.meets(a, r.when) and own and not other then
                    own_only = own_only + 1
                end
            end
        end
        -- the case the Seeker filter decides: a rule only the player's own Seeker's lists answer
        assert.is_true(own_only > 0, own_only)
    end)

    it("says plainly when a deck meets no counter rule", function()
        -- 12 units (no spell deck), each costing 7 (no swarm), with no effect class or card tag
        local a = W.analyse("thundersteps", { ["Bloodfrenzy Berserker"] = 12 })
        assert.are.equal(1, #a.notes.open)
        assert.truthy(a.notes.open[1]:find("No "), a.notes.open[1])
    end)
end)

describe("S397 WorkshopAnalysis.measure", function()
    local a = nil
    before_each(function()
        a = W.analyse("sigrith", DECK_LISTS.sigrith.ranked[1].cards)
    end)

    it("reads a class, a card tag, a deck tag and a card type", function()
        assert.are.equal(7, W.measure(a, { class = "heal", min = 4 }))
        -- Herald of Salvation 1, Knight of Astaris 2, Truestone Exemplar 2
        assert.are.equal(5, W.measure(a, { tag = "damage_absorb", min = 2 }))
        assert.are.equal(0, W.measure(a, { tag = "swarm", min = 1 }))
        assert.are.equal(a.types.unit, W.measure(a, { type = "unit", max = 11 }))
        assert.are.equal(a.types.channel, W.measure(a, { type = "channel", min = 11 }))
        -- the deck tags read 1 when they hold: the Vorendal box deck is a swarm, the Sigrith ranked list a ranged line
        local v = W.analyse("vorendal", DECK_LISTS.vorendal.official.cards)
        assert.is_true(v.tags.swarm)
        assert.are.equal(1, W.measure(v, { tag = "swarm", min = 1 }))
        assert.is_true(a.tags.ranged_units)
        assert.are.equal(1, W.measure(a, { tag = "ranged_units", min = 1 }))
        assert.are.equal(0, W.measure(a, { tag = "no_such_tag", min = 1 }))
    end)

    it("honours min and max in WorkshopAnalysis.meets", function()
        local units = a.types.unit
        assert.is_true(W.meets(a, { type = "unit", max = units }))
        assert.is_false(W.meets(a, { type = "unit", max = units - 1 }))
        assert.is_true(W.meets(a, { type = "unit", min = units }))
        assert.is_false(W.meets(a, { type = "unit", min = units + 1 }))
        assert.is_true(W.meets(a, { class = "heal", min = 7, max = 7 }))
        assert.is_false(W.meets(a, { class = "heal", min = 8, max = 9 }))
    end)

    it("every counter rule's selectors read a number for every shipped list", function()
        for _, l in ipairs(all_lists()) do
            local x = W.analyse(l.key, l.cards)
            for _, r in ipairs(WORKSHOP_DATA.counter_rules) do
                assert.is_number(W.measure(x, r.when))
                assert.is_number(W.measure(x, r.counter))
            end
        end
    end)
end)

describe("S397 WorkshopAnalysis.ascii", function()
    it("folds an accented title to ASCII", function()
        assert.are.equal("MUIE", W.ascii(DECK_LISTS.sigrith.ranked[1].title))
        assert.are.equal("Nar'Tak", W.ascii("Nar\226\128\153Tak"))
    end)
end)
