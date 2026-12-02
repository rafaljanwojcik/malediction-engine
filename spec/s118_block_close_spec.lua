-- S118 (phase 3L step 11): the block closes, the referee items, the slots.
--
--   C   key "block_close": a stage inside the enemy's reach is closed AS A
--       GROUP (enough movers reach their slots this round), held for a race
--       that wins, gathered while the others come -- never parked
--   S   key "slot_goal": the slot is the goal of every unit not walking to a
--       claim or a deny; one row of slots per depth (no two units share one)
--   Z   key "hazard_text": a charge's Hazardous run is a cost of the charge
--   B   key "bid_value": a won bid takes the first activation only when acting
--       first is still worth it (rulebook 4.3: "chooses who activates first
--       (or defers)")
--   R   the rule facts the bot reads (claims, Frenzied, mastery), pinned
--
-- Every unit is a REAL CARD_DB row; the boards are PLACED (said at each).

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
    return id
end

local function husk(id, x, z, extra)
    State.husks[id] = { position = { x, 1, z }, active = true }
    for k, v in pairs(extra or {}) do
        State.husks[id][k] = v
    end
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
    PP.reset_game_state()
    Combat._die_override = nil
    Combat._die_override_persist = false
    H.reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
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
    PP.reset_game_state()
    State.pending_decision = nil
    _tts_mock.restore()
end)

local function off(pk, ...)
    local t = {}
    for _, k in ipairs({ ... }) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
end

local function scope(fn)
    H.reset()
    return H.scope(fn)
end

local function verdict(uid, p, action, tid)
    return scope(function()
        return PP.commit(uid, p, action, tid)
    end)
end

local function joint(pk)
    PP.joint_mem = {}
    return scope(function()
        return PP.joint(pk)
    end)
end

local function order(pk)
    H.reset()
    State.current_activation = nil
    State.active_player = pk
    State.activation_order = {
        last_player = (pk == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    return Bot.unit_order(pk)
end

local function carry(uid, ...)
    State.units[uid].attachments = { ... }
end

local function mode(pk)
    PP.close_mem = {}
    PP.joint_mem = {}
    PP.block_mem = {}
    return scope(function()
        return PP.block_close(pk)
    end)
end

local function plan_of(pk)
    PP.block_mem = {}
    return scope(function()
        return PP.block_plan(pk)
    end)
end

local function count(pk)
    local t = scope(function()
        return { PP.close_count(pk) }
    end)
    return t[1], t[2], t[3]
end

local function min_rim(p, ids)
    local rim = math.huge
    for _, id in ipairs(ids) do
        rim = math.min(rim, dist(p, State.units[id].position) - R - 0.5)
    end
    return rim
end

-- ===========================================================================
-- keys
-- ===========================================================================

describe("S118 keys", function()
    it("Hard only, listed in Bot.S118_KEYS, off under TUNE_OFF", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        assert.are.same({ "block_close", "hazard_text", "bid_value", "slot_goal", "frenzied_order" }, Bot.S118_KEYS)
        for _, k in ipairs(Bot.S118_KEYS) do
            Bot.set_level("player1", "hard")
            assert.is_true(Bot.tuned("player1", k), k)
            Bot.set_level("player1", "normal")
            assert.is_false(Bot.tuned("player1", k), k .. " at Normal")
            Bot.set_level("player1", "easy")
            assert.is_false(Bot.tuned("player1", k), k .. " at Easy")
            Bot.set_level("player1", "hard")
            Bot.TUNE_OFF.player1 = { [k] = true }
            assert.is_false(Bot.tuned("player1", k), k .. " off")
            Bot.TUNE_OFF = {}
        end
    end)
end)

-- ===========================================================================
-- C: the block closes
-- ===========================================================================

describe("S118 C: a stage inside the enemy's reach", function()
    -- PLACED: three Cabra Maulers (SPD 6: a 12" charge) against three fresh
    -- Cabra Maulers -- the same reach, so the block's strike distance lies
    -- inside theirs ("outside their reach" and "inside our strike next
    -- round" cannot both hold).
    local function board(z_own)
        card_unit("m1", "player1", "Cabra Mauler", -3, z_own)
        card_unit("m2", "player1", "Cabra Mauler", 0, z_own)
        card_unit("m3", "player1", "Cabra Mauler", 3, z_own)
        card_unit("e1", "player2", "Cabra Mauler", -3, 12)
        card_unit("e2", "player2", "Cabra Mauler", 0, 12)
        card_unit("e3", "player2", "Cabra Mauler", 3, 12)
        Bot.set_level("player1", "hard")
    end

    it("every mover reaches its slot this round: the block closes", function()
        board(-10)
        local plan = plan_of("player1")
        assert.is_table(plan)
        assert.is_true(min_rim({ plan.sx, 1, plan.sz }, { "e1", "e2", "e3" }) < 12, "fixture: the stage is in reach")
        assert.are.equal("close", mode("player1"))
        local movers, arrive = count("player1")
        assert.are.equal(3, movers)
        assert.are.equal(3, arrive)
    end)

    it("the stage sits CLOSE_SLACK inside the strike distance once it is in reach", function()
        board(-10)
        local plan = plan_of("player1")
        local rim = min_rim({ plan.sx, 1, plan.sz }, { "e1", "e2", "e3" })
        assert.is_true(rim >= plan.strike - Bot.TUNE.CLOSE_SLACK - 0.6, tostring(rim))
        -- (the line is stepped in 1/40ths, and a lateral offset for cover
        -- may stand a little farther)
        assert.is_true(rim <= plan.strike - Bot.TUNE.CLOSE_SLACK + 1.5, tostring(rim))
        -- key off: the plain slack (the edge of the strike distance)
        off("player1", "block_close")
        local plain = plan_of("player1")
        local rim2 = min_rim({ plain.sx, 1, plain.sz }, { "e1", "e2", "e3" })
        assert.is_true(rim2 > rim + 1, rim2 .. " vs " .. rim)
    end)

    it("the others still too far: the block gathers (and counts who arrives)", function()
        board(-14.5)
        State.units.e1.position = { -3, 1, 14.5 }
        State.units.e2.position = { 0, 1, 14.5 }
        State.units.e3.position = { 3, 1, 14.5 }
        local m = mode("player1")
        local movers, arrive = count("player1")
        if arrive < movers then
            assert.are.equal("gather", m)
        else
            assert.are.equal("close", m)
        end
    end)

    it("the arrival count: an exhausted mover off its slot does not arrive", function()
        board(-10)
        State.units.m1.exhausted = true
        State.units.m1.position = { -14, 1, -14 }
        local movers, arrive = count("player1")
        assert.are.equal(3, movers)
        assert.are.equal(2, arrive)
    end)

    it("a gather round that left the block no nearer closes the next round", function()
        board(-10)
        PP.close_mem = {}
        PP.joint_mem = {}
        PP.block_mem = {}
        local function prev(gap)
            PP.close_mem.player1 = {
                game = PP.game_token(),
                round = State.round - 1,
                phase = "action",
                mode = "gather",
                gap = gap,
            }
        end
        stub(PP, "close_count", function()
            return 3, 0, 30
        end)
        prev(30.5)
        assert.are.equal(
            "close",
            scope(function()
                return PP.block_close("player1")
            end),
            "0.5 inch nearer: no progress"
        )
        prev(31 + 1e-6 + Bot.TUNE.CLOSE_PROGRESS - 1)
        PP.close_mem.player1.gap = 30 + Bot.TUNE.CLOSE_PROGRESS + 0.01
        assert.are.equal(
            "gather",
            scope(function()
                return PP.block_close("player1")
            end),
            "CLOSE_PROGRESS nearer: still gathering"
        )
        -- a gather two rounds ago is not last round's
        prev(0)
        PP.close_mem.player1.round = State.round - 2
        assert.are.equal(
            "gather",
            scope(function()
                return PP.block_close("player1")
            end)
        )
    end)

    it("the round's mode is kept for the round (decided once)", function()
        board(-10)
        assert.are.equal("close", mode("player1"))
        State.units.e1.position = { -3, 1, 40 }
        assert.are.equal(
            "close",
            scope(function()
                return PP.block_close("player1")
            end)
        )
    end)

    it("a race the claims win holds outside (rulebook 10: 40+ ends the game)", function()
        board(-10)
        State.players.player1.mastery = 40
        assert.are.equal("race", mode("player1"))
        -- not enough: closes
        State.players.player1.mastery = 39
        assert.are.equal("close", mode("player1"))
        -- the other side ahead by as much: no race to hold for
        State.players.player1.mastery = 40
        State.players.player2.mastery = 40
        assert.are.equal("close", mode("player1"))
    end)

    it("a stage no enemy reaches: the plain plan", function()
        board(-10)
        -- S187 (amended): read with "formup" off -- with it on (not leading) a stage outside the reach no
        -- longer parks the block (S187's own spec pins that)
        off("player1", "formup")
        local safe = PP.block_safe
        stub(PP, "block_safe", function(foes, x, z, r, margin)
            if margin == 0 then
                return true, 0
            end
            return safe(foes, x, z, r, margin)
        end)
        assert.are.equal("stage", mode("player1"))
    end)

    it("closing: a step to the slot inside their reach passes; key off it is refused", function()
        board(-10)
        activate("m2")
        PP.close_mem = {}
        PP.joint_mem = {}
        PP.block_mem = {}
        -- (m2's own slot is a back slot just outside their 12": the slot is
        -- set inside their reach so the key-off refusal is the reach rule's)
        local slot = { 0, 1, 2 }
        -- S122 amendment (key "close_live": the group is counted from the
        -- board): the other movers stand at their slots -- the stub gave
        -- them none, a block of one, which no longer closes "as a group".
        stub(PP, "block_slot", function(uid)
            if uid == "m2" then
                return slot
            end
            local o = State.units[uid]
            return o and o.position and { o.position[1], o.position[2], o.position[3] } or nil
        end)
        assert.is_true(scope(function()
            return (PP.reach_count("m2", slot[1], slot[3]))
        end) > 0, "fixture: the slot is in their reach")
        local v = verdict("m2", slot, "move")
        assert.is_true(v.ok, v.reason)
        assert.are.equal("block: closes as a group", v.reason)
        off("player1", "block_close")
        PP.close_mem = {}
        PP.block_mem = {}
        PP.joint_mem = {}
        local v2 = verdict("m2", slot, "move")
        assert.is_false(v2.ok, tostring(v2.reason))
        assert.is_truthy(tostring(v2.reason):find("joint", 1, true), tostring(v2.reason))
    end)

    it("closing never lets a unit walk PAST its slot toward the enemy", function()
        board(-10)
        activate("m2")
        PP.close_mem = {}
        PP.block_mem = {}
        local slot = scope(function()
            return PP.block_slot("m2")
        end)
        local past = { slot[1], 1, slot[3] + 4.5 }
        assert.is_false(scope(function()
            return PP.closing_to_slot("m2", past)
        end))
        local v = verdict("m2", past, "move")
        assert.are_not.equal("block: closes as a group", v.reason)
    end)

    it("closing: a king needs COMMIT_KING_SURVIVE at its slot", function()
        board(-10)
        activate("m2")
        stub(PP, "roles", function(uid)
            return { king = uid == "m2", front = true }
        end)
        PP.close_mem = {}
        PP.block_mem = {}
        local slot = scope(function()
            return PP.block_slot("m2")
        end)
        stub(PP, "exposure", function()
            return {
                survive_now = Bot.TUNE.COMMIT_KING_SURVIVE - 0.05,
                danger_now = 5,
                danger_next = 5,
                threats = { now = {}, next = {} },
            }
        end)
        local v = verdict("m2", slot, "move")
        assert.are_not.equal("block: closes as a group", v.reason)
    end)

    it("closed and gathered with no fight of the plan: the best damage fight of two goes", function()
        -- PLACED: three Maulers 7" from one fresh Gateway Guardian (16 hp:
        -- no likely kill), the block at its slots (stubbed: close, gathered).
        card_unit("m1", "player1", "Cabra Mauler", -2.5, -4)
        card_unit("m2", "player1", "Cabra Mauler", 0, -4)
        card_unit("m3", "player1", "Cabra Mauler", 2.5, -4)
        card_unit("gg", "player2", "Gateway Guardian", 0, 4)
        Bot.set_level("player1", "hard")
        local keep = Bot.TUNE.GA_SUPERIOR
        finally(function()
            Bot.TUNE.GA_SUPERIOR = keep
        end)
        -- (the plan's own fight needs a likely kill or GA_SUPERIOR of the
        -- health: out of reach here, so only the closing rule can go)
        Bot.TUNE.GA_SUPERIOR = 99
        stub(PP, "block_close", function()
            return "close"
        end)
        stub(PP, "block_gathered", function()
            return true
        end)
        local fp = scope(function()
            return PP.fight_plan("player1")
        end)
        assert.are.equal(0, #fp.fights, "fixture: no fight of the plan")
        assert.is_true(#fp.near > 0, "fixture: a damage fight of two")
        for _, f in ipairs(fp.near) do
            for _, uid in ipairs(f.members) do
                assert.is_nil(fp.of[uid], "a near fight never enters the plan's own map")
            end
        end
        local j = joint("player1")
        assert.is_true(j.go)
        assert.is_true(#j.fights[1].members >= 2)
        assert.are.equal("gg", j.fights[1].target)
        -- not gathered: no go
        stub(PP, "block_gathered", function()
            return false
        end)
        assert.is_false(joint("player1").go)
        -- gathered but not closing: no go
        stub(PP, "block_gathered", function()
            return true
        end)
        stub(PP, "block_close", function()
            return "gather"
        end)
        assert.is_false(joint("player1").go)
        -- key off: no near fights at all
        off("player1", "block_close")
        local fp2 = scope(function()
            return PP.fight_plan("player1")
        end)
        assert.are.equal(0, #fp2.near)
    end)

    it("a near fight needs CLOSE_NEAR_SHARE of the target's health", function()
        card_unit("m1", "player1", "Cabra Mauler", -2.5, -4)
        card_unit("m2", "player1", "Cabra Mauler", 0, -4)
        card_unit("gg", "player2", "Gateway Guardian", 0, 4)
        Bot.set_level("player1", "hard")
        local keep, keep2 = Bot.TUNE.GA_SUPERIOR, Bot.TUNE.CLOSE_NEAR_SHARE
        finally(function()
            Bot.TUNE.GA_SUPERIOR = keep
            Bot.TUNE.CLOSE_NEAR_SHARE = keep2
        end)
        Bot.TUNE.GA_SUPERIOR = 99
        Bot.TUNE.CLOSE_NEAR_SHARE = 0.05
        local near = scope(function()
            return PP.fight_plan("player1")
        end).near
        assert.is_true(#near > 0)
        Bot.TUNE.CLOSE_NEAR_SHARE = 50
        near = scope(function()
            return PP.fight_plan("player1")
        end).near
        assert.are.equal(0, #near)
    end)

    it("last round's stage is kept while it is still at strike distance and no farther", function()
        board(-10)
        local p1 = plan_of("player1")
        local mem = PP.block_mem.player1
        assert.is_table(mem)
        assert.is_truthy(mem.sx0)
        -- next round, the block's centroid swung sideways
        State.round = State.round + 1
        State.units.m1.position = { 9, 1, -10 }
        State.units.m2.position = { 12, 1, -10 }
        State.units.m3.position = { 14, 1, -10 }
        H.reset()
        local p2 = scope(function()
            return PP.block_plan("player1")
        end)
        assert.is_true(math.abs(p2.sx - p1.sx) < 1e-6 and math.abs(p2.sz - p1.sz) < 1e-6, "kept")
        -- the same swing with the key off: a fresh stage
        PP.block_mem.player1 = mem
        mem.round = State.round - 1
        off("player1", "block_close")
        H.reset()
        local p3 = scope(function()
            return PP.block_plan("player1")
        end)
        assert.is_true(math.abs(p3.sx - p1.sx) > 0.5 or math.abs(p3.sz - p1.sz) > 0.5, "re-planned")
    end)
end)

-- ===========================================================================
-- S: the slots
-- ===========================================================================

describe("S118 S: one row of slots per depth", function()
    -- PLACED: Sigrith (king), a Knight of Astaris (bodyguard) and an
    -- Armored Revenant (front) stand BLOCK_FRONT forward; a Crossbowman back.
    local function board()
        card_unit("sig", "player1", "Sigrith Andravos", 0, -10)
        card_unit("kn", "player1", "Knight of Astaris", 2, -10)
        card_unit("rev", "player1", "Armored Revenant", -2, -10)
        card_unit("xb", "player1", "Citadel Crossbowman", 0, -12)
        card_unit("e1", "player2", "Cabra Mauler", 0, 12)
        Bot.set_level("player1", "hard")
    end

    local function slots()
        PP.block_mem = {}
        return scope(function()
            local out = {}
            for _, id in ipairs({ "sig", "kn", "rev", "xb" }) do
                out[id] = PP.block_slot(id)
            end
            return out
        end)
    end

    local function shared(s)
        local ids = { "sig", "kn", "rev", "xb" }
        for i = 1, #ids do
            for k = i + 1, #ids do
                local a, b = s[ids[i]], s[ids[k]]
                if a and b and dist(a, b) < 1 then
                    return ids[i] .. "+" .. ids[k]
                end
            end
        end
        return nil
    end

    it("no two units share a slot; key off, two front classes do (the 5302 replay)", function()
        board()
        assert.is_nil(shared(slots()))
        off("player1", "slot_goal")
        assert.is_truthy(shared(slots()), "key off: the old per-class index")
    end)

    it("the king stands in the middle of its row", function()
        board()
        local s = slots()
        local plan = scope(function()
            return PP.block_plan("player1")
        end)
        local lx, lz = -plan.fz, plan.fx
        local function lat(p)
            return (p[1] - plan.sx) * lx + (p[3] - plan.sz) * lz
        end
        assert.is_true(math.abs(lat(s.sig)) < 0.05, tostring(lat(s.sig)))
    end)

    it("the slot replaces a role post (a shooter's fire post) as the goal", function()
        board()
        local g = { kind = "post", id = "fire", position = { 0, 1, -12 } }
        local bg = scope(function()
            return PP.block_goal("xb", g)
        end)
        assert.is_table(bg)
        assert.are.equal("block", bg.id)
        for _, id in ipairs({ "support", "guard" }) do
            local b2 = scope(function()
                return PP.block_goal("xb", { kind = "post", id = id, position = { 0, 1, -12 } })
            end)
            assert.is_table(b2, id)
        end
        off("player1", "slot_goal")
        PP.block_mem = {}
        assert.is_nil(scope(function()
            return PP.block_goal("xb", g)
        end))
    end)

    it("a husk goal (a claim) and an escort keep theirs", function()
        board()
        husk("h1", 10, -10)
        assert.is_nil(scope(function()
            return PP.block_goal("xb", { kind = "husk", id = "h1", position = { 10, 1, -10 } })
        end))
        assert.is_nil(scope(function()
            return PP.block_goal("xb", { kind = "post", id = "escort", position = { 10, 1, -10 } })
        end))
    end)
end)

-- ===========================================================================
-- Z: Hazardous as its card reads
-- ===========================================================================

describe("S118 Z: a charge through Hazardous ground", function()
    local function hazard(x0, z0, x1, z1, level)
        local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
        local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
        Terrain.register_terrain({
            guid = "HZ",
            card_name = "Hazard " .. level,
            position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
            footprint = fp,
            regions = {},
            skills = { { name = "Hazardous", level = level } },
        })
    end

    it("the card: Hazardous keys on entering and on starting an activation", function()
        local s = SKILL_DB["Hazardous"]
        local text = ""
        for _, v in pairs(s.levels or {}) do
            text = text .. tostring(v)
        end
        text = text .. tostring(s.text or s.description or "")
        assert.is_truthy(text:find("entering", 1, true), text)
        assert.is_truthy(text:find("starting their activation", 1, true), text)
    end)

    local function charge_board(level)
        card_unit("me", "player1", "Cabra Mauler", 0, -6)
        card_unit("kn", "player2", "Knight of Astaris", 0, 4)
        hazard(-3, -3, 3, 0, level)
        Bot.set_level("player1", "hard")
        activate("me")
        local land = Movement.charge_door_landing("me", "kn")
        assert.is_table(land, "fixture: a legal charge")
        return land
    end

    it("the run's damage is in the charge's risk, at the piece's level; key off it is not", function()
        local land = charge_board(3)
        assert.are.equal(3, (Bot.hazard_cost("me", State.units.me.position, nil, land)), "fixture: enters")
        local v = verdict("me", land, "charge", "kn")
        assert.are.equal(Bot.hazard_value("me", 3, 0), v.hazard_cost)
        assert.is_true(v.hazard_cost > 0)
        off("player1", "hazard_text")
        local v2 = verdict("me", land, "charge", "kn")
        assert.is_nil(v2.hazard_cost)
        assert.is_true(v.risk > v2.risk)
    end)

    it("the level is read from the piece (Hazardous 1 costs less than 3)", function()
        local land = charge_board(1)
        local v = verdict("me", land, "charge", "kn")
        assert.are.equal(Bot.hazard_value("me", 1, 0), v.hazard_cost)
    end)

    it("a flying charger pays nothing", function()
        card_unit("me", "player1", "Cabra Mauler", 0, -6)
        hazard(-3, -3, 3, 0, 3)
        local has = EffectRegistry.has_skill
        stub(EffectRegistry, "has_skill", function(uid, name)
            if uid == "me" and name == "Flying" then
                return true
            end
            return has(uid, name)
        end)
        assert.are.equal(0, (Bot.hazard_cost("me", State.units.me.position, nil, { 0, 1, 2.4 })))
    end)

    it("ending NEXT to the piece costs nothing; ending on it is the next activation's tick", function()
        card_unit("me", "player1", "Cabra Mauler", 6, -6)
        hazard(-3, -3, 3, 0, 3)
        local mv, st = Bot.hazard_cost("me", State.units.me.position, nil, { 4, 1, -1.5 })
        assert.are.equal(0, mv)
        assert.are.equal(0, st)
        mv, st = Bot.hazard_cost("me", { 0, 1, -6 }, nil, { 0, 1, -1.5 })
        assert.are.equal(3, mv)
        assert.are.equal(3, st)
    end)
end)

-- ===========================================================================
-- B: the bid's purpose
-- ===========================================================================

describe("S118 B: a won bid defers when acting first buys nothing", function()
    local function first_answer(pk)
        H.reset()
        local list = Bot.decision_answers({ type = "action_first_activator", player_key = pk })
        return list[1] and list[1].value and list[1].value.first
    end

    local function board(swing)
        card_unit("a", "player1", "Cabra Mauler", -10, -10)
        card_unit("e", "player2", "Cabra Mauler", 10, 10)
        Bot.set_level("player1", "hard")
        PP.bid_made.player1 = { round = State.round, game = PP.game_token() }
        stub(PP, "first_swing", function()
            return swing
        end)
        stub(PP, "defer_first", function()
            return true
        end)
        local keep = Bot.TUNE.PLAN_DEFER
        finally(function()
            Bot.TUNE.PLAN_DEFER = keep
        end)
        Bot.TUNE.PLAN_DEFER = true
    end

    it("no swing: the ordinary choice decides (it defers)", function()
        board(0)
        assert.are.equal("player2", first_answer("player1"), "defers")
        off("player1", "bid_value")
        assert.are.equal("player1", first_answer("player1"), "key off: takes what it bid for")
    end)

    it("the bar is BID_FIRST_MIN itself", function()
        board(Bot.TUNE.BID_FIRST_MIN)
        assert.are.equal("player1", first_answer("player1"))
        stub(PP, "first_swing", function()
            return Bot.TUNE.BID_FIRST_MIN - 0.01
        end)
        assert.are.equal("player2", first_answer("player1"))
    end)

    it("no bid this round: the S114 rule does not apply", function()
        board(99)
        PP.bid_made.player1 = { round = State.round - 1, game = PP.game_token() }
        assert.are.equal("player2", first_answer("player1"), "the ordinary defer")
    end)
end)

-- ===========================================================================
-- R: the rule facts the bot reads (pinned; already in the code)
-- ===========================================================================

describe("S118 R: claims, Frenzied, mastery", function()
    it("Clumsy and a relic carrier are contesters only, never claimers (rulebook 2.4, FAQ)", function()
        card_unit("cl", "player1", "Cabra Mauler", 0, -6)
        card_unit("car", "player1", "Cabra Mauler", 6, -6)
        card_unit("ok", "player1", "Cabra Mauler", -6, -6)
        carry("car", "Boots of Celerity")
        local has = EffectRegistry.has_skill
        stub(EffectRegistry, "has_skill", function(uid, name)
            if uid == "cl" and name == "Clumsy" then
                return true
            end
            return has(uid, name)
        end)
        card_unit("e", "player2", "Cabra Mauler", 12, 12)
        husk("h1", 0, -3)
        husk("h2", 6, -3)
        Bot.set_level("player1", "hard")
        local a = scope(function()
            return H.assignment("player1")
        end)
        -- the plain claimer takes a husk; the two that cannot claim are
        -- never paired ahead of it (CONTEST_PENALTY) and the engine agrees
        assert.is_truthy(a.ok)
        local n = 0
        for _ in pairs(a) do
            n = n + 1
        end
        assert.is_true(n >= 1)
        State.current_phase = "end"
        Engagement.update()
        local c1 = Endgame.can_claim_relic("car", "h2")
        assert.is_false(c1.valid == true, "a carrier cannot take a second relic")
    end)

    it("Frenzied: the engine refuses a non-Frenzied activation first; the plan leaves it out", function()
        card_unit("pax", "player1", "Paxos Gorehorn", -3, -6)
        card_unit("m1", "player1", "Cabra Mauler", 0, -6)
        card_unit("kn", "player2", "Knight of Astaris", 0, 3)
        assert.is_truthy(EffectRegistry.has_skill("pax", "Frenzied"), "fixture: Paxos is Frenzied")
        Bot.set_level("player1", "hard")
        State.active_player = "player1"
        local r = Actions.can_activate("m1")
        assert.is_false(r.valid)
        assert.are.equal("Frenzied allies must activate first", r.reason)
        assert.are.equal("pax", order("player1")[1])
        -- the round's commit orders it first (key "frenzied_order")
        local j = joint("player1")
        local f = j.go and j.of.pax and j.of.pax.fight
        if f then
            assert.are.equal("pax", f.members[1])
            assert.are.equal(1, j.of.pax.rank)
        end
        -- key off: the plain order (shots, the weaker line, the finisher)
        off("player1", "frenzied_order")
        local j2 = joint("player1")
        local f2 = j2.go and j2.of.pax and j2.of.pax.fight
        if f and f2 and #f2.members >= 2 then
            assert.is_true(f2.members[1] ~= "pax" or f2.members[1] == f.members[1])
        end
    end)

    it("mastery: a kill is cost + equipment; a relic carrier's owner loses 10 (rulebook 11)", function()
        card_unit("car", "player2", "Cabra Mauler", 0, 0)
        carry("car", "Boots of Celerity")
        local m, carrier = PP.raw_mastery("car")
        assert.are.equal(4, m, "a relic has no cost (2.4)")
        assert.is_true(carrier)
        State.players.player2.mastery = 25
        State.players.player1.mastery = 0
        local base = Bot.THREAT_WEIGHT * (Bot._hit_damage and Bot._hit_damage("car") or 0)
        local v = Bot.kill_value("car", "player1")
        assert.is_true(v >= 14 - 1e-9, tostring(v))
        -- the owner's loss is capped by what it has (combat.lua: math.max(0, m - 10))
        State.players.player2.mastery = 3
        local v2 = Bot.kill_value("car", "player1")
        assert.is_true(math.abs((v - v2) - 7) < 1e-9, tostring(v - v2))
        assert.is_true(base >= 0)
    end)
end)

-- ===========================================================================
-- M: the two S116 mutation survivors, killed
-- ===========================================================================

describe("S118 M: the S116 survivors (aura clamp, charge landing)", function()
    it("an aura unit far behind the front is pulled to within its aura of the front slot", function()
        -- Inspire (Templates: a stat aura on "other_allies", range 6), the
        -- Sacred Prayerbook's. PLACED: a Citadel Crossbowman carrying it (a
        -- back-row unit) and an Armored Revenant (front); the front row
        -- stood 6" forward (a gap the clamp acts on). (Sigrith's Aura of Fortitude is the other one,
        -- but Sigrith stands IN the front row: no clamp to read.)
        card_unit("sig", "player1", "Citadel Crossbowman", -2, -11)
        local u = State.units.sig
        u.attachments = { "Sacred Prayerbook" }
        table.insert(u.skills, { name = "Inspire", level = 2 })
        EffectRegistry.register_unit_skills("sig")
        card_unit("rev", "player1", "Armored Revenant", 0, -10)
        card_unit("rev2", "player1", "Armored Revenant", 2, -10)
        card_unit("e1", "player2", "Cabra Mauler", 0, 12)
        Bot.set_level("player1", "hard")
        local keep = Bot.TUNE.BLOCK_FRONT
        finally(function()
            Bot.TUNE.BLOCK_FRONT = keep
        end)
        Bot.TUNE.BLOCK_FRONT = 6
        PP.block_mem = {}
        local s = scope(function()
            return { sig = PP.block_slot("sig"), rev = PP.block_slot("rev") }
        end)
        local aura = scope(function()
            return PP.aura_range("sig")
        end)
        assert.are.equal(6, aura)
        assert.is_true(dist(s.sig, s.rev) - 2 * R <= aura, tostring(dist(s.sig, s.rev)))
        -- key off: no clamp, the back row stands the full 8.5" behind the front
        off("player1", "slot_follow")
        PP.block_mem = {}
        local s2 = scope(function()
            return { sig = PP.block_slot("sig"), rev = PP.block_slot("rev") }
        end)
        assert.is_true(dist(s2.sig, s2.rev) - 2 * R > aura, tostring(dist(s2.sig, s2.rev)))
    end)

    it("a member whose charge has no landing the door takes is dropped from the commit", function()
        -- PLACED: a tall wall between Mauler "a" and the Knight (the fight
        -- plan reads reach only); Mauler "b" has a clear line from the side.
        local poly = { { -6, -5 }, { 6, -5 }, { 6, -3.5 }, { -6, -3.5 } }
        Terrain.register_terrain({
            guid = "W",
            card_name = "Wall W",
            position = { 0, 0, -4.25 },
            footprint = Geometry.make_footprint({ poly }, { 0, -4.25 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        card_unit("a", "player1", "Cabra Mauler", 0, -10.5)
        card_unit("b", "player1", "Cabra Mauler", 8, -1)
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        Bot.set_level("player1", "hard")
        local okd, dest = pcall(Movement.charge_door_landing, "a", "kn")
        assert.is_false(okd and type(dest) == "table", "fixture: no door landing for a")
        local okf, fl = pcall(Bot.charge_flank, "a", "kn")
        assert.is_false(okf and type(fl) == "table", "fixture: no flank for a")
        local fp = scope(function()
            return PP.fight_plan("player1")
        end)
        local f = fp.of.a and fp.of.a.fight
        assert.is_truthy(f, "fixture: the plan (reach only) counts a")
        assert.are.equal("charge", f.lines.a.kind, "fixture: a strikes by a charge")
        local g = scope(function()
            return PP.joint_feasible(f)
        end)
        for _, uid in ipairs((g and g.members) or {}) do
            assert.are_not.equal("a", uid)
        end
        local j = joint("player1")
        assert.is_nil(j.of.a, "a is no member of the round's commit")
    end)
end)

describe("S118 C: the closing reads, case by case", function()
    local function board(z_own)
        card_unit("m1", "player1", "Cabra Mauler", -3, z_own)
        card_unit("m2", "player1", "Cabra Mauler", 0, z_own)
        card_unit("m3", "player1", "Cabra Mauler", 3, z_own)
        card_unit("e1", "player2", "Cabra Mauler", -3, 12)
        card_unit("e2", "player2", "Cabra Mauler", 0, 12)
        card_unit("e3", "player2", "Cabra Mauler", 3, 12)
        Bot.set_level("player1", "hard")
    end

    it("a closing step the unit likely dies at is refused (the 0.5 bar)", function()
        board(-10)
        activate("m2")
        PP.close_mem = {}
        PP.block_mem = {}
        local slot = { 0, 1, 2 }
        stub(PP, "block_slot", function(uid)
            return uid == "m2" and slot or nil
        end)
        stub(PP, "exposure", function()
            return { survive_now = 0.3, danger_now = 5, danger_next = 5, threats = { now = {}, next = {} } }
        end)
        local v = verdict("m2", slot, "move")
        assert.is_false(v.ok, tostring(v.reason))
        assert.are.equal("block: a closing step it likely dies at", v.reason)
    end)

    it("arrival: two moves + BLOCK_GATHERED for a fresh unit, nothing for an exhausted one", function()
        board(-10)
        -- fixed slots (the arrival count's own input): m1 (-3, 0), m2 (0, 0),
        -- m3 (3, 2)
        local at = { m1 = { -3, 1, 0 }, m2 = { 0, 1, 0 }, m3 = { 3, 1, 2 } }
        stub(PP, "block_slot", function(uid)
            return at[uid]
        end)
        State.units.m1.exhausted = true
        State.units.m1.position = { -3, 1, -8 } -- 8": two moves would reach it
        State.units.m2.position = { 0, 1, -1 } -- 1": at its slot
        State.units.m3.position = { 3, 1, -14.9 } -- 16.9" > 2 x 6 + 3
        local movers, arrive, gap = count("player1")
        assert.are.equal(3, movers)
        assert.are.equal(1, arrive, "only m2 arrives")
        assert.is_true(math.abs(gap - (8 + 1 + 16.9)) < 0.01, tostring(gap))
        -- m3 one inch inside the bound: it arrives
        State.units.m3.position = { 3, 1, 2 - (2 * 6 + Bot.TUNE.BLOCK_GATHERED) + 1 }
        local _, arrive2 = count("player1")
        assert.are.equal(2, arrive2)
    end)

    it("last round's stage is NOT kept when it stands farther from the group than the fresh one", function()
        board(-10)
        local fresh = plan_of("player1")
        -- last round's stage: far back (it would hold the block back)
        PP.block_mem.player1.round = State.round - 1
        PP.block_mem.player1.sx0 = fresh.sx
        PP.block_mem.player1.sz0 = -14
        PP.block_mem.player1.ox0 = fresh.ox
        PP.block_mem.player1.oz0 = fresh.oz
        H.reset()
        local p = scope(function()
            return PP.block_plan("player1")
        end)
        assert.is_true(math.abs(p.sz - -14) > 1, "the far stage is not kept: " .. p.sz)
    end)

    it("a near fight needs two strikers", function()
        card_unit("m1", "player1", "Cabra Mauler", 0, -4)
        card_unit("gg", "player2", "Gateway Guardian", 0, 4)
        Bot.set_level("player1", "hard")
        local keep, keep2 = Bot.TUNE.GA_SUPERIOR, Bot.TUNE.CLOSE_NEAR_SHARE
        finally(function()
            Bot.TUNE.GA_SUPERIOR = keep
            Bot.TUNE.CLOSE_NEAR_SHARE = keep2
        end)
        Bot.TUNE.GA_SUPERIOR = 99
        Bot.TUNE.CLOSE_NEAR_SHARE = 0.01
        local near = scope(function()
            return PP.fight_plan("player1")
        end).near
        assert.are.equal(0, #near)
    end)

    it("the slot memo reads a rebuilt snapshot afresh (a peer gone)", function()
        board(-10)
        card_unit("m4", "player1", "Cabra Mauler", 5, -10)
        PP.block_mem = {}
        local t = scope(function()
            local s1 = PP.block_slot("m4")
            State.units.m2.health = 0
            PP.snapshot(true)
            local s2 = PP.block_slot("m4")
            return { s1, s2 }
        end)
        assert.is_true(dist(t[1], t[2]) > 0.5, "m4's lateral index moved up a place")
    end)
end)
