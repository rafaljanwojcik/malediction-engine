-- S401 (Deck Workshop, stage S0): the Workshop's generated facts (lua/data/workshop_data.lua, written by
-- scripts/gen_workshop_data.py): the Seekers' sigils, every deck card's faction and rank, the effect classes and card
-- tags frozen from the printed text, the counter rules and the shipped lists' scores. Shape only; the values are held
-- equal to their Python sources by scripts/agent_bridge/tests/test_workshop_data.py.
require("lua.data.workshop_data")

local SEEKERS = {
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

local CLASSES = {
    removal = true,
    no_roll = true,
    forced = true,
    exhaust = true,
    extra = true,
    cancel = true,
    reach = true,
    heal = true,
    recover = true,
}

describe("S401 WORKSHOP_DATA", function()
    it("gives the sigils of all twelve Seekers", function()
        local n = 0
        for _ in pairs(WORKSHOP_DATA.sigils) do
            n = n + 1
        end
        assert.are.equal(12, n)
        for _, key in ipairs(SEEKERS) do
            local sig = WORKSHOP_DATA.sigils[key]
            assert.is_table(sig, key)
            assert.is_true(#sig == 1 or #sig == 2, key)
        end
        assert.are.same({ "Order of the Shattered Throne", "Primal Blood" }, WORKSHOP_DATA.sigils.auric)
        assert.are.same({ "Order of the Shattered Throne" }, WORKSHOP_DATA.sigils.sigrith)
    end)

    it("gives every deck card its faction (false: none) and rank", function()
        assert.are.equal("Conclave of the Spheres", WORKSHOP_DATA.card_faction["Twin Flames"])
        assert.is_false(WORKSHOP_DATA.card_faction["Great Shield"])
        assert.are.equal("basic", WORKSHOP_DATA.card_rank["Valcarist Priest"])
        assert.is_nil(WORKSHOP_DATA.card_faction["Sigrith Andravos"])
        for name, rank in pairs(WORKSHOP_DATA.card_rank) do
            assert.is_true(rank == "basic" or rank == "elite" or rank == "unique", name)
            assert.is_not_nil(WORKSHOP_DATA.card_faction[name], name)
        end
        -- (fix round) a card bearing two sigils has the list of both; every other card one faction or false
        for name, f in pairs(WORKSHOP_DATA.card_faction) do
            assert.is_true(f == false or type(f) == "string" or (type(f) == "table" and #f >= 2), name)
        end
        assert.are.same(
            { "Conclave of the Spheres", "Legion of the Fallen" },
            WORKSHOP_DATA.card_faction["Jonru's Collector"]
        )
    end)

    it("holds the effect classes of a known card, every one a threats class", function()
        assert.are.same({ "no_roll" }, WORKSHOP_DATA.classes["Twin Flames"])
        assert.are.same({ "cancel" }, WORKSHOP_DATA.classes["Neutralizing Ward"])
        for name, list in pairs(WORKSHOP_DATA.classes) do
            assert.is_true(#list > 0, name)
            for _, cl in ipairs(list) do
                assert.is_true(CLASSES[cl] == true, name .. ": " .. tostring(cl))
            end
        end
        assert.is_true(#WORKSHOP_DATA.card_tags["Cataclysmic Blast"] > 0)
    end)

    it("holds the unit facts and thresholds deck tags need", function()
        local u = WORKSHOP_DATA.units["Valcarist Priest"]
        assert.is_table(u)
        assert.is_number(u.rng)
        local r = WORKSHOP_DATA.tag_rules
        assert.are.same({ ranged_copies = 6, ranged_rng = 6, swarm_copies = 10, swarm_cost = 3 }, r)
    end)

    it("has counter rules with a selector, a weight, a text and sources", function()
        assert.is_true(#WORKSHOP_DATA.counter_rules >= 8)
        for _, rule in ipairs(WORKSHOP_DATA.counter_rules) do
            assert.is_string(rule.id)
            assert.is_true(type(rule.text) == "string" and #rule.text > 0, rule.id)
            assert.is_true(#rule.sources > 0, rule.id)
            assert.is_true(rule.weight >= 0 and rule.weight <= 1, rule.id)
            for _, side in ipairs({ rule.when, rule.counter }) do
                assert.is_true((side.class or side.tag or side.type) ~= nil, rule.id)
                assert.is_true((side.min or side.max) ~= nil, rule.id)
            end
        end
    end)

    it("scores the shipped lists that print a record, and matchups carry games", function()
        assert.are.same({ games = 15, win_rate = 0.733, wins = 11 }, WORKSHOP_DATA.list_scores.sigrith["ranked:muie"])
        assert.are.equal(5, WORKSHOP_DATA.list_scores.thundersteps["community:veloma-oct-2026"].games)
        local m = WORKSHOP_DATA.matchups.griza.thundersteps
        assert.are.equal(34, m.games)
        assert.is_true(m.wins <= m.games)
    end)

    it("is up to date with its sources (gen_workshop_data.py --check)", function()
        local ph = assert(io.popen("python scripts/gen_workshop_data.py --check 2>&1"))
        local out = ph:read("a")
        local ok = ph:close()
        assert.truthy(out:find("workshop data up to date", 1, true), out)
        assert.is_true(ok == true or ok == 0, out)
    end)
end)
