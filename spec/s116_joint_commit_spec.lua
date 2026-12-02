-- S116 (phase 3L step 10): the joint commit and the play-test N O P items.
--
--   J   key "joint_commit": "go" is a round decision (PP.joint) -- a fight
--       with a quorum goes together; without one nobody ends in this
--       round's reach and nobody charges alone
--   K   key "king_guard": a Seeker strikes only for a win counted honestly
--       or where nothing else reaches it
--   C   key "claim_text": rulebook 12's three conditions are the claim model
--   F   key "slot_follow": the stage at the strike distance, aura slots
--
-- Every unit is a REAL CARD_DB row; positions are PLACED from the notes'
-- coordinates (said so at each board) -- the boards of the play-tests could
-- not be rebuilt exactly (the layout changed between versions, notes N).
-- Where a rule depends on a game rule the line is quoted.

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

local function first_action(list)
    local a = list[1]
    local v = a and type(a.value) == "table" and a.value
    return v and v.action or (a and a.value)
end

local function s116_off(pk)
    local t = {}
    for _, k in ipairs(Bot.S116_KEYS) do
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

local function target_of(a)
    return a and (PP.answer_target(a))
end

local function carry(uid, ...)
    State.units[uid].attachments = { ... }
end

-- ===========================================================================
-- keys
-- ===========================================================================

describe("S116 keys", function()
    it("Hard only, listed in Bot.S116_KEYS, off under TUNE_OFF", function()
        card_unit("a", "player1", "Cabra Mauler", 0, 0)
        assert.are.same({ "joint_commit", "king_guard", "claim_text", "slot_follow" }, Bot.S116_KEYS)
        for _, k in ipairs(Bot.S116_KEYS) do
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
-- J: the joint commit
-- ===========================================================================

describe("S116 J: three units that reach go in the same round", function()
    -- PLACED: a lone Knight of Astaris; two Cabra Maulers 7" off (a charge
    -- each) and a Citadel Crossbowman in shot range; the enemy has nothing
    -- else on the board.
    local function board()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("m1", "player1", "Cabra Mauler", -1.5, -8)
        card_unit("m2", "player1", "Cabra Mauler", 1.5, -8)
        card_unit("xb", "player1", "Citadel Crossbowman", 0, -10)
        Bot.set_level("player1", "hard")
    end

    it("the round's commit names all three, the shot first", function()
        board()
        local j = joint("player1")
        assert.is_true(j.go)
        assert.are.equal(1, #j.fights)
        local f = j.fights[1]
        assert.are.equal("kn", f.target)
        assert.are.equal(3, #f.members)
        assert.are.equal("xb", f.members[1], "the shot sets up first")
        local o = order("player1")
        assert.are.equal("xb", o[1])
    end)

    it("each member's strike passes as the plan's", function()
        board()
        for _, id in ipairs({ "m1", "m2" }) do
            activate(id)
            local m = menu(id)
            assert.are.equal("charge", first_action(m), id)
            assert.are.equal("kn", target_of(m[1]), id)
            State.current_activation = nil
        end
        activate("xb")
        local m = menu("xb")
        local v = m[1] and type(m[1].value) == "table" and m[1].value
        assert.is_truthy(
            v and (target_of(m[1]) == "kn" or v.action == "move"),
            "the Crossbowman shoots or steps to shoot"
        )
    end)

    it("the go is kept for the round: the members stay members after the enemy moves", function()
        board()
        local j = joint("player1")
        State.units.kn.position = { 0.5, 1, 0.5 }
        local again = scope(function()
            return PP.joint("player1")
        end)
        assert.are.equal(j, again)
        assert.is_true(again.go)
    end)
end)

describe("S116 J: no commit -- nobody walks into this round's reach, nobody charges alone", function()
    -- PLACED: one Cabra Mauler against a Knight of Astaris with two fresh
    -- Cabra Maulers beside it (no likely kill, one striker: no quorum).
    local function board()
        card_unit("me", "player1", "Cabra Mauler", 0, -20)
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("e1", "player2", "Cabra Mauler", 2.5, 1)
        card_unit("e2", "player2", "Cabra Mauler", -2.5, 1)
        Bot.set_level("player1", "hard")
    end

    it("no quorum: no go", function()
        board()
        local j = joint("player1")
        assert.is_false(j.go)
    end)

    it("the lone charge is refused", function()
        board()
        State.units.me.position = { 0, 1, -9 }
        activate("me")
        local land = Movement.charge_door_landing("me", "kn")
        assert.is_table(land, "fixture: the charge is legal")
        local v = verdict("me", land, "charge", "kn")
        assert.is_false(v.ok)
        assert.are.equal("joint: no commit this round", v.reason)
        assert.are_not.equal("charge", first_action(menu("me")))
    end)

    it("a walk to 4 inches of the enemy is refused; a walk that stays out of reach is not", function()
        board()
        activate("me")
        local v = verdict("me", { 0, 1, -5.5 }, "move")
        assert.is_false(v.ok)
        assert.are.equal("joint: into this round's reach", v.reason)
        s116_off("player1")
        local old = verdict("me", { 0, 1, -5.5 }, "move")
        assert.are_not.equal(v.reason, old.reason)
        Bot.TUNE_OFF = {}
        local back = verdict("me", { 0, 1, -23 }, "move")
        assert.is_nil((back.reason or ""):find("joint", 1, true))
    end)

    it("enemies that already acted: off its slot, a walk into their reach is still refused", function()
        board()
        for _, id in ipairs({ "kn", "e1", "e2" }) do
            State.units[id].exhausted = true
        end
        activate("me")
        local v = verdict("me", { 0, 1, -5.5 }, "move")
        assert.is_false(v.ok)
        assert.are.equal("joint: alone in reach", v.reason)
    end)

    it("two strikers without a likely kill are a quorum", function()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("m1", "player1", "Cabra Mauler", -1.5, -8)
        card_unit("m2", "player1", "Cabra Mauler", 1.5, -8)
        Bot.set_level("player1", "hard")
        local j = joint("player1")
        assert.is_true(j.go)
        local f = j.fights[1]
        assert.are.equal(2, #f.members)
        assert.is_true(f.p_kill < Bot.TUNE.GA_KILL_P, "fixture: no likely kill")
    end)

    it("a likely kill it survives is no lone first contact", function()
        board()
        State.units.kn.health = 1
        State.units.e1.position = { 14, 1, 14 }
        State.units.e2.position = { -14, 1, 14 }
        State.units.me.position = { 0, 1, -9 }
        activate("me")
        local land = Movement.charge_door_landing("me", "kn")
        local v = verdict("me", land, "charge", "kn")
        assert.is_true(v.ok, v.reason)
        local j = joint("player1")
        assert.is_true(j.go, "one striker with a likely kill is a quorum")
        assert.are.equal(1, #j.fights[1].members)
    end)
end)

describe("S116 J: the play-test cases", function()
    it("O G2 R4: Disgraced Kinship does not end 4 inches from the Guardian in the open", function()
        -- PLACED from the notes: Kinship (7.9,6.3) walked to (-0.3,2.1),
        -- 3.8" from the Gateway Guardian, 4" from the Battlecaster; the
        -- rest of the bot's block at (9..13, 2..8); the human units fresh.
        card_unit("kin", "player1", "Disgraced Kinship", 7.9, 6.3)
        card_unit("eph", "player1", "Epher, the Setting Sun", 11.4, 8.0)
        card_unit("gri", "player1", "Griza, Lingering Wound", 12.6, 2.0)
        card_unit("cus", "player1", "Brighthold Custodian", 12.1, 3.5)
        card_unit("gg", "player2", "Gateway Guardian", -3.4, 4.6)
        card_unit("bc", "player2", "Virtahn Battlecaster", -2.8, -1.6)
        card_unit("lon", "player2", "Londriel, Spellwarden", -6.5, 2.5)
        Bot.set_level("player1", "hard")
        activate("kin")
        local v = verdict("kin", { -0.3, 1, 2.1 }, "move")
        assert.is_false(v.ok)
        -- S118 amendment: with "block_close" the point is a step toward the
        -- Kinship's (closer) slot of a closing block; it likely dies there
        -- (survive under 0.5, the closing bar), so the step is refused as
        -- no arrival of the group.
        assert.is_truthy(
            v.reason:find("joint", 1, true) or v.reason == "block: a closing step it likely dies at",
            v.reason
        )
        for _, a in ipairs(menu("kin")) do
            local d = type(a.value) == "table" and a.value.action == "move" and a.value.destination
            if d then
                assert.is_true(dist(d, State.units.gg.position) > 6, "no move ends beside the Guardian")
            end
        end
    end)

    it("P G2 R4: the Herald's charge on Muq'Tovor goes only with the group", function()
        -- PLACED from the notes: Herald (-8.1,-4.1) charged Muq'Tovor
        -- (-0.4,-8.0) alone; Revenant (-5.4,-3.7), Knight (-8.7,-2.2),
        -- Sigrith (-9.9,-4.1); the human pair Muq + Boneclaw, its main
        -- group ~10" behind (Thundersteps, a Tarok Beast).
        card_unit("her", "player1", "Herald of Salvation", -8.1, -4.1)
        card_unit("rev", "player1", "Armored Revenant", -5.4, -3.7)
        card_unit("kn", "player1", "Knight of Astaris", -8.7, -2.2)
        card_unit("sig", "player1", "Sigrith Andravos", -9.9, -4.1)
        card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", -0.4, -8.0)
        carry("muq", "Trapjaw Chain")
        card_unit("bcr", "player2", "Boneclaw Raider", 1.3, -6.6)
        card_unit("ts", "player2", "Thundersteps", 6.0, 2.0)
        card_unit("tb", "player2", "Tarok Beast", 6.8, -0.1)
        Bot.set_level("player1", "hard")
        activate("her")
        local land = Movement.charge_door_landing("her", "muq")
        assert.is_table(land, "fixture: the Herald can charge")
        local v = verdict("her", land, "charge", "muq")
        local f = scope(function()
            return PP.fight_of("her")
        end)
        -- S177 (amended; owner ruling 1): another own unit can strike Muq'Tovor this round too (PP.s177_open's
        -- group), so the Herald may OPEN the fight (key "open_fight") -- the group goes in, not a single.
        if v.ok and tostring(v.reason):find("^open:") then
            assert.are.equal("open: starts the fight", v.reason)
        elseif v.ok then
            assert.is_truthy(f, "a charge that passes is the commit's")
            assert.is_true(#f.members >= 2 or f.p_kill >= Bot.TUNE.GA_KILL_P)
        else
            assert.is_truthy(v.reason:find("joint", 1, true), v.reason)
        end
        -- (the S116 check itself, pinned with the opening off: a charge that passes is the commit's)
        local saved_off = Bot.TUNE_OFF.player1
        Bot.TUNE_OFF.player1 = { open_fight = true }
        local v0 = verdict("her", land, "charge", "muq")
        local f0 = scope(function()
            return PP.fight_of("her")
        end)
        Bot.TUNE_OFF.player1 = saved_off
        if v0.ok then
            assert.is_truthy(f0, "a charge that passes is the commit's")
            assert.is_true(#f0.members >= 2 or f0.p_kill >= Bot.TUNE.GA_KILL_P)
        else
            assert.is_truthy(v0.reason:find("joint", 1, true), v0.reason)
        end
    end)

    it("P G2 R2: a Crossbowman does not run 14 inches ahead of its army", function()
        -- PLACED from the notes: (-2.7,-2.8) -> (5.3,-2.7), 8" from Muq,
        -- 10" from Thundersteps, 14" from its nearest ally.
        card_unit("xb", "player1", "Citadel Crossbowman", -2.7, -2.8)
        card_unit("rev", "player1", "Armored Revenant", -14, -10)
        card_unit("kn", "player1", "Knight of Astaris", -12, -12)
        card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", 12.0, -6.5)
        card_unit("ts", "player2", "Thundersteps", 13.0, 4.0)
        Bot.set_level("player1", "hard")
        activate("xb")
        local v = verdict("xb", { 5.3, 1, -2.7 }, "move")
        assert.is_false(v.ok)
        assert.is_truthy(v.reason:find("joint", 1, true), v.reason)
    end)

    it("N G1 R3: a Tarok Beast does not walk alone into the line", function()
        -- PLACED from the notes: the Beast ended at (6.2,-2.6) in front of
        -- the human line (Armored Revenant, Sigrith, Commander); the bot's
        -- other units 10" back.
        card_unit("tb", "player2", "Tarok Beast", 6.0, 6.0)
        card_unit("m1", "player2", "Cabra Mauler", 0, 12)
        card_unit("m2", "player2", "Cabra Mauler", 3, 13)
        card_unit("rev", "player1", "Armored Revenant", 5.0, -5.0)
        card_unit("sig", "player1", "Sigrith Andravos", 10.0, -6.0)
        card_unit("cmd", "player1", "Warfront Commander", 7.5, -7.5)
        Bot.set_level("player2", "hard")
        activate("tb")
        local v = verdict("tb", { 6.2, 1, -2.6 }, "move")
        assert.is_false(v.ok)
        assert.is_truthy(v.reason:find("joint", 1, true), v.reason)
    end)
end)

-- ===========================================================================
-- K: kings
-- ===========================================================================

describe("S116 K: a Seeker strikes only to win or out of reach", function()
    it("N G1 R3: Thundersteps does not charge into the army", function()
        -- PLACED from the notes: Thundersteps (Seeker, relic carrier)
        -- charged Commander_7 and ended inside the army -- Sigrith 5", the
        -- Revenant 5", a Crossbowman 7"; its group 7-10" away.
        card_unit("ts", "player2", "Thundersteps", 7.0, 6.5, { radius = 0.886 })
        carry("ts", "Trapjaw Chain")
        card_unit("m1", "player2", "Cabra Mauler", 9, 14)
        card_unit("m2", "player2", "Cabra Mauler", 13, 12)
        card_unit("cmd", "player1", "Warfront Commander", 5.9, -1.4)
        card_unit("sig", "player1", "Sigrith Andravos", 1.5, -3.5)
        card_unit("rev", "player1", "Armored Revenant", 10.5, -4.0)
        card_unit("xb", "player1", "Citadel Crossbowman", 6.0, -8.5)
        State.players.player2.mastery = 30
        State.players.player1.mastery = 2
        Bot.set_level("player2", "hard")
        activate("ts")
        local land = Movement.charge_door_landing("ts", "cmd")
        assert.is_table(land, "fixture: the charge is legal")
        local v = verdict("ts", land, "charge", "cmd")
        assert.is_false(v.ok)
        Bot.TUNE_OFF.player2 = { joint_commit = true }
        local k = verdict("ts", land, "charge", "cmd")
        assert.is_false(k.ok)
        assert.are.equal("king: strikes only to win or out of reach", k.reason)
    end)

    local function kar_board()
        -- PLACED from the notes (P G1 R8, 48-44): Kar-Mamok (12/14,
        -- Goredrinker Axe) charges Disciple_5 (8 hp, Trapjaw Chain) beside
        -- three refreshed human units.
        card_unit("kar", "player2", "Kar-Mamok", 1.9, 5.3, { health = 12 })
        carry("kar", "Goredrinker Axe")
        card_unit("dis", "player1", "Disciple of Anush-Vah", -3.4, 8.3)
        carry("dis", "Trapjaw Chain")
        card_unit("daa", "player1", "Dead-at-Arms", -5.5, 10.5)
        card_unit("rev", "player1", "Armored Revenant", -6.5, 6.5)
        card_unit("m1", "player1", "Cabra Mauler", -2.0, 12.0)
        State.players.player2.mastery = 48
        State.players.player1.mastery = 44
        Bot.set_level("player2", "hard")
    end

    it("P G1 R8: the carrier kill at 48-44 is no win when the Seeker dies there", function()
        kar_board()
        activate("kar")
        local land = Movement.charge_door_landing("kar", "dis")
        assert.is_table(land, "fixture: the charge is legal")
        assert.is_true(Bot.kill_value("dis", "player2", "kar") >= Bot.KILL_WIN_BONUS, "fixture: the old win bonus")
        local new = verdict("kar", land, "charge", "dis")
        assert.is_false(new.ok, new.reason)
        assert.is_true((new.husk_loss or 0) > 0, "the dropped husk is at risk")
        -- S124 (key "cost_mastery"; engine S121): July 2026 RB p16 "the
        -- opponent gains mastery equal to the defeated unit's cost" -- the
        -- Seeker's 10, no Goredrinker Axe term; the old read (key off) 10 + 1.
        assert.are.equal(
            10,
            scope(function()
                return PP.raw_mastery("kar")
            end)
        )
        Bot.TUNE_OFF.player2 = { cost_mastery = true }
        assert.are.equal(
            10 + 1,
            scope(function()
                return PP.raw_mastery("kar")
            end)
        )
        Bot.TUNE_OFF.player2 = nil
        local win = scope(function()
            return PP.honest_win("kar", "dis", 0.9, new.survive)
        end)
        assert.is_false(win)
    end)

    it("the same kill wins when nothing can answer it", function()
        kar_board()
        for _, id in ipairs({ "daa", "rev", "m1" }) do
            State.units[id] = nil
        end
        local win = scope(function()
            return PP.honest_win("kar", "dis", 0.9, 1)
        end)
        assert.is_true(win)
    end)

    it("a husk the enemy would claim counts against the win (rulebook 12)", function()
        kar_board()
        husk("h1", -6, 9)
        State.players.player1.mastery = 40
        State.players.player2.mastery = 40
        local claims = scope(function()
            return PP.claims_left("player1", "player2", "dis", nil, nil)
        end)
        assert.are.equal(1, claims)
        local gained = scope(function()
            return PP.raw_mastery("dis")
        end)
        local win = scope(function()
            return PP.honest_win("kar", "dis", 0.9, 1)
        end)
        -- 40 + the Disciple's cost and Chain against 40 - 10 (the relic
        -- swing) + 10 (h1's claim)
        assert.are.equal(40 + gained > 40, win)
        assert.is_false(scope(function()
            -- with no swing, the claim makes it a tie at best
            State.units.dis.attachments = {}
            return PP.honest_win("kar", "dis", 0.9, 1)
        end))
    end)
end)

-- ===========================================================================
-- C: claims by the rule text
-- ===========================================================================

describe("S116 C: a shot at the claimer is no contest", function()
    -- Rulebook 12: "A unit may claim if ALL three conditions are true: 1.
    -- Unit is nearby a husk (within 1"). 2. Unit is not engaged. 3. No
    -- enemies are nearby the husk (within 1")." PLACED: a husk, an own
    -- Cabra Mauler beside it, an enemy Citadel Crossbowman 17" off (its
    -- move and shot reach the claimer; its walk does not reach the husk).
    local function board()
        husk("h1", 0, 0)
        card_unit("me", "player1", "Cabra Mauler", 0, -2.2)
        card_unit("xb", "player2", "Citadel Crossbowman", 0, -17)
        Bot.set_level("player1", "hard")
    end

    it("claim_text: uncontested; old: the shot contested", function()
        board()
        assert.is_true(scope(function()
            return PP.uncontested("me", "h1")
        end))
        Bot.TUNE_OFF.player1 = { claim_text = true }
        assert.is_false(scope(function()
            return PP.uncontested("me", "h1")
        end))
    end)

    it("an enemy that can walk to the husk still contests", function()
        board()
        State.units.xb.position = { 0, 1, 9 }
        assert.is_false(scope(function()
            return PP.uncontested("me", "h1")
        end))
    end)
end)

describe("S116 C: the claim walk ends where the engine's claim check passes", function()
    -- N G2 R1, PLACED from the notes: an uncontested husk at (-2,14), an
    -- Umberland Shade 3.1" (centre) from it; the enemy far.
    it("the first move ends nearby the husk by Endgame's own measure", function()
        husk("h4", -2, 14)
        card_unit("sh", "player1", "Umberland Shade", 1.1, 14.3)
        card_unit("e1", "player2", "Cabra Mauler", 10, -14)
        Bot.set_level("player1", "hard")
        activate("sh")
        local m = menu("sh")
        local v = m[1] and type(m[1].value) == "table" and m[1].value
        assert.is_truthy(v and v.action == "move", "a move first")
        State.units.sh.position = v.destination
        local ok = Endgame.can_claim_relic("sh", "h4")
        assert.is_true(ok.valid, tostring(ok.reason))
    end)
end)

-- ===========================================================================
-- F: slots
-- ===========================================================================

describe("S116 F: slots follow the front and read real ranges", function()
    it("an aura unit's slot is within its aura of the front slot", function()
        card_unit("sig", "player1", "Sigrith Andravos", -10, -10)
        card_unit("m1", "player1", "Cabra Mauler", -12, -8)
        card_unit("m2", "player1", "Cabra Mauler", -8, -12)
        card_unit("xb", "player1", "Citadel Crossbowman", -12, -12)
        card_unit("e1", "player2", "Cabra Mauler", 10, 10)
        Bot.set_level("player1", "hard")
        local r = scope(function()
            return PP.aura_range("sig")
        end)
        assert.are.equal(6, r, "Aura of Fortitude: within 6 inches")
        local s_sig = scope(function()
            return PP.block_slot("sig")
        end)
        local s_m = scope(function()
            return PP.block_slot("m1")
        end)
        assert.is_table(s_sig)
        assert.is_true(dist(s_sig, s_m) - 2 * R <= 6)
    end)

    it("on a go the stage moves to the commit's target", function()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0)
        card_unit("m1", "player1", "Cabra Mauler", -5.5, -6)
        card_unit("m2", "player1", "Cabra Mauler", -2.5, -7)
        card_unit("xb", "player1", "Citadel Crossbowman", -5, -8)
        Bot.set_level("player1", "hard")
        assert.is_true(joint("player1").go, "fixture: a go")
        local p = scope(function()
            return PP.block_plan("player1")
        end)
        assert.is_table(p)
        assert.is_true(math.abs(p.sx) > 0.5, "fixture: off the axis")
        assert.is_true(math.abs(math.sqrt(p.sx ^ 2 + p.sz ^ 2) - Bot.TUNE.JOINT_STAGE_BACK) < 0.01)
    end)
end)
