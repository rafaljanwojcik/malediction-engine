require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("bidding")

-- Known test cards with specific echo costs
local COST_1 = "Amulet of Vigor" -- echo_cost = 1
local COST_3 = "Adrenaline Rush" -- echo_cost = 3
local COST_4 = "Amblis Transposition" -- echo_cost = 4
local COST_25 = "Andravon" -- echo_cost = 25

---Helper: fill a player's hand with specific cards.
---@param player_key string
---@param cards string[]
local function set_hand(player_key, cards)
    State.players[player_key].hand = {}
    for _, c in ipairs(cards) do
        table.insert(State.players[player_key].hand, c)
    end
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Bidding", function()
    before_each(function()
        State.init()
        Events.reset()
        Combat.reset()
        State._decision_auto_resolver = nil
        Bidding._die_roll_fn = nil
    end)

    -- =========================================================
    -- Bid resolution
    -- =========================================================

    describe("_resolve_bid", function()
        it("higher cost wins as side a", function()
            local r = Bidding._resolve_bid(COST_25, COST_3)
            assert.are.equal("a", r.winner)
            assert.are.equal(25, r.cost_a)
            assert.are.equal(3, r.cost_b)
        end)

        it("higher cost wins as side b", function()
            local r = Bidding._resolve_bid(COST_1, COST_4)
            assert.are.equal("b", r.winner)
            assert.are.equal(1, r.cost_a)
            assert.are.equal(4, r.cost_b)
        end)

        it("equal costs result in tie", function()
            local r = Bidding._resolve_bid(COST_3, COST_3)
            assert.are.equal("tie", r.winner)
            assert.are.equal(3, r.cost_a)
            assert.are.equal(3, r.cost_b)
        end)

        it("missing card defaults to cost 0", function()
            local r = Bidding._resolve_bid("Nonexistent Card", COST_1)
            assert.are.equal("b", r.winner)
            assert.are.equal(0, r.cost_a)
            assert.are.equal(1, r.cost_b)
        end)
    end)

    -- =========================================================
    -- Banish card
    -- =========================================================

    describe("_banish_card", function()
        it("removes card from hand and adds to banish", function()
            set_hand("player1", { COST_1, COST_3, COST_4 })
            local ok = Bidding._banish_card("player1", COST_3)
            assert.is_true(ok)
            assert.are.equal(2, #State.players.player1.hand)
            assert.are.equal(1, #State.players.player1.banish)
            assert.are.equal(COST_3, State.players.player1.banish[1])
        end)

        it("fires on_card_banished event", function()
            set_hand("player1", { COST_1 })
            local fired = false
            Events.on("on_card_banished", function(data)
                fired = true
                assert.are.equal("player1", data.player_key)
                assert.are.equal(COST_1, data.card_name)
                assert.are.equal("bid", data.source)
            end)
            Bidding._banish_card("player1", COST_1)
            assert.is_true(fired)
        end)

        it("returns false if card not in hand", function()
            set_hand("player1", { COST_1 })
            local ok = Bidding._banish_card("player1", COST_25)
            assert.is_false(ok)
            assert.are.equal(1, #State.players.player1.hand)
        end)
    end)

    -- =========================================================
    -- Initiative Bid
    -- =========================================================

    describe("start_initiative_bid", function()
        before_each(function()
            State.initiative = "player1"
            set_hand("player1", { COST_1, COST_3, COST_4 })
            set_hand("player2", { COST_1, COST_3, COST_25 })
        end)

        describe("challenger passes", function()
            it("does not change initiative", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return "pass"
                    end
                end
                local done = false
                Bidding.start_initiative_bid(function()
                    done = true
                end)
                assert.is_true(done)
                assert.are.equal("player1", State.initiative)
            end)

            it("does not banish any cards", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return "pass"
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal(0, #State.players.player1.banish)
                assert.are.equal(0, #State.players.player2.banish)
            end)

            it("fires callback", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return "pass"
                    end
                end
                local done = false
                Bidding.start_initiative_bid(function()
                    done = true
                end)
                assert.is_true(done)
            end)
        end)

        describe("holder forfeits", function()
            it("transfers initiative to challenger", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25
                    elseif d.type == "initiative_bid_holder" then
                        return "forfeit"
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal("player2", State.initiative)
            end)

            it("banishes challenger card only", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25
                    elseif d.type == "initiative_bid_holder" then
                        return "forfeit"
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal(1, #State.players.player2.banish)
                assert.are.equal(0, #State.players.player1.banish)
            end)

            it("holder hand is unchanged", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25
                    elseif d.type == "initiative_bid_holder" then
                        return "forfeit"
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal(3, #State.players.player1.hand)
            end)
        end)

        describe("contest", function()
            it("higher cost challenger wins", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25 -- cost 25
                    elseif d.type == "initiative_bid_holder" then
                        return COST_3 -- cost 3
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal("player2", State.initiative)
            end)

            it("higher cost holder retains initiative", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_1 -- cost 1
                    elseif d.type == "initiative_bid_holder" then
                        return COST_4 -- cost 4
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal("player1", State.initiative)
            end)

            it("tie goes to challenger", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_3
                    elseif d.type == "initiative_bid_holder" then
                        return COST_3
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal("player2", State.initiative)
            end)

            it("banishes both cards", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25
                    elseif d.type == "initiative_bid_holder" then
                        return COST_3
                    end
                end
                Bidding.start_initiative_bid(function() end)
                assert.are.equal(1, #State.players.player2.banish)
                assert.are.equal(1, #State.players.player1.banish)
            end)
        end)

        describe("on_initiative_changed event", function()
            it("fires when initiative transfers", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_25
                    elseif d.type == "initiative_bid_holder" then
                        return COST_1
                    end
                end
                local event_data = nil
                Events.on("on_initiative_changed", function(data)
                    event_data = data
                end)
                Bidding.start_initiative_bid(function() end)
                assert.is_not_nil(event_data)
                assert.are.equal("player1", event_data.old_holder)
                assert.are.equal("player2", event_data.new_holder)
            end)

            it("does not fire when holder retains", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "initiative_bid_challenger" then
                        return COST_1
                    elseif d.type == "initiative_bid_holder" then
                        return COST_25
                    end
                end
                -- Give holder a card with cost 25
                set_hand("player1", { COST_1, COST_3, COST_25 })
                local fired = false
                Events.on("on_initiative_changed", function()
                    fired = true
                end)
                Bidding.start_initiative_bid(function() end)
                assert.is_false(fired)
            end)
        end)
    end)

    -- =========================================================
    -- Setup Bid
    -- =========================================================

    describe("start_setup_bid", function()
        before_each(function()
            set_hand("player1", { COST_1, COST_3, COST_4, COST_25 })
            set_hand("player2", { COST_1, COST_3, COST_4, COST_25 })
        end)

        describe("winner chooses", function()
            it("winner picks deployment zone, loser gets initiative", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_25 -- p1 wins
                        else
                            return COST_1
                        end
                    elseif d.type == "setup_bid_choice" then
                        return "deployment_zone"
                    elseif d.type == "deployment_zone_choice" then
                        return 1
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal("player2", State.initiative) -- loser gets initiative
                assert.are.equal(1, State.deployment_zone.player1) -- winner picked zone 1
                assert.are.equal(4, State.deployment_zone.player2) -- diagonal opposite
            end)

            it("winner picks initiative, loser picks zone", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_25
                        else
                            return COST_1
                        end
                    elseif d.type == "setup_bid_choice" then
                        return "initiative"
                    elseif d.type == "deployment_zone_choice" then
                        return 2
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal("player1", State.initiative) -- winner chose initiative
                assert.are.equal(2, State.deployment_zone.player2) -- loser picked zone 2
                assert.are.equal(3, State.deployment_zone.player1) -- diagonal opposite
            end)

            it("prompts the correct player for zone choice", function()
                local zone_chooser = nil
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_25
                        else
                            return COST_1
                        end
                    elseif d.type == "setup_bid_choice" then
                        return "deployment_zone"
                    elseif d.type == "deployment_zone_choice" then
                        zone_chooser = d.player_key
                        return 1
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal("player1", zone_chooser) -- winner chose zone
            end)

            it("player2 wins when they bid higher", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_1
                        else
                            return COST_25
                        end
                    elseif d.type == "setup_bid_choice" then
                        assert.are.equal("player2", d.player_key)
                        return "deployment_zone"
                    elseif d.type == "deployment_zone_choice" then
                        return 1
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal("player1", State.initiative) -- loser
            end)
        end)

        describe("tie resolution", function()
            it("resolves tie via die roll", function()
                local roll_idx = 0
                local rolls = { 15, 5 } -- player1 wins tiebreak
                Bidding._die_roll_fn = function()
                    roll_idx = roll_idx + 1
                    return rolls[roll_idx]
                end
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        return COST_3 -- both bid same cost → tie
                    elseif d.type == "setup_bid_choice" then
                        return "initiative"
                    elseif d.type == "deployment_zone_choice" then
                        return 1
                    end
                end
                Bidding.start_setup_bid(function() end)
                -- player1 won tiebreak, chose initiative
                assert.are.equal("player1", State.initiative)
            end)

            it("re-rolls on die tie", function()
                local roll_idx = 0
                local rolls = { 10, 10, 3, 18 } -- first pair ties, second pair: p2 wins
                Bidding._die_roll_fn = function()
                    roll_idx = roll_idx + 1
                    return rolls[roll_idx]
                end
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        return COST_3
                    elseif d.type == "setup_bid_choice" then
                        assert.are.equal("player2", d.player_key)
                        return "deployment_zone"
                    elseif d.type == "deployment_zone_choice" then
                        return 2
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal(4, roll_idx) -- used all 4 rolls
            end)

            -- Theatrical tiebreak: players physically roll their own dice.
            -- The `setup_bid_tiebreak_roll` decision carries no button; the
            -- UI starts Combat.await_player_roll which resolves the decision
            -- with the rolled value once the die rests. BOTH players are
            -- always prompted in turn -- hot seat means one human rolling
            -- both dice, and State.hot_seat == false means TWO seated humans,
            -- so there is a person to roll pk2's die either way.
            --
            -- This used to branch on State.hot_seat, auto-rolling pk2 via
            -- Combat.roll_die in the else. That branch was written for "no
            -- human opponent" (Stage 3 bot play) and was dead code while
            -- hot_seat was pinned true; once a real writer made false
            -- reachable it started routing a genuine second human down the
            -- no-human-opponent path, stealing their die roll.
            describe("theatrical roll prompt", function()
                local original_roll_die, original_await
                before_each(function()
                    Bidding._die_roll_fn = nil
                    original_roll_die = Combat.roll_die
                    original_await = Combat.await_player_roll
                end)
                after_each(function()
                    Combat.roll_die = original_roll_die
                    Combat.await_player_roll = original_await
                end)

                it("hot-seat: prompts each player to physically roll in turn", function()
                    State.hot_seat = true
                    local prompts = {}
                    -- Resolver returns the value the player "rolled" —
                    -- mirrors how UI_Decision will call State.resolve_decision(value)
                    -- after detecting the physical die coming to rest.
                    local queued_values = { 15, 5 }
                    State._decision_auto_resolver = function(d)
                        if d.type == "setup_bid_tiebreak_roll" then
                            table.insert(prompts, { pk = d.player_key, roll_for = d.context.roll_for })
                            return queued_values[#prompts]
                        end
                    end
                    local winner
                    Bidding._setup_bid_tiebreak("player1", "player2", function(w)
                        winner = w
                    end)
                    assert.are.equal(2, #prompts)
                    assert.are.equal("player1", prompts[1].pk)
                    assert.are.equal("player1", prompts[1].roll_for)
                    assert.are.equal("player2", prompts[2].pk)
                    assert.are.equal("player2", prompts[2].roll_for)
                    assert.are.equal("player1", winner)
                end)

                it("two seated humans (hot_seat false): pk2 is PROMPTED to roll, never engine-rolled", function()
                    -- hot_seat == false means two humans are seated, so the
                    -- second player rolls their own die exactly like in hot
                    -- seat. Engine-rolling it here takes the die out of a
                    -- present human's hands.
                    State.hot_seat = false
                    local auto_rolls = {}
                    Combat.roll_die = function(pk, cb)
                        table.insert(auto_rolls, pk)
                        cb(18)
                    end
                    local prompts = {}
                    local queued_values = { 7, 12 } -- p2 rolls higher
                    State._decision_auto_resolver = function(d)
                        if d.type == "setup_bid_tiebreak_roll" then
                            table.insert(prompts, { pk = d.player_key, roll_for = d.context.roll_for })
                            return queued_values[#prompts]
                        end
                    end
                    local winner
                    Bidding._setup_bid_tiebreak("player1", "player2", function(w)
                        winner = w
                    end)
                    assert.are.equal(2, #prompts, "the second human must get their own roll prompt")
                    assert.are.equal("player1", prompts[1].pk)
                    assert.are.equal("player2", prompts[2].pk)
                    assert.are.equal("player2", prompts[2].roll_for)
                    assert.are.same({}, auto_rolls, "Combat.roll_die must not roll for a seated human")
                    -- The winner follows the PROMPTED values (7 vs 12), not
                    -- the auto-rolled 18 -- proof the branch is really gone.
                    assert.are.equal("player2", winner)
                end)

                it("hot-seat: re-prompts on tied physical rolls", function()
                    State.hot_seat = true
                    local queued = { 10, 10, 7, 20 } -- tie, then p2 wins
                    local idx = 0
                    State._decision_auto_resolver = function(d)
                        if d.type == "setup_bid_tiebreak_roll" then
                            idx = idx + 1
                            return queued[idx]
                        end
                    end
                    local winner
                    Bidding._setup_bid_tiebreak("player1", "player2", function(w)
                        winner = w
                    end)
                    assert.are.equal(4, idx) -- 2 rounds × 2 rolls
                    assert.are.equal("player2", winner)
                end)

                it("_die_roll_fn hook bypasses the prompt (test fast-path)", function()
                    State.hot_seat = true
                    local rolls = { 15, 5 }
                    local i = 0
                    Bidding._die_roll_fn = function()
                        i = i + 1
                        return rolls[i]
                    end
                    local prompt_count = 0
                    State._decision_auto_resolver = function(d)
                        if d.type == "setup_bid_tiebreak_roll" then
                            prompt_count = prompt_count + 1
                            return 0
                        end
                    end
                    local winner
                    Bidding._setup_bid_tiebreak("player1", "player2", function(w)
                        winner = w
                    end)
                    assert.are.equal(0, prompt_count) -- hook skips the prompt
                    assert.are.equal("player1", winner)
                end)

                it("announces each roll via printToAll", function()
                    State.hot_seat = true
                    local announcements = {}
                    local original_print = _G.printToAll
                    _G.printToAll = function(msg, _color)
                        table.insert(announcements, msg)
                    end
                    local queued = { 15, 5 }
                    local idx = 0
                    State._decision_auto_resolver = function(d)
                        if d.type == "setup_bid_tiebreak_roll" then
                            idx = idx + 1
                            return queued[idx]
                        end
                    end
                    Bidding._setup_bid_tiebreak("player1", "player2", function() end)
                    _G.printToAll = original_print
                    assert.are.equal(2, #announcements)
                    assert.is_truthy(announcements[1]:find("15"))
                    assert.is_truthy(announcements[2]:find("5"))
                end)
            end)
        end)

        -- S25 Stage B: the tiebreak flow was generalised into a public
        -- roll_off() so Placement can reuse it for the D2 terrain-order roll
        -- (game_rules.md:73). _setup_bid_tiebreak is now a thin wrapper --
        -- every spec above this line covers the wrapper, these cover the
        -- parts that only the generalised entry point exposes.
        describe("roll_off (generalised)", function()
            it("is a public entry point taking an opts table", function()
                local rolls = { 4, 19 }
                local i = 0
                Bidding._die_roll_fn = function()
                    i = i + 1
                    return rolls[i]
                end
                local winner
                Bidding.roll_off("player1", "player2", {}, function(w)
                    winner = w
                end)
                assert.are.equal("player2", winner)
            end)

            it("tolerates a nil opts table", function()
                local rolls = { 19, 4 }
                local i = 0
                Bidding._die_roll_fn = function()
                    i = i + 1
                    return rolls[i]
                end
                local winner
                Bidding.roll_off("player1", "player2", nil, function(w)
                    winner = w
                end)
                assert.are.equal("player1", winner)
            end)

            it("re-rolls on a tie and keeps the label across the re-roll", function()
                local queued = { 8, 8, 3, 14 }
                local idx = 0
                local prompts = {}
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid_tiebreak_roll" then
                        idx = idx + 1
                        table.insert(prompts, d.player_key)
                        return queued[idx]
                    end
                end
                local msgs = {}
                local saved = _G.printToAll
                _G.printToAll = function(m) -- luacheck: ignore 122
                    table.insert(msgs, tostring(m))
                end
                local winner
                Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function(w)
                    winner = w
                end)
                _G.printToAll = saved -- luacheck: ignore 122
                assert.are.equal(4, idx)
                assert.are.equal("player2", winner)
                assert.are.equal(4, #msgs)
                for _, m in ipairs(msgs) do
                    assert.is_truthy(m:find("TERRAIN ORDER"), "label missing from: " .. m)
                end
            end)

            -- The roll decision type is FIXED, deliberately. roll_off used to
            -- take an `opts.decision_type` override; nothing ever passed a
            -- value other than the default, and a genuinely different one was
            -- a silent game-freeze: per contract G4 a new decision type needs a
            -- `UI_Decision._show_<type>` plus a `UI_Decision.show` branch, and
            -- without them `show` returns false, main.lua's _on_pending_decision
            -- treats that as a refusal (G1), the roll callback never runs and
            -- placement never begins. `context.label` is what discriminates one
            -- roll-off from another. This test exists to keep the knob deleted.
            it("always raises the canonical roll decision type", function()
                local seen = {}
                local rolls = { 12, 3 }
                local i = 0
                State._decision_auto_resolver = function(d)
                    table.insert(seen, d.type)
                    i = i + 1
                    return rolls[i]
                end
                Bidding.roll_off(
                    "player1",
                    "player2",
                    { decision_type = "a_type_ui_cannot_render", label = "TERRAIN ORDER" },
                    function() end
                )
                assert.are.same({ "setup_bid_tiebreak_roll", "setup_bid_tiebreak_roll" }, seen)
            end)
        end)

        describe("banishment", function()
            it("banishes both bid cards", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_25
                        else
                            return COST_4
                        end
                    elseif d.type == "setup_bid_choice" then
                        return "initiative"
                    elseif d.type == "deployment_zone_choice" then
                        return 1
                    end
                end
                Bidding.start_setup_bid(function() end)
                assert.are.equal(1, #State.players.player1.banish)
                assert.are.equal(COST_25, State.players.player1.banish[1])
                assert.are.equal(1, #State.players.player2.banish)
                assert.are.equal(COST_4, State.players.player2.banish[1])
            end)

            it("reduces hand sizes by one each", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "setup_bid" then
                        if d.player_key == "player1" then
                            return COST_3
                        else
                            return COST_1
                        end
                    elseif d.type == "setup_bid_choice" then
                        return "initiative"
                    elseif d.type == "deployment_zone_choice" then
                        return 1
                    end
                end
                local p1_before = #State.players.player1.hand
                local p2_before = #State.players.player2.hand
                Bidding.start_setup_bid(function() end)
                assert.are.equal(p1_before - 1, #State.players.player1.hand)
                assert.are.equal(p2_before - 1, #State.players.player2.hand)
            end)
        end)
    end)

    -- =========================================================
    -- Mulligan
    -- =========================================================

    describe("mulligan", function()
        before_each(function()
            -- Fill deck with enough cards for multiple mulligans
            for _ = 1, 20 do
                table.insert(State.players.player1.deck, COST_1)
            end
        end)

        describe("keep immediately", function()
            it("draws 7 cards and keeps them", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(7, #State.players.player1.hand)
                assert.are.equal(13, #State.players.player1.deck)
            end)

            it("fires callback", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        return "keep"
                    end
                end
                local done = false
                Bidding.start_mulligan("player1", function()
                    done = true
                end)
                assert.is_true(done)
            end)
        end)

        describe("one mulligan", function()
            it("draws 6 cards after mulligan", function()
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count == 1 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(6, #State.players.player1.hand)
            end)

            it("returns cards to deck before redrawing", function()
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count == 1 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                -- Started with 20, drew 7, returned 7, redrew 6
                -- deck should have 20 - 6 = 14
                assert.are.equal(14, #State.players.player1.deck)
            end)

            it("total cards in deck + hand remains consistent", function()
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count == 1 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                local total = #State.players.player1.hand + #State.players.player1.deck
                assert.are.equal(20, total)
            end)
        end)

        describe("multiple mulligans", function()
            it("2 mulligans → 5 cards", function()
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count <= 2 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(5, #State.players.player1.hand)
            end)

            it("3 mulligans → 4 cards", function()
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count <= 3 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(4, #State.players.player1.hand)
            end)

            it("card integrity maintained across mulligans", function()
                -- Use distinct card names to verify integrity
                State.players.player1.deck = {}
                for i = 1, 20 do
                    table.insert(State.players.player1.deck, "Card_" .. i)
                end
                local mulligan_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        mulligan_count = mulligan_count + 1
                        if mulligan_count <= 2 then
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                local total = #State.players.player1.hand + #State.players.player1.deck
                assert.are.equal(20, total)
            end)
        end)

        describe("max cap", function()
            it("5 mulligans → 2 cards, auto-keeps", function()
                local decision_count = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        decision_count = decision_count + 1
                        return "mulligan"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(2, #State.players.player1.hand)
                -- Should have been prompted 5 times (mulligans 0-4), then auto-kept at 5
                assert.are.equal(5, decision_count)
            end)

            it("no prompt when at max", function()
                -- With 7 - 6 = 1 card next draw, should still prompt (> 0)
                -- With 7 - 7 = 0 cards, should NOT prompt (cap or ≤ 0)
                local prompts = {}
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        table.insert(prompts, d.context.mulligan_count)
                        return "mulligan"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                -- Prompts at mulligan_count 0,1,2,3,4 (max 5 reached at count=5, auto-keep)
                assert.are.equal(5, #prompts)
                -- Verify no prompt at count 5 or higher
                for _, mc in ipairs(prompts) do
                    assert.is_true(mc < Config.MAX_MULLIGANS)
                end
            end)
        end)

        -- =============================================================
        -- Reload resume.
        --
        -- Under the S25 Stage B setup order a mid-setup reload re-raises
        -- setup_ready (pending_decision is not serialized) →
        -- Setup.commit_start_game → Phases.start_game, which re-runs the whole
        -- mulligan/bid chain against a hand that was ALREADY dealt and came
        -- back with the save. _mulligan_round(pk, 0, cb) used to draw
        -- STARTING_HAND_SIZE unconditionally, so the resume dealt a second full
        -- hand (7 restored + 7 drawn) and moved seven more physical cards into
        -- the hand zone.
        -- =============================================================
        describe("resume after a reload", function()
            local function dealt_hand(n)
                local cards = {}
                for _ = 1, n do
                    table.insert(cards, COST_1)
                end
                set_hand("player1", cards)
            end

            it("does not deal a second hand over one that is already dealt", function()
                dealt_hand(Config.STARTING_HAND_SIZE)
                local deck_before = #State.players.player1.deck
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(7, #State.players.player1.hand, "the resume dealt a SECOND hand")
                assert.are.equal(deck_before, #State.players.player1.deck, "the resume drew from the deck")
            end)

            it("still offers the keep/mulligan prompt and still calls back", function()
                dealt_hand(Config.STARTING_HAND_SIZE)
                local prompts = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        prompts = prompts + 1
                        return "keep"
                    end
                end
                local done = false
                Bidding.start_mulligan("player1", function()
                    done = true
                end)
                assert.are.equal(1, prompts, "the resume must not skip the player's own decision")
                assert.is_true(done)
            end)

            -- The hand size IS the counter: after k mulligans the hand holds
            -- STARTING_HAND_SIZE - k. Recovering k from it means the resume does
            -- not refund mulligans the player already spent -- and, more
            -- concretely, does not let a player who had mulliganed down to 5
            -- redraw 6.
            it("resumes the ladder from the restored hand size", function()
                dealt_hand(5) -- 7 - 2 == two mulligans already spent
                local seen_count
                local n = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        n = n + 1
                        if n == 1 then
                            seen_count = d.context.mulligan_count
                            return "mulligan"
                        end
                        return "keep"
                    end
                end
                Bidding.start_mulligan("player1", function() end)
                assert.are.equal(2, seen_count, "the resume refunded mulligans the player had already spent")
                assert.are.equal(4, #State.players.player1.hand, "the third mulligan draws 7 - 3 = 4")
            end)

            it("auto-keeps when the restored hand is already at the mulligan cap", function()
                dealt_hand(Config.STARTING_HAND_SIZE - Config.MAX_MULLIGANS)
                local prompts = 0
                State._decision_auto_resolver = function(d)
                    if d.type == "mulligan" then
                        prompts = prompts + 1
                        return "mulligan"
                    end
                end
                local done = false
                Bidding.start_mulligan("player1", function()
                    done = true
                end)
                assert.are.equal(0, prompts, "a hand at the cap has no mulligans left to offer")
                assert.is_true(done)
                assert.are.equal(2, #State.players.player1.hand)
            end)
        end)
    end)

    -- =========================================================
    -- Pre-game integration (mulligan → setup bid → deploy)
    -- =========================================================

    describe("pre-game integration", function()
        before_each(function()
            -- Fill both decks
            for _ = 1, 20 do
                table.insert(State.players.player1.deck, COST_1)
                table.insert(State.players.player2.deck, COST_3)
            end
        end)

        it("full flow reaches deploy phase", function()
            State._decision_auto_resolver = function(d)
                if d.type == "mulligan" then
                    return "keep"
                elseif d.type == "setup_bid" then
                    if d.player_key == "player1" then
                        return COST_1
                    else
                        return COST_3
                    end
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            Phases.start_game()
            assert.are.equal("deploy", State.current_phase)
        end)

        it("both players have hands after mulligan", function()
            State._decision_auto_resolver = function(d)
                if d.type == "mulligan" then
                    return "keep"
                elseif d.type == "setup_bid" then
                    if d.player_key == "player1" then
                        return COST_1
                    else
                        return COST_3
                    end
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            Phases.start_game()
            -- Both drew 7, then each lost 1 to setup bid
            assert.are.equal(6, #State.players.player1.hand)
            assert.are.equal(6, #State.players.player2.hand)
        end)

        it("initiative is set after setup bid", function()
            State._decision_auto_resolver = function(d)
                if d.type == "mulligan" then
                    return "keep"
                elseif d.type == "setup_bid" then
                    if d.player_key == "player1" then
                        return COST_1
                    else
                        return COST_3
                    end
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            Phases.start_game()
            -- Player2 won setup bid (cost 3 > 1) and chose initiative
            assert.are.equal("player2", State.initiative)
        end)

        it("deployment zone is set after setup bid", function()
            State._decision_auto_resolver = function(d)
                if d.type == "mulligan" then
                    return "keep"
                elseif d.type == "setup_bid" then
                    if d.player_key == "player1" then
                        return COST_1
                    else
                        return COST_3
                    end
                elseif d.type == "setup_bid_choice" then
                    return "deployment_zone"
                elseif d.type == "deployment_zone_choice" then
                    return 2
                end
            end
            Phases.start_game()
            assert.is_not_nil(State.deployment_zone)
            -- Winner (player2) chose zone, loser gets initiative
            assert.are.equal("player1", State.initiative)
        end)
    end)

    -- =========================================================
    -- Legacy save shape: State.deployment_zone as a bare integer
    -- =========================================================

    -- Builds before the per-player table wrote `State.deployment_zone = zone_id`.
    -- `x = x or {}` keeps a number (it is truthy) and the very next line throws
    -- "attempt to index a number value". setup.lua's writer was switched to a
    -- `type(...) ~= "table"` test; these pin the two writers in bidding.lua to
    -- the same form so the pair cannot drift. Bridge._zone_id_for still reads
    -- the old shape, which is exactly the population that reaches here.
    describe("legacy bare-integer deployment_zone", function()
        local function resolver(winner_choice)
            return function(d)
                if d.type == "setup_bid" then
                    return (d.player_key == "player1") and COST_1 or COST_3
                elseif d.type == "setup_bid_choice" then
                    return winner_choice
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
        end

        before_each(function()
            set_hand("player1", { COST_1 })
            set_hand("player2", { COST_3 })
            -- The legacy value. Player2 wins the bid (3 > 1) either way.
            State.deployment_zone = 3
        end)

        it("survives the winner taking initiative (loser picks the corner)", function()
            State._decision_auto_resolver = resolver("initiative")
            Bidding.start_setup_bid(function() end)
            assert.are.equal("table", type(State.deployment_zone))
            assert.are.equal(1, State.deployment_zone.player1)
            assert.are.equal(4, State.deployment_zone.player2)
        end)

        it("survives the winner taking the corner", function()
            State._decision_auto_resolver = resolver("deployment_zone")
            Bidding.start_setup_bid(function() end)
            assert.are.equal("table", type(State.deployment_zone))
            assert.are.equal(1, State.deployment_zone.player2)
            assert.are.equal(4, State.deployment_zone.player1)
        end)
    end)

    -- =========================================================
    -- Refresh integration (initiative bid during refresh)
    -- =========================================================

    describe("refresh integration", function()
        before_each(function()
            State.current_phase = "end_phase"
            State.round = 1
            State.initiative = "player1"
            -- Fill decks for draw
            for _ = 1, 10 do
                table.insert(State.players.player1.deck, COST_1)
                table.insert(State.players.player2.deck, COST_3)
            end
        end)

        it("initiative bid fires during refresh after draw", function()
            local bid_fired = false
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    bid_fired = true
                    -- Verify draw already happened (2 cards per player)
                    assert.are.equal(2, #State.players.player1.hand)
                    return "pass"
                end
            end
            Phases.advance() -- end_phase → refresh
            assert.is_true(bid_fired)
        end)

        it("initiative can change during refresh", function()
            -- Give player2 a hand card for bidding after draw
            set_hand("player2", { COST_25 })
            set_hand("player1", { COST_1 })
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    return COST_25 -- challenger (p2) bids high
                elseif d.type == "initiative_bid_holder" then
                    return COST_1 -- holder (p1) bids low
                end
            end
            Phases.advance()
            assert.are.equal("player2", State.initiative)
        end)

        it("draw precedes bid", function()
            local draw_count_at_bid = nil
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    draw_count_at_bid = #State.players.player2.hand
                    return "pass"
                end
            end
            Phases.advance()
            -- Player2 had 0 hand cards, drew 2 during refresh
            assert.are.equal(2, draw_count_at_bid)
        end)
    end)
end)

-- =========================================================
-- S25 Stage C (D12): the blind bid.
--
-- game_rules.md:102 and :117 -- "place one card face-down. Reveal
-- simultaneously."
--
-- SIBLING describe rather than a nested one: this block installs a fake
-- _G.Bridge, which the describe("Bidding") block above deliberately leaves
-- unset (its assertions are about the logical hand/banish lists, and a Bridge
-- whose get_bid_card returns nothing is closer to that than a partial one).
-- Keeping it separate means neither block can silently change what the other
-- measures.
-- =========================================================

describe("Bidding blind bid (S25 Stage C: D12)", function()
    local COST_1_D12 = "Amulet of Vigor" -- echo_cost = 1
    local COST_25_D12 = "Andravon" -- echo_cost = 25

    local calls

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        Combat.reset()
        State._decision_auto_resolver = nil
        Bidding._die_roll_fn = nil
        calls = {}
        -- A Bridge that records the ORDER of the calls that matter. The
        -- banish has two halves and they are timed differently, so both are on
        -- the log: "banish:<pk>" is the LOGICAL half (hand -> banish list) and
        -- "physical:<pk>" is the card actually flying to the pile.
        --
        -- get_bid_card must return a real object, not nil: it is the only thing
        -- gating Bridge.banish_bid_card, so nil would make every "the card did
        -- not fly yet" assertion vacuously true.
        _G.Bridge = {
            reveal_bid_cards = function()
                table.insert(calls, "reveal")
                return 2
            end,
            get_bid_card = function(pk)
                return { _pk = pk }
            end,
            banish_bid_card = function(pk)
                table.insert(calls, "physical:" .. tostring(pk))
            end,
            show_deployment_zones = function() end,
        }
        local real_resolve = Bidding._resolve_bid
        Bidding._resolve_bid = function(a, b)
            table.insert(calls, "resolve")
            return real_resolve(a, b)
        end
        local real_banish = Bidding._banish_card
        Bidding._banish_card = function(pk, card)
            table.insert(calls, "banish:" .. tostring(pk))
            return real_banish(pk, card)
        end
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    ---Index of the first occurrence of `want` in the call log, or nil.
    ---@param want string
    ---@return integer|nil
    local function at(want)
        for i, c in ipairs(calls) do
            if c == want then
                return i
            end
        end
        return nil
    end

    describe("the setup bid reveals both cards before comparing or banishing", function()
        before_each(function()
            State.players.player1.hand = { COST_25_D12, COST_1_D12 }
            State.players.player2.hand = { COST_1_D12, COST_25_D12 }
            State._decision_auto_resolver = function(d)
                if d.type == "setup_bid" then
                    return (d.player_key == "player1") and COST_25_D12 or COST_1_D12
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
        end)

        it("calls Bridge.reveal_bid_cards at all", function()
            Bidding.start_setup_bid(function() end)
            assert.is_truthy(
                at("reveal"),
                "nothing revealed the two face-down cards -- Bridge.banish_bid_card flips face-up and "
                    .. "setPositionSmooth's in consecutive statements, so the comparison is never seen"
            )
        end)

        it("reveals BEFORE the comparison", function()
            Bidding.start_setup_bid(function() end)
            assert.is_truthy(at("reveal"), "no reveal happened at all")
            assert.is_true(at("reveal") < at("resolve"), "the bid was resolved before either card was turned over")
        end)

        it("reveals BEFORE either card is banished", function()
            Bidding.start_setup_bid(function() end)
            assert.is_truthy(at("reveal"), "no reveal happened at all")
            assert.is_true(
                at("reveal") < at("banish:player1"),
                "player1 card was struck from the hand before it was ever turned face-up in place"
            )
            assert.is_true(at("reveal") < at("banish:player2"), "same for the player2 card")
            -- The half that is actually visible: Bridge.banish_bid_card is the
            -- fly-away, and it must never precede the flip.
            assert.is_true(
                at("reveal") < at("physical:player1"),
                "player1 card flew to the banish pile before it was ever turned face-up in place"
            )
            assert.is_true(at("reveal") < at("physical:player2"), "same for the player2 card")
        end)

        it("reveals exactly once -- it is not re-fired per card", function()
            Bidding.start_setup_bid(function() end)
            local n = 0
            for _, c in ipairs(calls) do
                if c == "reveal" then
                    n = n + 1
                end
            end
            assert.are.equal(1, n)
        end)
    end)

    describe("the initiative-bid contest reveals both cards before comparing", function()
        before_each(function()
            State.initiative = "player1"
            State.players.player1.hand = { COST_25_D12 }
            State.players.player2.hand = { COST_1_D12 }
        end)

        it("reveals before resolving and before either banish", function()
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    return COST_1_D12
                elseif d.type == "initiative_bid_holder" then
                    return COST_25_D12
                end
            end
            Bidding.start_initiative_bid(function() end)
            assert.is_truthy(at("reveal"), "the contest branch never reveals -- same leak as the setup bid")
            assert.is_true(at("reveal") < at("resolve"), "resolved before the cards were turned over")
            assert.is_true(at("reveal") < at("banish:player2"), "the challenger card left the hand un-revealed")
            assert.is_true(at("reveal") < at("banish:player1"), "the holder card left the hand un-revealed")
            assert.is_true(at("reveal") < at("physical:player2"), "the challenger card flew away un-revealed")
            assert.is_true(at("reveal") < at("physical:player1"), "the holder card flew away un-revealed")
        end)
    end)

    describe("the holder prompt is not told what the challenger bid", function()
        local function run_contest(holder_answer, capture)
            State.initiative = "player1"
            State.players.player1.hand = { COST_25_D12 }
            State.players.player2.hand = { COST_1_D12 }
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    return COST_1_D12
                elseif d.type == "initiative_bid_holder" then
                    if capture then
                        capture(d)
                    end
                    return holder_answer
                end
            end
            Bidding.start_initiative_bid(function() end)
        end

        it("the initiative_bid_holder decision carries NO challenger_card in its context", function()
            -- THE HARD RULES VIOLATION. game_rules.md:102 / :117 say the bid is
            -- face-down and revealed simultaneously; the holder prompt used to
            -- print the challenger card NAME, which is strictly worse than the
            -- physical leak because a player cannot avoid it by not looking at
            -- the table.
            local ctx = nil
            run_contest("forfeit", function(d)
                ctx = d.context
            end)
            assert.is_not_nil(ctx, "the holder was never prompted")
            assert.is_nil(
                ctx.challenger_card,
                "the holder decision context still names the face-down challenger card -- ui.lua prints it"
            )
        end)

        it("still names WHO the challenger is, which is public information", function()
            local ctx = nil
            run_contest("forfeit", function(d)
                ctx = d.context
            end)
            assert.are.equal("player2", ctx.challenger)
        end)

        it("the forfeit path still banishes the right card, which the engine knows by closure", function()
            -- Proof the context field was PROMPT decoration only: dropping it
            -- must not disturb the resolution, which reads the challenger card
            -- from the enclosing local.
            run_contest("forfeit", nil)
            assert.are.same({ COST_1_D12 }, State.players.player2.banish)
            assert.are.equal("player2", State.initiative)
        end)
    end)

    -- =====================================================================
    -- The reveal has to be separated from the PRESENTATION by real TIME.
    --
    -- Statement order is not enough and the sibling describes above cannot
    -- see the difference. `Bridge.reveal_bid_cards()` and the fly-away after it
    -- ran in the SAME synchronous frame, and `Bridge.banish_bid_card` itself
    -- issues setPositionSmooth and setRotation in consecutive statements. TTS
    -- renders once, after the whole call chain returns — so the shipped code
    -- was pixel-for-pixel identical to code with no reveal in it at all. The
    -- cards became face-up at the exact instant they started flying to the
    -- banish piles, which is the state the reveal was added to prevent.
    --
    -- A reviewer proved it by mutation: deleting BOTH reveal_bid_cards() call
    -- sites and swapping the two statements inside Bridge.banish_bid_card —
    -- zero rendered difference — still left the suite at 3506/5, and all five
    -- reds were tests that merely spy on whether reveal_bid_cards was CALLED.
    --
    -- WHAT WAITS AND WHAT DOES NOT. These tests used to assert that NOTHING
    -- happened in the reveal's own frame, including the initiative transfer.
    -- That over-shot: it shipped a live regression where the bid was over and
    -- the engine had not decided who won for the whole pause (1.5 s then)
    -- (`s25ui.blind_bid_holder_prompt`, 106/1/107). The line is logical vs
    -- presentational — see the "Bidding decides the bid before the pause"
    -- block at the bottom of this file, which owns the immediate half. These
    -- tests own the deferred half: the card flight and the next prompt.
    --
    -- `Wait.time` is replaced with a recorder here, which predates
    -- `_tts_mock.wait_time_defer` and is kept because these tests also read the
    -- scheduled DELAY back off the registration.
    -- =====================================================================

    describe("the reveal is separated from the resolution by real time", function()
        local scheduled

        before_each(function()
            scheduled = {}
            _G.Wait = {
                time = function(f, seconds)
                    table.insert(scheduled, { fn = f, seconds = seconds })
                end,
                frames = function(f)
                    if f then
                        f()
                    end
                end,
                condition = function(f)
                    if f then
                        f()
                    end
                end,
                stop = function() end,
            }
        end)

        ---Drive a setup bid to the moment both cards are on the table.
        ---@param on_done function
        local function run_setup_bid(on_done)
            State.players.player1.hand = { COST_25_D12, COST_1_D12 }
            State.players.player2.hand = { COST_1_D12, COST_25_D12 }
            State._decision_auto_resolver = function(d)
                if d.type == "setup_bid" then
                    return (d.player_key == "player1") and COST_25_D12 or COST_1_D12
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            Bidding.start_setup_bid(on_done)
        end

        ---Drive an initiative contest where the CHALLENGER outbids the holder,
        ---so the initiative transfer is observable.
        ---@param holder_answer string
        ---@param on_done function
        local function run_contest(holder_answer, on_done)
            State.initiative = "player1"
            State.players.player1.hand = { COST_1_D12 }
            State.players.player2.hand = { COST_25_D12 }
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    return COST_25_D12
                elseif d.type == "initiative_bid_holder" then
                    return holder_answer
                end
            end
            Bidding.start_initiative_bid(on_done)
        end

        describe("the setup bid", function()
            it("does not fly the cards away or advance in the reveal's own frame", function()
                local finished = 0
                run_setup_bid(function()
                    finished = finished + 1
                end)

                assert.is_truthy(at("reveal"), "nothing revealed the two face-down cards")
                assert.is_nil(
                    at("physical:player1"),
                    "the card started flying away in the reveal's own frame -- TTS renders once after the "
                        .. "whole call chain returns, so nobody ever sees the comparison they bid blind on"
                )
                assert.is_nil(at("physical:player2"), "same for the other card")
                assert.are.equal(0, finished, "the setup advanced past the bid before the reveal was visible")
            end)

            it("schedules the tail behind a pause the players can actually read the cards in", function()
                run_setup_bid(function() end)
                assert.are.equal(1, #scheduled, "no Wait.time separates the reveal from the presentation")
                assert.is_true(
                    (scheduled[1].seconds or 0) >= 1,
                    "the pause is under a second -- not long enough to read two card names off the table"
                )
            end)

            it("runs the deferred tail, exactly once, when the pause elapses", function()
                local finished = 0
                run_setup_bid(function()
                    finished = finished + 1
                end)
                -- Settled at the reveal, before the pause: the comparison and
                -- both banish lists.
                assert.is_truthy(at("resolve"), "the bid was not compared at the reveal")
                assert.are.same({ COST_25_D12 }, State.players.player1.banish)
                assert.are.same({ COST_1_D12 }, State.players.player2.banish)

                scheduled[1].fn()

                assert.is_truthy(at("physical:player1"), "the card never left the battlefield")
                assert.is_truthy(at("physical:player2"))
                assert.are.equal(1, finished, "the setup-bid callback did not fire exactly once")
            end)
        end)

        describe("the initiative contest", function()
            it("hands over initiative at the reveal, but keeps the cards and the next prompt back", function()
                local finished = 0
                run_contest(COST_1_D12, function()
                    finished = finished + 1
                end)

                assert.is_truthy(at("reveal"), "the contest branch never revealed")
                assert.is_truthy(at("resolve"), "the contest was not decided at the reveal")
                assert.are.equal(
                    "player2",
                    State.initiative,
                    "the challenger outbid 25 to 1, and the transfer sat inside the deferred tail -- for the "
                        .. "whole pause the engine had not decided who won"
                )
                assert.is_nil(at("physical:player2"), "the challenger card flew away in the reveal's own frame")
                assert.is_nil(at("physical:player1"), "same for the holder card")
                assert.are.equal(0, finished, "the round advanced before the players could see the cards")
            end)

            it("runs the deferred tail, exactly once, when the pause elapses", function()
                local finished = 0
                run_contest(COST_1_D12, function()
                    finished = finished + 1
                end)
                scheduled[1].fn()

                assert.is_truthy(at("physical:player1"), "the holder card never left the battlefield")
                assert.is_truthy(at("physical:player2"), "the challenger card never left the battlefield")
                assert.are.equal("player2", State.initiative, "the challenger outbid 25 to 1 and did not win")
                assert.are.equal(1, finished, "the initiative-bid callback did not fire exactly once")
            end)
        end)

        describe("the forfeit branch", function()
            -- The one path that never called reveal_bid_cards at all. Only the
            -- challenger's card exists, and it was flipped-and-flown in a
            -- single statement inside Bridge.banish_bid_card.
            -- game_rules.md:102 makes this presentation rather than a
            -- violation (one participant, one banished card, the identity
            -- becomes public anyway) -- but there is no reason for it to be
            -- the odd one out.
            it("reveals the single card that exists, and defers its flight like the others", function()
                local finished = 0
                run_contest("forfeit", function()
                    finished = finished + 1
                end)

                assert.is_truthy(at("reveal"), "the forfeit path still flips-and-flies in one statement")
                assert.is_nil(at("physical:player2"), "the card flew away in the reveal's own frame")
                assert.are.equal(0, finished)
                -- Decided at the reveal. A forfeit has nothing to compare, so
                -- there is nothing left for a pause to decide.
                assert.are.equal("player2", State.initiative, "the forfeit had not been applied yet")
                assert.are.same({ COST_25_D12 }, State.players.player2.banish)

                assert.are.equal(1, #scheduled, "the forfeit path scheduled no pause")
                scheduled[1].fn()

                assert.is_truthy(at("physical:player2"), "the card never left the battlefield")
                assert.are.equal(1, finished, "the forfeit callback did not fire exactly once")
            end)
        end)

        describe("the chat announcement", function()
            -- The chat line closes the rules-fidelity half (game_rules.md:102,
            -- :117 -- "reveal simultaneously") INDEPENDENTLY of render timing.
            -- It survives a headless VM, a player who looked away, and a Wait
            -- that never fires.
            local lines

            before_each(function()
                lines = {}
                _G.printToAll = function(msg)
                    table.insert(lines, tostring(msg))
                end
            end)

            ---@return string
            local function chat()
                return table.concat(lines, "\n")
            end

            it("names both cards and both echo costs", function()
                run_setup_bid(function() end)
                local text = chat()
                assert.is_truthy(text:find(COST_25_D12, 1, true), "the announcement does not name both cards: " .. text)
                assert.is_truthy(text:find(COST_1_D12, 1, true), "the announcement does not name both cards: " .. text)
                assert.is_truthy(text:find("25", 1, true), "the announcement does not carry the echo costs: " .. text)
            end)

            it("is emitted with the reveal, not with the deferred tail", function()
                -- A player who tabs away during the pause still gets the
                -- result; a Wait that never fires still leaves a record.
                run_setup_bid(function() end)
                assert.is_truthy(chat():find(COST_25_D12, 1, true), "the announcement waited for the pause to elapse")
            end)

            it("names the single card on the forfeit path", function()
                run_contest("forfeit", function() end)
                assert.is_truthy(chat():find(COST_25_D12, 1, true), "the forfeit path announced nothing")
            end)
        end)

        it("still completes when the VM has no Wait.time at all", function()
            -- G1: the callback fires exactly once on EVERY path, including the
            -- one where the pause cannot be scheduled.
            _G.Wait = {
                frames = function(f)
                    if f then
                        f()
                    end
                end,
                condition = function(f)
                    if f then
                        f()
                    end
                end,
                stop = function() end,
            }
            local finished = 0
            run_setup_bid(function()
                finished = finished + 1
            end)
            -- `resolve` is settled at the reveal now, so it proves nothing here
            -- -- the fallback is about the DEFERRED half arriving anyway.
            assert.is_truthy(at("physical:player1"), "with no Wait.time the tail was dropped on the floor")
            assert.is_truthy(at("physical:player2"))
            assert.are.equal(1, finished, "the callback did not fire exactly once")
        end)
    end)
end)

-- =========================================================================
-- The bid is DECIDED at the reveal. Only the PRESENTATION waits.
--
-- THE REGRESSION THIS BLOCK EXISTS FOR. The D12 reveal pause put the WHOLE
-- tail behind `Wait.time` -- including `State.initiative`, the
-- `on_initiative_changed` event and the hand/banish mutation. So for the pause
-- (~1.5 s then, 3 s since S98) the bid was over and the engine had not decided who won, and
-- every reader of `State.initiative` in that window got the stale holder. The
-- in-TTS suite caught it (106/1/107: `s25ui.blind_bid_holder_prompt`, "forfeit
-- hands initiative to the challenger", expected player2, actual player1) and
-- busted could not, because `spec/tts_mock.lua` ran `Wait.time` inline and
-- collapsed the pause to zero width.
--
-- Worse than stale: `State.pending_decision` is not serialized and TTS does not
-- serialize pending `Wait`s either, so a save inside that window came back with
-- the bid never resolved -- the result simply lost.
--
-- So these tests run with the mock's pause DEFERRED
-- (`_tts_mock.wait_time_defer`), which is the live VM's timing, and assert on
-- the world as it stands DURING the pause. Deliberately the mock's own
-- deferral rather than a hand-rolled `_G.Wait` recorder like the sibling block
-- above: that recorder is what let the mock stay blind for a whole session, and
-- a spec that never exercises the mock's deferred path cannot keep it honest.
-- =========================================================================

describe("Bidding decides the bid before the pause, not after it", function()
    local CHEAP = "Amulet of Vigor" -- echo_cost = 1
    local DEAR = "Andravon" -- echo_cost = 25

    local moved -- physical bid cards sent to a banish pile, in order

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        Combat.reset()
        State._decision_auto_resolver = nil
        Bidding._die_roll_fn = nil
        moved = {}
        _G.Bridge = {
            reveal_bid_cards = function()
                return 2
            end,
            -- A real object, so the PHYSICAL half of the banish is observable.
            -- Returning nil here (as the sibling block does) would make "the
            -- card did not fly during the pause" vacuously true.
            get_bid_card = function(pk)
                return { _pk = pk }
            end,
            banish_bid_card = function(pk)
                table.insert(moved, pk)
            end,
            show_deployment_zones = function() end,
        }
        -- The live VM's timing. Off by default in the mock; see tts_mock.lua.
        _tts_mock.wait_time_defer(true)
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    ---Drive an initiative bid to just past the holder's answer.
    ---@param holder_answer string "forfeit", or the holder's card
    ---@param on_done function
    local function run_initiative_bid(holder_answer, on_done)
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP }
        State.players.player2.hand = { DEAR }
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return DEAR
            elseif d.type == "initiative_bid_holder" then
                return holder_answer
            end
        end
        Bidding.start_initiative_bid(on_done)
    end

    describe("the mock can express the pause at all", function()
        -- If these two go red the rest of the block is measuring nothing: every
        -- assertion below is of the form "during the pause", and an inline
        -- Wait.time means there is no during.
        it("parks the reveal pause instead of running it inline", function()
            run_initiative_bid("forfeit", function() end)
            assert.are.equal(1, _tts_mock.wait_time_pending(), "the reveal pause was not deferred by the mock")
            assert.is_true(
                (_tts_mock.wait_time_seconds(1) or 0) >= 1,
                "the pause is under a second -- not long enough to read a card name off the table"
            )
        end)

        it("runs it inline again once the deferral is switched off", function()
            _tts_mock.wait_time_defer(false)
            local finished = 0
            run_initiative_bid("forfeit", function()
                finished = finished + 1
            end)
            assert.are.equal(0, _tts_mock.wait_time_pending(), "the inline default parked a callback")
            assert.are.equal(1, finished, "the inline default did not run the tail")
        end)
    end)

    describe("the forfeit branch", function()
        it("hands initiative to the challenger DURING the pause", function()
            -- The exact assertion s25ui.blind_bid_holder_prompt makes in TTS,
            -- one frame after the Forfeit button: expected player2, actual
            -- player1 while the transfer sat inside the deferred tail.
            run_initiative_bid("forfeit", function() end)
            assert.are.equal(1, _tts_mock.wait_time_pending(), "precondition: the pause is still pending")
            assert.are.equal(
                "player2",
                State.initiative,
                "the forfeit was decided the moment the card was revealed, but initiative sat inside the "
                    .. "deferred tail -- for the whole pause the engine had not decided who won"
            )
        end)

        it("fires on_initiative_changed DURING the pause", function()
            local seen = nil
            Events.on("on_initiative_changed", function(data)
                seen = data
            end)
            run_initiative_bid("forfeit", function() end)
            assert.is_not_nil(seen, "the event was deferred with the presentation")
            assert.are.equal("player1", seen.old_holder)
            assert.are.equal("player2", seen.new_holder)
            assert.are.equal("forfeit", seen.reason)
        end)

        it("settles the logical banish DURING the pause", function()
            run_initiative_bid("forfeit", function() end)
            assert.are.same({}, State.players.player2.hand, "the spent card was still in the challenger's hand")
            assert.are.same({ DEAR }, State.players.player2.banish, "the banish list had not been credited")
        end)

        it("holds the card's FLIGHT back until the pause elapses", function()
            run_initiative_bid("forfeit", function() end)
            assert.are.same({}, moved, "the card flew to the banish pile in the reveal's own frame")
            _tts_mock.wait_time_step()
            assert.are.same({ "player2" }, moved, "the card never left the battlefield")
        end)

        it("holds the flow continuation back, and runs it exactly once", function()
            local finished = 0
            run_initiative_bid("forfeit", function()
                finished = finished + 1
            end)
            assert.are.equal(0, finished, "the round advanced before the players could see the card")
            _tts_mock.wait_time_step()
            assert.are.equal(1, finished, "the callback did not fire exactly once")
            _tts_mock.wait_time_step()
            assert.are.equal(1, finished, "a second step re-ran the tail -- the one-shot guard is gone")
        end)
    end)

    describe("the contest branch", function()
        it("hands initiative to the winning challenger DURING the pause", function()
            run_initiative_bid(CHEAP, function() end) -- challenger bid 25 vs 1
            assert.are.equal(1, _tts_mock.wait_time_pending(), "precondition: the pause is still pending")
            assert.are.equal("player2", State.initiative, "the challenger outbid 25 to 1 and had not won yet")
        end)

        it("settles both logical banishes DURING the pause", function()
            run_initiative_bid(CHEAP, function() end)
            assert.are.same({ DEAR }, State.players.player2.banish, "the challenger card was not banished yet")
            assert.are.same({ CHEAP }, State.players.player1.banish, "the holder card was not banished yet")
            assert.are.same({}, moved, "both cards flew away in the reveal's own frame")
        end)

        it("leaves initiative alone DURING the pause when the holder outbids", function()
            -- The other half of the same claim: "decided at the reveal" has to
            -- mean the RIGHT answer immediately, not merely an early write.
            State.initiative = "player1"
            State.players.player1.hand = { DEAR }
            State.players.player2.hand = { CHEAP }
            local fired = false
            Events.on("on_initiative_changed", function()
                fired = true
            end)
            State._decision_auto_resolver = function(d)
                if d.type == "initiative_bid_challenger" then
                    return CHEAP
                elseif d.type == "initiative_bid_holder" then
                    return DEAR
                end
            end
            Bidding.start_initiative_bid(function() end)
            assert.are.equal("player1", State.initiative, "the holder bid 25 against 1 and lost initiative")
            assert.is_false(fired, "on_initiative_changed fired for a transfer that never happened")
        end)
    end)

    describe("the setup bid", function()
        ---@param on_done function
        local function run_setup_bid(on_done)
            State.players.player1.hand = { DEAR, CHEAP }
            State.players.player2.hand = { CHEAP, DEAR }
            State._decision_auto_resolver = function(d)
                if d.type == "setup_bid" then
                    return (d.player_key == "player1") and DEAR or CHEAP
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            Bidding.start_setup_bid(on_done)
        end

        it("settles both logical banishes DURING the pause", function()
            run_setup_bid(function() end)
            assert.are.equal(1, _tts_mock.wait_time_pending(), "precondition: the pause is still pending")
            assert.are.same({ DEAR }, State.players.player1.banish)
            assert.are.same({ CHEAP }, State.players.player2.banish)
            assert.are.equal(1, #State.players.player1.hand, "the spent card was still in hand")
        end)

        it("holds the winner's own prompt back until the pause elapses", function()
            -- The flow continuation is the ONE thing that must still wait: a
            -- prompt painted over the reveal makes the pause pointless.
            local prompts = {}
            State._decision_auto_resolver = function(d)
                table.insert(prompts, d.type)
                if d.type == "setup_bid" then
                    return (d.player_key == "player1") and DEAR or CHEAP
                elseif d.type == "setup_bid_choice" then
                    return "initiative"
                elseif d.type == "deployment_zone_choice" then
                    return 1
                end
            end
            State.players.player1.hand = { DEAR, CHEAP }
            State.players.player2.hand = { CHEAP, DEAR }
            local finished = 0
            Bidding.start_setup_bid(function()
                finished = finished + 1
            end)
            assert.are.same({ "setup_bid", "setup_bid" }, prompts, "the winner was prompted over the reveal")
            assert.are.same({}, moved, "the cards flew away in the reveal's own frame")
            assert.are.equal(0, finished)

            _tts_mock.wait_time_step()
            assert.are.same({ "player1", "player2" }, moved, "the cards never left the battlefield")
            assert.are.equal("player1", State.initiative, "the winner's choice never resolved")
            assert.are.equal(1, finished, "the setup-bid callback did not fire exactly once")
        end)
    end)
end)

-- =========================================================================
-- S27-D4: a reload during a bid must not strand the physical card.
--
-- THE MECHANISM, as VERIFIED LIVE (the recorded description had it backwards):
-- the card is NOT removed from State.players[pk].hand when it is dropped or
-- confirmed. `Bidding._banish_card` is the only remover and it runs after BOTH
-- players have answered. So for the whole window in which a reload can land,
-- the logical hand still lists the card while the PHYSICAL card sits FACE-DOWN
-- in the bid zone -- and `Bridge._bid_card_objects` is module state, not
-- serialized, so after the reload nothing in the engine can name that object.
--
-- WHAT THESE SPECS PIN. The recovery is driven off a serialized GUID, not off a
-- scan of the bid zone, and the LOGICAL HAND is the arbiter of where the
-- recovered card belongs:
--   * still in hand  -> the bid never resolved   -> back to the owner's hand
--   * not in hand    -> _banish_card already ran -> on to the banish pile
-- The second case is the one the reveal pause opens (see the "SAVING INSIDE THE
-- PAUSE" note on Bidding._reveal_and_pause, which documents exactly this
-- residual: initiative moved, hands updated, "two physical cards left face-up
-- on the battlefield instead of in the banish piles").
-- =========================================================================

describe("Bidding bid-card reload recovery (S27-D4)", function()
    local CHEAP_D4 = "Amulet of Vigor" -- echo_cost = 1
    local DEAR_D4 = "Andravon" -- echo_cost = 25

    local slots -- the live Bridge._bid_card_objects stand-in
    local sent_home -- one entry per return_bid_card_to_hand
    local sent_banish -- one entry per banish_bid_card
    local world -- guid -> fake card object; a guid absent here does not exist

    ---Fake card object with a stable GUID, as TTS hands them out.
    ---@param guid string
    ---@return table
    local function card(guid)
        local o = {
            getGUID = function()
                return guid
            end,
        }
        world[guid] = o
        return o
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        Combat.reset()
        State._decision_auto_resolver = nil
        Bidding._die_roll_fn = nil
        slots = { player1 = nil, player2 = nil }
        sent_home = {}
        sent_banish = {}
        world = {}
        -- Only the guids we minted exist. The stock mock's getObjectFromGUID
        -- manufactures an object for ANY string, which would make the
        -- "card object no longer exists" case unreachable.
        _G.getObjectFromGUID = function(guid)
            return world[guid]
        end
        _G.Bridge = {
            _bid_card_objects = slots,
            reveal_bid_cards = function()
                return 2
            end,
            get_bid_card = function(pk)
                local o = slots[pk]
                slots[pk] = nil
                return o
            end,
            banish_bid_card = function(pk, obj)
                table.insert(sent_banish, { pk = pk, guid = obj and obj.getGUID() })
            end,
            return_bid_card_to_hand = function(pk, obj)
                slots[pk] = nil
                table.insert(sent_home, { pk = pk, guid = obj and obj.getGUID() })
            end,
            show_deployment_zones = function() end,
        }
    end)

    after_each(function()
        _tts_mock.restore()
    end)

    ---A save/load round trip: everything State.serialize carries survives,
    ---everything else (module state, pending_decision, pending Waits) dies.
    local function reload()
        local saved = State.serialize()
        State.init()
        slots.player1 = nil
        slots.player2 = nil
        State.deserialize(saved)
    end

    -- ------------------------------------------------------------------
    -- The record itself
    -- ------------------------------------------------------------------

    it("records the bid card's GUID at the moment the bid is confirmed", function()
        local seen
        State.players.player1.hand = { DEAR_D4, CHEAP_D4 }
        State.players.player2.hand = { CHEAP_D4, DEAR_D4 }
        slots.player1 = card("P1CARD")
        State._decision_auto_resolver = function(d)
            if d.type == "setup_bid" then
                if d.player_key == "player1" then
                    return DEAR_D4
                end
                -- The live repro's exact instant: player1 has answered,
                -- player2 has not, player1's hand is still 2 long.
                seen = State.players.player1.bid_card
                slots.player2 = card("P2CARD")
                return CHEAP_D4
            elseif d.type == "setup_bid_choice" then
                return "initiative"
            elseif d.type == "deployment_zone_choice" then
                return 1
            end
        end

        Bidding.start_setup_bid(function() end)

        assert.is_table(seen, "nothing recorded which physical card player1 bid")
        assert.are.equal("P1CARD", seen.guid)
        assert.are.equal(DEAR_D4, seen.card_name)
    end)

    it("rides along in State.serialize without a state.lua change", function()
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)

        local saved = State.serialize()
        State.init()
        State.deserialize(saved)

        assert.is_table(State.players.player1.bid_card, "the record did not survive the save")
        assert.are.equal("P1CARD", State.players.player1.bid_card.guid)
    end)

    -- ------------------------------------------------------------------
    -- The four cases
    -- ------------------------------------------------------------------

    it("case 1: no bid in progress -- recovers nothing and moves nothing", function()
        reload()

        local recovered = Bidding.rehydrate_after_load()

        assert.are.same({}, recovered)
        assert.are.same({}, sent_home)
        assert.are.same({}, sent_banish)
    end)

    it("case 2: one player has bid -- that card goes back to its owner's hand", function()
        State.players.player1.hand = { DEAR_D4, CHEAP_D4 }
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)

        reload()
        local recovered = Bidding.rehydrate_after_load()

        assert.are.equal("hand", recovered.player1)
        assert.are.same({ { pk = "player1", guid = "P1CARD" } }, sent_home)
        assert.are.same({}, sent_banish, "the card was banished while still in the logical hand")
        assert.is_nil(recovered.player2)
    end)

    it("case 3: both have bid but nothing resolved -- both cards go home", function()
        State.players.player1.hand = { DEAR_D4 }
        State.players.player2.hand = { CHEAP_D4 }
        slots.player1 = card("P1CARD")
        slots.player2 = card("P2CARD")
        Bidding._record_bid_card("player1", DEAR_D4)
        Bidding._record_bid_card("player2", CHEAP_D4)

        reload()
        local recovered = Bidding.rehydrate_after_load()

        assert.are.equal("hand", recovered.player1)
        assert.are.equal("hand", recovered.player2)
        assert.are.same({
            { pk = "player1", guid = "P1CARD" },
            { pk = "player2", guid = "P2CARD" },
        }, sent_home)
        assert.are.same({}, sent_banish)
    end)

    it("case 4: the card object no longer exists -- reports it and does not throw", function()
        State.players.player1.hand = { DEAR_D4 }
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)
        world["P1CARD"] = nil -- deleted between the save and the load

        reload()
        local ok, recovered = pcall(Bidding.rehydrate_after_load)

        assert.is_true(ok, "a vanished card object threw out of the load path")
        assert.are.equal("missing", recovered.player1)
        assert.are.same({}, sent_home)
        assert.are.same({}, sent_banish)
        assert.is_nil(State.players.player1.bid_card, "a record naming a dead object was kept forever")
    end)

    -- ------------------------------------------------------------------
    -- The case the reveal pause opens
    -- ------------------------------------------------------------------

    it("resolved-but-unpresented: the card is out of hand, so it flies to the banish pile", function()
        State.players.player1.hand = { DEAR_D4 }
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)
        -- The reveal's `settle` ran; the reload landed inside the reveal pause,
        -- so `present` (and with it _banish_card_physical) never did.
        Bidding._banish_card("player1", DEAR_D4)

        reload()
        local recovered = Bidding.rehydrate_after_load()

        assert.are.equal("banished", recovered.player1)
        assert.are.same({ { pk = "player1", guid = "P1CARD" } }, sent_banish)
        assert.are.same({}, sent_home, "a card already in the banish LIST was handed back to the hand")
    end)

    it("is not fooled by a second copy of the same card still in hand", function()
        -- Hands hold duplicates, so "is a card of this NAME still in the hand?"
        -- is not the same question as "did _banish_card already run for the card
        -- that was bid?". Reload inside the reveal pause with a spare copy in
        -- hand and the two answers diverge -- the name is still there, but the
        -- bid card's echo has already been credited to the banish list.
        State.players.player1.hand = { DEAR_D4, DEAR_D4 }
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)
        Bidding._banish_card("player1", DEAR_D4) -- one copy leaves; one remains

        reload()
        local recovered = Bidding.rehydrate_after_load()

        assert.are.equal(1, #State.players.player1.hand, "spec setup is wrong")
        assert.are.equal("banished", recovered.player1)
        assert.are.same({ { pk = "player1", guid = "P1CARD" } }, sent_banish)
        assert.are.same({}, sent_home, "the spare copy's NAME masked a card that was already banished")
    end)

    -- ------------------------------------------------------------------
    -- Lifetime
    -- ------------------------------------------------------------------

    it("clears the record once the bid resolves, so the next reload recovers nothing", function()
        State.players.player1.hand = { DEAR_D4, CHEAP_D4 }
        State.players.player2.hand = { CHEAP_D4, DEAR_D4 }
        slots.player1 = card("P1CARD")
        local mid
        State._decision_auto_resolver = function(d)
            if d.type == "setup_bid" then
                if d.player_key == "player1" then
                    return DEAR_D4
                end
                mid = State.players.player1.bid_card
                slots.player2 = card("P2CARD")
                return CHEAP_D4
            elseif d.type == "setup_bid_choice" then
                return "initiative"
            elseif d.type == "deployment_zone_choice" then
                return 1
            end
        end

        Bidding.start_setup_bid(function() end)

        assert.is_table(mid, "nothing was recorded, so this spec would pass on an empty fix")
        assert.is_nil(State.players.player1.bid_card, "the resolved bid left a record behind")
        assert.is_nil(State.players.player2.bid_card, "the resolved bid left a record behind")
    end)

    it("is idempotent: a second run after a recovery moves nothing more", function()
        State.players.player1.hand = { DEAR_D4 }
        slots.player1 = card("P1CARD")
        Bidding._record_bid_card("player1", DEAR_D4)

        reload()
        Bidding.rehydrate_after_load()
        local again = Bidding.rehydrate_after_load()

        assert.are.same({}, again)
        assert.are.equal(1, #sent_home, "the card was sent home twice")
    end)

    it("records the initiative-bid challenger's card too", function()
        State.initiative = "player1"
        State.players.player1.hand = { CHEAP_D4 }
        State.players.player2.hand = { DEAR_D4 }
        slots.player2 = card("CHALLENGER")
        local seen
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return DEAR_D4
            elseif d.type == "initiative_bid_holder" then
                seen = State.players.player2.bid_card
                return "forfeit"
            end
        end

        Bidding.start_initiative_bid(function() end)

        assert.is_table(seen, "the challenger's card was unrecoverable for the whole holder prompt")
        assert.are.equal("CHALLENGER", seen.guid)
    end)
end)
