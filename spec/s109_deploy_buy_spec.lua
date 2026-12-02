-- S109 (phase 3L step 5): DEPLOYMENT AND BUYING AS A PLAN. Seventeen
-- hand-played games and the step-4 measurement (phase_3l.md sections 6, 8, 9):
--
--   1. a reinforcement goes where it is needed, not to the home corner
--   2. a round-1 formation with a front and a back, nothing boxed in
--   3. a stationary unit only where it does its job (else it is kept)
--   4. what to buy and what echo to keep for the round's spells
--   5. plan gaps: the Seeker in Answer the Call, Dual Spell, Thunderous
--      Devastation
--
-- Every board is driven through the bot's OWN answers (Bot.decision_answers)
-- and the engine's own doors (State.resolve_decision -> Bridge.stage_unit /
-- Bridge.place_unit), with the S109 keys on, and where the old play differs,
-- with them off too. Every unit is a REAL CARD_DB row; positions are PLACED
-- (said so at each board). S109_REPORT=1 prints the measured numbers.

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
local REPORT = os.getenv("S109_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S109_REPORT " .. string.format(...))
    end
end

local R = 0.75
local CORNER = { -15, 1, -15 } -- player1's zone (zone 4)

local S109_KEYS = { deploy_plan = true, buy_plan = true, plan_gaps = true, group_advance = true }

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function keys_off(pk)
    local t = {}
    for k in pairs(S109_KEYS) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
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

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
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

---Drive seat `pk`'s deploy turn through the bot's own first answer at every
---prompt (staging, then placement), until the turn passes on.
local function drive(pk)
    for _ = 1, 40 do
        local d = State.pending_decision
        if not d or d.player_key ~= pk or (d.type ~= "deploy_select" and d.type ~= "deploy_place") then
            return
        end
        H.reset()
        local list = Bot.decision_answers(d)
        local a = list[1]
        assert(a, "no answer for " .. d.type)
        local v = a.value
        if v == Bot.NIL then
            v = nil
        end
        if os.getenv("S109_DEBUG") then
            print(
                "DRIVE",
                d.type,
                a.label,
                type(v) == "table" and v.position and string.format("%.2f,%.2f", v.position[1], v.position[3]) or ""
            )
        end
        State.resolve_decision(v)
    end
    error("drive: the deploy turn never passed on")
end

---Stage `names` for player1 at the engine door, then start placement.
local function stage_all(names)
    for _, n in ipairs(names) do
        local res = Bridge.stage_unit("player1", n)
        assert(res.valid, "fixture: cannot stage " .. n .. ": " .. tostring(res.reason))
    end
    Phases._deploy_done_staging("player1")
    assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)
end

local function placed(pk, name)
    local out = {}
    for uid, u in pairs(State.units) do
        if u.owner == pk and u.card_name == name and u.position then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

local function in_zone(uid)
    return Movement.is_in_deployment_zone(State.units[uid].position, 4)
end

---Has `uid` a legal straight move of min(SPD, 4)" from where it stands --
---out of the zone (any of 24 directions, the engine's own
---Movement.validate_move)?
local function full_move(uid)
    local u = State.units[uid]
    local spd = u.stats and u.stats.spd
    if type(spd) ~= "number" then
        return true
    end
    spd = math.min(spd, 4)
    for k = 0, 23 do
        local a = k * 2 * math.pi / 24
        local p = { u.position[1] + spd * math.cos(a), 1, u.position[3] + spd * math.sin(a) }
        local ok, v = pcall(Movement.validate_move, uid, p)
        if ok and type(v) == "table" and v.valid then
            return true
        end
    end
    return false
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
    State.round = 1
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
    State.pending_decision = nil
    State.deploy_state = nil
    _tts_mock.restore()
end)

describe("S109 keys", function()
    it("the four keys are on at Normal and Hard, off at Easy and under TUNE_OFF", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        for k in pairs(S109_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            assert.is_false(Bot.tuned("player1", k), k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
        end
        Bot.set_level("player1", "normal")
        for k in pairs(S109_KEYS) do
            assert.is_true(Bot.tuned("player1", k), k)
        end
        Bot.TUNE_OFF.player2 = { deploy_plan = true }
        assert.is_false(Bot.tuned("player2", "deploy_plan"))
    end)
end)

-- ===========================================================================
-- (a) / (b) round 1: a formation with a front and a back
-- ===========================================================================

describe("S109 (a) round 1, the Thundersteps deck", function()
    local NAMES = { "Thundersteps", "Primal Totem", "Tarok Beast", "Tarok Beast", "Cabra Mauler" }

    local function board()
        husk("h1", 0, 0)
        husk("h2", -6, 4)
        arm(1, { "Primal Totem", "Tarok Beast", "Tarok Beast", "Cabra Mauler" }, 40, "Thundersteps")
        stage_all(NAMES)
    end

    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": every staged unit gets a legal point, nothing is boxed in, the Totem stands forward", function()
            Bot.set_level("player1", level)
            board()
            drive("player1")
            assert.are.equal(0, #State.deploy_state.staged.player1, "everything staged was placed")
            local n = 0
            for _, name in ipairs({ "Thundersteps", "Primal Totem", "Tarok Beast", "Cabra Mauler" }) do
                for _, uid in ipairs(placed("player1", name)) do
                    n = n + 1
                    assert.is_true(in_zone(uid), uid .. " in the zone")
                    assert.is_true(full_move(uid), uid .. " can move out after all are placed")
                end
            end
            assert.are.equal(5, n)
            local totem = placed("player1", "Primal Totem")[1]
            local td = dist(State.units[totem].position, CORNER)
            report("(a) %s: totem %.2f from the corner", level, td)
            assert.is_true(td >= 3.5, string.format("the Totem is not tucked behind the corner (%.2f)", td))
        end)
    end
end)

describe("S109 (b) round 1, the Sigrith deck", function()
    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": the Revenant stands forward of every Crossbowman", function()
            Bot.set_level("player1", level)
            husk("h1", 0, 0)
            arm(
                1,
                { "Citadel Crossbowman", "Citadel Crossbowman", "Citadel Crossbowman", "Armored Revenant" },
                40,
                "Sigrith Andravos"
            )
            stage_all({
                "Sigrith Andravos",
                "Citadel Crossbowman",
                "Citadel Crossbowman",
                "Citadel Crossbowman",
                "Armored Revenant",
            })
            drive("player1")
            assert.are.equal(0, #State.deploy_state.staged.player1)
            local rev = placed("player1", "Armored Revenant")[1]
            local centre = { 0, 1, 0 }
            local rd = dist(State.units[rev].position, centre)
            for _, cb in ipairs(placed("player1", "Citadel Crossbowman")) do
                local cbd = dist(State.units[cb].position, centre)
                report("(b) %s: revenant %.2f, crossbowman %.2f", level, rd, cbd)
                assert.is_true(rd < cbd, string.format("Revenant %.2f is forward of %s %.2f", rd, cb, cbd))
            end
        end)
    end
end)

-- ===========================================================================
-- (c) a reinforcement with no husk open goes to the fight, not home
-- ===========================================================================

describe("S109 (c) round 4, no husk open, the Seeker engaged at mid-board", function()
    local function board()
        -- PLACED: the Seeker at the centre engaged by a Knight; a relic
        -- carrier 3" behind it toward the home corner; two more enemies
        -- behind the Knight.
        card_unit("seek", "player1", "Thundersteps", 0, 0)
        card_unit("carrier", "player1", "Boneclaw Raider", -2.1, -2.1, { attachments = { "Fang of the Damned" } })
        card_unit("knight", "player2", "Knight of Astaris", 1.5, 1.5)
        card_unit("e2", "player2", "Citadel Crossbowman", 7, 6)
        card_unit("e3", "player2", "Armored Revenant", 6, 8)
        arm(4, { "Muq'Tovor, Bodybreaker" }, 9, "Thundersteps")
        assert.is_true(Engagement.is_engaged("seek"), "PRECONDITION: the Seeker is engaged")
        assert.is_false(Engagement.is_engaged("carrier"), "PRECONDITION: the carrier is not")
    end

    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": keys off, the old play sends it to the home corner", function()
            Bot.set_level("player1", level)
            keys_off("player1")
            board()
            drive("player1")
            local m = placed("player1", "Muq'Tovor, Bodybreaker")[1]
            assert.is_truthy(m)
            assert.is_true(in_zone(m), "the old play: home corner")
        end)

        it(level .. ": keys on, placed forward by the anchor on the enemy side", function()
            Bot.set_level("player1", level)
            board()
            drive("player1")
            local m = placed("player1", "Muq'Tovor, Bodybreaker")[1]
            assert.is_truthy(m, "Muq'Tovor is deployed")
            assert.is_false(in_zone(m), "not in the home corner")
            local p = State.units[m].position
            local kn = State.units.knight.position
            report("(c) %s: muq at (%.2f, %.2f)", level, p[1], p[3])
            assert.is_true(dist(p, kn) < dist(State.units.carrier.position, kn), "on the enemy side of its anchor")
        end)
    end
end)

-- ===========================================================================
-- (d) / (e) stationary units
-- ===========================================================================

describe("S109 (d) the Primal Totem", function()
    it("round 2, the group 12in forward: placed forward within 6in of the most allies, or kept", function()
        Bot.set_level("player1", "hard")
        card_unit("seek", "player1", "Thundersteps", -6, -6)
        card_unit("t1", "player1", "Tarok Beast", -4.5, -7.2)
        card_unit("c1", "player1", "Cabra Mauler", -7.2, -4.5)
        card_unit("e1", "player2", "Armored Revenant", 8, 8)
        card_unit("e2", "player2", "Citadel Crossbowman", 9, 6)
        arm(2, { "Primal Totem" }, 2, "Thundersteps")
        drive("player1")
        local t = placed("player1", "Primal Totem")[1]
        if t then
            assert.is_false(in_zone(t), "never in the home corner")
            local near = 0
            for _, id in ipairs({ "seek", "t1", "c1" }) do
                if Movement.rim_distance_position(id, State.units[t].position, R) <= 6 + 0.01 then
                    near = near + 1
                end
            end
            report("(d) totem forward, %d allies within 6in", near)
            assert.is_true(near >= 2, "an anchor among the group")
        else
            assert.are.equal(1, count(State.players.player1.hand, "Primal Totem"), "kept")
        end
    end)

    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": round 1 with no forward use, the Totem is not bought", function()
            Bot.set_level("player1", level)
            husk("h1", 0, 0)
            arm(1, { "Primal Totem", "Tarok Beast" }, 14, "Thundersteps")
            drive("player1")
            assert.are.equal(1, count(State.players.player1.hand, "Primal Totem"), "the Totem is kept")
            assert.are.equal(1, #placed("player1", "Thundersteps"), "the Seeker is deployed")
        end)
    end

    it("keys off: the old play buys it into the corner", function()
        Bot.set_level("player1", "hard")
        keys_off("player1")
        husk("h1", 0, 0)
        arm(1, { "Primal Totem", "Tarok Beast" }, 14, "Thundersteps")
        drive("player1")
        assert.are.equal(0, count(State.players.player1.hand, "Primal Totem"))
    end)
end)

describe("S109 (e) the Arcane Sentinel", function()
    it("round 2: placed where its 10in covers a husk the group holds", function()
        Bot.set_level("player1", "hard")
        card_unit("km", "player1", "Kar-Mamok", -8, -8)
        card_unit("ux", "player1", "Uncaged Experiment", -6, -5.2)
        husk("h1", -6, -4)
        card_unit("e1", "player2", "Armored Revenant", 9, 9)
        arm(2, { "Arcane Sentinel" }, 4, "Kar-Mamok")
        drive("player1")
        local s = placed("player1", "Arcane Sentinel")[1]
        assert.is_truthy(s, "bought and placed")
        local rim = dist(State.units[s].position, State.husks.h1.position) - R - 0.4
        report("(e) sentinel rim to the held husk %.2f", rim)
        assert.is_true(rim <= 10, "the husk is inside its 10in")
    end)

    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": no point covers a husk -- the Sentinel is kept", function()
            Bot.set_level("player1", level)
            card_unit("km", "player1", "Kar-Mamok", -13, -13)
            husk("h1", 8, 8)
            card_unit("e1", "player2", "Armored Revenant", 9, 9)
            arm(2, { "Arcane Sentinel" }, 4, "Kar-Mamok")
            drive("player1")
            assert.are.equal(0, #placed("player1", "Arcane Sentinel"))
            assert.are.equal(1, count(State.players.player1.hand, "Arcane Sentinel"), "kept")
        end)
    end
end)

-- ===========================================================================
-- (f) what to buy and what to keep
-- ===========================================================================

describe("S109 (f) the purchase plan keeps echo for the round's spell", function()
    local function atc_board()
        -- PLACED: a Knight engaged by an enemy Tarok Beast mid-board; the
        -- Seeker still in its zone.
        card_unit("kn", "player1", "Knight of Astaris", 0, 0)
        card_unit("tb", "player2", "Tarok Beast", 1.6, 0)
        arm(3, { "Answer the Call", "Citadel Crossbowman" }, 12, "Sigrith Andravos")
        assert.is_true(Engagement.is_engaged("kn"), "PRECONDITION: an ally is engaged")
    end

    for _, level in ipairs({ "hard", "normal" }) do
        it(level .. ": Answer the Call + the Seeker in its zone + an engaged ally: echo for both is kept", function()
            Bot.set_level("player1", level)
            atc_board()
            drive("player1")
            assert.are.equal(0, #placed("player1", "Sigrith Andravos"), "the Seeker is not staged")
            assert.is_true(State.players.player1.echo >= 12, "echo for the cast and the Seeker is kept")
            H.reset()
            local plan = H.scope(function()
                return Bot._P.plan_reinforce("player1")
            end)
            assert.is_truthy(plan, "the cast is planned")
            assert.are.equal("Sigrith Andravos", plan.card_pick, "with the Seeker")
        end)
    end

    it("keys off: the old play stages the Seeker", function()
        Bot.set_level("player1", "hard")
        keys_off("player1")
        atc_board()
        drive("player1")
        assert.are.equal(1, #placed("player1", "Sigrith Andravos"))
    end)

    it("the Liena deck: a castable spell with a target keeps its echo", function()
        Bot.set_level("player1", "hard")
        assert.is_nil(Bot.spell_exclusion("Choice of Brutality"), "PRECONDITION: the bot casts it")
        -- PLACED: a slow enemy 9" away -- near enough to be the spell's
        -- target this round, out of reach of the Seeker (no screen needed).
        card_unit("km", "player1", "Kar-Mamok", 0, 0)
        card_unit("sc", "player2", "Stitched Corpse", 9, 0)
        arm(3, { "Choice of Brutality", "Uncaged Experiment" }, 5, "Kar-Mamok")
        drive("player1")
        assert.are.equal(0, #placed("player1", "Uncaged Experiment"), "the unit waits")
        assert.is_true(State.players.player1.echo >= 3, "echo kept for the spell")
    end)
end)

-- ===========================================================================
-- (g) never dropped alone into enemy reach
-- ===========================================================================

describe("S109 (g) a placement into the reach of three enemies with no support", function()
    local function board()
        -- PLACED: the only forward anchor is a Totem (no attack); three
        -- enemies stand round it, one contesting the husk beside it.
        card_unit("totem", "player1", "Primal Totem", 0, 0)
        card_unit("e1", "player2", "Tarok Beast", 3.5, 0)
        card_unit("e2", "player2", "Tarok Beast", 0, 3.5)
        card_unit("e3", "player2", "Cabra Mauler", 3, -3)
        husk("h1", 1.8, -1.8)
        arm(2, { "Muq'Tovor, Bodybreaker" }, 9, "Thundersteps")
        -- The Seeker deployed earlier, at home (an anchor in the zone).
        card_unit("seek", "player1", "Thundersteps", -13, -13)
    end

    it("keys off: the old Hard play reinforces by the contested husk", function()
        Bot.set_level("player1", "hard")
        keys_off("player1")
        board()
        drive("player1")
        local m = placed("player1", "Muq'Tovor, Bodybreaker")[1]
        assert.is_truthy(m)
        assert.is_true(dist(State.units[m].position, State.units.totem.position) < 4)
    end)

    it("keys on: refused for a non-screen unit (home, or not bought)", function()
        Bot.set_level("player1", "hard")
        board()
        drive("player1")
        local m = placed("player1", "Muq'Tovor, Bodybreaker")[1]
        if m then
            report("(g) muq at (%.2f, %.2f)", State.units[m].position[1], State.units[m].position[3])
            assert.is_true(dist(State.units[m].position, State.units.totem.position) > 6, "not by the Totem")
        end
    end)
end)

-- ===========================================================================
-- (h) plan gaps
-- ===========================================================================

describe("S109 (h) plan gaps", function()
    local function activate(uid, ap)
        local owner = State.units[uid].owner
        State.current_phase = "action"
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

    local function names(list)
        local out = {}
        for _, s in ipairs(list) do
            out[s.card_name] = s
        end
        return out
    end

    it("Dual Spell: Polinore's second channel from hand is offered", function()
        Bot.set_level("player1", "hard")
        card_unit("pol", "player1", "Polinore, Prime Archivist", 0, 0)
        card_unit("e1", "player2", "Tarok Beast", 5, 0)
        State.players.player1.hand = { "Twin Flames" }
        State.players.player1.echo = 10
        activate("pol")
        local act = State.current_activation
        act.spell_played = true
        act.channel_played = true
        act.channels_played_from_hand = 1
        local ok_play = Spells.can_play_spell("player1", "Twin Flames")
        assert.is_true(ok_play.valid, "PRECONDITION: the engine accepts the second channel")
        H.reset()
        assert.is_truthy(names(Bot.castable_spells("player1", "pol"))["Twin Flames"], "offered")
        keys_off("player1")
        H.reset()
        Bot._tried = nil
        assert.is_nil(names(Bot.castable_spells("player1", "pol"))["Twin Flames"], "the old play: never")
    end)

    it("Thunderous Devastation is planned when the upgrade kills", function()
        Bot.set_level("player1", "hard")
        card_unit("ts", "player1", "Thundersteps", 0, 0)
        -- A wounded enemy in contact: a hit kills it, a graze does not.
        card_unit("e1", "player2", "Armored Revenant", 1.6, 0, { health = 7 })
        State.players.player1.hand = { "Thunderous Devastation" }
        State.players.player1.echo = 6
        activate("ts", 1)
        H.reset()
        local s = names(Bot.castable_spells("player1", "ts"))["Thunderous Devastation"]
        assert.is_truthy(s, "planned")
        assert.are.equal("ts", s.seeker_plan.picks[0], "on the active unit")
        keys_off("player1")
        H.reset()
        Bot._tried = nil
        assert.is_nil(names(Bot.castable_spells("player1", "ts"))["Thunderous Devastation"], "the old play: never")
    end)

    it("Thunderous Devastation is not planned when the plain swing already kills", function()
        Bot.set_level("player1", "hard")
        card_unit("ts", "player1", "Thundersteps", 0, 0)
        card_unit("e1", "player2", "Armored Revenant", 1.6, 0, { health = 2 })
        State.players.player1.hand = { "Thunderous Devastation" }
        State.players.player1.echo = 6
        activate("ts", 1)
        H.reset()
        assert.is_nil(names(Bot.castable_spells("player1", "ts"))["Thunderous Devastation"])
    end)
end)

-- ===========================================================================
-- (r) the step-3/4 review and the round-3 play-tests, folded into step 5
-- ===========================================================================

describe("S109 (r) review and play-test fixes", function()
    local function activate(uid, ap)
        local owner = State.units[uid].owner
        State.current_phase = "action"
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

    local function menu(uid)
        H.reset()
        Engagement.update()
        local d = {
            type = "action_choose_action",
            player_key = State.units[uid].owner,
            context = { unit_id = uid, ap = State.current_activation.ap },
        }
        Bot._sample_memo = {}
        local ok, list = pcall(Bot.action_answers, d)
        Bot._sample_memo = nil
        assert(ok, tostring(list))
        return list
    end

    local function husk_rim(p, uid, hid)
        return dist(p, State.husks[hid].position) - State.units[uid].base_radius - 0.4
    end

    it("BLOCKER 1: an own claimer never walks off its claim to deny an equal one", function()
        husk("h1", -2.8, 0)
        husk("h2", 5.5, 0)
        card_unit("mau", "player2", "Cabra Mauler", -1.4, 0)
        card_unit("arch", "player1", "Deadeye Archer", 6.9, 0)
        card_unit("far", "player1", "Armored Revenant", -14, 14)
        Bot.set_level("player2", "hard")
        activate("mau")
        local v = menu("mau")[1].value
        if type(v) == "table" and v.destination then
            assert.is_true(husk_rim(v.destination, "mau", "h1") <= 1.001, "still on its own claim")
        end
    end)

    it("MAJOR 2: a 3-hp Seeker is not sent to a free husk under two archers", function()
        husk("h1", 0, 4)
        card_unit("sig", "player2", "Sigrith Andravos", 0, 0, { health = 3 })
        card_unit("own", "player2", "Armored Revenant", 0, -3)
        card_unit("a1", "player1", "Farsight Ambusher", -5, 20.5)
        card_unit("a2", "player1", "Farsight Ambusher", 5, 20.5)
        Bot.set_level("player2", "hard")
        activate("sig")
        H.reset()
        local hid = H.scope(function()
            return PP.free_husk("sig")
        end)
        assert.is_nil(hid)
        local v = menu("sig")[1].value
        if type(v) == "table" and v.destination then
            assert.is_true(husk_rim(v.destination, "sig", "h1") > 1, "not into the halo")
        end
    end)

    it("MAJOR 3: a fire post sees its target (line of sight, units block)", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, -8)
        card_unit("frt", "player2", "Armored Revenant", 0, 1.5)
        card_unit("tgt", "player1", "Cabra Mauler", 0, 9.5, { exhausted = true })
        Bot.set_level("player2", "hard")
        activate("xb")
        H.reset()
        local g = H.scope(function()
            return PP.post_goal("xb", Bot.move_goal("xb"))
        end)
        if g and g.id == "fire" then
            local los = Movement.has_los_to_base(g.position, State.units.tgt.position, R)
            assert.is_true(los.clear, "the post has the shot")
        end
    end)

    it("MAJOR 4: a Priest with a kill shot shoots before it prays", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0)
        card_unit("o1", "player2", "Armored Revenant", 2.5, -1)
        card_unit("o2", "player2", "Armored Revenant", -2.5, -1)
        card_unit("tgt", "player1", "Deadeye Archer", 0, 5, { health = 1 })
        Bot.set_level("player2", "hard")
        activate("pri")
        local v = menu("pri")[1].value
        assert.are.equal("attack", type(v) == "table" and v.action or tostring(v))
    end)

    it("MAJOR 5: a group nobody reaches is WAITING (its fronts may step forward alone)", function()
        card_unit("a", "player2", "Armored Revenant", 0, 0)
        card_unit("b", "player2", "Armored Revenant", 0, -3)
        card_unit("e1", "player1", "Armored Revenant", 0, 22)
        Bot.set_level("player2", "hard")
        State.round = 3
        H.reset()
        assert.is_true(H.scope(function()
            return PP.group_waiting("player2")
        end))
        card_unit("e2", "player1", "Tarok Beast", 0, 12)
        H.reset()
        assert.is_false(
            H.scope(function()
                return PP.group_waiting("player2")
            end),
            "an enemy reaches it: not waiting"
        )
    end)

    it("play-test 1: a Sentinel an enemy can reach this round is held last", function()
        card_unit("sen", "player2", "Arcane Sentinel", 0, 0)
        card_unit("a1", "player2", "Cabra Mauler", 6, 0)
        card_unit("e1", "player1", "Armored Revenant", 0, 18)
        Bot.set_level("player2", "hard")
        State.current_phase = "action"
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        H.reset()
        local ord = Bot.unit_order("player2")
        assert.are.equal("sen", ord[#ord])
    end)

    it("play-test 2: a Seeker losing the race walks to a free husk the acted enemies could reach", function()
        husk("h4", -14, -2)
        card_unit("km", "player2", "Kar-Mamok", -13.5, 7.9)
        card_unit("bz", "player1", "Bloodfrenzy Berserker", -3.5, -10, { exhausted = true })
        Bot.set_level("player2", "hard")
        State.players.player1.mastery = 26
        State.players.player2.mastery = 0
        activate("km")
        H.reset()
        local hid = H.scope(function()
            return PP.free_husk("km")
        end)
        assert.are.equal("h4", hid)
        State.players.player1.mastery = 0
        H.reset()
        local lvl = H.scope(function()
            return PP.free_husk("km")
        end)
        assert.is_nil(lvl, "level: the king stays wary")
    end)

    it("play-test 3: Andravon's Protection on a lethal hit and on a full prevention with Divine Retribution", function()
        Bot.set_level("player2", "hard")
        card_unit("xb", "player2", "Citadel Crossbowman", 0, 0, { health = 5 })
        card_unit("kn", "player2", "Knight of Astaris", 3, 0)
        card_unit("ts", "player1", "Thundersteps", 1.6, 2)
        State.players.player2.hand = { "Healing Light", "Ward of Valcaris", "Rites of Might" }
        local lethal = Bot.decision_answers({
            type = "andravons_protection",
            player_key = "player2",
            context = { target_id = "xb", damage = 6, prevent = 3 },
        })
        assert.is_table(lethal[1].value)
        assert.is_string(lethal[1].value.card_name, "discards to save it")
        activate("ts")
        State._legacy_effects = State._legacy_effects or {}
        State._legacy_effects.player2 = { "Divine Retribution" }
        local full = Bot.decision_answers({
            type = "andravons_protection",
            player_key = "player2",
            context = { target_id = "kn", damage = 3, prevent = 3 },
        })
        assert.is_table(full[1].value)
        assert.is_string(full[1].value.card_name, "a full prevention buys the free attack")
        keys_off("player2")
        local old = Bot.decision_answers({
            type = "andravons_protection",
            player_key = "player2",
            context = { target_id = "kn", damage = 3, prevent = 3 },
        })
        assert.are.equal("decline", old[1].value, "keys off: declined")
    end)

    it("play-test 4: losing the race bids up (PP.first_swing)", function()
        card_unit("ts", "player2", "Thundersteps", 0, 0)
        card_unit("e1", "player1", "Armored Revenant", 2, 0, { health = 3 })
        Bot.set_level("player2", "hard")
        H.reset()
        local level = PP.first_swing("player2")
        State.players.player1.mastery = 30
        State.players.player2.mastery = 0
        H.reset()
        assert.is_true(PP.first_swing("player2") > level + 1e-6)
    end)

    it("play-test 5: Great Shield goes to the Shield Wall Knight, not the Crossbowman", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("kn", "player2", "Knight of Astaris", -6, -6)
        card_unit("e1", "player1", "Armored Revenant", 2, 4)
        Bot.set_level("player2", "hard")
        H.reset()
        local rows = Bot._M6S1.rank_targets("player2", "Great Shield", { "xb", "kn" }, false)
        assert.are.equal("kn", rows[1].unit_id)
    end)

    it("play-test J4: Writhing Pain only on a target the active unit can attack", function()
        card_unit("mor", "player2", "Countess Morrida Umberland", 0, 0)
        card_unit("far", "player1", "Armored Revenant", 0, 21)
        State.players.player2.hand = { "Writhing Pain" }
        State.players.player2.echo = 6
        Bot.set_level("player2", "hard")
        activate("mor")
        H.reset()
        for _, s in ipairs(Bot.castable_spells("player2", "mor")) do
            assert.are_not.equal("Writhing Pain", s.card_name)
        end
    end)
end)
