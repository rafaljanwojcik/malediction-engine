-- S107 (phase 3L step 4): THE ROUND AS A PLAN. Six hand-played games and a
-- review after step 3 (play-test notes E / F / G, phase_3l_games.md):
--
--   1. deny the enemy's claim (rule 20)       PP.enemy_claims / deny_options / plan_menu
--   2. take the claim nobody can contest      PP.free_claim / PP.ray_run
--   3. kings: superiority, retreat, the kill  PP.commit / PP.retreat_moves / should_leave
--   4. the order of activations               PP.round_order / PP.defer_first
--   5. initiative by stake                    PP.first_swing / PP.bid_card
--   6. a spell move passes the verdict        cast_commit
--   7. the score race                         PP.race
--   8. minors (next round's risk, the shot from contact)
--
-- Each board: the OLD answer with the S107 keys off, the right one with them
-- on. Every unit is a REAL CARD_DB row. Positions come from the notes where
-- they give them; the rest are PLACED (said so at each board).
-- S107_REPORT=1 prints the measured numbers.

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
local REPORT = os.getenv("S107_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S107_REPORT " .. string.format(...))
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

local function husk_rim(p, uid, hid)
    return dist(p, State.husks[hid].position) - State.units[uid].base_radius - 0.4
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
    Bot._sample_memo = {}
    local ok, list = pcall(Bot.action_answers, d)
    Bot._sample_memo = nil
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

local function target_of(a)
    local tid = PP.answer_target(a)
    return tid
end

local S107_KEYS = {
    deny = true,
    claim_tempo = true,
    king_play = true,
    round_plan = true,
    bid_stake = true,
    cast_commit = true,
    race = true,
    next_risk = true,
}

local function keys_off(pk)
    local t = {}
    for k in pairs(S107_KEYS) do
        t[k] = true
    end
    -- S114 amendment: the old play is also without S114's keys (its
    -- "charge_flank" finds charges the old straight-in door missed, so an
    -- "old menu ended" fixture would otherwise charge).
    for _, k in ipairs(Bot.S114_KEYS) do
        t[k] = true
    end
    -- S116 amendment: and without S116's keys (the joint commit refuses the
    -- old walk into reach before the verdict this fixture pins is read).
    for _, k in ipairs(Bot.S116_KEYS) do
        t[k] = true
    end
    -- S122 amendment: and without S122's "edge_slide" (it slides the
    -- off-board goal-line point back onto the board, so the old Seeker by
    -- the edge would reach the halo without claim_tempo's ray).
    t.edge_slide = true
    Bot.TUNE_OFF[pk] = t
end

local function keys_on()
    Bot.TUNE_OFF = {}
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
    _tts_mock.restore()
end)

describe("S107 keys", function()
    it("the eight keys are on at Normal and Hard, off at Easy and under TUNE_OFF", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        for k in pairs(S107_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            assert.is_false(Bot.tuned("player1", k), k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
        end
        Bot.set_level("player1", "normal")
        for k in pairs(S107_KEYS) do
            assert.is_true(Bot.tuned("player1", k), k)
        end
        Bot.TUNE_OFF.player2 = { deny = true }
        assert.is_false(Bot.tuned("player2", "deny"))
    end)
end)

-- ===========================================================================
-- 1. deny the enemy's claim
-- ===========================================================================

describe("S107 1: deny the enemy's claim", function()
    it("PP.enemy_claims reads the round-end claims and their stake (the game when it wins it)", function()
        husk("h1", 0, 6)
        card_unit("arch", "player1", "Deadeye Archer", 0, 4.6)
        card_unit("beast", "player1", "Tarok Beast", 6, 6.3) -- Clumsy: no claim
        card_unit("weav", "player2", "Momentum Weaver", 0, -4)
        Bot.set_level("player2", "hard")
        H.reset()
        local c = H.scope(function()
            return PP.enemy_claims("player2")
        end)
        assert.are.equal(1, #c)
        assert.are.equal("arch", c[1].uid)
        assert.are.equal(10, c[1].stake)
        State.players.player1.mastery = 30
        H.reset()
        c = H.scope(function()
            return PP.enemy_claims("player2")
        end)
        assert.is_true(c[1].stake >= 100, "a claim that wins the game is worth the game")
    end)

    -- Notes G (game 2 R6): a Momentum Weaver (RNG 10) shot a Clumsy
    -- Fleshripper twice and left the 8-hp Deadeye Archer on the husk -- the
    -- only claim, worth the game (31 -> 41). PLACED: the Fleshripper in
    -- contact with the Weaver, the Archer 7" off.
    it("the Weaver aims at the claim that wins the game, not the Clumsy unit in contact", function()
        husk("h1", 0, 6)
        card_unit("arch", "player1", "Deadeye Archer", 0, 7.4, { health = 8 })
        card_unit("flesh", "player1", "Fleshripper", 1.0, 0.9, { health = 3 })
        card_unit("weav", "player2", "Momentum Weaver", -0.4, -0.5)
        State.players.player1.mastery = 31
        State.players.player2.mastery = 22
        Bot.set_level("player2", "hard")
        activate("weav")
        keys_off("player2")
        local old = menu("weav")
        report("1b old: %s", table.concat(labels(old), " | "))
        keys_on()
        local new = menu("weav")
        report("1b new: %s", table.concat(labels(new), " | "))
        -- NOT REPRODUCED: on this board the old Hard menu already shoots the
        -- Archer (H.value's claimant bonus); the notes do not give the board
        -- that made it shoot the Fleshripper. Kept as the new answer's guard.
        assert.are.equal("arch", target_of(new[1]), "the claimer is attacked first")
    end)

    -- Notes E (game 1 R4): a Mauler with Knockback stood beside the single
    -- enemy contesting ITS husk and ended. Positions from the note (husk_1
    -- (12,-9), Mauler (11.7,-7.2), Revenant (11.2,-10.4)).
    it("a holder charges the lone enemy contesting its husk (it ended before)", function()
        husk("h1", 12, -9)
        card_unit("mau", "player2", "Cabra Mauler", 11.7, -7.2)
        card_unit("rev", "player1", "Armored Revenant", 11.2, -10.4)
        card_unit("far", "player1", "Armored Revenant", -12, 12) -- PLACED
        Bot.set_level("player2", "hard")
        activate("mau")
        keys_off("player2")
        local old = menu("mau")
        report("1c old: %s", table.concat(labels(old), " | "))
        keys_on()
        local new = menu("mau")
        report("1c new: %s", table.concat(labels(new), " | "))
        if REPORT then
            H.reset()
            local la = Bot.legal_actions("mau", { moves = false })
            for _, e in ipairs(la) do
                report("1c legal %s %s", tostring(e.kind), tostring(e.target_id))
            end
            local okc, vc = pcall(Movement.validate_charge, "mau", "rev")
            report("1c validate_charge %s %s", tostring(okc and vc.valid), tostring(okc and vc.reason))
        end
        assert.are.equal("end activation", old[1].label, "fixture: the old holder ended")
        -- No charge lands there (the husk's base is in the lane): the holder
        -- steps into contact with the contester, staying in the halo, and its
        -- next answer is the attack (Knockback then prices the push).
        local v = new[1].value
        assert.is_table(v)
        -- S114 amendment ("charge_flank"): a flank landing the engine's
        -- charge door accepts now exists, so the holder CHARGES into contact
        -- -- still at the husk; without the key it steps (as before).
        assert.is_true(v.action == "move" or v.action == "charge", tostring(v.action))
        assert.is_true(dist(v.destination, State.units.rev.position) - 1.5 <= 1.001, "in contact")
        assert.is_true(husk_rim(v.destination, "mau", "h1") <= 1.001, "still at the husk")
        if v.action == "charge" then
            local land = Phases._charge_landing("mau", "rev", v.destination)
            assert.is_true(land.valid, "the door accepts the flank landing")
        end
        H.reset()
        local bl = H.scope(function()
            return PP.blockers("player2")
        end)
        assert.are.equal("contester", bl.rev and bl.rev.kind)
    end)

    -- Notes G (game 2 R6): a Spellbound Devourer (16 hp, Pull) walked 5" to
    -- (5.4, 1.1), 4.8" from the husk the Archer stood beside, and ended: no
    -- attack, no contest. PLACED: the husk (0.6, 1), the Archer beside it,
    -- two Dead-at-Arms and Morrida behind it; the human at 31.
    it("with the game at stake a unit contests or engages the claimer", function()
        husk("h1", 0.6, 1.0)
        card_unit("arch", "player1", "Deadeye Archer", -0.9, 1.0, { health = 8 })
        card_unit("d1", "player1", "Dead-at-Arms", -3.5, 3.0)
        card_unit("d2", "player1", "Dead-at-Arms", -3.5, -1.0)
        card_unit("mor", "player1", "Countess Morrida Umberland", -6.5, 1.0)
        card_unit("dev", "player2", "Spellbound Devourer", 10.4, 1.1)
        State.players.player1.mastery = 31
        State.players.player2.mastery = 22
        Bot.set_level("player2", "hard")
        activate("dev")
        keys_off("player2")
        -- S111 amendment: the old menu read without "manoeuvre" too (it
        -- would reposition the idle Devourer instead of ending).
        Bot.TUNE_OFF.player2.manoeuvre = true
        local old = menu("dev")
        keys_on()
        local new = menu("dev")
        report("1d old: %s / new: %s", table.concat(labels(old), " | "), table.concat(labels(new), " | "))
        local v = new[1].value
        assert.is_table(v)
        assert.is_truthy(v.destination, "a move or a charge")
        local p = v.destination
        report("1d new dest (%.2f, %.2f) target %s", p[1], p[3], tostring(target_of(new[1])))
        -- AMENDED S250: was `assert.are.equal("end activation", old[1].label)`.
        -- The husk stands in the straight lane to the Archer; since 2026-12-15
        -- a landing round its side keeps the base on a traced line (decisions.md,
        -- "judged by its base") and S250 gives the bots that landing (the charge
        -- aid's, measured (1.32, 1.92)) -- so the menu read WITHOUT the keys
        -- charges the claimer too. The keys still never leave it idle.
        -- (S250 fix round: pinned -- the measured fixture charges; with
        -- Bot.SIDE_CHARGES = false it ends, and this goes red.)
        assert.are.equal("charge arch", old[1].label, "the old menu charges the claimer")
        local od = old[1].value.destination
        assert.is_true(Phases._charge_landing("dev", "arch", od).valid, "the door accepts the old menu's landing")
        -- S114 amendment ("charge_flank"): a flank landing on the claimer the
        -- charge door accepts now exists -- the charge engages it at once.
        if v.action == "charge" then
            assert.are.equal("arch", target_of(new[1]))
            assert.is_true(dist(p, State.units.arch.position) - 1.5 <= 1.001, "it engages the claimer")
            return
        end
        -- Two moves away: the first leg now, the contest on the second.
        State.units.dev.position = { p[1], 1, p[3] }
        State.current_activation.ap = 1
        local second = menu("dev")
        local p2 = second[1].value and second[1].value.destination
        report("1d second: %s", table.concat(labels(second), " | "))
        assert.is_truthy(p2, "the second leg is a move")
        local near = husk_rim(p2, "dev", "h1") <= 1.001 or dist(p2, State.units.arch.position) - 1.5 <= 1.001
        assert.is_true(near, "it ends contesting the husk or engaging the claimer")
    end)

    it("a Knockback stop that takes the claimer out of claim range is worth the stake", function()
        -- A shot's Knockback (no contact): the Archer stands at the husk.
        husk("h1", 0, 3)
        card_unit("weav", "player2", "Momentum Weaver", -4, 1.6)
        card_unit("arch", "player1", "Deadeye Archer", 0, 1.6)
        card_unit("own", "player2", "Cabra Mauler", 2.6, -2.0)
        card_unit("own2", "player2", "Cabra Mauler", -2.6, -2.0)
        Bot.set_level("player2", "hard")
        activate("weav")
        H.reset()
        local here = PP.claim_value_at("player2", "arch", { 0, 1, 1.6 })
        local off = PP.claim_value_at("player2", "arch", { 4, 1, 1.6 })
        report("1e claim value here %.1f, pushed %.1f", here, off)
        assert.is_true(off - here >= 10 - 1e-9)
        -- the read leaves the engagement pairs as it found them.
        assert.is_false(Engagement.is_engaged("arch"))
        local d = {
            type = "knockback_decision",
            player_key = "player2",
            context = { target_id = "arch", attacker_id = "weav", max_inches = 4, pending_damage = 0 },
        }
        keys_off("player2")
        if REPORT then
            for n = 1, 4 do
                local ok, st = pcall(Movement.forced_move_stop, "arch", 1, 0, n)
                report(
                    "1e n=%d ok=%s stop=%s val=%s",
                    n,
                    tostring(ok),
                    (ok and type(st) == "table" and st.stop_pos) and string.format("%.2f", st.stop_pos[1])
                        or tostring(st),
                    tostring(ok and st.stop_pos and Bot._M6S3.value_at("player2", "arch", st.stop_pos, 0))
                )
            end
            report("1e buttons %s", tostring(Bot._M6S3.buttons()))
        end
        local old_n = Bot._M6S3.forced_choice(d, "push")
        keys_on()
        local new_n = Bot._M6S3.forced_choice(d, "push")
        report("1e push old %d new %d", old_n, new_n)
        assert.is_true(new_n >= 2, "pushed out of claim range")
    end)

    it("an engaged unit contesting a husk does not leave it (unless it is about to die)", function()
        husk("h1", 0, 0)
        card_unit("xb", "player2", "Citadel Crossbowman", -1.2, -0.6)
        card_unit("rev", "player1", "Armored Revenant", 1.2, -0.6)
        Bot.set_level("player2", "hard")
        activate("xb")
        keys_off("player2")
        H.reset()
        local old = H.scope(function()
            return PP.should_leave("xb")
        end)
        keys_on()
        H.reset()
        local new, why = H.scope(function()
            return PP.should_leave("xb")
        end)
        report("1f leave old %s new %s (%s)", tostring(old), tostring(new), tostring(why))
        assert.is_true(old, "fixture: the old shooter leaves")
        assert.is_false(new)
    end)
end)

-- ===========================================================================
-- 2. claim tempo
-- ===========================================================================

describe("S107 2: the claim nobody can contest", function()
    -- Notes E, games 1 and 2 round 1: Thundersteps / Kar-Mamok (base 1.182")
    -- stopped 2.66" from husk_4 (-2, 14). Reproduced headless (seed 111): the
    -- second move starts at (5.38, 13.62); the goal-line point is off the
    -- board (the husk is 1" from the edge), the 15-degree ray at the goal
    -- line's length ends at rim 1.07.
    it("a big-base Seeker steps into the halo of a husk by the board edge", function()
        husk("h4", -2, 14)
        card_unit("ts", "player2", "Thundersteps", 5.38, 13.62, { radius = 1.182 })
        card_unit("e1", "player1", "Armored Revenant", 10, -13)
        Bot.set_level("player2", "hard")
        activate("ts", 1)
        keys_off("player2")
        local old = menu("ts")
        keys_on()
        local new = menu("ts")
        local po = old[1].value and old[1].value.destination
        local pn = new[1].value and new[1].value.destination
        report(
            "2a old %s rim %.2f / new %s rim %.2f",
            old[1].label,
            po and husk_rim(po, "ts", "h4") or -1,
            new[1].label,
            pn and husk_rim(pn, "ts", "h4") or -1
        )
        assert.is_truthy(po and pn)
        assert.is_true(husk_rim(po, "ts", "h4") > 1, "fixture: the old move stops outside claim range")
        assert.is_true(husk_rim(pn, "ts", "h4") <= 1.001, "the new move ends in claim range")
    end)

    it("PP.ray_run lands every ray's end in the halo", function()
        for _, deg in ipairs({ 0, 15, -30, 60 }) do
            local t = PP.ray_run(7.39, deg, 1.182, 0.4, 0.5, 6)
            local th = math.rad(deg)
            local ex, ez = t * math.cos(th), t * math.sin(th)
            local c = math.sqrt((7.39 - ex) ^ 2 + ez ^ 2)
            report("2b deg %d run %.2f centre %.2f", deg, t, c)
            if deg <= 15 and deg >= -15 then
                assert.is_true(c - 1.182 - 0.4 <= 1.0, "ray " .. deg)
            end
        end
    end)

    -- Notes F: a Seeker ended 3.2" from an open husk with nothing of the
    -- enemy's within 15". PLACED: Sigrith 6" from the husk, two enemies 16"+.
    it("PP.free_claim: nobody can reach the husk this round; the Seeker takes it", function()
        husk("h1", 0, 0)
        card_unit("sig", "player2", "Sigrith Andravos", 0, -6)
        card_unit("e1", "player1", "Armored Revenant", 0, 16, { exhausted = true })
        card_unit("e2", "player1", "Cabra Mauler", 12, 14)
        Bot.set_level("player2", "hard")
        activate("sig")
        H.reset()
        local hid = H.scope(function()
            return PP.free_husk("sig")
        end)
        assert.are.equal("h1", hid)
        keys_on()
        local new = menu("sig")
        local p = new[1].value and new[1].value.destination
        report("2c new %s rim %.2f", new[1].label, p and husk_rim(p, "sig", "h1") or -1)
        assert.is_truthy(p)
        -- a fresh Mauler 6" from the husk can contest: not free.
        card_unit("e3", "player1", "Cabra Mauler", 4, 4)
        H.reset()
        hid = H.scope(function()
            return PP.free_husk("sig")
        end)
        assert.is_nil(hid)
    end)
end)

-- ===========================================================================
-- 3. kings
-- ===========================================================================

describe("S107 3: kings", function()
    -- Notes E (game 1 R4): the Boneclaw Raider carrying a relic walked into
    -- reach of three enemies with Thundersteps 3.6" away ("a friend nearby
    -- seems to pass as support"). Positions from the note; the enemies PLACED
    -- in reach of the destination (4.0, 0.9).
    it("a friend nearby is not support: the carrier's walk into reach is refused", function()
        card_unit("raid", "player2", "Boneclaw Raider", -1.7, 3.5, { health = 5, attachments = { "Umbral Cloak" } })
        card_unit("bst", "player2", "Tarok Beast", 2.0, 3.9)
        card_unit("rev", "player1", "Armored Revenant", 12.5, 1.5)
        Bot.set_level("player2", "hard")
        H.reset()
        local p = { 4.0, 1, 0.9 }
        keys_off("player2")
        local old = H.scope(function()
            return PP.commit("raid", p, "move")
        end)
        keys_on()
        H.reset()
        local new = H.scope(function()
            return PP.commit("raid", p, "move")
        end)
        report("3a old %s (%s) new %s (%s)", tostring(old.ok), old.reason, tostring(new.ok), new.reason)
        assert.is_true(old.ok, "fixture: the old verdict let the carrier walk in")
        assert.is_false(new.ok)
        assert.is_true(new.alone)
    end)

    it("an unengaged endangered carrier is offered a step AWAY from its threats", function()
        card_unit("pri", "player2", "Valcarist Priest", 0, 0, { health = 4, attachments = { "Umbral Cloak" } })
        card_unit("e1", "player1", "Armored Revenant", 0, 9)
        card_unit("e2", "player1", "Cabra Mauler", 3, 9.5)
        card_unit("own", "player2", "Armored Revenant", -8, -10)
        Bot.set_level("player2", "hard")
        activate("pri")
        keys_off("player2")
        local old = menu("pri")
        keys_on()
        local new = menu("pri")
        report("3b old %s / new %s", table.concat(labels(old), " | "), table.concat(labels(new), " | "))
        local mv = nil
        for _, a in ipairs(new) do
            if type(a.value) == "table" and a.value.action == "move" then
                mv = a.value.destination
                break
            end
        end
        assert.is_truthy(mv, "a move is offered")
        assert.is_true(mv[3] < -0.5, "the step goes away from the threats")
    end)

    -- Notes F: a full-health Seeker ended 3.1" from a 2-hp enemy worth 7.
    -- PLACED: Thundersteps, a 2-hp Bloodfrenzy Berserker 3.1" (rim) away, an
    -- 8-hp unit behind it, the rest of the enemy exhausted.
    it("a king takes the likely kill whose answer it survives", function()
        card_unit("ts", "player2", "Thundersteps", 0, 0, { radius = 1.182 })
        card_unit("ber", "player1", "Bloodfrenzy Berserker", 0, 5.03, { health = 2 })
        card_unit("e2", "player1", "Armored Revenant", 3, 7, { health = 8, exhausted = true })
        Bot.set_level("player2", "hard")
        activate("ts")
        keys_on()
        local new = menu("ts")
        report("3c new %s", table.concat(labels(new), " | "))
        assert.are.equal("ber", target_of(new[1]))
    end)

    it("an engaged king with a likely kill in contact does not leave", function()
        card_unit("ts", "player2", "Thundersteps", 0, 0, { radius = 1.182, health = 12 })
        card_unit("ber", "player1", "Bloodfrenzy Berserker", 0, 2.4, { health = 2, attachments = { "Umbral Cloak" } })
        card_unit("e2", "player1", "Armored Revenant", 2.6, 0.8)
        card_unit("e3", "player1", "Cabra Mauler", -2.6, 0.8)
        Bot.set_level("player2", "hard")
        activate("ts")
        keys_off("player2")
        H.reset()
        local old = H.scope(function()
            return PP.should_leave("ts")
        end)
        keys_on()
        H.reset()
        local new, why = H.scope(function()
            return PP.should_leave("ts")
        end)
        report("3d leave old %s new %s (%s)", tostring(old), tostring(new), tostring(why))
        assert.is_true(old, "fixture: the old king leaves")
        assert.is_false(new)
    end)
end)

-- ===========================================================================
-- 4. the order of activations
-- ===========================================================================

describe("S107 4: the order of activations", function()
    -- Notes catalogue F7: the Primal Totem prayed AFTER its allies left.
    it("the Totem prays while its allies stand round it: it goes first", function()
        card_unit("tot", "player2", "Primal Totem", 0, 0)
        card_unit("a1", "player2", "Tarok Beast", 2.5, 0)
        card_unit("a2", "player2", "Tarok Beast", -2.5, 0)
        card_unit("a3", "player2", "Cabra Mauler", 0, 2.5)
        card_unit("e1", "player1", "Armored Revenant", 0, 20)
        Bot.set_level("player2", "hard")
        -- S177 (amended; owner, live game 2026-11-22: "its always activating
        -- the primal totem, which doesnt contribute anything to the fight"):
        -- the Pray-first rule is pinned with the "order_strike" switch
        -- (Bot.TUNE.ORDER_STRIKE) off, and holds with it on (below).
        keys_off("player2")
        local old = order("player2")
        keys_on()
        Bot.TUNE.ORDER_STRIKE = false
        local okn, new = pcall(order, "player2")
        Bot.TUNE.ORDER_STRIKE = true
        assert(okn, tostring(new))
        report("4a old %s / new %s", table.concat(old, ","), table.concat(new, ","))
        assert.are.equal("tot", new[1])
        assert.are_not.equal("tot", old[1], "fixture: the old order moved the allies first")
        -- S177 follow-up 2 (order_strike counts only a strike the bot will TAKE): the Tarok Beasts have no
        -- strike the bot would take (below), so they are no strikers and the Totem prays first under
        -- order_strike too.
        local s177 = order("player2")
        H.reset()
        local takes = H.scope(function()
            return PP.s177_takes_strike("a1")
        end)
        assert.is_false(takes, "S177: a1 would not take its charge")
        -- (why, review W5: its only strike is the long charge on the lone Revenant, and the engine's door gives
        -- that charge no landing -- PP.s177_takes_strike never reaches the landing verdict)
        H.reset()
        H.scope(function()
            local _, _, strikes = PP.s177_strike("a1")
            for _, st in ipairs(strikes) do
                assert.are.equal("charge", st.how)
                local okl, land = pcall(Movement.charge_door_landing, "a1", st.tid)
                assert.is_false(okl and type(land) == "table", "a1 has a landing on " .. tostring(st.tid))
            end
        end)
        assert.are.equal("tot", s177[1], "S177: no striker goes ahead of the Totem")
    end)

    -- Notes E (game 2): the Arcane Sentinel (Overwatch) activated first every
    -- round and threw its reaction away.
    it("an Overwatch unit goes last", function()
        card_unit("sen", "player2", "Arcane Sentinel", 0, 0)
        card_unit("a1", "player2", "Cabra Mauler", 6, 0)
        -- S109 (amended): 18" (was 22"): an Overwatch unit goes last while an
        -- enemy can still come within its 10" this round (play-test 3: a
        -- Sentinel no enemy can reach is a harmless pass). At 22" the
        -- Revenant's 10" of move cannot reach it.
        card_unit("e1", "player1", "Armored Revenant", 0, 18)
        Bot.set_level("player2", "hard")
        keys_on()
        local new = order("player2")
        report("4b new %s", table.concat(new, ","))
        assert.are.equal("sen", new[#new])
    end)

    it("a unit that will probably die before it acts goes first", function()
        card_unit("low", "player2", "Citadel Crossbowman", 0, 0, { health = 2 })
        -- S129 amendment (engine S128): a1 stood at (-10, -10), rim 12.6 --
        -- outside its old 12" charge, so "low" was alone; the charge reach is
        -- now 2 x SPD + melee reach = 13 (July 2026 rulebook p22 CHARGE step 2: "... and is able to get in melee reach
        -- with 2x [SPD]."), so a1 stands at (-11, -11),
        -- rim 14.1, and "low" is alone as the board intends.
        card_unit("a1", "player2", "Cabra Mauler", -11, -11)
        card_unit("e1", "player1", "Armored Revenant", 0, 5)
        card_unit("e2", "player1", "Cabra Mauler", 3, 6)
        Bot.set_level("player2", "hard")
        keys_on()
        local new = order("player2")
        report("4c new %s", table.concat(new, ","))
        assert.are.equal("low", new[1])
    end)

    it("the first activation is deferred when the enemy has more units in reach", function()
        card_unit("a1", "player2", "Cabra Mauler", 0, -8)
        card_unit("e1", "player1", "Armored Revenant", 0, 4)
        card_unit("e2", "player1", "Boneclaw Raider", 4, 6)
        card_unit("e3", "player1", "Bloodfrenzy Berserker", -4, 6)
        Bot.set_level("player2", "hard")
        H.reset()
        assert.is_true(PP.defer_first("player2"))
        local d = { type = "action_first_activator", player_key = "player2", context = {} }
        local list = Bot.answers({ kind = "decision", decision = d, pk = "player2" })
        report("4d first %s", tostring(list[1] and list[1].label))
        assert.are.equal("defer", list[1].label)
    end)
end)

-- ===========================================================================
-- 5. initiative by stake
-- ===========================================================================

describe("S107 5: initiative by stake", function()
    it("a kill at stake: it bids a card that wins (the old Hard passed without a spare card)", function()
        card_unit("ts", "player2", "Thundersteps", 0, 0, { radius = 1.182 })
        card_unit("sig", "player1", "Sigrith Andravos", 0, 3, { health = 1 })
        State.players.player2.hand = { "Tarok Beast", "Armored Revenant" }
        State.players.player1.hand = { "Tarok Beast" }
        Bot.set_level("player2", "hard")
        local d = { type = "initiative_bid_challenger", player_key = "player2", context = { holder = "player1" } }
        keys_off("player2")
        H.reset()
        local old = Bot._M6S1.initiative_answers(d)
        keys_on()
        H.reset()
        local new = Bot._M6S1.initiative_answers(d)
        report(
            "5a old %s new %s stake %.1f",
            tostring(old[1] and old[1].value),
            tostring(new[1] and new[1].value),
            PP.first_swing("player2")
        )
        assert.is_nil(old[1], "fixture: the old Hard passed")
        assert.is_truthy(new[1])
    end)

    it("nothing at stake: it keeps its card (the old Hard threw its spare)", function()
        card_unit("ts", "player2", "Thundersteps", 0, -12, { radius = 1.182 })
        card_unit("sig", "player1", "Sigrith Andravos", 0, 13)
        State.players.player2.hand = { "Enforce Balance" }
        State.players.player1.hand = { "Tarok Beast" }
        Bot.set_level("player2", "hard")
        local d = { type = "initiative_bid_holder", player_key = "player2", context = { challenger = "player1" } }
        keys_off("player2")
        H.reset()
        local old = Bot._M6S1.initiative_answers(d)
        keys_on()
        H.reset()
        local new = Bot._M6S1.initiative_answers(d)
        report("5b old %s new %s", tostring(old[1] and old[1].value), tostring(new[1] and new[1].value))
        assert.are.equal("Enforce Balance", old[1] and old[1].value, "fixture: the old Hard bid its spare")
        assert.is_nil(new[1])
    end)

    it("the holder never bids at the assumed challenger's cost (ties go to the challenger)", function()
        card_unit("ts", "player2", "Thundersteps", 0, 0, { radius = 1.182 })
        card_unit("sig", "player1", "Sigrith Andravos", 0, 3, { health = 1 })
        State.players.player2.hand = { "Tarok Beast", "Cabra Mauler", "Armored Revenant" }
        State.players.player1.hand = { "Tarok Beast" }
        Bot.set_level("player2", "hard")
        H.reset()
        local c = PP.bid_card("player2", "challenger")
        H.reset()
        local h = PP.bid_card("player2", "holder")
        local cost = function(n)
            return n and tonumber(CARD_DB[n].echo_cost) or -1
        end
        report("5c challenger %s holder %s", tostring(c), tostring(h))
        assert.is_true(h == nil or cost(h) > cost(c) or cost(h) >= 4)
    end)
end)

-- ===========================================================================
-- 6. a spell move passes the verdict
-- ===========================================================================

describe("S107 6: a spell move passes the verdict", function()
    -- Notes E (game 2 R3): a Reckless Researcher cast Trample Through into
    -- three enemies and died. PLACED: the three around the landing.
    it("Trample Through is not planned into three fresh enemies", function()
        card_unit("res", "player2", "Reckless Researcher", 0, 0)
        card_unit("m1", "player1", "Cabra Mauler", 0, 4)
        card_unit("m2", "player1", "Armored Revenant", 1.8, 6.6)
        card_unit("m3", "player1", "Armored Revenant", -1.8, 6.6)
        State.players.player2.hand = { "Trample Through" }
        State.players.player2.echo = 10
        Bot.set_level("player2", "hard")
        keys_off("player2")
        H.reset()
        local old = H.scope(function()
            return Bot._P.plan_trample("player2")
        end)
        keys_on()
        H.reset()
        local new = H.scope(function()
            return Bot._P.plan_trample("player2")
        end)
        report("6 old %s new %s", tostring(old and old.why), tostring(new and new.why))
        assert.is_truthy(old, "fixture: the old plan tramples")
        assert.is_nil(new)
    end)
end)

-- ===========================================================================
-- 7. the score race
-- ===========================================================================

describe("S107 7: the score race", function()
    -- Notes F: at 36 a unit attacked instead of stepping 2" onto a winning
    -- husk. PLACED: a Mauler 2" from a free husk, an enemy in contact.
    it("a winning claim outranks an attack", function()
        husk("h1", 0, 0)
        card_unit("mau", "player2", "Citadel Crossbowman", 0, -3.6) -- PLACED
        card_unit("e1", "player1", "Tarok Beast", 0, -11, { exhausted = true })
        State.players.player2.mastery = 36
        State.players.player1.mastery = 20
        Bot.set_level("player2", "hard")
        activate("mau")
        H.reset()
        local race = H.scope(function()
            return PP.race("player2")
        end)
        assert.is_true(race.winning_claim)
        keys_off("player2")
        local old = menu("mau")
        keys_on()
        local new = menu("mau")
        report("7a old %s / new %s", table.concat(labels(old), " | "), table.concat(labels(new), " | "))
        assert.are.equal("e1", target_of(old[1]), "fixture: the old menu shot")
        local v = new[1].value
        assert.are.equal("move", v and v.action)
        assert.is_true(husk_rim(v.destination, "mau", "h1") <= 1.001, "it steps into the winning claim")
    end)

    -- Notes catalogue F27: at 40 the relic Knight charged off its husk into
    -- five units. PLACED: the carrier, one enemy in charge reach, no kill.
    it("ahead near 40 a king drops a charge that does not kill", function()
        card_unit("kn", "player2", "Knight of Astaris", 0, 0, { attachments = { "Umbral Cloak" } })
        card_unit("e1", "player1", "Armored Revenant", 0, 6)
        card_unit("own", "player2", "Armored Revenant", -1, -2)
        State.players.player2.mastery = 38
        State.players.player1.mastery = 20
        husk("h1", 10, -10)
        card_unit("cl", "player2", "Tarok Beast", 11, -11) -- Clumsy: no claim
        Bot.set_level("player2", "hard")
        activate("kn")
        H.reset()
        keys_on()
        local new = menu("kn")
        report("7b new %s", table.concat(labels(new), " | "))
        for _, a in ipairs(new) do
            assert.are_not.equal("charge e1", a.label)
        end
    end)

    it("the deny stake grows with the enemy's total", function()
        Bot.set_level("player2", "hard")
        State.players.player1.mastery = 12
        local low = PP.stake("player1")
        State.players.player1.mastery = 26
        local high = PP.stake("player1")
        keys_off("player2")
        local flat = PP.stake("player1")
        report("7c stake 12 -> %.1f, 26 -> %.1f, off %.1f", low, high, flat)
        assert.is_true(high > low)
        assert.are.equal(10, flat)
    end)
end)

-- ===========================================================================
-- 8. minors
-- ===========================================================================

describe("S107 8: minors", function()
    it("a charge into enemies that have all acted still carries next round's risk", function()
        card_unit("b", "player2", "Tarok Beast", 0, 0)
        card_unit("e1", "player1", "Armored Revenant", 0, 6, { exhausted = true })
        card_unit("e2", "player1", "Armored Revenant", 2, 7, { exhausted = true })
        Bot.set_level("player2", "hard")
        H.reset()
        local p = { 0, 1, 4.4 }
        keys_off("player2")
        local old = H.scope(function()
            return PP.commit("b", p, "charge", "e1")
        end)
        keys_on()
        H.reset()
        local new = H.scope(function()
            return PP.commit("b", p, "charge", "e1")
        end)
        report("8a risk old %.2f new %.2f", old.risk, new.risk)
        assert.is_true(new.risk > old.risk)
    end)

    it("an engaged shooter swings in melee before it shoots from contact", function()
        card_unit("xb", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("e1", "player1", "Tarok Beast", 0, 1.6)
        card_unit("e2", "player1", "Armored Revenant", 4, 6)
        Bot.set_level("player2", "hard")
        activate("xb")
        keys_off("player2")
        local old = menu("xb")
        keys_on()
        local new = menu("xb")
        report("8b old %s / new %s", table.concat(labels(old), " | "), table.concat(labels(new), " | "))
        local v = new[1].value
        assert.is_false(type(v) == "table" and v.action == "attack" and v.attack_type == "ranged")
    end)
end)

-- ===========================================================================
-- KEEP: what works stays as it is
-- ===========================================================================

describe("S107 KEEP", function()
    it("a unit holding a husk with nothing to deny still ends on it", function()
        husk("h1", 0, 0)
        card_unit("mau", "player2", "Cabra Mauler", 0, -1.6)
        card_unit("e1", "player1", "Armored Revenant", 0, 20)
        Bot.set_level("player2", "hard")
        activate("mau")
        local new = menu("mau")
        report("K1 new %s", table.concat(labels(new), " | "))
        assert.are.equal("end activation", new[1].label)
    end)

    it("focus fire: the wounded unit in reach is still attacked first", function()
        card_unit("rev", "player2", "Armored Revenant", 0, 0)
        card_unit("e1", "player1", "Cabra Mauler", 0, 1.6, { health = 2 })
        card_unit("e2", "player1", "Cabra Mauler", 1.6, 0.4)
        Bot.set_level("player2", "hard")
        activate("rev")
        local new = menu("rev")
        assert.are.equal("e1", target_of(new[1]))
    end)
end)

describe("S107 cost", function()
    it("a 12-unit board: a unit selection and a menu with the S107 keys on vs off", function()
        local foes = { "Cabra Mauler", "Tarok Beast", "Citadel Crossbowman", "Boneclaw Raider", "Armored Revenant" }
        local mine = { "Knight of Astaris", "Citadel Crossbowman", "Valcarist Priest", "Warfront Commander" }
        for i = 1, 6 do
            card_unit("f" .. i, "player1", foes[(i - 1) % #foes + 1], -10 + 4 * i, 8)
            card_unit("o" .. i, "player2", mine[(i - 1) % #mine + 1], -10 + 4 * i, -8)
        end
        husk("h1", 0, 0)
        husk("h2", 12, 0)
        Bot.set_level("player2", "hard")
        local function timed(fn, n)
            local t0 = os.clock()
            for _ = 1, n do
                fn()
            end
            return (os.clock() - t0) / n
        end
        keys_off("player2")
        local o_off = timed(function()
            order("player2")
        end, 3)
        keys_on()
        local o_on = timed(function()
            order("player2")
        end, 3)
        activate("o2")
        keys_off("player2")
        local m_off = timed(function()
            menu("o2")
        end, 3)
        keys_on()
        local m_on = timed(function()
            menu("o2")
        end, 3)
        report("cost (ms off/on): order %.1f/%.1f menu %.1f/%.1f", o_off * 1000, o_on * 1000, m_off * 1000, m_on * 1000)
        assert.is_true(o_on < 2.0 and m_on < 2.0)
    end)
end)
