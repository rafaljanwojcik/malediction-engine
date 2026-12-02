-- S181 item 3 (live09 pilot: "player1 initiative bid challenger: (hidden)", then the deploy order with no holder
-- prompt: the agent could not tell what happened). Whether a bidder placed a card face-down or passed is seen at the
-- table (rules 4.1: "If they don't bid, initiative stays with current holder"); only the card is hidden until the
-- reveal. The journal now says it in the words the console's event lines use (AB.public_words: "passes the bid";
-- "a face-down bid"), and never names the card.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local BARTER = "Barter"

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = stats.hp,
    })
    return id
end

describe("S181 item 3: an initiative bid is journaled as a face-down bid or a pass", function()
    local saved_resolve = nil
    before_each(function()
        _tts_mock.snapshot()
        saved_resolve = UI_Decision and UI_Decision.resolve
    end)
    after_each(function()
        if Events and Events.off then
            Events.off("agent_view_journal")
        end
        if UI_Decision and saved_resolve then
            UI_Decision.resolve = saved_resolve
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function journal(ty, answer, hand)
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        State.players.player1.hand = hand or { BARTER }
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.install("player2")
        State.set_pending_decision({ type = ty, player_key = "player1", context = {}, callback = function() end })
        UI_Decision.resolve(answer)
        return table.concat(AV.journal_events("player2"), "\n")
    end

    it("B1. the challenger's pass and the holder's forfeit say 'passes the bid'", function()
        local t = journal("initiative_bid_challenger", "pass")
        assert.truthy(t:find("player1 initiative bid challenger: passes the bid", 1, true), t)
        t = journal("initiative_bid_holder", "forfeit")
        assert.truthy(t:find("player1 initiative bid holder: passes the bid", 1, true), t)
    end)

    it("B2. a bid of a card in hand says 'a face-down bid' and never names the card", function()
        local t = journal("initiative_bid_challenger", BARTER)
        assert.truthy(t:find("player1 initiative bid challenger: a face-down bid", 1, true), t)
        assert.is_nil(t:find(BARTER, 1, true), t)
        t = journal("initiative_bid_holder", BARTER)
        assert.truthy(t:find("player1 initiative bid holder: a face-down bid", 1, true), t)
        assert.is_nil(t:find(BARTER, 1, true), t)
    end)

    it(
        "B3. an answer the engine refuses (a card not in hand) stays '(hidden)', never a false 'face-down bid'",
        function()
            local t = journal("initiative_bid_challenger", BARTER, {})
            assert.truthy(t:find("player1 initiative bid challenger: (hidden)", 1, true), t)
            -- a hand holding other cards (mutation L2: the membership test dropped)
            t = journal("initiative_bid_challenger", BARTER, { "Healing Light" })
            assert.truthy(t:find("player1 initiative bid challenger: (hidden)", 1, true), t)
        end
    )

    it("B4. the setup bid reads like the console's line (fix round T-E); the mulligan is unchanged", function()
        local t = journal("setup_bid", BARTER)
        assert.truthy(t:find("player1 setup bid: a face-down bid", 1, true), t)
        assert.is_nil(t:find(BARTER, 1, true), t)
        t = journal("setup_bid", BARTER, { "Healing Light" })
        assert.truthy(t:find("player1 setup bid: (hidden)", 1, true), t)
        t = journal("mulligan", "mulligan")
        assert.truthy(t:find("player1 mulligan: (hidden)", 1, true), t)
    end)

    it("B5. a word another prompt takes ('forfeit' at the challenger's, 'pass' at the holder's) is no pass", function()
        local t = journal("initiative_bid_challenger", "forfeit")
        assert.is_nil(t:find("passes the bid", 1, true), t)
        assert.truthy(t:find("player1 initiative bid challenger: (hidden)", 1, true), t)
        t = journal("initiative_bid_holder", "pass")
        assert.is_nil(t:find("passes the bid", 1, true), t)
    end)

    -- fix round T-B: the reviewer's repro (REVIEW181 F2, spec/zz_rev181_bid_spec.lua), on the REAL engine prompt
    local function engine_bid()
        State.init()
        State.initiative = "player2" -- player1 challenges
        State.players.player1.hand = { BARTER }
        State.players.player2.hand = { BARTER }
        dofile("lua/agent_view.lua")
        AgentView.install("player2")
        Bidding.start_initiative_bid(function() end)
        return AgentView
    end

    it("B6. a challenger's 'forfeit' is refused by the engine and does not read 'passes the bid'", function()
        local AV = engine_bid()
        assert.equals("initiative_bid_challenger", State.pending_decision.type)
        UI_Decision.resolve("forfeit")
        local d = State.pending_decision
        assert.equals("initiative_bid_challenger", d and d.type)
        local t = table.concat(AV.journal_events("player2"), "\n")
        assert.is_nil(t:find("passes the bid", 1, true), t)
    end)

    it("B7. a holder's 'pass' is refused by the engine and does not read 'passes the bid'", function()
        local AV = engine_bid()
        UI_Decision.resolve(BARTER)
        assert.equals("initiative_bid_holder", State.pending_decision.type)
        UI_Decision.resolve("pass")
        local d = State.pending_decision
        assert.equals("initiative_bid_holder", d and d.type)
        local t = table.concat(AV.journal_events("player1"), "\n")
        assert.is_nil(t:find("holder: passes the bid", 1, true), t)
    end)

    it("W1. a swift window's INFO names the window in plain words, never the engine id (fix round T-G D2)", function()
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        local ctx = { window_type = "hit_scored", available_swifts = {}, trigger_context = { target_id = "R" } }
        local out = AV.prompt_info({ pk = "player1" }, { type = "swift_reaction" }, ctx, {})
        local t = (type(out) == "table") and table.concat(out, " | ") or tostring(out)
        assert.truthy(t:find("window: hit scored", 1, true), t)
        assert.is_nil(t:find("hit_scored", 1, true), t)
    end)

    it("W2. the engine's 'nothing has opened its <id> window' is said in words; unknown words are left", function()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        assert.are.equal(
            "reaction-only swift: nothing has opened its window (attack declared)",
            AV.window_words("reaction-only swift: nothing has opened its attack_declared window")
        )
        assert.are.equal("its odd_thing window", AV.window_words("its odd_thing window"))
        local n = 0
        for _ in pairs(AV.WINDOW_NAMES) do
            n = n + 1
        end
        assert.are.equal(12, n)
    end)

    it("W3. the hand's 'not now' reason names the window in words (the view builder)", function()
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        State.current_phase = "action"
        State.current_activation = { unit_id = "R", ap_remaining = 2, ap = 2 }
        State.players.player1.hand = { "Healing Light" }
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV.cast_block = function()
            return "reaction-only swift: nothing has opened its attack_declared window"
        end
        local v = AV.view("R")
        State.current_activation = nil
        local row = v.me.hand[1]
        assert.are.equal("reaction-only swift: nothing has opened its window (attack declared)", row.why)
        assert.truthy(
            row.text:find("[not now: reaction-only swift: nothing has opened its window (attack declared)]", 1, true)
        )
    end)

    it("G1. a grant's give-up option reads 'end the grant (end_granted)' and still sends end_granted", function()
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        State.current_phase = "action"
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player1",
            context = { unit_id = "R", ap_budget = 2 },
        }
        State.pending_decision = d
        local give = nil
        for _, o in ipairs(AV.options({ decision = d, pk = "player1" })) do
            if o.kind == "end_granted" then
                give = o
            end
        end
        State.pending_decision = nil
        assert.is_table(give)
        assert.are.equal("end the grant (end_granted)", give.label)
        assert.are.equal("end_granted", give.send)
    end)

    it("B8. the opponent's real bid as the agent sees it: a face-down bid, no card name", function()
        local AV = engine_bid()
        UI_Decision.resolve(BARTER)
        local t = table.concat(AV.journal_events("player2"), "\n")
        assert.truthy(t:find("player1 initiative bid challenger: a face-down bid", 1, true), t)
        assert.is_nil(t:find(BARTER, 1, true), t)
    end)
end)
