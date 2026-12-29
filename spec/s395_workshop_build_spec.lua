-- S395: the Deck Workshop's deck builder rules (lua/workshop_build.lua). The pool a Seeker may draw from (the deck
-- card types, a rank, and the faction rule of docs/reference/game_rules.md section 18: a card with a sigil only when
-- the Seeker bears it; a card with no sigil in any deck), the legality check (DeckBuild.check, the faction rule and a
-- known Seeker, every problem as its own plain line), add / remove with a refusal reason, and the status line.
-- Real data only: CARD_DB, DECK_LISTS and WORKSHOP_DATA (scripts/gen_workshop_data.py).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")

local W = WorkshopBuild
local KEYS = { "sigrith", "auric", "thundersteps", "ingor", "nartak", "vorendal" }
for _, k in ipairs({ "morrida", "polinore", "londriel", "jonru", "griza", "liena" }) do
    KEYS[#KEYS + 1] = k
end

---Every deck card name the data knows, sorted.
local function deck_names()
    local out = {}
    for name in pairs(WORKSHOP_DATA.card_faction) do
        out[#out + 1] = name
    end
    table.sort(out)
    return out
end

---The first card (by name) whose faction is `faction` and rank `rank` (nil: any rank).
local function card_of(faction, rank)
    for _, name in ipairs(deck_names()) do
        if WORKSHOP_DATA.card_faction[name] == faction and (rank == nil or CARD_DB[name].rank == rank) then
            return name
        end
    end
    return nil
end

---The faction rule read straight from the data: a card's sigils (a faction, or a list for a card bearing two) must
---all be the Seeker's.
local function allowed(key, name)
    local f = WORKSHOP_DATA.card_faction[name]
    if f == false then
        return true
    end
    local need = (type(f) == "table") and f or { f }
    for _, x in ipairs(need) do
        local has = false
        for _, s in ipairs(WORKSHOP_DATA.sigils[key]) do
            has = has or s == x
        end
        if not has then
            return false
        end
    end
    return true
end

---A legal list for `key` of `n` cards built from its pool (basic first, each at its rank's cap).
local function legal_list(key, n)
    local cards, total = {}, 0
    for _, rank in ipairs({ "basic", "elite", "unique" }) do
        for _, e in ipairs(W.pool(key, rank)) do
            local take = math.min(DeckBuild.COPY_LIMIT[rank], n - total)
            if take <= 0 then
                return cards
            end
            cards[e.name] = take
            total = total + take
        end
    end
    return cards
end

describe("S395 P: the pool", function()
    it("P1. sigils: the data's, a fresh copy each call; an unknown Seeker has none", function()
        assert.are.same(WORKSHOP_DATA.sigils.auric, W.sigils("auric"))
        local s = W.sigils("auric")
        s[1] = "changed"
        assert.are.same(WORKSHOP_DATA.sigils.auric, W.sigils("auric"))
        assert.are.same({}, W.sigils("nobody"))
        assert.are.same({}, W.sigils(nil))
    end)

    it("P2. every Seeker and rank: exactly the deck cards of that rank the faction rule allows", function()
        for _, key in ipairs(KEYS) do
            for _, rank in ipairs({ "basic", "elite", "unique" }) do
                local pool = W.pool(key, rank)
                local got = {}
                for _, e in ipairs(pool) do
                    got[e.name] = true
                    local cd = CARD_DB[e.name]
                    assert.is_truthy(DeckBuild.TYPE_ORDER[cd.card_type], e.name)
                    assert.are.equal(rank, cd.rank, e.name)
                    assert.is_true(allowed(key, e.name), key .. " " .. e.name)
                    assert.are.equal(DeckBuild.COPY_LIMIT[rank], e.cap)
                    assert.is_table(e.face, e.name .. " has a picture")
                end
                for _, name in ipairs(deck_names()) do
                    if CARD_DB[name].rank == rank and allowed(key, name) then
                        assert.is_true(got[name] == true, key .. " misses " .. name)
                    end
                end
                assert.is_true(#pool > 0, key .. " " .. rank)
            end
        end
    end)

    it("P3. sorted as DeckBuild.entries sorts a wall (type, echo cost, name)", function()
        local pool = W.pool("griza", "elite")
        local cards = {}
        for _, e in ipairs(pool) do
            cards[e.name] = 1
        end
        local want = DeckBuild.entries(cards)
        assert.are.equal(#want, #pool)
        for i = 1, #want do
            assert.are.equal(want[i].name, pool[i].name, i)
        end
    end)

    it("P4. a card with no sigil is in every pool; a Primal card is not in Sigrith's", function()
        local free = card_of(false)
        local primal = card_of("Primal Blood")
        assert.is_truthy(free and primal)
        for _, key in ipairs(KEYS) do
            assert.is_true(W.in_pool(key, free), key)
        end
        assert.is_false(W.in_pool("sigrith", primal))
        assert.is_true(W.in_pool("thundersteps", primal))
        assert.is_false(W.in_pool("nobody", free))
        assert.is_false(W.in_pool("sigrith", "Not A Card"))
        assert.are.same({}, W.pool("nobody", "basic"))
        assert.are.same({}, W.pool("sigrith", "legendary"))
    end)

    it("P5. a caller's change to a pool never reaches the next call", function()
        local a = W.pool("sigrith", "basic")
        local first = a[1].name
        a[1] = nil
        assert.are.equal(first, W.pool("sigrith", "basic")[1].name)
    end)
end)

describe("S395 C: the check", function()
    it("C1. every shipped list of every Seeker passes (box, Malediction Stats, top ranked)", function()
        local n = 0
        for _, key in ipairs(KEYS) do
            local lists = DeckBuild.lists_for(key)
            local all = { lists.official }
            for _, l in ipairs(lists.community) do
                all[#all + 1] = l
            end
            for _, l in ipairs(lists.ranked) do
                all[#all + 1] = l
            end
            for _, l in ipairs(all) do
                local ok, lines = W.check(key, l.cards)
                assert.is_true(ok, key .. " " .. tostring(l.name) .. ": " .. table.concat(lines, " | "))
                assert.are.same({}, lines)
                n = n + 1
            end
        end
        assert.is_true(n >= 24)
    end)

    it("C2. a card of a sigil the Seeker does not bear is refused, named with its faction", function()
        local cards = DeckBuild.copy_cards(DeckBuild.lists_for("sigrith").official.cards)
        local primal = card_of("Primal Blood", "unique")
        cards[primal] = 1
        local ok, lines = W.check("sigrith", cards)
        assert.is_false(ok)
        local hit = nil
        for _, l in ipairs(lines) do
            if l:find(primal, 1, true) then
                hit = l
            end
        end
        assert.is_truthy(hit, table.concat(lines, " | "))
        assert.is_truthy(hit:find("Primal Blood", 1, true), hit)
        assert.is_truthy(hit:find("Sigrith", 1, true), hit)
    end)

    it("C3. every problem is its own line: copies, unknown card, size, the Seeker", function()
        local basic = card_of(false, "basic") or card_of("Order of the Shattered Throne", "basic")
        local ok, lines = W.check("sigrith", { [basic] = 4, ["Not A Card"] = 1 })
        assert.is_false(ok)
        local text = table.concat(lines, "\n")
        assert.is_truthy(text:find(basic .. ": 4 copies", 1, true), text)
        assert.is_truthy(text:find("Not A Card", 1, true), text)
        assert.is_truthy(text:find("add 25 more cards", 1, true), text)
        assert.is_true(#lines >= 3)
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("; ", 1, true), l)
        end
        local ok2, lines2 = W.check(nil, legal_list("sigrith", 30))
        assert.is_false(ok2)
        assert.are.equal("pick a Seeker first", lines2[1])
        local ok3, lines3 = W.check("nobody", legal_list("sigrith", 30))
        assert.is_false(ok3)
        assert.is_truthy(lines3[1]:find("nobody", 1, true))
        assert.is_false((W.check("sigrith", "not a table")))
    end)

    it("C4. the size line: too few says how many to add, too many how many to take out", function()
        local list = legal_list("griza", 50)
        assert.are.equal(50, DeckBuild.total(list))
        assert.is_true((W.check("griza", list)))
        local extra = card_of(false, "unique")
        list[extra] = 1
        assert.are.equal(51, DeckBuild.total(list))
        local ok, lines = W.check("griza", list)
        assert.is_false(ok)
        assert.are.equal("take out 1 card (a deck holds 30 to 50)", lines[#lines])
        local _, few = W.check("griza", legal_list("griza", 29))
        assert.are.equal("add 1 more card (a deck holds 30 to 50)", few[#few])
    end)
end)

describe("S395 A: add, remove, status", function()
    it("A1. add: a copy at a time, up to the rank's cap; refusals say why and change nothing", function()
        local cards = {}
        local basic = W.pool("sigrith", "basic")[1].name
        for n = 1, 3 do
            assert.is_true((W.add(cards, "sigrith", basic)))
            assert.are.equal(n, cards[basic])
        end
        local ok, why = W.add(cards, "sigrith", basic)
        assert.is_false(ok)
        assert.are.equal(basic .. ": a basic card, at most 3 copies", why)
        assert.are.equal(3, cards[basic])
        local unique = W.pool("sigrith", "unique")[1].name
        assert.is_true((W.add(cards, "sigrith", unique)))
        local _, why_u = W.add(cards, "sigrith", unique)
        assert.are.equal(unique .. ": a unique card, at most 1 copy", why_u)
        local primal = card_of("Primal Blood")
        local ok_p, why_p = W.add(cards, "sigrith", primal)
        assert.is_false(ok_p)
        assert.is_truthy(why_p:find("Primal Blood", 1, true), why_p)
        assert.is_nil(cards[primal])
        local ok_s, why_s = W.add(cards, nil, basic)
        assert.is_false(ok_s)
        assert.are.equal("pick a Seeker first", why_s)
    end)

    it("A2. add: never past 50 cards", function()
        local cards = legal_list("griza", 50)
        local extra = nil
        for _, e in ipairs(W.pool("griza", "unique")) do
            if not cards[e.name] then
                extra = e.name
                break
            end
        end
        assert.is_truthy(extra)
        local ok, why = W.add(cards, "griza", extra)
        assert.is_false(ok)
        assert.are.equal("the deck is full: 50 cards at most", why)
        assert.is_nil(cards[extra])
        assert.is_false(W.can_add(cards, "griza", "unique"))
    end)

    it("A3. remove: one copy; the last copy takes the card out; a card not in the deck is refused", function()
        local cards = {}
        local basic = W.pool("thundersteps", "basic")[1].name
        W.add(cards, "thundersteps", basic)
        W.add(cards, "thundersteps", basic)
        assert.is_true((W.remove(cards, basic)))
        assert.are.equal(1, cards[basic])
        assert.is_true((W.remove(cards, basic)))
        assert.is_nil(cards[basic])
        local ok, why = W.remove(cards, basic)
        assert.is_false(ok)
        assert.are.equal(basic .. " is not in the deck", why)
    end)

    it("A4. can_add: a row takes more while some pool card is under its cap and the deck under 50", function()
        local cards = {}
        assert.is_true(W.can_add(cards, "sigrith", "unique"))
        for _, e in ipairs(W.pool("sigrith", "unique")) do
            cards[e.name] = 1
        end
        assert.is_false(W.can_add(cards, "sigrith", "unique"))
        assert.is_true(W.can_add(cards, "sigrith", "basic"))
        assert.is_false(W.can_add(cards, nil, "basic"))
    end)

    it("A5. status: the count and the range; the first problem when not legal", function()
        local list = legal_list("sigrith", 30)
        assert.are.equal("30 cards (30 to 50)", W.status("sigrith", list))
        assert.are.equal(
            "12 cards (30 to 50): add 18 more cards (a deck holds 30 to 50)",
            W.status("sigrith", legal_list("sigrith", 12))
        )
        assert.are.equal("0 cards (30 to 50): pick a Seeker first", W.status(nil, {}))
        local primal = card_of("Primal Blood", "unique")
        list[primal] = 1
        local line = W.status("sigrith", list)
        assert.is_truthy(line:find("^31 cards %(30 to 50%): "), line)
        assert.is_truthy(line:find(primal, 1, true), line)
    end)

    it("A6. rank_of: the card data's rank (nil for a card it does not know)", function()
        local name = W.pool("ingor", "elite")[1].name
        assert.are.equal("elite", W.rank_of(name))
        assert.is_nil(W.rank_of("Not A Card"))
    end)
end)

describe("S395 S: a card bearing two sigils (fix round: Jonru's Collector, Conclave and Legion)", function()
    local COLLECTOR = "Jonru's Collector"

    it("S1. the data gives it both sigils", function()
        assert.are.same({ "Conclave of the Spheres", "Legion of the Fallen" }, WORKSHOP_DATA.card_faction[COLLECTOR])
    end)

    it("S2. only a Seeker bearing both may take it: Jonru and Morrida yes, Polinore and Vorendal no", function()
        assert.is_true(W.in_pool("jonru", COLLECTOR))
        assert.is_true(W.in_pool("morrida", COLLECTOR))
        assert.is_false(W.in_pool("polinore", COLLECTOR))
        assert.is_false(W.in_pool("vorendal", COLLECTOR))
        assert.is_false(W.in_pool("londriel", COLLECTOR))
        local function pooled(key)
            for _, e in ipairs(W.pool(key, "basic")) do
                if e.name == COLLECTOR then
                    return true
                end
            end
            return false
        end
        assert.is_true(pooled("jonru"))
        assert.is_false(pooled("polinore"))
    end)

    it("S3. add and check refuse it for Polinore, naming the sigil she lacks; Jonru may add it", function()
        local cards = {}
        local ok, why = W.add(cards, "polinore", COLLECTOR)
        assert.is_false(ok)
        assert.are.same({}, cards)
        assert.is_truthy(why:find("Legion of the Fallen", 1, true), why)
        assert.is_truthy(why:find("Polinore", 1, true), why)
        local list = legal_list("polinore", 30)
        assert.is_true((W.check("polinore", list)))
        list[COLLECTOR] = 3
        local legal, lines = W.check("polinore", list)
        assert.is_false(legal)
        assert.is_truthy(lines[1]:find(COLLECTOR, 1, true), lines[1])
        assert.is_true((W.add({}, "jonru", COLLECTOR)))
        local jl = legal_list("jonru", 27)
        if jl[COLLECTOR] then
            jl = legal_list("jonru", 30)
        else
            jl[COLLECTOR] = 3
        end
        assert.are.equal(3, jl[COLLECTOR])
        assert.are.equal(30, DeckBuild.total(jl))
        assert.is_true((W.check("jonru", jl)))
    end)
end)
