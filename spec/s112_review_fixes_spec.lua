-- S112 (phase 3L step 7): the fix round of the steps 5-6 review
-- (review_s6/review.md) and the 160-game measurement:
--
--   B1  a deploy point handed to the engine is a plain {x, y, z} array
--   M1  the decision node budget (key "node_budget"): Easy and keys-off
--       untouched, a guaranteed reserve and chord-only calls when spent
--   M2  the S109 fixes that changed play outside a key (now "plan_gaps")
--   M3  follow_front counts the units that already moved up, scales with
--       the army, a free walk needs no follower; reposition leans to the goal
--   D   dithering: a reposition does not undo the last one
--   C   card use: reserves released when the game is ending
--
-- Every unit is a REAL CARD_DB row; positions are PLACED (said so at each
-- board). S112_REPORT=1 prints the measured numbers.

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

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H
local REPORT = os.getenv("S112_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S112_REPORT " .. string.format(...))
    end
end

local R = 0.75

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, card_name, x, z, opts)
    opts = opts or {}
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
        exhausted = opts.exhausted or false,
        base_radius = opts.radius or R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    for _, att in ipairs(opts.attachments or {}) do
        local ok, why = EffectRegistry.equip_attachment(id, att)
        assert(ok, "fixture: cannot equip " .. att .. ": " .. tostring(why))
    end
    return id
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
end

local function dist(a, b)
    return math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)
end

local function activate(uid, ap)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    if ap then
        State.current_activation.ap = ap
    end
end

---The menu of the active `uid`, through the decision door (the node budget
---of one decision is opened there, as in play).
local function menu(uid)
    H.reset()
    Engagement.update()
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    local ok, list = pcall(Bot.action_answers, d)
    assert(ok, tostring(list))
    return list
end

local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function first_move(list)
    for _, a in ipairs(list) do
        local v = type(a.value) == "table" and a.value
        if v and v.action == "move" then
            return a
        end
    end
    return nil
end
local function off(pk, keys)
    local t = {}
    for _, k in ipairs(keys) do
        t[k] = true
    end
    -- S115: the step-9 keys came later -- an old answer is without them too
    -- (plan_claims re-decides which unit walks to which husk on these boards).
    for _, k in ipairs(Bot.S115_KEYS) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
end

---Open a deploy phase with player1 deploying first, at `round`.
local function arm(round, pk_hand, echo, seeker)
    State.current_phase = "deploy"
    State.round = round
    State.deployment_zone = { player1 = 4, player2 = 1 }
    State.players.player1.hand = pk_hand or {}
    State.players.player1.echo = echo or 0
    State.players.player1.seeker_card = seeker
    State.players.player2.seeker_card = nil
    Engagement.update()
    Phases.start_deploy_phase("player1")
end

local function stage_all(names)
    for _, n in ipairs(names) do
        local res = Bridge.stage_unit("player1", n)
        assert(res.valid, "fixture: cannot stage " .. n .. ": " .. tostring(res.reason))
    end
    Phases._deploy_done_staging("player1")
    assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)
end

---Drive seat `pk`'s deploy turn through the bot's own first answer; with
---`deliver`, an answer's own delivery (the claim-and-place path) is used.
local function drive(pk, deliver)
    for _ = 1, 40 do
        local d = State.pending_decision
        if not d or d.player_key ~= pk or (d.type ~= "deploy_select" and d.type ~= "deploy_place") then
            return
        end
        H.reset()
        local list = Bot.decision_answers(d)
        local a = list[1]
        assert(a, "no answer for " .. d.type)
        if deliver and a.deliver then
            a.deliver(d)
        else
            local v = a.value
            if v == Bot.NIL then
                v = nil
            end
            State.resolve_decision(v)
        end
    end
    error("drive: the deploy turn never passed on")
end

---The first key of `t` that is not 1, 2 or 3 (a mixed table), or nil.
local function stray_key(t)
    for k in pairs(t) do
        if not (k == 1 or k == 2 or k == 3) then
            return k
        end
    end
    return nil
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 10
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._route_hint = {}
    Bot._route_read = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    H.reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_reinforcement_anchors", function() end)
    stub(Bridge, "move_card_to_hand", function()
        return true
    end)
    stub(Bridge, "move_card_to_seeker_zone", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    H.reset()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    Bot._sample_memo = nil
    PP.bid_focus_of = {}
    State.pending_decision = nil
    State.deploy_state = nil
    _tts_mock.restore()
end)

-- ===========================================================================
-- B1: a deploy point handed to the engine is a plain {x, y, z} array
-- ===========================================================================

describe("S112 B1: deploy positions carry no stray field", function()
    -- The S109 (a) Thundersteps board: two Tarok Beasts staged (the same
    -- card at the same radius, so PP.dp_room re-reads the cached points of
    -- the one placed); no standee to claim (headless), so the planned point
    -- itself is the unit's position.
    for _, level in ipairs({ "hard", "normal" }) do
        for _, deliver in ipairs({ false, true }) do
            local path = deliver and "claim-and-place" or "plain answer"
            it(level .. ", " .. path .. ": every placed position and every cached point is {x, y, z}", function()
                Bot.set_level("player1", level)
                husk("h1", 0, 0)
                husk("h2", -6, 4)
                arm(1, { "Primal Totem", "Tarok Beast", "Tarok Beast", "Cabra Mauler" }, 40, "Thundersteps")
                stage_all({ "Thundersteps", "Primal Totem", "Tarok Beast", "Tarok Beast", "Cabra Mauler" })
                drive("player1", deliver)
                local n = 0
                for uid, u in pairs(State.units) do
                    if u.position then
                        n = n + 1
                        assert.is_nil(stray_key(u.position), uid .. " position has a stray field")
                        for i = 1, 3 do
                            assert.is_number(u.position[i], uid .. "[" .. i .. "]")
                        end
                    end
                end
                assert.is_true(n >= 5, "the five staged units were placed")
                for key, e in pairs(PP.dp_pts_cache) do
                    for _, p in ipairs(e.pts) do
                        assert.is_nil(stray_key(p), key .. ": a cached point was decorated")
                    end
                end
            end)
        end
    end
end)

-- ===========================================================================
-- M1: the decision node budget (key "node_budget")
-- ===========================================================================

describe("S112 M1: the decision node budget", function()
    ---The moves of `uid` toward enemy `eid` with `memo` open as the
    ---decision's (nil: none), and the sampler's stats.
    local function sample(uid, eid, memo)
        H.reset()
        Engagement.update()
        local e = State.units[eid]
        local goal = { kind = "enemy", id = eid, position = e.position, radius = R }
        Bot._sample_memo = memo
        local list = Bot.sample_moves(uid, goal)
        Bot._sample_memo = nil
        return list, Bot._last_sample
    end

    ---A wall of own Revenants across the line from (0, 0) to (0, 14), from
    ---x = -6 to 6 at z = 3 (PLACED): every move north must curve round it.
    local function wall_board()
        card_unit("rev", "player1", "Armored Revenant", 0, 0)
        card_unit("e1", "player2", "Armored Revenant", 0, 14)
        local k = 0
        for x = -6, 6, 1.5 do
            k = k + 1
            card_unit("w" .. k, "player1", "Armored Revenant", x, 3)
        end
    end

    local function dests(list)
        local out = {}
        for _, m in ipairs(list) do
            table.insert(out, string.format("%.3f,%.3f", m.destination[1], m.destination[3]))
        end
        return table.concat(out, " ")
    end

    it("the key is on at Normal and Hard, off at Easy, listed in Bot.S112_KEYS", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        for _, k in ipairs(Bot.S112_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            assert.is_false(Bot.tuned("player1", k), k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
        end
        Bot.set_level("player1", "normal")
        for _, k in ipairs(Bot.S112_KEYS) do
            assert.is_true(Bot.tuned("player1", k), k)
        end
        assert.are.same({
            "node_budget",
            "follow_scale",
            "man_objective",
            "card_endgame",
            "contact_shot",
            "deny_cell",
            "place_commit",
            "king_tether",
            "dire_last",
            "no_idle_contact",
        }, Bot.S112_KEYS)
    end)

    it("Easy: a spent budget changes nothing (the pre-S111 sampler)", function()
        Bot.set_level("player1", "easy")
        wall_board()
        local free = sample("rev", "e1", nil)
        local spent = sample("rev", "e1", { __nodes = 0 })
        local fresh = sample("rev", "e1", { __nodes = Bot.DECISION_NODE_BUDGET })
        report("M1 easy: free %s | spent %s", dests(free), dests(spent))
        assert.is_true(#free > 0, "the wall board has moves")
        assert.are.equal(dests(free), dests(spent))
        assert.are.equal(dests(free), dests(fresh))
    end)

    for _, level in ipairs({ "normal", "hard" }) do
        it(level .. ", key off: a spent budget changes nothing", function()
            Bot.set_level("player1", level)
            off("player1", { "node_budget" })
            wall_board()
            local free = sample("rev", "e1", nil)
            local spent = sample("rev", "e1", { __nodes = 0 })
            assert.is_true(#free > 0)
            assert.are.equal(dests(free), dests(spent))
        end)

        it(level .. ", key on: an open board keeps its moves with the budget spent (chord-only)", function()
            Bot.set_level("player1", level)
            card_unit("rev", "player1", "Armored Revenant", 0, 0)
            card_unit("e1", "player2", "Armored Revenant", 0, 14)
            local free = sample("rev", "e1", nil)
            local spent, st = sample("rev", "e1", { __nodes = 0, __seen = { rev = true } })
            assert.is_true(#free > 0)
            assert.is_true(#spent > 0, "never no moves on an open board")
            assert.are.equal(0, st.expansions, "no path search was made")
            assert.are.equal(dests(free), dests(spent))
        end)

        it(level .. ", key on: the wall board searches within the share, and the share is spent", function()
            Bot.set_level("player1", level)
            wall_board()
            local memo = { __nodes = Bot.DECISION_NODE_BUDGET }
            local list, st = sample("rev", "e1", memo)
            report("M1 %s wall: %d moves, %d expansions, total %s", level, #list, st.expansions, tostring(st.total))
            assert.is_true(#list > 0, "a curve round the wall is found")
            assert.is_true(st.expansions > 0, "the wall needs a search")
            -- a unit's first sample: everything less NODE_REJOIN
            assert.are.equal(Bot.DECISION_NODE_BUDGET - Bot.TUNE.NODE_REJOIN, st.total)
            assert.is_true(st.expansions <= st.total)
            assert.are.equal(
                Bot.DECISION_NODE_BUDGET - st.expansions - (st.route_expansions or 0),
                memo.__nodes,
                "the sample's nodes leave the budget"
            )
            -- spent: the same wall gets no search at all
            local _, st2 = sample("rev", "e1", { __nodes = 40, __seen = { rev = true } })
            assert.are.equal(0, st2.expansions)
        end)
    end

    it("the shares: ordinary, a unit's first sample, the rejoin", function()
        local T = Bot.TUNE
        local memo = { __nodes = 1000 }
        assert.are.equal(math.min(Bot.MOVE_EXPANSION_BUDGET, 1000 - T.NODE_REJOIN), Bot._sample_share(memo, "a"))
        assert.are.equal(math.min(Bot.MOVE_EXPANSION_BUDGET, 1000 - T.NODE_RESERVE), Bot._sample_share(memo, "a"))
        memo.__nodes = 200
        assert.are.equal(0, Bot._sample_share(memo, "a"), "an ordinary sample leaves the reserve")
        assert.are.equal(200 - T.NODE_REJOIN, Bot._sample_share(memo, "b"), "a first sample dips into it")
        Bot._sample_rejoin = true
        assert.are.equal(200, Bot._sample_share(memo, "a"), "the rejoin may spend it all")
        Bot._sample_rejoin = nil
        assert.is_true(T.NODE_RESERVE > T.NODE_REJOIN and T.NODE_REJOIN >= T.MOVE_FAN_MIN_NODES)
    end)
end)

-- ===========================================================================
-- M2: the S109 fixes that changed play outside a key are "plan_gaps" fixes
-- ===========================================================================

describe("S112 M2: the S109 fixes sit behind plan_gaps", function()
    local function free(uid)
        H.reset()
        return H.scope(function()
            return PP.free_husk(uid)
        end)
    end

    local function has_label(list, label)
        for _, l in ipairs(labels(list)) do
            if l == label then
                return true
            end
        end
        return false
    end

    it("commit: a losing king takes the plain bar (0.65 to survive passes) only with plan_gaps", function()
        -- PLACED: Sigrith at 5 hp, a Cabra Mauler 12in north; the step to
        -- (0, 5) reads survive 0.65 -- under COMMIT_KING_SURVIVE, over
        -- KING_LOSING_SURVIVE.
        card_unit("sig", "player2", "Sigrith Andravos", 0, 0, { health = 5 })
        card_unit("own", "player2", "Armored Revenant", 0, -3)
        card_unit("e1", "player1", "Cabra Mauler", 0, 12)
        Bot.set_level("player2", "hard")
        -- S116 amendment: the S109 bars without the joint commit (with no
        -- commit this round the king does not step into the reach at all).
        off("player2", { "joint_commit" })
        activate("sig")
        local function verdict()
            H.reset()
            return H.scope(function()
                return PP.commit("sig", { 0, 1, 5 }, "move")
            end)
        end
        local level = verdict()
        assert.is_true(level.survive > Bot.TUNE.KING_LOSING_SURVIVE and level.survive < Bot.TUNE.COMMIT_KING_SURVIVE)
        assert.is_false(level.ok, "level: the king's bar")
        State.players.player1.mastery = 26
        State.players.player2.mastery = 0
        assert.is_true(verdict().ok, "losing: the plain bar")
        off("player2", { "plan_gaps", "joint_commit" })
        assert.is_false(verdict().ok, "plan_gaps off: the old king's bar")
        assert.is_false(PP.losing("player2"))
        off("player2", { "race" })
        assert.is_false(PP.losing("player2"))
    end)

    it("free claim: a losing king ignores the acted enemies only with plan_gaps", function()
        husk("h4", -14, -2)
        card_unit("km", "player2", "Kar-Mamok", -13.5, 7.9)
        card_unit("bz", "player1", "Bloodfrenzy Berserker", -3.5, -10, { exhausted = true })
        Bot.set_level("player2", "hard")
        State.players.player1.mastery = 26
        State.players.player2.mastery = 0
        activate("km")
        assert.are.equal("h4", free("km"))
        off("player2", { "plan_gaps" })
        assert.is_nil(free("km"), "off: the king stays wary")
    end)

    it("free claim: a shooter's move-and-shoot reach contests the husk only with plan_gaps", function()
        -- PLACED: a (non-king) Revenant 4in from a husk, two Farsight
        -- Ambushers 16.5in beyond it.
        husk("h1", 0, 4)
        card_unit("own", "player2", "Armored Revenant", 0, 0)
        card_unit("a1", "player1", "Farsight Ambusher", -5, 20.5)
        card_unit("a2", "player1", "Farsight Ambusher", 5, 20.5)
        Bot.set_level("player2", "hard")
        activate("own")
        assert.is_nil(free("own"))
        off("player2", { "plan_gaps" })
        assert.are.equal("h1", free("own"))
    end)

    it("free claim: a husk another own unit claims is not free only with plan_gaps", function()
        husk("h1", 0, 4)
        card_unit("c", "player2", "Armored Revenant", 0, 5.6)
        card_unit("own", "player2", "Armored Revenant", 0, 0)
        card_unit("e", "player1", "Armored Revenant", 0, 28)
        Bot.set_level("player2", "hard")
        activate("own")
        assert.is_nil(free("own"))
        off("player2", { "plan_gaps" })
        assert.are.equal("h1", free("own"))
    end)

    it("free claim: a 3-hp king keeps its bar at the claim point only with plan_gaps", function()
        husk("h1", 0, 4)
        card_unit("sig", "player2", "Sigrith Andravos", 0, 0, { health = 3 })
        card_unit("own", "player2", "Armored Revenant", 0, -3)
        card_unit("a1", "player1", "Farsight Ambusher", -5, 20.5)
        card_unit("a2", "player1", "Farsight Ambusher", 5, 20.5)
        Bot.set_level("player2", "hard")
        activate("sig")
        assert.is_nil(free("sig"))
        off("player2", { "plan_gaps" })
        assert.are.equal("h1", free("sig"))
    end)

    it("rank_moves: a king's halo step keeps its bar only with plan_gaps", function()
        -- PLACED: Sigrith at 5 hp, a Cabra Mauler 12in north, a husk 5.5in
        -- north whose halo reads survive 0.65 (under the king's 0.75). The
        -- free claim is STUBBED to name it (the board's contest read would
        -- refuse it first): this pins the bar inside rank_moves.
        husk("h1", 0, 5.5)
        card_unit("sig", "player2", "Sigrith Andravos", 0, 0, { health = 5 })
        card_unit("own", "player2", "Armored Revenant", 0, -3)
        card_unit("e1", "player1", "Cabra Mauler", 0, 12)
        Bot.set_level("player2", "hard")
        activate("sig")
        stub(PP, "free_husk", function(uid)
            if uid == "sig" then
                return "h1", 1
            end
            return nil, nil
        end)
        local function into_halo(list)
            local a = first_move(list)
            if not a then
                return false
            end
            local p = a.value.destination
            return dist(p, State.husks.h1.position) - R - 0.4 <= 1.001
        end
        local on = menu("sig")
        report("M2 halo on: %s", table.concat(labels(on), " | "))
        assert.is_false(into_halo(on), "on: no halo step under the bar")
        off("player2", { "plan_gaps" })
        local old = menu("sig")
        report("M2 halo off: %s", table.concat(labels(old), " | "))
        assert.is_true(into_halo(old), "off: the old halo step")
    end)

    it("deny: an own claimer stays on its claim only with plan_gaps", function()
        husk("h1", -2.8, 0)
        husk("h2", 5.5, 0)
        card_unit("mau", "player2", "Cabra Mauler", -1.4, 0)
        card_unit("arch", "player1", "Deadeye Archer", 6.9, 0)
        card_unit("far", "player1", "Armored Revenant", -14, 14)
        Bot.set_level("player2", "hard")
        activate("mau")
        local v = menu("mau")[1].value
        assert.is_true(
            not (type(v) == "table" and v.destination)
                or dist(v.destination, State.husks.h1.position) - R - 0.4 <= 1.001,
            "on: still on its own claim"
        )
        off("player2", { "plan_gaps" })
        local old = menu("mau")[1].value
        -- AMENDED S250: with the fix off the unit still leaves its claim to deny, but since the bots
        -- take the charge aid's landings it does so by a side charge onto the Archer (was: a deny walk).
        assert.are.equal("charge", type(old) == "table" and old.action)
        assert.is_true(dist(old.destination, State.husks.h1.position) - R - 0.4 > 1.001, "off: it leaves its claim")
    end)

    it("support: a kill from where it stands mutes the Pray lead only with plan_gaps", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0)
        card_unit("o1", "player2", "Armored Revenant", 2.5, -1)
        card_unit("o2", "player2", "Armored Revenant", -2.5, -1)
        card_unit("tgt", "player1", "Deadeye Archer", 0, 5, { health = 1 })
        Bot.set_level("player2", "hard")
        activate("pri")
        assert.is_false(has_label(menu("pri"), "skill Pray"), "on: the kill comes first")
        off("player2", { "plan_gaps" })
        assert.is_true(has_label(menu("pri"), "skill Pray"), "off: Pray leads")
    end)

    it("unit order: a hold unit no enemy can reach is not held last only with plan_gaps", function()
        card_unit("sen", "player2", "Arcane Sentinel", 0, 0)
        card_unit("a1", "player2", "Cabra Mauler", 6, 0)
        card_unit("e1", "player1", "Armored Revenant", 0, 28)
        Bot.set_level("player2", "hard")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        H.reset()
        assert.are.same({ "sen", "a1" }, Bot.unit_order("player2"))
        off("player2", { "plan_gaps" })
        H.reset()
        assert.are.same({ "a1", "sen" }, Bot.unit_order("player2"))
    end)
end)

-- ===========================================================================
-- M3: follow_front scales with the army (key "follow_scale")
-- ===========================================================================

describe("S112 M3: who follows the front", function()
    ---Is the first move of `list` into an enemy reach (and where)?
    local function into_reach(uid, list)
        local a = first_move(list)
        if not a then
            return false, nil
        end
        local d = a.value.destination
        H.reset()
        return not H.scope(function()
            return PP.safe_at(uid, d)
        end), d
    end

    -- PLACED, round 3: the S111 A2 board -- a front Armored Revenant, the
    -- enemy block 20in ahead (nobody reaches the group: it waits); the
    -- followers at `fpos` (exhausted: they already moved this round).
    local function waiting_board(fpos, exhausted, card)
        husk("h1", 0, 12)
        card_unit("front", "player2", "Armored Revenant", 0, 0)
        for i, p in ipairs(fpos) do
            card_unit("f" .. i, "player2", card or "Armored Revenant", p[1], p[2], { exhausted = exhausted })
        end
        -- S129 amendment (engine S128): the block stood at z 20 / 20.5; every
        -- charge reach grew by the unit's melee reach (July 2026 rulebook p22
        -- CHARGE step 2: "... and is able to get in melee reach with 2x
        -- [SPD]."), so it stands 1" farther for "nobody reaches the group".
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 21.0)
        card_unit("e2", "player1", "Bloodfrenzy Berserker", 3, 21.5)
        card_unit("e3", "player1", "Cabra Mauler", -3, 21.5)
        Bot.set_level("player2", "hard")
    end

    it("the last activation: two units that already moved up are its followers", function()
        waiting_board({ { -2, 2.5 }, { 2, 2.5 } }, true)
        -- S114 amendment: this pins S112's follow_front read; with
        -- "block_plan" an ungathered block first walks to its stage outside
        -- reach and goes once gathered (s114 spec, "the block goes").
        -- S116 amendment: and without "joint_commit" -- with no commit this
        -- round nobody ends in the reach of enemies that can still act.
        Bot.TUNE_OFF.player2 = { block_plan = true, joint_commit = true }
        activate("front")
        H.reset()
        assert.is_true(H.scope(function()
            return PP.group_waiting("player2")
        end))
        assert.are.equal(
            2,
            H.scope(function()
                return PP.followers("front", { 0, 1, 4 })
            end)
        )
        local new, d = into_reach("front", menu("front"))
        report("M3 moved-up: into reach %s (%.2f)", tostring(new), d and d[3] or -1)
        assert.is_true(new, "it steps forward with the block that moved up")
        off("player2", { "follow_scale", "block_plan" })
        H.reset()
        assert.are.equal(
            0,
            H.scope(function()
                return PP.followers("front", { 0, 1, 4 })
            end)
        )
        assert.is_false((into_reach("front", menu("front"))), "old: only unactivated movers follow")
    end)

    it("an army of two movers needs one follower", function()
        waiting_board({ { -2, -2.5 } }, false)
        -- S116 amendment: S112's follow read, without the joint commit.
        Bot.TUNE_OFF.player2 = { joint_commit = true }
        activate("front")
        H.reset()
        assert.are.equal(
            1,
            H.scope(function()
                return PP.follow_need("front")
            end)
        )
        assert.is_true((into_reach("front", menu("front"))))
        off("player2", { "follow_scale" })
        assert.is_false((into_reach("front", menu("front"))), "old: two followers it does not have")
    end)

    it("with three other movers one follower is not enough (FOLLOW_MIN 2)", function()
        waiting_board({ { -2, -2.5 }, { -2, -14 }, { 2, -14 } }, false)
        activate("front")
        H.reset()
        assert.are.equal(
            2,
            H.scope(function()
                return PP.follow_need("front")
            end)
        )
        assert.is_false((into_reach("front", menu("front"))))
    end)

    it("alone, the plain verdict decides (no group-advance licence)", function()
        waiting_board({}, false)
        activate("front")
        H.reset()
        assert.are.equal(
            0,
            H.scope(function()
                return PP.follow_need("front")
            end)
        )
        assert.is_false((into_reach("front", menu("front"))))
    end)

    it("a hold unit is never a follower (m7)", function()
        -- two Deadeye Archers (Persist: hold) beside the spot
        waiting_board({ { -2, -2.5 }, { 2, -2.5 } }, false, "Deadeye Archer")
        activate("front")
        H.reset()
        assert.are.equal(
            0,
            H.scope(function()
                return PP.followers("front", { 0, 1, 4 })
            end)
        )
        off("player2", { "follow_scale" })
        H.reset()
        assert.are.equal(
            2,
            H.scope(function()
                return PP.followers("front", { 0, 1, 4 })
            end)
        )
    end)

    describe("a claimer's walk to a husk nobody contests this round", function()
        -- PLACED: a claimer Revenant 14in from a husk with no follower. The
        -- move verdict is STUBBED to the "alone" refusal the notes saw (an
        -- enemy that reaches the walk but not the husk is hard to place
        -- against the real reach model): this pins rank_moves' licence.
        ---The goal moves of `uid` that rank_moves keeps.
        local function ranked(uid)
            H.reset()
            Bot._sample_memo = {}
            local out = H.scope(function()
                return PP.rank_moves(uid, PP.moves_to(uid, Bot.move_goal(uid)), State.current_activation.ap)
            end)
            Bot._sample_memo = nil
            return out
        end

        local function claim_board(enemy_at)
            husk("h1", 0, 14)
            card_unit("cl", "player2", "Armored Revenant", 0, 0)
            card_unit("e1", "player1", "Armored Revenant", enemy_at[1], enemy_at[2])
            Bot.set_level("player2", "hard")
            -- S115: this pins S112's follow rule for a claimer that walks;
            -- plan_claims (the enemy's two-round reach covers the husk) is off
            Bot.TUNE_OFF.player2 = { plan_claims = true }
            activate("cl")
            local commit = PP.commit
            stub(PP, "commit", function(uid, point, action, tid)
                if uid == "cl" and action == "move" then
                    return {
                        ok = false,
                        reason = "alone",
                        survive = 0.6,
                        gain = 0,
                        risk = 1,
                        danger_now = 1,
                        danger_next = 0,
                    }
                end
                return commit(uid, point, action, tid)
            end)
        end

        it("uncontested: it walks (old: refused for no follower)", function()
            claim_board({ 18, 28 })
            H.reset()
            assert.is_true(H.scope(function()
                return PP.uncontested("cl", "h1")
            end))
            assert.is_true(#ranked("cl") > 0, "walks to the husk")
            off("player2", { "follow_scale" })
            assert.are.equal(0, #ranked("cl"), "old: no follower, no walk")
        end)

        it("contested: an enemy that can still act reaches the husk -- no licence", function()
            claim_board({ 0, 22 })
            H.reset()
            assert.is_false(H.scope(function()
                return PP.uncontested("cl", "h1")
            end))
            assert.are.equal(0, #ranked("cl"))
        end)

        it("an acted enemy does not contest this round; one standing at the husk does", function()
            claim_board({ 0, 22 })
            State.units.e1.exhausted = true
            H.reset()
            assert.is_true(H.scope(function()
                return PP.uncontested("cl", "h1")
            end))
            State.units.e1.position = { 0, 1, 15.6 }
            H.reset()
            assert.is_false(H.scope(function()
                return PP.uncontested("cl", "h1")
            end))
        end)
    end)
end)

-- ===========================================================================
-- D / M3: the reposition leans to the goal and does not dither
-- (key "man_objective")
-- ===========================================================================

describe("S112 D: the reposition", function()
    local function repos(uid)
        H.reset()
        return H.scope(function()
            return PP.reposition_moves(uid)
        end)
    end

    -- PLACED: the S111 M open board, the 4-hp Crossbowman starting 6in back;
    -- its first move this activation took it 6in north (into the Archers'
    -- reach), the enemies unmoved.
    local function stepped_board(card)
        husk("h1", 0, 22)
        card_unit("me", "player2", card or "Citadel Crossbowman", 0, -6, { health = 4 })
        card_unit("own", "player2", "Armored Revenant", -2.5, -7.5)
        card_unit("e1", "player1", "Deadeye Archer", -1, 13)
        card_unit("e2", "player1", "Deadeye Archer", 1.5, 13.5)
        card_unit("e3", "player1", "Armored Revenant", 0, 15)
        Bot.set_level("player2", "hard")
        activate("me")
        menu("me") -- the activation's first menu notes where it began
        State.units.me.position = { 0, 1, 0 }
        State.current_activation.ap = 1
    end

    it("does not walk back along this activation's own step while the threat reads the same", function()
        stepped_board()
        local mv = repos("me")
        assert.are.equal(1, #mv)
        local d = mv[1].destination
        local cos = (d[3] - 0) / math.sqrt(d[1] ^ 2 + d[3] ^ 2)
        report("D back: on (%.2f, %.2f) cos %.2f", d[1], d[3], cos)
        assert.is_true(cos >= Bot.TUNE.MAN_UNDO_COS, "not back along the step")
        off("player2", { "man_objective" })
        local old = repos("me")[1].destination
        local cos_old = old[3] / math.sqrt(old[1] ^ 2 + old[3] ^ 2)
        assert.is_true(cos_old < Bot.TUNE.MAN_UNDO_COS, "fixture: the old one walked back")
    end)

    it("a changed threat picture lifts the rule", function()
        stepped_board()
        State.units.e3.position = { 4, 1, 12 }
        local d = repos("me")[1].destination
        H.reset()
        local ux = H.scope(function()
            return PP.undo_dir("me", 0, 0)
        end)
        assert.is_nil(ux)
        assert.is_truthy(d)
    end)

    it("the previous activation's step counts while the unit stands where it ended", function()
        stepped_board()
        -- the activation ends where it moved; a new one begins there
        State.current_activation = nil
        State.units.me.exhausted = false
        activate("me")
        menu("me")
        local ux, uz = PP.undo_dir("me", 0, 0)
        assert.is_truthy(ux)
        assert.is_true(math.abs(ux) < 1e-6 and math.abs(uz - 1) < 1e-6, "the step north")
        local r = PP.act_from.me
        assert.are.equal(State.units, r.game)
    end)

    it("a step under MAN_MIN_STEP that buys no cover or safety is not made", function()
        card_unit("me", "player2", "Armored Revenant", -14, -14)
        card_unit("b1", "player2", "Armored Revenant", -2, -2)
        card_unit("b2", "player2", "Armored Revenant", 0, -2.5)
        card_unit("e1", "player1", "Deadeye Archer", 0, 13)
        Bot.set_level("player2", "hard")
        activate("me")
        assert.are.equal(1, #repos("me"), "a straggler closes on its block")
        local old = Bot.TUNE.MAN_MIN_STEP
        Bot.TUNE.MAN_MIN_STEP = 99
        local n = #repos("me")
        Bot.TUNE.MAN_MIN_STEP = old
        assert.are.equal(0, n, "every step is short: none is worth it (cohesion alone)")
    end)

    it("a utility that passes its gate comes before the reposition", function()
        -- PLACED: the open board with a 4-hp Valcarist Priest at (0, 0).
        husk("h1", 0, 22)
        card_unit("me", "player2", "Valcarist Priest", 0, 0, { health = 4 })
        card_unit("own", "player2", "Armored Revenant", -2.5, -1.5)
        card_unit("e1", "player1", "Deadeye Archer", -1, 13)
        card_unit("e2", "player1", "Deadeye Archer", 1.5, 13.5)
        card_unit("e3", "player1", "Armored Revenant", 0, 15)
        Bot.set_level("player2", "hard")
        activate("me")
        local list = labels(menu("me"))
        report("D priest on: %s", table.concat(list, " | "))
        local function at(l, name)
            for i, x in ipairs(l) do
                if x == name then
                    return i
                end
            end
            return math.huge
        end
        assert.is_true(at(list, "skill Pray") < at(list, "move"))
        off("player2", { "man_objective" })
        local old = labels(menu("me"))
        assert.is_true(at(old, "move") < at(old, "skill Pray"), "fixture: the old menu moved first")
    end)

    it("with every cell in reach, the least exposed cell that still closes on the goal", function()
        -- PLACED: four Farsight Ambushers round a Revenant (every cell in a
        -- reach), an Arcane Sentinel 15.5in north whose 10in covers the
        -- full step to the husk but not the shorter one.
        husk("h1", 0, 14)
        card_unit("me", "player2", "Armored Revenant", 0, 0)
        card_unit("e1", "player1", "Farsight Ambusher", -14, 6)
        card_unit("e2", "player1", "Farsight Ambusher", 14, 6)
        card_unit("e3", "player1", "Farsight Ambusher", 0, 18)
        card_unit("e4", "player1", "Farsight Ambusher", 0, -14)
        card_unit("s1", "player1", "Arcane Sentinel", 0, 15.5)
        Bot.set_level("player2", "hard")
        -- S115: the husk goal this pins is one plan_claims would not send to
        Bot.TUNE_OFF.player2 = { plan_claims = true }
        activate("me")
        local d = repos("me")[1].destination
        report("D exposed: on (%.2f, %.2f)", d[1], d[3])
        assert.is_true(d[3] > 0.5, "still closes on the goal")
        assert.is_true(dist(d, State.units.s1.position) - 2 * R > 10, "out of the Sentinel's 10in")
        off("player2", { "man_objective" })
        local old = repos("me")[1].destination
        assert.is_true(dist(old, State.units.s1.position) - 2 * R <= 10, "fixture: the old one walked into it")
    end)
end)

-- ===========================================================================
-- C: card use (key "card_endgame")
-- ===========================================================================

describe("S112 C: echo and cards are not carried to the end", function()
    local function castable(pk, uid)
        H.reset()
        local t = {}
        for _, s in ipairs(Bot.castable_spells(pk, uid)) do
            t[s.card_name] = true
        end
        return t
    end

    -- PLACED: a wounded Armored Revenant (4 hp) of a Normal seat with
    -- Healing Light (2) and a Citadel Crossbowman (3) in hand, 4 echo: the
    -- reserve for the Crossbowman (3) leaves the heal unaffordable.
    local function heal_board(hand, echo)
        card_unit("rev", "player1", "Armored Revenant", 0, 0, { health = 4 })
        card_unit("sc", "player2", "Stitched Corpse", 4, 0)
        State.players.player1.hand = hand or { "Healing Light", "Citadel Crossbowman" }
        State.players.player1.echo = echo or 4
        Bot.set_level("player1", "normal")
        activate("rev")
    end

    it("PP.game_ending: either projection within ENDGAME_NEAR of the win; off with the key", function()
        heal_board()
        H.reset()
        assert.is_false(PP.game_ending("player1"))
        State.players.player2.mastery = 40 - Bot.TUNE.ENDGAME_NEAR
        assert.is_true(PP.game_ending("player1"))
        State.players.player2.mastery = 40 - Bot.TUNE.ENDGAME_NEAR - 1
        assert.is_false(PP.game_ending("player1"))
        State.players.player1.mastery = 40 - Bot.TUNE.ENDGAME_NEAR
        assert.is_true(PP.game_ending("player1"))
        off("player1", { "card_endgame" })
        assert.is_false(PP.game_ending("player1"))
        Bot.TUNE_OFF = {}
        Bot.set_level("player1", "easy")
        assert.is_false(PP.game_ending("player1"))
    end)

    it("the game ending, the deploy reserve is released and the heal is cast", function()
        heal_board()
        assert.are.equal(3, Bot.echo_reserve("player1"))
        assert.is_nil(castable("player1", "rev")["Healing Light"], "fixture: the reserve blocks it")
        State.players.player2.mastery = 35
        assert.are.equal(0, Bot.echo_reserve("player1"))
        assert.is_true(castable("player1", "rev")["Healing Light"])
        local m = menu("rev")
        assert.are.equal("Healing Light", type(m[1].value) == "table" and m[1].value.card_name or tostring(m[1].label))
        off("player1", { "card_endgame" })
        assert.are.equal(3, Bot.echo_reserve("player1"))
        assert.is_nil(castable("player1", "rev")["Healing Light"], "off: still held back")
    end)

    it("a stationary unit in hand holds no echo back (buy_plan buys it only for a job)", function()
        heal_board({ "Healing Light", "Primal Totem" }, 3)
        assert.are.equal(0, Bot.echo_reserve("player1"))
        assert.is_true(castable("player1", "rev")["Healing Light"])
        off("player1", { "card_endgame" })
        assert.are.equal(2, Bot.echo_reserve("player1"))
        assert.is_nil(castable("player1", "rev")["Healing Light"])
        off("player1", { "buy_plan" })
        assert.are.equal(2, Bot.echo_reserve("player1"), "the read needs buy_plan too")
    end)

    it("Easy keeps its reserve", function()
        heal_board()
        Bot.set_level("player1", "easy")
        State.players.player2.mastery = 35
        local before = Bot.EASY.NO_RESERVE
        Bot.EASY.NO_RESERVE = false
        local r = Bot.echo_reserve("player1")
        Bot.EASY.NO_RESERVE = before
        assert.are.equal(3, r)
    end)

    it("a unit card is worth no later deploy when the game is ending (card_plan_worth)", function()
        heal_board({ "Citadel Crossbowman" }, 6)
        H.reset()
        local level = PP.card_plan_worth("player1", "Citadel Crossbowman")
        State.players.player2.mastery = 35
        H.reset()
        local ending = PP.card_plan_worth("player1", "Citadel Crossbowman")
        assert.is_true(level > 0)
        assert.are.equal(0, ending)
        assert.is_true(PP.card_plan_worth("player1", "Healing Light") >= 0)
    end)
end)

-- ===========================================================================
-- P: the play-test findings (testers L and K)
-- ===========================================================================

describe("S112 P: play-test boards", function()
    local function has_label(list, label)
        for _, l in ipairs(labels(list)) do
            if l == label then
                return true
            end
        end
        return false
    end

    -- L G1 R5 (from the log): Polinore (-8.1, 4.7) engaged with Rogarth
    -- (-6.0, 5.0); the Truestone Exemplar it shot is PLACED 6.3in north.
    local function contact_board(hp)
        card_unit("pol", "player2", "Polinore, Prime Archivist", -8.1, 4.7, { health = hp })
        card_unit("rog", "player1", "Rogarth, the Breaker", -6.0, 5.0)
        card_unit("tru", "player1", "Truestone Exemplar", -8.1, 11)
        Bot.set_level("player2", "hard")
        activate("pol")
    end

    it("L1: an engaged king does not shoot when the free hits can kill it (8 hp: Rogarth's crit)", function()
        contact_board(8)
        H.reset()
        local dp = H.scope(function()
            return (H.retaliation_cost("pol"))
        end)
        assert.is_true(dp > 0 and dp < Bot.HARD.RETALIATION_RISK_P, "the old guard let it through")
        assert.is_false(has_label(menu("pol"), "attack tru"))
        -- even a kill worth far more than the free hits: a king never risks it
        card_unit("low", "player1", "Sigrith Andravos", -8.1, 9, { health = 1 })
        H.reset()
        assert.is_false(H.contact_shot_ok("pol", "low"))
        State.units.low = nil
        off("player2", { "contact_shot" })
        assert.is_true(has_label(menu("pol"), "attack tru"), "old: it shot")
    end)

    it("L1: at full health the shot is priced (a graze-only shot at DEF 16 is not worth Rogarth's hit)", function()
        contact_board(14)
        H.reset()
        local dp, er = H.retaliation_cost("pol")
        assert.are.equal(0, dp)
        assert.is_true(er > 0)
        assert.is_false(H.contact_shot_ok("pol", "tru"))
        assert.is_false(has_label(menu("pol"), "attack tru"))
        assert.is_true(has_label(menu("pol"), "attack rog"), "the melee attack stays")
    end)

    it("L1: a shot worth its free hit is kept (a kill on a 1-hp target)", function()
        card_unit("arc", "player2", "Deadeye Archer", 0, 0)
        card_unit("sc", "player1", "Stitched Corpse", 1.6, 0)
        card_unit("tgt", "player1", "Cabra Mauler", 0, 6, { health = 1 })
        Bot.set_level("player2", "hard")
        activate("arc")
        H.reset()
        assert.is_true(H.contact_shot_ok("arc", "tgt"))
    end)

    it("L2: the charge beside a husk the enemy would claim ends in the husk's claim range", function()
        -- L G1 R5 (from the log): the Gargoyle at (-6.1, -14), the 2-hp
        -- Cabra beside husk_5 (-4.9, 0.9), the claimer Cabra at (-2.6, 2.5).
        husk("husk_5", -4.9, 0.9)
        card_unit("garg", "player2", "Spellbound Gargoyle", -6.1, -14, { health = 8 })
        card_unit("c14", "player1", "Cabra Mauler", -6.5, 0.8, { health = 2 })
        card_unit("c3", "player1", "Cabra Mauler", -2.6, 2.5)
        Bot.set_level("player2", "hard")
        State.players.player1.mastery = 35
        State.players.player2.mastery = 41
        activate("garg")
        local function charge_at(list, tid)
            for _, a in ipairs(list) do
                local v = type(a.value) == "table" and a.value
                if v and v.action == "charge" and a.label == "charge " .. tid then
                    return v.destination
                end
            end
        end
        local d = charge_at(menu("garg"), "c14")
        assert.is_truthy(d)
        local rim = dist(d, State.husks.husk_5.position) - R - 0.4
        report("L2 landing (%.2f, %.2f) rim to husk %.2f", d[1], d[3], rim)
        assert.is_true(rim <= 1, "contests the husk")
        local land = Phases._charge_landing("garg", "c14", d)
        assert.is_true(land.valid, "the engine door takes it")
        -- the claimer's end-phase claim is refused with the Gargoyle there
        State.units.c14 = nil
        State.units.garg.position = d
        State.units.c3.position = { -3.4, 1, 1.6 }
        Engagement.update()
        local claim = Endgame.can_claim_relic("c3", "husk_5")
        assert.is_false(claim.valid)
    end)

    it("L2: keys off, the default landing (2.2in from the husk) as the game saw it", function()
        husk("husk_5", -4.9, 0.9)
        card_unit("garg", "player2", "Spellbound Gargoyle", -6.1, -14, { health = 8 })
        card_unit("c14", "player1", "Cabra Mauler", -6.5, 0.8, { health = 2 })
        card_unit("c3", "player1", "Cabra Mauler", -2.6, 2.5)
        Bot.set_level("player2", "hard")
        activate("garg")
        off("player2", { "deny_cell" })
        for _, a in ipairs(menu("garg")) do
            if a.label == "charge c14" then
                assert.is_true(dist(a.value.destination, State.husks.husk_5.position) - R - 0.4 > 1)
            end
        end
    end)

    -- L G2 R2 (from a replay of the game's log): Griza at (9.15, 13.77),
    -- the Tragedy (Helm of Wrath) at (10.79, 6.33), the Kinship at (11, 2.92);
    -- the enemy Lancer on husk_4 (-14, 0), 25in west. No terrain (the game
    -- had seven pieces).
    local function griza_board()
        State.round = 2
        card_unit("art", "player2", "Conclave Artillerist", -4, -3)
        card_unit("kin", "player1", "Disgraced Kinship", 11, 2.92)
        card_unit("gr", "player1", "Griza, Lingering Wound", 9.15, 13.77)
        card_unit("lon", "player2", "Londriel, Spellwarden", -5.5, -4)
        card_unit("tra", "player1", "Tragedy of the Wronged", 10.79, 6.33, {
            exhausted = true,
            attachments = { "Helm of Wrath" },
        })
        card_unit("l4", "player2", "Warden's Lancer", -10.5, -12.9, { attachments = { "Boots of Celerity" } })
        card_unit("l5", "player2", "Warden's Lancer", -13.4, 1.5, { exhausted = true })
        husk("husk_3", 14, 2)
        husk("husk_4", -14, 0)
        State.players.player1.mastery = 10
        State.players.player2.mastery = 10
        Bot.set_level("player1", "hard")
        activate("gr")
    end

    local function ally_gap(p)
        local best = math.huge
        for _, id in ipairs({ "kin", "tra" }) do
            best = math.min(best, dist(p, State.units[id].position))
        end
        return best
    end

    it("L3: the king's walk to the remote husk never leaves the block", function()
        griza_board()
        local here = ally_gap(State.units.gr.position)
        local a = first_move(menu("gr"))
        assert.is_truthy(a)
        assert.is_true(ally_gap(a.value.destination) <= here + 1e-6, "no farther from its nearest ally")
        -- its second step (from where the first ended)
        State.units.gr.position = a.value.destination
        State.current_activation.ap = 1
        local here2 = ally_gap(a.value.destination)
        local b = first_move(menu("gr"))
        assert.is_true(b == nil or ally_gap(b.value.destination) <= here2 + 1e-6 or ally_gap(b.value.destination) <= 10)
        off("player1", { "king_tether", "man_objective" })
        State.units.gr.position = { 9.15, 1, 13.77 }
        State.current_activation.ap = 2
        local old = first_move(menu("gr"))
        assert.is_true(ally_gap(old.value.destination) > here, "old: the walk west, away from the block")
    end)

    it("L5: a Deadly Bargain Spirit placed alone in enemy reach is priced as exposed", function()
        -- PLACED: the 2-hp Penitent on a husk beside two enemies (L G2 R5).
        husk("h5", 2, 9)
        card_unit("pen", "player1", "Revalis Penitent", 2, 9.4, { health = 2 })
        card_unit("e1", "player2", "Londriel, Spellwarden", -3, 7)
        card_unit("e2", "player2", "Gateway Guardian", -2, 11)
        card_unit("own", "player1", "Disgraced Kinship", 12, 2.6)
        Bot.set_level("player1", "hard")
        H.reset()
        assert.is_true(PP.placed_alone("player1", "pen"))
        assert.are.equal(1, Bot._M7.spirit_exposure("player1", "pen", "Tragedy of the Wronged", {}))
        off("player1", { "place_commit" })
        assert.are.equal(0, Bot._M7.spirit_exposure("player1", "pen", "Tragedy of the Wronged", {}))
        Bot.TUNE_OFF = {}
        State.units.e1.position = { -20, 1, -20 }
        State.units.e2.position = { -20, 1, -16 }
        H.reset()
        assert.is_false(PP.placed_alone("player1", "pen"), "no enemy reaches it: not alone")
        State.units.e1.position = { -3, 1, 7 }
        H.reset()
        assert.is_true(PP.placed_alone("player1", "pen"), "one enemy, no ally in support: alone")
        State.units.own.position = { 4, 1, 10 }
        H.reset()
        assert.is_false(PP.placed_alone("player1", "pen"), "one enemy, an ally beside it: not alone")
    end)

    it("K8: a unit its own activation kills (Dire 3, 2 hp) activates last", function()
        -- PLACED (K G2 R5): the 2-hp Shade engaged with a Bloodfeast Raptor.
        card_unit("sh", "player2", "Armored Revenant", 0, 0, { health = 3 })
        card_unit("ok", "player2", "Armored Revenant", -8, -8)
        card_unit("rap", "player1", "Bloodfeast Raptor", 1.6, 0)
        Bot.set_level("player2", "hard")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        H.reset()
        assert.are.equal(3, PP.activation_damage("sh"))
        local ord = Bot.unit_order("player2")
        assert.are.equal("sh", ord[#ord])
        off("player2", { "dire_last" })
        assert.are.same({ "sh", "ok" }, PP.lethal_last("player2", { "sh", "ok" }))
        Bot.TUNE_OFF = {}
        assert.are.same({ "ok", "sh" }, PP.lethal_last("player2", { "sh", "ok" }))
        State.units.sh.health = 4
        assert.are.same({ "sh", "ok" }, PP.lethal_last("player2", { "sh", "ok" }), "survives it: keeps its place")
        State.units.sh.health = 3
        assert.are.same({ "ok", "sh" }, PP.lethal_last("player2", { "sh", "ok" }), "exactly lethal: last")
    end)
end)

describe("S112 P: the last AP never walks into contact (K item 10)", function()
    it("a Berserker with 1 AP left does not end adjacent to the Revenant it cannot attack", function()
        -- PLACED: the Berserker 4.5in from an enemy Revenant, 1 AP left.
        card_unit("bz", "player2", "Bloodfrenzy Berserker", 0, 0)
        card_unit("own", "player2", "Armored Revenant", -2, -2)
        card_unit("e1", "player1", "Armored Revenant", 0, 4.5)
        Bot.set_level("player2", "hard")
        activate("bz", 1)
        local function contact(list)
            for _, a in ipairs(list) do
                local v = type(a.value) == "table" and a.value
                if v and v.action == "move" and dist(v.destination, State.units.e1.position) - 2 * R <= 1.05 then
                    return true
                end
            end
            return false
        end
        assert.is_false(contact(menu("bz")))
        -- S116 amendment: and without the joint commit (it refuses the walk
        -- into this round's reach on its own)
        off("player2", { "no_idle_contact", "joint_commit" })
        assert.is_true(contact(menu("bz")), "old: move into contact with no AP to attack")
    end)
end)

describe("S112 m4: one per-game token", function()
    it("a bid focus of another game is not read; Bot.stop drops every per-game record", function()
        PP.bid_focus_of.player2 = { uid = "x", round = State.round, game = "another game" }
        PP.plan_dir.x = { round = 1 }
        PP.act_from.x = {}
        PP.claim_walk.x = {}
        Bot.stop()
        assert.is_nil(PP.bid_focus_of.player2)
        assert.is_nil(PP.plan_dir.x)
        assert.is_nil(PP.act_from.x)
        assert.is_nil(PP.claim_walk.x)
        assert.are.same({}, PP.dp_pts_cache)
        local t = PP.game_token()
        State.init()
        assert.are_not.equal(t, PP.game_token())
    end)
end)

describe("S112 P: Andravon's Protection is not spent on a small hit from a thin hand (M item 18)", function()
    it("a full prevention of a 3-damage hit with 2 cards: declined (old: discarded)", function()
        Bot.set_level("player2", "hard")
        card_unit("xb", "player2", "Citadel Crossbowman", 0, 0, { health = 5 })
        card_unit("kn", "player2", "Knight of Astaris", 3, 0)
        card_unit("ts", "player1", "Thundersteps", 1.6, 2)
        State.players.player2.hand = { "Healing Light", "Ward of Valcaris" }
        activate("ts")
        State._legacy_effects = State._legacy_effects or {}
        State._legacy_effects.player2 = { "Divine Retribution" }
        local function ask()
            return Bot.decision_answers({
                type = "andravons_protection",
                player_key = "player2",
                context = { target_id = "kn", damage = 3, prevent = 3 },
            })[1].value
        end
        assert.are.equal("decline", ask())
        off("player2", { "card_endgame" })
        assert.is_table(ask(), "old: a card for 3 damage")
        Bot.TUNE_OFF = {}
        table.insert(State.players.player2.hand, "Rites of Might")
        assert.is_table(ask(), "a flush hand still buys the free attack")
    end)
end)
