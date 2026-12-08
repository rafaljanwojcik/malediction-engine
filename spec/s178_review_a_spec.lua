-- S178 review A repros, adopted (snapshot correctness, write-back, hidden information). Each `it` asserts the
-- SAFE behaviour: a red
-- result is a finding.
require("config")
require("cards")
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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("agent_snapshot")

local PRISTINE_EVENTS = Events.snapshot()
local SN = AgentSnapshot
local RAIDER = "Boneclaw Raider"

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
end

local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid)
    Phases._prompt_action()
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    Bot._remote_reset()
    AgentView.install("player2")
    SN.baseline()
end)

after_each(function()
    State.pending_decision = nil
    _tts_mock.restore()
end)

describe("REVIEW hidden information", function()
    it("H1. the opponent's face-down bid (State.players[opp].bid_card) never ships", function()
        blue_menu()
        State.players.player1.hand = { "Secret Bid Card", "Other" }
        local real = Bridge.peek_bid_card
        Bridge.peek_bid_card = function()
            return {
                getGUID = function()
                    return "bid123"
                end,
            }
        end
        Bidding._record_bid_card("player1", "Secret Bid Card")
        Bridge.peek_bid_card = real
        assert.is_table(State.players.player1.bid_card)
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find("Secret Bid Card", 1, true), "Red's face-down bid ships in the clear")
    end)

    it("H2. the agent's OWN deck order never ships (the view says: the order is hidden from you as well)", function()
        blue_menu()
        State.players.player2.deck = { "ZZ Top Card", "AA Second Card" }
        local text = SN.capture({ seat = "player2" })
        local a = text:find("ZZ Top Card", 1, true)
        local b = text:find("AA Second Card", 1, true)
        -- (adopted from review A; `is_nil` read `false` -- the safe outcome -- as a failure: is_falsy)
        assert.is_falsy(a and b and a < b and "ordered", "Blue's own deck ships in draw order")
    end)

    it("H3. the relic deck order never ships", function()
        blue_menu()
        State.relic_deck = { "Next Relic Marker", "Second Relic Marker" }
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find("Next Relic Marker", 1, true), "the relic deck's order ships")
    end)

    it("H4. the bot's memory of the OTHER seat's face-down bid never ships", function()
        blue_menu()
        Bot._last_action = { pk = "player1", label = "initiative bid Secret Bot Bid" }
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find("Secret Bot Bid", 1, true), "Bot._last_action of the other seat ships")
    end)

    it("H5. undo_snapshot carries the opponent's bid_card too", function()
        blue_menu()
        State.undo_snapshot =
            { players = { player1 = { hand = {}, deck = {}, bid_card = { card_name = "Undo Bid" } } } }
        local text = SN.capture({ seat = "player2" })
        assert.is_nil(text:find("Undo Bid", 1, true))
    end)
end)

describe("REVIEW redaction after a restart", function()
    it(
        "H6. the opponent's hand REPLACED in the frame between a restart's begin and its first step is still hidden",
        function()
            blue_menu()
            State.players.player1.hand = { "Old Hand Card" }
            local steps, text = {}, nil
            SN.capture_async({ seat = "player2" }, function(fn)
                steps[#steps + 1] = fn
            end, function(t)
                text = t
            end, 20)
            local k = 0
            local moved, swapped = false, false
            while #steps > 0 do
                k = k + 1
                if k == 2 and not moved then
                    moved = true
                    State.units.T.position = { 3, 1, 4 } -- the game moves: this step restarts (SN.begin runs now)
                end
                local fn = table.remove(steps, 1)
                fn()
                if moved and not swapped and k == 2 then
                    -- the frame after the restart's SN.begin, before its first step: a draw replaces the hand table
                    swapped = true
                    State.players.player1.hand = { "Fresh Drawn Secret" }
                end
            end
            assert.is_true(swapped)
            assert.is_string(text)
            assert.is_nil(text:find("Fresh Drawn Secret", 1, true), "the replaced hand shipped in the clear")
        end
    )
end)

describe("REVIEW write-back cannot touch live game state", function()
    -- (adopted from review A; rewritten for the v3 write-back: absolute values of allowlisted paths)
    it("W1. a hostile write-back naming State root fields is refused", function()
        blue_menu()
        local _, job = SN.capture({ seat = "player2" })
        local round0 = State.round
        local ok = SN.apply_writeback(
            '{"v":3,"g":{"root":{"r":1},"tabs":[[["State.round","State.game_result"],[99,"player2"]]]}}',
            "player2",
            job.objs
        )
        assert.is_false(ok)
        assert.are.equal(round0, State.round, "State.round written by a write-back")
        assert.is_nil(State.game_result, "State.game_result written by a write-back")
    end)

    it("W2. a hostile write-back naming the opponent's hand is refused", function()
        blue_menu()
        State.players.player1.hand = { "A", "B", "C" }
        local _, job = SN.capture({ seat = "player2" })
        local ok = SN.apply_writeback(
            '{"v":3,"g":{"root":{"r":1},"tabs":[[["State.players.player1.hand"],[{"r":2}]],[[1],["(hidden card)"]]]}}',
            "player2",
            job.objs
        )
        assert.is_false(ok)
        assert.are.same({ "A", "B", "C" }, State.players.player1.hand, "the live hand was rewritten")
    end)

    it(
        "W3. (round 3) a live table never crosses as a reference: only an anchor its shape names, resolved here",
        function()
            blue_menu()
            local u = State.units.T
            u.health = 12
            u.health = 3 -- live change after the capture
            local saved = AgentView.cur
            AgentView.cur = { id = 1 }
            -- an anchor where AgentView.cur's shape names none (a unit as the view's list) is refused
            local ok = SN.apply_writeback(
                '{"v":4,"seq":1,"w":{"AgentView.cur":{"fields":{"list":{"root":{"a":"units"},"tabs":[]}}}}}',
                "player2",
                {}
            )
            assert.is_false(ok)
            -- (round 4, F-D: the goal locks are the mirror's own; the anchor left is the tried set's activation)
            ok = SN.apply_writeback(
                '{"v":4,"seq":1,"w":{"Bot._tried":{"root":{"r":1},"tabs":[[["act","unit_id","names"],'
                    .. '[{"a":"act"},"T",{"r":2}]],[[],[]]]}}}',
                "player2",
                {}
            )
            assert.is_true(ok)
            assert.are.equal(State.current_activation, Bot._tried.act, "the live activation itself")
            -- an anchor its shape does not name there (a unit's position as the tried set's activation): refused
            ok = SN.apply_writeback(
                '{"v":4,"seq":2,"w":{"Bot._tried":{"root":{"r":1},"tabs":[[["act","unit_id"],'
                    .. '[{"a":"upos","k":"T"},"T"]]]}}}',
                "player2",
                { seq = 1 }
            )
            assert.is_false(ok)
            assert.are.equal(3, u.health, "the live health is untouched")
            Bot._tried = nil
            AgentView.cur = saved
        end
    )
end)

describe("REVIEW capture consistency (partial table)", function()
    it("C2. keys added to a table that is being written over several steps (the stamp does not see it)", function()
        blue_menu()
        local big = {}
        for i = 1, 400 do
            big["k" .. i] = i
        end
        -- (round 4, F-D: mastery_hist is the mirror's own now; AgentView.played is TTS's and ships)
        local played0 = AgentView.played
        AgentView.played = big
        -- (round 4, F-F) the function index ready first (a capture's first steps would build it: the freeze would then
        -- be later than the first step this test counts from)
        SN.prepare()
        local steps, text, err = {}, nil, nil
        SN.capture_async({ seat = "player2" }, function(fn)
            steps[#steps + 1] = fn
        end, function(t)
            text = t
        end, 50)
        local k = 0
        while #steps > 0 do
            k = k + 1
            if k > 3 then
                for j = 1, 40 do
                    big["n" .. k .. "_" .. j] = j -- Bot.tick / a timer adding entries mid-capture
                end
            end
            local ok, e = pcall(table.remove(steps, 1))
            if not ok then
                err = e
                break
            end
        end
        assert.is_nil(err, "the sliced capture threw: " .. tostring(err))
        local g = SN.decode(text)
        AgentView.played = played0
        local n = #g.tabs[g.roots["AgentView.played"].r][1]
        local seen = {}
        local dup = 0
        for _, key in ipairs(g.tabs[g.roots["AgentView.played"].r][1]) do
            if seen[key] then
                dup = dup + 1
            end
            seen[key] = true
        end
        local count = 0
        for _ in pairs(big) do
            count = count + 1
        end
        assert.are.equal(0, dup, "duplicated keys")
        assert.is_true(n == 400 or n == count, "entries " .. n .. " of " .. count)
    end)
end)

describe("REVIEW capture consistency", function()
    it(
        "C1. a change the stamp does not see, between two steps, gives a snapshot of a state that never existed",
        function()
            blue_menu()
            State.players.player1.echo, AgentView.J.cursor.player1 = 0, 0
            local before = SN.capture({ seat = "player2" })
            State.players.player1.echo, AgentView.J.cursor.player1 = 7, 7
            local after = SN.capture({ seat = "player2" })
            State.players.player1.echo, AgentView.J.cursor.player1 = 0, 0
            local torn = 0
            for k0 = 1, 60 do
                State.players.player1.echo, AgentView.J.cursor.player1 = 0, 0
                local steps, text = {}, nil
                SN.capture_async({ seat = "player2" }, function(fn)
                    steps[#steps + 1] = fn
                end, function(t)
                    text = t
                end, 20)
                local k = 0
                while #steps > 0 do
                    k = k + 1
                    if k == k0 then
                        State.players.player1.echo, AgentView.J.cursor.player1 = 7, 7
                    end
                    table.remove(steps, 1)()
                end
                if text and text ~= before and text ~= after then
                    torn = torn + 1
                end
            end
            assert.are.equal(0, torn, "torn snapshots: " .. torn)
        end
    )
end)
