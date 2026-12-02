-- S178 (review A M1): no secret reaches the snapshot, by construction. Unique marker strings are planted in every
-- string leaf of the other seat's private fields, both seats' deck ORDER, the relic deck, the bot's memory of the
-- other seat (records and seat-keyed entries), face-down bids, the other seat's pending decision context, the undo
-- snapshot and the resolution stack's private parts; a capture for each seat must carry none of them (a card name
-- that is also public elsewhere is not a marker: every marker is a string no public field holds).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("actions")
require("effects.spells")
require("terrain")
require("placement")
require("bridge")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("agent_snapshot")

local SN = AgentSnapshot
local PRISTINE_EVENTS = Events.snapshot()

local function opp_of(seat)
    return seat == "player1" and "player2" or "player1"
end

---Plant markers for the secrets `seat` may not see; returns the list of markers.
local function plant(seat)
    local opp = opp_of(seat)
    local marks = {}
    local n = 0
    local function m(tag)
        n = n + 1
        local s = "ZZMARK_" .. tag .. "_" .. n
        marks[#marks + 1] = s
        return s
    end
    local P = State.players
    P[opp].hand = { m("opp_hand"), m("opp_hand") }
    P[opp].deck = { m("opp_deck"), m("opp_deck"), m("opp_deck") }
    P[opp].bid_card = { guid = "g1", card_name = m("opp_bid") }
    -- a player field no build reads (the per-player allowlist: SN.PLAYER_FIELDS)
    P[opp].zz_unlisted = { m("opp_unlisted_field") }
    P[seat].zz_unlisted = { m("own_unlisted_field") }
    -- the seat's own deck: its contents may ship (sorted), its ORDER may not: two markers whose sorted order is the
    -- reverse of the draw order; the check below looks at the order, not the names
    P[seat].deck = { "ZZORDER_b_top", "ZZORDER_a_second" }
    State.relic_deck = { m("relic_next"), m("relic_second") }
    State.undo_snapshot = {
        players = {
            [opp] = {
                hand = { m("undo_opp_hand") },
                deck = { m("undo_opp_deck") },
                bid_card = { card_name = m("undo_bid") },
            },
            [seat] = { hand = {}, deck = {} },
        },
        relic_deck = { m("undo_relic") },
    }
    AgentView.private = { [opp] = { m("opp_private_look") }, [seat] = {} }
    -- the bot's memory of the other seat: records naming it, and its entries in seat-keyed tables
    Bot._last_action = { seat = opp, label = "bid " .. m("bot_last_action") }
    Bot._last_bid = { pk = opp, card = m("bot_last_bid") }
    Bot._last_position_plan = { pk = opp, plan = m("bot_position_plan") }
    Bot._watch = { decision = { type = "setup_bid", player_key = opp, context = { hand = { m("bot_watch_ctx") } } } }
    Bot._level_hits = Bot._level_hits or {}
    Bot._level_hits[opp] = { m("bot_level_hits") }
    if Bot._PP then
        Bot._PP.joint_mem[opp] = { note = m("pp_joint_mem") }
        Bot._PP.block_mem[opp] = { note = m("pp_block_mem") }
        Bot._PP.bid_focus_of[opp] = m("pp_bid_focus")
        -- (S187 fix round, review m4: the deadline's per-seat memory)
        Bot._PP.s187_mem[opp] = { game = m("pp_s187_mem"), formed = 1 }
    end
    if Bot._P then
        Bot._P.cache = { key = "k", plans = { { label = m("p_cache_plan"), pk = opp } }, rank = { pk = opp } }
    end
    -- a field of the game no trace says a build reads (the allowlist: SN.ALLOW), and a bot memory no build reads
    State.zz_unlisted = { m("unlisted_state_field") }
    Bot._zz_unlisted = { m("unlisted_bot_field") }
    -- the other seat's decision waiting in the queue: its context (a hand) never ships
    State.decision_queue = State.decision_queue or {}
    table.insert(State.decision_queue, {
        type = "mulligan",
        player_key = opp,
        context = { hand = { m("queued_opp_ctx") } },
    })
    return marks
end

describe("S178 markers: nothing a seat may not know is in its snapshot", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        State.current_phase = "action"
        State.round = 2
        Bot._remote_reset()
    end)
    after_each(function()
        State.decision_queue = nil
        State.undo_snapshot = nil
        State.zz_unlisted, Bot._zz_unlisted = nil, nil
        Bot._last_action, Bot._last_bid, Bot._last_position_plan, Bot._watch = nil, nil, nil, nil
        if Bot._P then
            Bot._P.cache = nil
        end
        -- (the module tables outlive the mock's restore: the planted entries go, or the next seat's own entries
        -- would hold this test's markers)
        for _, pk in ipairs({ "player1", "player2" }) do
            Bot._level_hits[pk] = nil
            if Bot._PP then
                Bot._PP.joint_mem[pk], Bot._PP.block_mem[pk], Bot._PP.bid_focus_of[pk] = nil, nil, nil
            end
        end
        _tts_mock.restore()
    end)

    for _, seat in ipairs({ "player1", "player2" }) do
        it("M1. a capture for " .. seat .. " carries no marker, and its own deck not in draw order", function()
            AgentView.install(seat)
            SN.baseline()
            local marks = plant(seat)
            local text = SN.capture({ seat = seat })
            local found = {}
            for _, mk in ipairs(marks) do
                if text:find(mk, 1, true) then
                    found[#found + 1] = mk
                end
            end
            assert.are.same({}, found, "markers in the snapshot")
            local a = text:find("ZZORDER_b_top", 1, true)
            local b = text:find("ZZORDER_a_second", 1, true)
            assert.is_truthy(a and b, "the seat's own deck contents ship (sorted)")
            assert.is_true(b < a, "the seat's own deck ships sorted, not in draw order")
            -- and the sliced capture, with the game changing between its steps
            local steps, sliced = {}, nil
            SN.capture_async({ seat = seat }, function(fn)
                steps[#steps + 1] = fn
            end, function(t)
                sliced = t
            end, 30)
            while #steps > 0 do
                State.players[opp_of(seat)].hand = { "ZZMARK_late_hand" }
                table.remove(steps, 1)()
            end
            assert.is_nil(sliced:find("ZZMARK_", 1, true), "a marker in the sliced capture")
        end)
    end

    it("M2. defense in depth: with the allowlist opened for them, the path rules still hide the secrets", function()
        -- (the allowlist does not ship State.undo_snapshot, State.relic_deck or a player's bid_card at all; were a
        -- trace to add them, SN.redaction's own rules must still hold)
        local allow, fields = SN.ALLOW, SN.PLAYER_FIELDS
        SN.ALLOW = nil
        SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        SN.PLAYER_FIELDS = setmetatable({}, {
            __index = function()
                return true
            end,
        })
        AgentView.install("player2")
        SN.baseline()
        local marks = plant("player2")
        local ok, text = pcall(SN.capture, { seat = "player2" })
        SN.ALLOW, SN.PLAYER_FIELDS = allow, fields
        SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
        assert.is_true(ok, tostring(text))
        local found = {}
        for _, mk in ipairs(marks) do
            -- (round 7, L-G: the undo snapshot has no path rule any more; it never ships because it is not in the
            -- allowlist, spec s178_r7a L-G1. With the allowlist removed here it ships, so its markers are not
            -- this test's claim. The test used to pass only when M1 ran first and left the per-key rule memo.)
            if text:find(mk, 1, true) and not mk:find("unlisted", 1, true) and not mk:find("undo_", 1, true) then
                found[#found + 1] = mk
            end
        end
        assert.are.same({}, found)
    end)
end)
