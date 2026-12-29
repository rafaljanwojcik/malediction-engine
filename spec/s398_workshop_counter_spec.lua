-- S398 (Deck Workshop, stage C-lua): the deterministic counter pick (lua/workshop_counter.lua). Shaped on the real
-- data: the shipped community and ranked lists (lua/data/deck_lists.lua), the Seeker matchups, list scores and counter
-- rules of lua/data/workshop_data.lua. score = 0.4 prior + 0.3 record + 0.3 fit (the plan's section C).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.data.deck_lists")
require("lua.data.workshop_data")
require("lua.workshop_analysis")
require("lua.workshop_counter")

local W = WorkshopAnalysis
local C = WorkshopCounter

local function ascii(s)
    return not tostring(s):find("[\128-\255]")
end

local function close(a, b)
    return math.abs(a - b) < 1e-9
end

local function check_candidate(c)
    assert.is_true(c.kind == "community" or c.kind == "ranked", c.kind)
    for _, p in ipairs({ "prior", "record", "fit" }) do
        assert.is_number(c.parts[p], p)
        assert.is_true(c.parts[p] >= 0 and c.parts[p] <= 1, p .. "=" .. c.parts[p])
    end
    assert.is_true(c.score >= 0 and c.score <= 1, c.score)
    assert.is_true(close(c.score, 0.4 * c.parts.prior + 0.3 * c.parts.record + 0.3 * c.parts.fit))
    assert.is_true(#c.why >= 1 and #c.why <= 3, #c.why)
    for _, l in ipairs(c.why) do
        assert.is_true(#l <= 90, l)
        assert.is_true(ascii(l), l)
    end
    assert.is_true(ascii(c.title), c.title)
    assert.is_true(ascii(c.seeker_name), c.seeker_name)
    assert.is_table(c.cards)
    assert.is_string(c.name)
end

local PLAYER_DECKS = {
    { "thundersteps", DECK_LISTS.thundersteps.official.cards },
    { "polinore", DECK_LISTS.polinore.community[1].cards },
    { "sigrith", DECK_LISTS.sigrith.ranked[1].cards },
    { "griza", DECK_LISTS.griza.official.cards },
}

describe("S398 WorkshopCounter parts", function()
    it("prior: the candidate Seeker's record against the player's, smoothed; 0.5 without data", function()
        -- Polinore won 20 of 31 against Griza (Malediction Stats, DECK_BUILDING.md:374)
        local e = WORKSHOP_DATA.matchups.polinore.griza
        assert.are.equal(31, e.games)
        assert.is_true(close((e.wins + 10) / (e.games + 20), C.prior("polinore", "griza")))
        assert.is_true(close(30 / 51, C.prior("polinore", "griza")))
        -- the other direction is the other page's figure
        assert.is_true(close((11 + 10) / (31 + 20), C.prior("griza", "polinore")))
        -- a pair the repository holds no figure for, in either direction
        local gap = nil
        for a in pairs(DECK_LISTS) do
            for b in pairs(DECK_LISTS) do
                if a ~= b and not (WORKSHOP_DATA.matchups[a] or {})[b] and not (WORKSHOP_DATA.matchups[b] or {})[a] then
                    gap = { a, b }
                end
            end
        end
        assert.is_table(gap)
        assert.are.equal(0.5, C.prior(gap[1], gap[2]))
        assert.are.equal(0.5, C.prior("liena", nil))
    end)

    it("prior (fix round): a pair recorded one way only reads the reverse entry's games less its wins", function()
        -- Griza against Auric: 19 of 35 on Griza's page; Auric's page gives no Griza figure
        local e = WORKSHOP_DATA.matchups.griza.auric
        assert.are.equal(35, e.games)
        assert.is_nil((WORKSHOP_DATA.matchups.auric or {}).griza)
        local m = C.matchup("auric", "griza")
        assert.is_table(m)
        assert.are.equal(35, m.games)
        assert.are.equal(35 - e.wins, m.wins)
        assert.is_true(m.mirrored)
        assert.is_true(close((35 - e.wins + 10) / (35 + 20), C.prior("auric", "griza")))
        -- the direction that is recorded is read as it is
        assert.is_true(close((e.wins + 10) / (35 + 20), C.prior("griza", "auric")))
        assert.is_nil(C.matchup("griza", "auric").mirrored)
        -- every pair with both directions in the data adds up, so the mirror says what the other page would
        for a, row in pairs(WORKSHOP_DATA.matchups) do
            for b, x in pairs(row) do
                local y = (WORKSHOP_DATA.matchups[b] or {})[a]
                if y then
                    assert.are.equal(x.games, y.games, a .. "/" .. b)
                    assert.are.equal(x.games, x.wins + y.wins, a .. "/" .. b)
                end
            end
        end
    end)

    it("why_of (fix round): the why-lines of any shipped list of a Seeker against your deck, nil for none", function()
        local mine = DECK_LISTS.sigrith.official.cards
        local a = W.analyse("sigrith", mine)
        local cands = C.candidates("sigrith", mine, a)
        for _, c in ipairs(cands) do
            assert.are.same(c.why, C.why_of("sigrith", mine, a, c.seeker, c.kind, c.name), c.name)
        end
        -- a list that is not a candidate (the same cards as an earlier list of its Seeker) still has its own lines
        local any = nil
        for _, l in ipairs(W.shipped()) do
            if l.kind == "ranked" and l.seeker ~= "sigrith" then
                any = l
            end
        end
        local why = C.why_of("sigrith", mine, nil, any.seeker, "ranked", any.name)
        assert.is_table(why)
        assert.is_truthy(why[1]:find("Top ranked list", 1, true), why[1])
        assert.is_nil(C.why_of("sigrith", mine, a, "thundersteps", "ranked", "no such list"))
        assert.is_nil(C.why_of("sigrith", mine, a, "sigrith", "community", "x"))
    end)

    it("record: the Wilson lower bound of the list's score; no record ranks between a good and a bad one", function()
        -- MUIE 11 of 15
        local p, n, z = 11 / 15, 15, 1.96
        local want = (p + z * z / (2 * n) - z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))) / (1 + z * z / n)
        assert.is_true(close(want, C.wilson(11, 15)))
        assert.is_true(close(want, C.record("sigrith", "ranked", "muie")))
        assert.are.equal(C.NEUTRAL_RECORD, C.record("thundersteps", "community", "guide-budget"))
        assert.are.equal(0, C.wilson(0, 0))
        -- a good record (Thundersteps full agro, 7-0) above the neutral value, a bad one (3 of 6) below it
        assert.is_true(C.record("thundersteps", "ranked", "full-agro-tournament") > C.NEUTRAL_RECORD)
        assert.is_true(C.record("jonru", "ranked", "mad-jonru-victusdrake") < C.NEUTRAL_RECORD)
        -- and below a list that won 3 of 4 (In'Gor, Try and Deck me out: Wilson bound 0.30)
        assert.is_true(C.record("ingor", "ranked", "try-and-deck-me-out") > C.NEUTRAL_RECORD)
        assert.are.equal(0.25, C.NEUTRAL_RECORD)
    end)

    it("fit: matched rule weights over the weights of the rules the player's deck meets", function()
        local mine = W.analyse("sigrith", DECK_LISTS.sigrith.ranked[1].cards)
        local theirs = W.core("thundersteps", DECK_LISTS.thundersteps.official.cards)
        local met, matched = 0, 0
        for _, r in ipairs(WORKSHOP_DATA.counter_rules) do
            if W.meets(mine, r.when) then
                met = met + r.weight
                if W.meets(theirs, r.counter) then
                    matched = matched + r.weight
                end
            end
        end
        assert.is_true(met > 0)
        local fit = C.fit(mine, theirs)
        assert.is_true(close(matched / met, fit))
        -- a deck meeting no rule: fit 0
        local none = W.analyse("thundersteps", { ["Bloodfrenzy Berserker"] = 12 })
        assert.are.equal(0, C.fit(none, theirs))
    end)
end)

describe("S398 WorkshopCounter.candidates", function()
    it("never offers the player's own Seeker, an official list or the same cards twice", function()
        for _, case in ipairs(PLAYER_DECKS) do
            local list = C.candidates(case[1], case[2])
            assert.is_true(#list > 10, #list)
            local seen = {}
            for _, c in ipairs(list) do
                assert.are_not.equal(case[1], c.seeker)
                check_candidate(c)
                local key = c.seeker .. "|" .. C.cards_key(c.cards)
                assert.is_nil(seen[key], key)
                seen[key] = true
            end
        end
    end)

    it("offers every other Seeker's community and ranked lists", function()
        local n = 0
        for key, box in pairs(DECK_LISTS) do
            if key ~= "griza" then
                n = n + #(box.community or {}) + #(box.ranked or {})
            end
        end
        assert.are.equal(n, #C.candidates("griza", DECK_LISTS.griza.official.cards))
    end)

    it("keeps the community list when a ranked list holds the same cards", function()
        _tts_mock.snapshot()
        local pol = DECK_LISTS.polinore
        local copy = {}
        for k, v in pairs(pol.community[1].cards) do
            copy[k] = v
        end
        local saved = pol.ranked
        pol.ranked = { saved[1], { name = "twin", title = "Twin", source = "x, 90% over 50 games", cards = copy } }
        W.reset_cache()
        local ok, err = pcall(function()
            local list = C.candidates("griza", DECK_LISTS.griza.official.cards)
            local names = {}
            for _, c in ipairs(list) do
                if c.seeker == "polinore" then
                    names[#names + 1] = c.kind .. ":" .. c.name
                end
            end
            table.sort(names)
            assert.are.same({
                "community:guide-budget",
                "community:guide-unlimited",
                "community:" .. pol.community[1].name,
                "ranked:polinore-deck-demigra",
            }, names)
        end)
        pol.ranked = saved
        W.reset_cache()
        _tts_mock.restore()
        assert.is_true(ok, tostring(err))
    end)

    it("orders best first, deterministically: score, then more games, then name", function()
        for _, case in ipairs(PLAYER_DECKS) do
            local a = C.candidates(case[1], case[2])
            local b = C.candidates(case[1], case[2])
            assert.are.equal(#a, #b)
            for i = 1, #a do
                assert.are.equal(a[i].seeker .. a[i].name, b[i].seeker .. b[i].name)
                if i > 1 then
                    local p, q = a[i - 1], a[i]
                    assert.is_true(p.score >= q.score)
                    if p.score == q.score then
                        assert.is_true(p.games >= q.games)
                    end
                end
            end
        end
    end)

    it("breaks a score tie by more recorded games, then by the list's name, then the Seeker", function()
        local x = { score = 0.5, games = 7, name = "b", seeker = "auric" }
        local y = { score = 0.5, games = 3, name = "a", seeker = "auric" }
        assert.is_true(C.better(x, y))
        assert.is_false(C.better(y, x))
        y.games = 7
        assert.is_true(C.better(y, x))
        local z = { score = 0.5, games = 7, name = "a", seeker = "griza" }
        assert.is_true(C.better(y, z))
        assert.is_false(C.better(z, y))
        assert.is_true(C.better({ score = 0.6, games = 0, name = "z", seeker = "z" }, x))
    end)

    it("says the record, the matchup and the best matched rule in plain lines", function()
        local list = C.candidates("griza", DECK_LISTS.griza.official.cards)
        local pol = nil
        for _, c in ipairs(list) do
            if c.seeker == "polinore" and c.name == "polinore-deck-demigra" then
                pol = c
            end
        end
        assert.is_table(pol)
        assert.are.equal("Top ranked list: 86% over 7 games", pol.why[1])
        assert.are.equal("Polinore won 65% of 31 recorded games against Griza (Malediction Stats)", pol.why[2])
        local lines = 0
        for _, c in ipairs(list) do
            lines = lines + #c.why
            if c.kind == "community" and not (WORKSHOP_DATA.list_scores[c.seeker] or {})["community:" .. c.name] then
                assert.truthy(c.why[1]:find("no recorded games", 1, true), c.why[1])
            end
        end
        assert.is_true(lines > #list)
    end)

    it("does not error on an empty, a one-card or an unknown deck", function()
        for _, case in ipairs({
            { "thundersteps", {} },
            { "thundersteps", { ["Tarok Beast"] = 1 } },
            { nil, nil },
            { "nobody", { ["No Such Card"] = 2 } },
        }) do
            local list = C.candidates(case[1], case[2])
            assert.is_true(#list > 0)
            for _, c in ipairs(list) do
                check_candidate(c)
            end
            assert.is_table(C.pick(case[1], case[2], nil, 0))
        end
    end)
end)

describe("S398 WorkshopCounter.pick", function()
    it("passes over `skip` better candidates and wraps past the end", function()
        local cards = DECK_LISTS.thundersteps.official.cards
        local a = W.analyse("thundersteps", cards)
        local list = C.candidates("thundersteps", cards, a)
        local n = #list
        local function id(c)
            return c.seeker .. ":" .. c.kind .. ":" .. c.name
        end
        assert.are.equal(id(list[1]), id(C.pick("thundersteps", cards, a)))
        assert.are.equal(id(list[1]), id(C.pick("thundersteps", cards, a, 0)))
        assert.are.equal(id(list[2]), id(C.pick("thundersteps", cards, a, 1)))
        assert.are.equal(id(list[n]), id(C.pick("thundersteps", cards, a, n - 1)))
        assert.are.equal(id(list[1]), id(C.pick("thundersteps", cards, a, n)))
        assert.are.equal(id(list[3]), id(C.pick("thundersteps", cards, a, 2 * n + 2)))
        assert.are.equal(id(list[n]), id(C.pick("thundersteps", cards, a, -1)))
        assert.are.equal(id(list[1]), id(C.pick("thundersteps", cards, a, "x")))
        assert.are.equal(id(list[2]), id(C.pick("thundersteps", cards, a, 1.7)))
    end)

    it("hands out a fresh copy of the candidate's cards", function()
        local cards = DECK_LISTS.thundersteps.official.cards
        local c = C.pick("thundersteps", cards, nil, 0)
        local name = next(c.cards)
        local before = c.cards[name]
        c.cards[name] = 99
        local again = C.pick("thundersteps", cards, nil, 0)
        assert.are.equal(before, again.cards[name])
    end)
end)
