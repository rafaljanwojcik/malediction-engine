-- S302 (community content step 3): a seat plays a community deck list (card names and counts) instead of its
-- Seeker's box deck; its Seeker and Legacy are unchanged. scripts/bot_match/game.lua: Game.check_deck_list (the
-- list checked against the card data before any game: unknown card, illegal copy count, a card that is no deck card,
-- a size outside 30-50), Game.custom_deck / Game.seed_seat / Game.models_of with a list, Game.play_one with
-- o.decks (or Game.SEAT_DECKS, set by Game.set_seat_decks for the play console), and the opponent's view of a custom
-- list (ruling 24: a custom deck's list is hidden, so the box list is never reported as its deck).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- Malediction Stats meta report Oct-Nov 2026, Thundersteps (Veloma 4-1): 30 cards
local function veloma()
    return {
        name = "veloma-oct-2026",
        cards = {
            ["Paxos Gorehorn"] = 3,
            ["Behemoth Khuyakine"] = 2,
            ["Tarok Beast"] = 3,
            ["Spirit Shaman"] = 3,
            ["Cabra Mauler"] = 3,
            ["Boneclaw Raider"] = 2,
            ["Endless Rage"] = 1,
            ["Trial of Stone"] = 2,
            ["Choice of Brutality"] = 1,
            ["Raptor's Lift"] = 2,
            ["Ymirian Rage"] = 1,
            ["Adrenaline Rush"] = 3,
            ["Cataclysmic Blast"] = 1,
            ["Unstoppable Rush"] = 1,
            ["Scout's Boots"] = 2,
        },
    }
end

local function tally(list)
    local t = {}
    for _, c in ipairs(list or {}) do
        t[c] = (t[c] or 0) + 1
    end
    return t
end

describe("S302 custom deck lists", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        Game.SEAT_DECKS = nil
        Game._decks_seeded = nil
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    describe("Game.check_deck_list", function()
        it("accepts a legal 30-card list", function()
            local ok, why = Game.check_deck_list(veloma())
            assert.is_true(ok, tostring(why))
        end)

        it("refuses an unknown card, naming it", function()
            local l = veloma()
            l.cards["Paxos Gorehorn"] = nil
            l.cards["Paxos Gorehorne"] = 3
            local ok, why = Game.check_deck_list(l)
            assert.is_false(ok)
            assert.truthy(tostring(why):find("Paxos Gorehorne", 1, true))
            assert.truthy(tostring(why):find("unknown card", 1, true))
        end)

        it("refuses more copies than the card's rank allows (basic 3, elite 2, unique 1)", function()
            for card, n in pairs({ ["Tarok Beast"] = 4, ["Boneclaw Raider"] = 3, ["Ymirian Rage"] = 2 }) do
                local l = veloma()
                l.cards[card] = n
                l.cards["Adrenaline Rush"] = 3 - (n - (veloma().cards[card] or 0))
                local ok, why = Game.check_deck_list(l)
                assert.is_false(ok, card)
                assert.truthy(tostring(why):find(card, 1, true), why)
                assert.truthy(tostring(why):find("copies", 1, true), why)
            end
        end)

        it("refuses a card that is no deck card (a relic, a Seeker, a Legacy, a terrain)", function()
            for _, card in ipairs({ "Ring of Time", "Thundersteps", "Storm's Eye" }) do
                local l = veloma()
                l.cards["Scout's Boots"] = 1
                l.cards[card] = 1
                assert.is_truthy(CARD_DB[card], card .. " is in CARD_DB (the fixture's premise)")
                local ok, why = Game.check_deck_list(l)
                assert.is_false(ok, card)
                assert.truthy(tostring(why):find(card, 1, true), why)
            end
        end)

        it("refuses a list under 30 or over 50 cards, and a count that is not a whole number above 0", function()
            local l = veloma()
            l.cards["Scout's Boots"] = nil
            local ok, why = Game.check_deck_list(l)
            assert.is_false(ok)
            assert.truthy(tostring(why):find("28", 1, true), why)
            l = veloma()
            l.cards["Scout's Boots"] = 1.5
            assert.is_false((Game.check_deck_list(l)))
            l = veloma()
            l.cards["Scout's Boots"] = 0
            assert.is_false((Game.check_deck_list(l)))
            assert.is_false((Game.check_deck_list({ name = "x" })))
        end)
    end)

    describe("a seat seeded with a list", function()
        it("Game.custom_deck: the list's cards, the box's own Seeker and Legacy", function()
            local d = Game.custom_deck("thundersteps", veloma())
            local box = Game.resolve_deck("thundersteps")
            assert.are.equal(box.seeker, d.seeker)
            assert.are.equal(box.legacy, d.legacy)
            assert.are.equal(30, #d.deck)
            assert.are.same(veloma().cards, tally(d.deck))
        end)

        it("Game.seed_seat with a list: the seat's deck is the list (shuffled), Seeker and Legacy unchanged", function()
            Game.play_one({ seed = 3, p1 = { seeker = "thundersteps" }, p2 = { seeker = "auric" }, max_ticks = 1 })
            math.randomseed(11)
            Game.seed_seat("player1", "thundersteps", veloma())
            local p = State.players.player1
            assert.are.same(veloma().cards, tally(p.deck))
            assert.are.equal(Game.resolve_deck("thundersteps").seeker, p.seeker_card)
            assert.are.equal(Game.resolve_deck("thundersteps").legacy, p.legacy_card)
            -- the same seed gives the same order (the list is expanded in name order before the shuffle)
            local first = {}
            for i, c in ipairs(p.deck) do
                first[i] = c
            end
            math.randomseed(11)
            Game.seed_seat("player1", "thundersteps", veloma())
            assert.are.same(first, State.players.player1.deck)
        end)

        it("Game.seed_seat without a list seeds the box deck exactly as before", function()
            Game.play_one({ seed = 3, p1 = { seeker = "thundersteps" }, p2 = { seeker = "auric" }, max_ticks = 1 })
            math.randomseed(5)
            Game.seed_seat("player1", "thundersteps")
            local want = Game.resolve_deck("thundersteps").deck
            math.randomseed(5)
            for i = #want, 2, -1 do
                local j = math.random(1, i)
                want[i], want[j] = want[j], want[i]
            end
            assert.are.same(want, State.players.player1.deck)
        end)

        it("Game.models_of with a list: the list's units, the Seeker, and the box's summons only", function()
            local models = tally(Game.models_of("thundersteps", veloma()))
            assert.are.equal(3, models["Paxos Gorehorn"])
            assert.are.equal(2, models["Behemoth Khuyakine"])
            assert.are.equal(1, models["Thundersteps"])
            -- a box unit the list does not hold has no model in the tray
            assert.is_nil(models["Primal Totem"])
            assert.is_nil(models["Bloodfrenzy Berserker"])
            -- without a list: as before
            assert.are.same(tally(Game.models_of("thundersteps")), tally(Game.models_of("thundersteps", nil)))
        end)

        it("Game.play_one with o.decks: the result names the seat's list and its card count", function()
            local r = Game.play_one({
                seed = 3,
                p1 = { seeker = "thundersteps" },
                p2 = { seeker = "auric" },
                decks = { player1 = veloma() },
                max_ticks = 1,
            })
            assert.are.equal("veloma-oct-2026", r.p1.deck_list and r.p1.deck_list.name)
            assert.are.equal(30, r.p1.deck_list and r.p1.deck_list.cards)
            assert.is_nil(r.p2.deck_list)
            -- no list: no key at all (a box-deck result is unchanged)
            local r0 =
                Game.play_one({ seed = 3, p1 = { seeker = "thundersteps" }, p2 = { seeker = "auric" }, max_ticks = 1 })
            assert.is_nil(r0.p1.deck_list)
            assert.is_nil(r0.p2.deck_list)
        end)

        it("Game.play_one refuses an illegal list before the game starts", function()
            local l = veloma()
            l.cards["Tarok Beast"] = 4
            local r = Game.play_one({
                seed = 3,
                p1 = { seeker = "thundersteps" },
                p2 = { seeker = "auric" },
                decks = { player1 = l },
                max_ticks = 50,
            })
            assert.are.equal("error", r.outcome)
            assert.truthy(tostring(r.reason):find("player1", 1, true), r.reason)
            assert.truthy(tostring(r.reason):find("Tarok Beast", 1, true), r.reason)
            assert.are.equal(0, r.ticks)
        end)
    end)

    describe("the play console's door: Game.set_seat_decks", function()
        it("stores checked lists for the next game; refuses an illegal list and a game already seeded", function()
            local got = Game.set_seat_decks({ player2 = veloma() })
            assert.is_true(got.ok, tostring(got.error))
            assert.are.equal("veloma-oct-2026", Game.SEAT_DECKS.player2.name)
            local bad = veloma()
            bad.cards["Nope"] = 1
            local refused = Game.set_seat_decks({ player1 = bad })
            assert.is_nil(refused.ok)
            assert.truthy(tostring(refused.error):find("Nope", 1, true))
            -- the earlier lists stand
            assert.are.equal("veloma-oct-2026", Game.SEAT_DECKS.player2.name)
            local r =
                Game.play_one({ seed = 3, p1 = { seeker = "auric" }, p2 = { seeker = "thundersteps" }, max_ticks = 1 })
            assert.are.equal("veloma-oct-2026", r.p2.deck_list and r.p2.deck_list.name)
            local late = Game.set_seat_decks({ player2 = veloma() })
            assert.is_nil(late.ok)
            assert.truthy(tostring(late.error):find("already", 1, true))
        end)

        it("set_seat_decks_file reads the JSON the two-seat host writes", function()
            local path = os.tmpname()
            local f = assert(io.open(path, "w"))
            f:write('{"player1": {"name": "veloma-oct-2026", "cards": {"Paxos Gorehorn": 3, "Behemoth Khuyakine": 2, ')
            f:write(
                '"Tarok Beast": 3, "Spirit Shaman": 3, "Cabra Mauler": 3, "Boneclaw Raider": 2, "Endless Rage": 1, '
            )
            f:write('"Trial of Stone": 2, "Choice of Brutality": 1, "Raptor\'s Lift": 2, "Ymirian Rage": 1, ')
            f:write('"Adrenaline Rush": 3, "Cataclysmic Blast": 1, "Unstoppable Rush": 1, "Scout\'s Boots": 2}}, ')
            f:write('"player2": null}')
            f:close()
            local text = Game.set_seat_decks_file(path)
            os.remove(path)
            assert.truthy(text:find('"ok":true', 1, true), text)
            assert.are.same(veloma().cards, Game.SEAT_DECKS.player1.cards)
            assert.is_nil(Game.SEAT_DECKS.player2)
        end)
    end)

    describe("the opponent's view of a custom list (ruling 24: hidden)", function()
        it("AB.standard_deck reports no printed list for a seat on a custom list; the other seat as before", function()
            local saved = rawget(_G, "AB")
            local box = function(pk)
                return { "box card of " .. pk }, "box"
            end
            local fake = { standard_deck = box }
            _G.AB = fake -- luacheck: ignore 111
            local ok, err = pcall(function()
                Game.hide_custom_lists({ player2 = true })
                local l2, why = fake.standard_deck("player2")
                assert.is_nil(l2)
                assert.truthy(tostring(why):find("custom", 1, true), why)
                assert.are.same({ "box card of player1" }, (fake.standard_deck("player1")))
                -- a later game with no list: every seat reads the box list again; no second wrapper is stacked
                Game.hide_custom_lists({})
                assert.are.same({ "box card of player2" }, (fake.standard_deck("player2")))
                local w = fake.standard_deck
                Game.hide_custom_lists({ player1 = true })
                assert.are.equal(w, fake.standard_deck)
                assert.is_nil((fake.standard_deck("player1")))
            end)
            _G.AB = saved -- luacheck: ignore 111
            Game._custom_seats = {}
            assert(ok, err)
        end)

        it("Game.play_one hides the list of the seat that plays one, and only for that game", function()
            local saved = rawget(_G, "AB")
            local fake = {
                standard_deck = function(pk)
                    return { "box card of " .. pk }
                end,
            }
            _G.AB = fake -- luacheck: ignore 111
            local ok, err = pcall(function()
                Game.play_one({
                    seed = 3,
                    p1 = { seeker = "auric" },
                    p2 = { seeker = "thundersteps" },
                    decks = { player2 = veloma() },
                    max_ticks = 1,
                })
                assert.is_nil((fake.standard_deck("player2")))
                assert.are.same({ "box card of player1" }, (fake.standard_deck("player1")))
                Game.play_one({ seed = 3, p1 = { seeker = "auric" }, p2 = { seeker = "thundersteps" }, max_ticks = 1 })
                assert.are.same({ "box card of player2" }, (fake.standard_deck("player2")))
            end)
            _G.AB = saved -- luacheck: ignore 111
            Game._custom_seats = {}
            assert(ok, err)
        end)
    end)

    -- S322 (review: eight list units had no base scale and played on the world's 0.75" fallback base)
    describe("every unit of the community lists has its real base", function()
        it("Game.base_radius_of names a base for each unit card in community_decks.json", function()
            local f = assert(io.open("scripts/agent_bridge/community_decks.json", "r"))
            local text = f:read("*a")
            f:close()
            local data = Game.Intent.json_decode(text)
            local missing, n = {}, 0
            for key, lists in pairs(data) do
                if key ~= "_about" and type(lists) == "table" then
                    for _, list in pairs(lists) do
                        for name in pairs(type(list) == "table" and list.cards or {}) do
                            local cd = CARD_DB[name]
                            if cd and (cd.card_type == "unit" or cd.card_type == "seeker") then
                                n = n + 1
                                if not Game.base_radius_of(name) then
                                    missing[#missing + 1] = name
                                end
                            end
                        end
                    end
                end
            end
            table.sort(missing)
            assert.is_true(n > 20, "PRECONDITION: the lists' units read (" .. n .. ")")
            assert.are.same({}, missing)
        end)

        it(
            "the reinforcement units' scales are the Miniature Pool's (Masarin Deathsinger 1.2, Behemoth 2.4)",
            function()
                assert.are.equal(1.2 * Game.BASE_PER_SCALE, Game.base_radius_of("Masarin Deathsinger"))
                assert.are.equal(2.4 * Game.BASE_PER_SCALE, Game.base_radius_of("Behemoth Khuyakine"))
                assert.are.equal(1.8 * Game.BASE_PER_SCALE, Game.base_radius_of("Siro, Hand of Law"))
            end
        )
    end)
end)
