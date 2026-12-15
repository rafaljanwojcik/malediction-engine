-- S111 (phase 3L step 6): ATTACK AS A GROUP, the score and safety residue,
-- hidden information. The round-3 play-test notes of the step-4 bot
-- (helpers H, I, J) and the step-5 smoke (lone commits rose with the group
-- advance, kills and claims did not):
--
--   A1/A3 a fight the group can win is fought (PP.fight_plan); a kill that
--         is there is taken (before a Shift, a walk, a Pray)
--   A2    a waiting group's front steps into reach only when the block follows
--   A4    a claimer's stake in the target choice (an engaged unit may walk to it)
--   A5    the activation the initiative bid was for goes first
--   A6    free claims taken
--   B     ahead near 40 the kings stay; Death Throes splash; Battle Cry on an
--         attack; a wounded unit leaves reach
--   C     the opponent's open hand (PP.opp_answers); the own hand by plan
--
-- Every unit is a REAL CARD_DB row; positions are from the notes where they
-- give them and PLACED otherwise (said so at each board). With the S111 keys
-- off each board asserts the OLD answer the notes saw, with them on the new
-- one. S111_REPORT=1 prints the menus.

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
local REPORT = os.getenv("S111_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S111_REPORT " .. string.format(...))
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

local function is_attack(a)
    local v = a and type(a.value) == "table" and a.value
    return v and (v.action == "attack" or v.action == "charge" or (v.action == "skill" and target_of(a) ~= nil))
        or false
end

local S111_KEYS = {
    group_attack = true,
    follow_front = true,
    bid_focus = true,
    claim_fix = true,
    score_guard = true,
    opp_answers = true,
    hand_plan = true,
    manoeuvre = true,
}

local function keys_off(pk)
    local t = {}
    for k in pairs(S111_KEYS) do
        t[k] = true
    end
    -- S112: the step-7 keys came later -- the old answer is without them too.
    for _, k in ipairs(Bot.S112_KEYS) do
        t[k] = true
    end
    -- S115: and without the step-9 keys (plan_claims re-decides the husk
    -- walks the old fixtures rely on).
    for _, k in ipairs(Bot.S115_KEYS) do
        t[k] = true
    end
    -- S177: and without the opening (key "open_fight", owner ruling 1: a lone-looking charge with a striker
    -- behind it now opens the fight -- the old fixtures pin the refusal it replaces).
    t.open_fight = true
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

---A board from a headless smoke game's dump (one "U id owner "Card"
---(x,z) hpA/B rR [EXH] [att+att]" line per unit, "H id (x,z)" per husk, "M
---p1=.. p2=.." the mastery): the units placed as dumped, the ones marked
---EXH exhausted except `active` (it is activated by the board's test).
local function board(text, active)
    for line in text:gmatch("[^\n]+") do
        local id, owner, name, x, z, hp, r, rest =
            line:match('^%s*U (%S+) (%S+) "(.-)" %(([%-%d%.]+),([%-%d%.]+)%) hp(%d+)/%d+ r([%d%.]+)(.*)$')
        if id then
            local atts = {}
            local list = rest:match("%[(.-)%]")
            for a in (list or ""):gmatch("[^+]+") do
                table.insert(atts, a)
            end
            card_unit(id, owner, name, tonumber(x), tonumber(z), {
                health = tonumber(hp),
                radius = tonumber(r),
                exhausted = rest:find("EXH") ~= nil and id ~= active,
                attachments = atts,
            })
        else
            local hid, hx, hz = line:match("^%s*H (%S+) %(([%-%d%.]+),([%-%d%.]+)%)")
            if hid then
                husk(hid, tonumber(hx), tonumber(hz))
            end
            local m1, m2 = line:match("^%s*M p1=(%d+) p2=(%d+)")
            if m1 then
                State.players.player1.mastery = tonumber(m1)
                State.players.player2.mastery = tonumber(m2)
            end
        end
    end
end

---The old (keys off) and new (keys on) menus of `uid` at `ap`.
local function both(uid, tag, ap)
    activate(uid, ap)
    keys_off(State.units[uid].owner)
    local old = menu(uid)
    keys_on()
    local new = menu(uid)
    report("%s old: %s", tag, table.concat(labels(old), " | "))
    report("%s new: %s", tag, table.concat(labels(new), " | "))
    return old, new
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
    PP.bid_focus_of = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

describe("S111 keys", function()
    it("the eight keys are on at Normal and Hard, off at Easy and under TUNE_OFF", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        for k in pairs(S111_KEYS) do
            assert.is_true(Bot.tuned("player2", k), k)
            assert.is_false(Bot.tuned("player1", k), k)
            assert.is_string(Bot.TUNE_SWITCH_OF[k], k)
        end
        Bot.set_level("player1", "normal")
        for k in pairs(S111_KEYS) do
            assert.is_true(Bot.tuned("player1", k), k)
        end
        local listed = {}
        for _, k in ipairs(Bot.S111_KEYS) do
            listed[k] = true
        end
        for k in pairs(S111_KEYS) do
            assert.is_true(listed[k], k)
        end
    end)
end)

-- ===========================================================================
-- A1 / A3: attack as a group; the kills that are there
-- ===========================================================================

describe("S111 A1: the group attacks a fight it wins", function()
    -- Notes H g1 R6: Rogarth (11/16, 24" threat reach) with the Auric group
    -- round him ended in place, the 8-hp Crossbowman 9.3" away, the
    -- Revenant 7". Positions: Rogarth (5.4, 6.2); the group at x 5-8
    -- (PLACED: Auric (7.6, 5.3), two Battlemasters, the Truestone); the
    -- Crossbowman PLACED 9.3" west, the Revenant 7" north-west, the rest of
    -- the human block 6" behind them.
    local function rogarth_board()
        card_unit("rog", "player2", "Rogarth, the Breaker", 5.4, 6.2, { health = 11 })
        card_unit("auric", "player2", "Auric Evenhand", 7.6, 5.3)
        card_unit("bm1", "player2", "Astaris Battlemaster", 6.6, 3.6)
        card_unit("bm2", "player2", "Astaris Battlemaster", 8.0, 7.6)
        card_unit("tru", "player2", "Truestone Exemplar", 7.5, 1.8)
        card_unit("xbow", "player1", "Citadel Crossbowman", -3.9, 6.0)
        card_unit("rev", "player1", "Armored Revenant", 0.4, 10.0)
        card_unit("sig", "player1", "Sigrith Andravos", -9.0, 7.0)
        card_unit("kn", "player1", "Knight of Astaris", -8.5, 4.0)
        card_unit("cmd", "player1", "Warfront Commander", -10.0, 10.0)
        Bot.set_level("player2", "hard")
    end

    -- NOT REPRODUCED on this placed board: the step-5 bot already charges
    -- (the notes are of the step-4 bot). Kept as a guard of what works.
    -- S116 amendment (legitimate change): the charge it made is a lone one
    -- -- P(kill) 0.05 on the Crossbowman, survive 0.01, no other unit of
    -- the group strikes this round (the fight plan is empty) -- exactly the
    -- "feeds singles" play the joint commit refuses (play-tests N O P).
    -- The guard now pins both: with the S116 keys off it still charges.
    it("Rogarth fights with the group behind him (kept: it charges)", function()
        rogarth_board()
        -- S177 (amended; owner ruling 1, "accepts a losing-looking trade to start the fight"): with the
        -- group behind him able to strike the Crossbowman too, Rogarth now OPENS (key "open_fight");
        -- the S116 refusal is pinned with that key off.
        local _, new = both("rog", "A1a")
        assert.is_true(is_attack(new[1]), "S177: Rogarth opens the fight")
        local land = new[1].value.destination
        local v = H.scope(function()
            return PP.commit("rog", land, "charge", target_of(new[1]))
        end)
        assert.is_truthy(tostring(v.reason):find("^open:"), v.reason)
        local saved_off = Bot.TUNE_OFF.player2
        Bot.TUNE_OFF.player2 = { open_fight = true }
        local s116 = menu("rog")
        Bot.TUNE_OFF.player2 = saved_off
        assert.is_false(is_attack(s116[1]), "S116: no lone charge without a commit")
        local t = {}
        for _, k in ipairs(Bot.S116_KEYS) do
            t[k] = true
        end
        Bot.TUNE_OFF.player2 = t
        local pre = menu("rog")
        Bot.TUNE_OFF = {}
        assert.is_true(is_attack(pre[1]), "pre-S116 Rogarth attacks")
    end)
end)

describe("S111 A1b: a fight plan the group wins", function()
    -- PLACED: an Armored Revenant 8" from a 6-hp Twinblades Skirmisher with
    -- two Bloodfrenzy Berserkers 3" behind it, two Deadeye Archers in range
    -- behind the Revenant. Alone the charge is refused (the Berserkers reach
    -- the landing); as the plan's finisher it is not -- the Archers' shots
    -- count, and the Berserkers' answer is shared among three units.
    local function fight_board()
        card_unit("r1", "player2", "Armored Revenant", 0, 0)
        card_unit("r2", "player2", "Deadeye Archer", 3.0, -3.0)
        card_unit("r3", "player2", "Deadeye Archer", -3.0, -3.0)
        card_unit("tb", "player1", "Twinblades Skirmisher", 0.5, 9.0, { health = 6 })
        card_unit("m1", "player1", "Bloodfrenzy Berserker", -2.5, 12.0)
        card_unit("m2", "player1", "Bloodfrenzy Berserker", 3.0, 12.0)
        Bot.set_level("player2", "hard")
    end

    it("the Revenant charges as part of the plan (alone it was refused)", function()
        fight_board()
        local old, new = both("r1", "A1b")
        assert.is_false(is_attack(old[1]), "fixture: alone, the old Revenant does not charge")
        assert.are.equal("tb", target_of(new[1]), "the plan's charge")
        H.reset()
        local f = H.scope(function()
            return PP.fight_plan("player2").fights[1]
        end)
        assert.are.equal("tb", f.target)
        assert.is_true(f.gain > f.risk)
    end)

    it("the plan's set-up acts before its finisher", function()
        fight_board()
        keys_off("player2")
        local old = order("player2")
        keys_on()
        local new = order("player2")
        report("A1b order old %s new %s", table.concat(old, ","), table.concat(new, ","))
        for k, v in pairs(PP.last_plan or {}) do
            report("A1b score %s %.1f", k, v)
        end
        H.reset()
        H.scope(function()
            local fp = PP.fight_plan("player2")
            report("A1b fights %d", #fp.fights)
            for _, id in ipairs({ "r1", "r2", "r3" }) do
                local f, rk = PP.fight_of(id)
                report("A1b of %s %s %s", id, tostring(f and f.target), tostring(rk))
            end
        end)
        assert.are_not.equal("r1", new[1], "a shooter shoots first")
        assert.are.equal("r1", new[3], "the Revenant finishes")
    end)

    it("with group_attack off the plan is not read", function()
        fight_board()
        -- (S177: and without the opening, which would charge here for its own reasons)
        Bot.TUNE_OFF.player2 = { group_attack = true, open_fight = true }
        activate("r1")
        local m = menu("r1")
        assert.is_false(is_attack(m[1]))
    end)
end)

describe("S111 A3: the kills that are there", function()
    -- Smoke seed 401 (headless, the S110 bot), round 6: the Warfront
    -- Commander (12/12) in contact with a 2-hp Stitched Corpse, the nearest
    -- other enemy 8" off; its menu led with a Shift. The game's own dump.
    local COMMANDER = [[
  U deployed_armored_revenant_4 player1 "Armored Revenant" (1.75,-3.90) hp5/12 r0.886
  U deployed_countess_morrida_umberland_3 player2 "Countess Morrida Umberland" (10.79,-12.00) hp14/14 r0.886
  U deployed_deadeye_archer_11 player2 "Deadeye Archer" (-1.56,7.83) hp1/8 r0.591
  U deployed_fleshripper_1 player2 "Fleshripper" (1.37,-1.86) hp8/18 r1.182
  U deployed_fleshripper_13 player2 "Fleshripper" (4.96,-2.17) hp18/18 r1.182
  U deployed_knight_of_astaris_10 player1 "Knight of Astaris" (-2.68,7.45) hp12/12 r0.591
  U deployed_sigrith_andravos_5 player1 "Sigrith Andravos" (-4.78,-3.26) hp18/18 r0.886
  U deployed_stitched_corpse_7 player2 "Stitched Corpse" (-5.15,0.42) hp2/8 r0.591
  U deployed_umberland_shade_14 player2 "Umberland Shade" (6.38,-1.03) hp10/10 r0.591
  U deployed_umberland_shade_9 player2 "Umberland Shade" (7.49,-2.67) hp7/10 r0.591
  U deployed_warfront_commander_6 player1 "Warfront Commander" (-6.80,-0.27) hp12/12 r0.591 EXH
  M p1=25 p2=23
]]

    it("the Commander kills the 2-hp Corpse in contact instead of Shifting away", function()
        State.round = 6
        board(COMMANDER, "deployed_warfront_commander_6")
        Bot.set_level("player1", "hard")
        local old, new = both("deployed_warfront_commander_6", "A3a")
        -- NOT REPRODUCED headless without the game's terrain and items: the
        -- old menu already attacks here. Kept as a guard (the kill first).
        local _ = old
        assert.are.equal("deployed_stitched_corpse_7", target_of(new[1]), "the kill first")
    end)

    -- Smoke seed 409, round 6: the Tragedy of Greed 10" from a 2-hp
    -- Twinblades (worth 7.5 with its Helmet), the Tragedy of the Wronged
    -- beside it; the charge was refused "alone" and it walked.
    local TRAGEDY = [[
  U deployed_astaris_battlemaster_12 player1 "Astaris Battlemaster" (-0.88,8.01) hp14/14 r0.886
  U deployed_auric_evenhand_1 player1 "Auric Evenhand" (8.23,-6.51) hp20/20 r0.886 [Horned Helmet+Feral Gauntlets]
  U deployed_cabra_mauler_13 player1 "Cabra Mauler" (0.25,10.49) hp12/12 r0.886
  U deployed_griza,_lingering_wound_5 player2 "Griza, Lingering Wound" (-3.76,-6.62) hp14/14 r0.886
  U deployed_primal_totem_15 player1 "Primal Totem" (-2.48,8.80) hp8/8 r0.591
  U deployed_primal_totem_6 player1 "Primal Totem" (9.69,2.82) hp8/8 r0.591
  U deployed_tragedy_of_greed_14 player2 "Tragedy of Greed" (-7.15,3.75) hp8/8 r0.591 EXH
  U deployed_tragedy_of_the_wronged_16 player2 "Tragedy of the Wronged" (-5.26,5.02) hp10/10 r0.886
  U deployed_truestone_exemplar_10 player1 "Truestone Exemplar" (-3.47,2.44) hp15/16 r0.886 EXH
  U deployed_twinblades_skirmisher_3 player1 "Twinblades Skirmisher" (-0.60,-0.27) hp10/10 r0.591
  U deployed_twinblades_skirmisher_8 player1 "Twinblades Skirmisher" (-3.82,-1.74) hp2/10 r0.591 [Horned Helmet]
  H husk_2 (-9.00,12.00)
  M p1=39 p2=16
]]

    -- KEPT (the miss is right) WITH "price_of_waiting" OFF: the human stands at 39, so the Tragedy's
    -- death hands them the game -- its charge risks the game for 7 points.
    it("with price_of_waiting off, a unit whose death loses the game does not charge for a small kill", function()
        State.round = 6
        board(TRAGEDY, "deployed_tragedy_of_greed_14")
        Bot.set_level("player2", "hard")
        -- S187 (amended): read with "price_of_waiting" (Bot.TUNE.PRICE_OF_WAITING) off. With it on, the
        -- human at 39 has every own unit as a winning kill (L = 1 - 1/n), the Tragedy's +100 is weighted
        -- down in the S177 open veto and a charge is taken -- the next case pins that.
        -- (S187 fix round, review M-1b: every switch is restored from its saved value before any assert)
        local tune0 = {
            PRICE_OF_WAITING = Bot.TUNE.PRICE_OF_WAITING,
            KING_ENGAGE = Bot.TUNE.KING_ENGAGE,
            GROUP_STEP = Bot.TUNE.GROUP_STEP,
        }
        local function restore()
            for k, v in pairs(tune0) do
                Bot.TUNE[k] = v
            end
        end
        Bot.TUNE.PRICE_OF_WAITING = false
        -- S177 (amended): the S111 verdict is pinned with the "king_engage"
        -- switch (Bot.TUNE.KING_ENGAGE) off. With it on the charge on the Twinblades leads (below): every
        -- walk and staying leave the Tragedy at survive 0.005 (risk 104.5),
        -- the charge at 0.19 (gain 5.3, risk 89.8) -- the walk "risks the
        -- game" more than the charge does, by the model's own numbers.
        -- S186 (amended): the S177 lead is read with "group_step" (Bot.TUNE.GROUP_STEP) off. With it on, the
        -- Tragedy's walk beside the Tragedy of the Wronged -- which shares the enemy's lines on the end point --
        -- prices safer than the charge, and the menu leads with that walk (S186's own spec pins the group step).
        -- (The S111 verdict needs no pin: "lost_cause" leaves this +100 alone -- the human at 39 does not reach
        -- the win this End Phase unless it gets the kill.)
        Bot.TUNE.KING_ENGAGE = false
        local okb, old, new = pcall(both, "deployed_tragedy_of_greed_14", "A3b")
        Bot.TUNE.KING_ENGAGE = tune0.KING_ENGAGE
        if not okb then
            restore()
        end
        assert(okb, tostring(old))
        Bot.TUNE.GROUP_STEP = false
        local okm, s177 = pcall(menu, "deployed_tragedy_of_greed_14")
        restore()
        assert(okm, tostring(s177))
        assert.are.equal("deployed_twinblades_skirmisher_8", target_of(s177[1]), "S177: the safer strike leads")
        if REPORT then
            H.reset()
            H.scope(function()
                local fp = PP.fight_plan("player2")
                for _, f in ipairs(fp.fights) do
                    report(
                        "A3b fight %s p=%.2f gain=%.1f risk=%.1f members=%s",
                        f.target,
                        f.p_kill,
                        f.gain,
                        f.risk,
                        table.concat(f.members, ",")
                    )
                end
                for _, a in ipairs(Bot.legal_actions("deployed_tragedy_of_greed_14", { moves = false })) do
                    local c = a.destination
                        and PP.commit("deployed_tragedy_of_greed_14", a.destination, "charge", a.target_id)
                    report(
                        "A3b legal %s %s %s",
                        a.kind,
                        tostring(a.target_id),
                        c
                                and (tostring(c.ok) .. " " .. c.reason .. string.format(
                                    " s=%.2f g=%.1f r=%.1f",
                                    c.survive,
                                    c.gain,
                                    c.risk
                                ))
                            or ""
                    )
                end
            end)
        end
        assert.is_false(is_attack(old[1]), "fixture: the old menu walked")
        assert.is_false(is_attack(new[1]), "the new menu does not charge either")
    end)

    -- S187 fix round (review M-1): the same board with "price_of_waiting" ON and every other switch as
    -- shipped (Hard). The human at 39: every own unit's death is their win (L = 1 - 1/n). What carries the
    -- charge is the S177 OPEN veto (PP.s177_open's Bot.kill_value(..., true)): weighed, the Tragedy's +100
    -- drops under KILL_WIN_BONUS and the opening is no longer refused -- the Tragedy now CHARGES. (S187 fix
    -- round 2, verifier W2: measured, the commit risk read plain or the buyback zeroed leave this case green;
    -- the open veto's weigh dropped turns it red.) Its lead is the charge on the Truestone Exemplar (15/16,
    -- exhausted), not on the Twinblades (the builder's note said the Twinblades; that was with KING_ENGAGE
    -- and GROUP_STEP off). With only this key off it leads with a walk.
    it("with price_of_waiting on, the S177 open veto's weighed +100 lets the same unit charge (S187 key C)", function()
        State.round = 6
        board(TRAGEDY, "deployed_tragedy_of_greed_14")
        Bot.set_level("player2", "hard")
        activate("deployed_tragedy_of_greed_14")
        local on = menu("deployed_tragedy_of_greed_14")
        Bot.TUNE_OFF.player2 = { price_of_waiting = true }
        local okf, off = pcall(menu, "deployed_tragedy_of_greed_14")
        Bot.TUNE_OFF.player2 = nil
        assert(okf, tostring(off))
        assert.are.equal("charge", on[1] and on[1].value and on[1].value.action, "key on: a charge leads")
        -- S246 (a charge may sidestep obstacles inside its traced line): the Twinblades charge, the same straight
        -- landing and the same survive / gain / risk figures, is now judged an opening ("open: starts the fight")
        -- where it read "joint: no commit this round" before, and it leads; the Truestone charge comes second
        assert.are.equal("deployed_twinblades_skirmisher_8", target_of(on[1]))
        assert.are.equal("deployed_truestone_exemplar_10", target_of(on[2]))
        assert.is_false(is_attack(off[1]), "key off: no strike leads")
    end)
end)

-- ===========================================================================
-- A6: free claims
-- ===========================================================================

describe("S111 A6: the free claims the notes saw skipped", function()
    -- Notes H g2 R2-R4: Thundersteps at (-13.5, 7.9) ended in place, the open
    -- husk_4 (-14, -2) 9.9" away, nothing of the human within 25" of it.
    -- Positions from the notes (H g2 out/16).
    it("Thundersteps walks to the free husk", function()
        State.round = 2
        husk("h4", -14, -2)
        husk("h3", 14, 2)
        card_unit("ts", "player2", "Thundersteps", -13.5, 7.9, { radius = 0.886 })
        card_unit("tot", "player2", "Primal Totem", -11.5, 11.5)
        card_unit("bc", "player2", "Boneclaw Raider", -12.3, 12.8)
        card_unit("fr", "player1", "Fleshripper", 8.0, -6.0)
        card_unit("ig", "player1", "In'Gor, the Spiritbound", 9.0, -8.5)
        Bot.set_level("player2", "hard")
        local old, new = both("ts", "A6a")
        H.reset()
        report(
            "A6a free %s",
            tostring(H.scope(function()
                return PP.free_husk("ts")
            end))
        )
        local v = new[1].value
        assert.is_table(v, "the new Seeker moves")
        assert.are.equal("move", v.action)
        assert.is_true(dist(v.destination, State.husks.h4.position) < 9.9 - 3, "toward the husk")
        local _ = old
    end)
end)

-- ===========================================================================
-- A2: the front steps into reach only when the block follows
-- ===========================================================================

describe("S111 A2: a waiting group's front", function()
    -- PLACED, round 3: a front Armored Revenant with its group 12" behind
    -- (no follower reaches the spot this round); the enemy block waits 16"
    -- ahead (out of every own mover's reach: the group waits). The step-5
    -- rule let the front step into reach "alone" while it likely lived.
    local function waiting_board(followers)
        husk("h1", 0, 12)
        card_unit("front", "player2", "Armored Revenant", 0, 0)
        if followers then
            card_unit("f1", "player2", "Armored Revenant", -2.0, -2.5)
            card_unit("f2", "player2", "Armored Revenant", 2.0, -2.5)
        else
            card_unit("f1", "player2", "Armored Revenant", -2.0, -14)
            card_unit("f2", "player2", "Armored Revenant", 2.0, -14)
        end
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 20.0)
        card_unit("e2", "player1", "Bloodfrenzy Berserker", 3, 20.5)
        card_unit("e3", "player1", "Cabra Mauler", -3, 20.5)
        Bot.set_level("player2", "hard")
    end

    it("PP.followers counts the movers that reach the spot this round", function()
        waiting_board(true)
        H.reset()
        local n = H.scope(function()
            return PP.followers("front", { 0, 1, 4 })
        end)
        assert.are.equal(2, n)
        State.units.f1.position = { -2, 1, -14 }
        State.units.f2.position = { 2, 1, -14 }
        H.reset()
        n = H.scope(function()
            return PP.followers("front", { 0, 1, 4 })
        end)
        assert.are.equal(0, n)
    end)

    it("without followers the front does not step into the enemy's reach", function()
        waiting_board(false)
        local old, new = both("front", "A2")
        local function into_reach(list)
            local a = list[1]
            local v = a and type(a.value) == "table" and a.value
            if not (v and v.destination) then
                return false
            end
            H.reset()
            return not H.scope(function()
                return PP.safe_at("front", v.destination)
            end)
        end
        report("A2 old into reach %s, new %s", tostring(into_reach(old)), tostring(into_reach(new)))
        if REPORT then
            H.reset()
            H.scope(function()
                report(
                    "A2 waiting %s safe_here %s",
                    tostring(PP.group_waiting("player2")),
                    tostring(PP.safe_at("front", State.units.front.position))
                )
                for _, a in ipairs(old) do
                    local v = type(a.value) == "table" and a.value
                    if v and v.destination then
                        local c = PP.commit("front", v.destination, "move")
                        report(
                            "A2 old dest %.2f,%.2f safe %s %s s=%.2f",
                            v.destination[1],
                            v.destination[3],
                            tostring(PP.safe_at("front", v.destination)),
                            c.reason,
                            c.survive
                        )
                    end
                end
            end)
        end
        assert.is_true(into_reach(old), "fixture: the old front stepped into reach")
        assert.is_false(into_reach(new), "the new front stops at the edge")
    end)
end)

-- ===========================================================================
-- A5: the activation the bid was for goes first
-- ===========================================================================

describe("S111 A5: urgent first after a bid", function()
    -- Notes H g2 R3: the bot bid a 4-cost unit for initiative to save its
    -- 5-hp Boneclaw (engaged with the Fleshripper), then opened with the
    -- Totem's Pray; the Boneclaw died first thing. PLACED from the notes.
    local function bid_board()
        card_unit("tot", "player2", "Primal Totem", 7.2, 2.5)
        card_unit("bc", "player2", "Boneclaw Raider", 6.6, 1.3, { health = 5 })
        card_unit("ber", "player2", "Bloodfrenzy Berserker", 8.5, 4.0)
        card_unit("fr", "player1", "Fleshripper", 6.6, -0.9)
        card_unit("ig", "player1", "In'Gor, the Spiritbound", 10.0, -3.0)
        Bot.set_level("player2", "hard")
    end

    it("the bid records the unit its swing is about, and that unit acts first", function()
        bid_board()
        State.players.player2.hand = { "Cabra Mauler", "Primal Totem" }
        State.players.player1.hand = { "Gift of Flesh" }
        H.reset()
        local name = H.scope(function()
            return PP.bid_card("player2", "challenger")
        end)
        report("A5 bid %s focus %s", tostring(name), tostring(PP.last_swing_focus))
        assert.is_string(PP.last_swing_focus)
        PP.bid_focus_of.player2 = { uid = "bc", round = State.round, game = PP.game_token() }
        keys_off("player2")
        local old = order("player2")
        keys_on()
        local new = order("player2")
        report("A5 order old %s new %s", table.concat(old, ","), table.concat(new, ","))
        assert.are_not.equal("bc", old[1], "fixture: the old order did not open with it")
        assert.are.equal("bc", new[1])
        -- a focus of an earlier round is spent
        PP.bid_focus_of.player2 = { uid = "bc", round = State.round - 1, game = PP.game_token() }
        assert.are.same(old, order("player2"))
    end)
end)

-- ===========================================================================
-- A6: the free claim's walk
-- ===========================================================================

describe("S111 A6b: the claim walk is not undone", function()
    -- The smoke's free-claim misses (seeds 302, 304, 306): the first move
    -- of a free claim ends short of a second-move reach, the claim is no
    -- longer "free" at 1 AP, and the unit walks back to its role post. PLACED:
    -- a Momentum Weaver 12.3" from a husk nobody can contest.
    it("at 1 AP the husk the activation walked to stays its goal", function()
        State.round = 1
        husk("h3", 14, -2)
        card_unit("mw", "player2", "Momentum Weaver", 12.6, 10.2)
        card_unit("far", "player1", "Armored Revenant", -12, -12)
        Bot.set_level("player2", "hard")
        activate("mw")
        H.reset()
        local hid = H.scope(function()
            return PP.free_husk("mw")
        end)
        assert.are.equal("h3", hid, "fixture: a free claim at 2 AP")
        -- the first move fell short (a detour): 9.8" left, one move of 6
        State.units.mw.position = { 13.6, 1, 7.7 }
        State.current_activation.ap = 1
        keys_off("player2")
        H.reset()
        local old = H.scope(function()
            return PP.free_husk("mw")
        end)
        keys_on()
        H.reset()
        local new = H.scope(function()
            return PP.free_husk("mw")
        end)
        assert.is_nil(old, "fixture: the old read drops the claim")
        assert.are.equal("h3", new)
    end)
end)

-- ===========================================================================
-- B: score and safety
-- ===========================================================================

describe("S111 B: score and safety", function()
    -- Notes I g2 R5: at 35-38 Sigrith (18-hp carrier) walked 9" forward
    -- toward the fight. PLACED: Sigrith carrying a relic at 36, the human
    -- block 20" ahead, a husk beyond it.
    it("ahead near 40, the carrier king does not walk into reach", function()
        husk("h1", 0, 14)
        card_unit("sig", "player2", "Sigrith Andravos", 0, -4, { attachments = { "Fang of the Damned" } })
        card_unit("kn", "player2", "Knight of Astaris", 2, -5)
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 16)
        card_unit("e2", "player1", "Armored Revenant", 3, 15)
        State.players.player2.mastery = 36
        State.players.player1.mastery = 12
        Bot.set_level("player2", "hard")
        activate("sig")
        -- The forward step toward the husk the notes saw (9" toward the
        -- fight), scored by the move ranker as a menu move.
        local goal = { position = State.husks.h1.position, radius = 0.4, kind = "husk", id = "h1" }
        local function ranked()
            H.reset()
            local mv = { { kind = "move", destination = { 0, 1, 2 }, progress = 6, remaining = 12, goal = goal } }
            return H.scope(function()
                return PP.rank_moves("sig", mv, 2)
            end)
        end
        H.reset()
        assert.is_false(
            H.scope(function()
                return PP.safe_at("sig", { 0, 1, 2 })
            end),
            "fixture: the step ends in the enemy's reach"
        )
        keys_off("player2")
        local old = ranked()
        keys_on()
        local new = ranked()
        report("B1 old %d new %d", #old, #new)
        if REPORT then
            H.reset()
            H.scope(function()
                local r = PP.race("player2")
                local c = PP.commit("sig", { 0, 1, 2 }, "move")
                local st = PP.commit("sig", State.units.sig.position, "stay")
                report(
                    "B1 ahead %s king %s risk %.3f stay %.3f gain %.2f %s",
                    tostring(r.ahead),
                    tostring(PP.roles("sig").king),
                    c.risk,
                    st.risk,
                    c.gain,
                    c.reason
                )
            end)
        end
        assert.are.equal(1, #old, "fixture: the old ranker kept the step")
        assert.are.equal(0, #new, "the king stays")
    end)

    -- Notes H g2 R3: a Berserker killed a Cursehost Boar whose Death Throes
    -- 3 killed its own Totem and hit two more. PLACED: a Boar and a
    -- Disciple both in contact; the Totem (3 hp) 1" from the Boar.
    it("a Death Throes kill prices the own units in its burst", function()
        card_unit("ber", "player2", "Bloodfrenzy Berserker", 0, 0)
        card_unit("tot", "player2", "Primal Totem", -1.2, 2.6, { health = 3 })
        card_unit("boar", "player1", "Cursehost Boar", -0.6, 1.5, { health = 2 })
        card_unit("dis", "player1", "Disciple of Anush-Vah", 1.4, 0.4)
        Bot.set_level("player2", "hard")
        H.reset()
        local cost = H.scope(function()
            return PP.burst_cost("ber", "boar", 2, "melee")
        end)
        report("B2 burst %.2f", cost)
        assert.is_true(cost > 0)
        local old, new = both("ber", "B2")
        report("B2 old %s new %s", tostring(target_of(old[1])), tostring(target_of(new[1])))
        assert.are.equal("boar", target_of(old[1]), "fixture: the old target was the Boar")
        assert.are.equal("dis", target_of(new[1]))
    end)

    -- Notes J g1 R2: a 2/8 Deadeye Archer walked toward the enemy Seeker.
    it("a wounded unit worth something that cannot fight is endangered", function()
        card_unit("arch", "player2", "Deadeye Archer", 0, 0, { health = 2 })
        card_unit("pol", "player1", "Polinore, Prime Archivist", 0, 15)
        -- S129 amendment (engine S128): the Scholar stood at (2, 14), rim
        -- 12.6 -- outside its old 12" charge; the charge reach is now 2 x SPD
        -- + melee reach = 13 (July 2026 rulebook p22 CHARGE step 2: "... and is able to get in melee reach with 2x
        -- [SPD]."), so it stands at (2, 15), rim 13.6: the
        -- board keeps Polinore's shot as the one threat.
        card_unit("sch", "player1", "Conclave Scholar", 2, 15)
        Bot.set_level("player2", "hard")
        keys_off("player2")
        H.reset()
        local old = H.scope(function()
            return PP.endangered("arch")
        end)
        keys_on()
        H.reset()
        local shipped = H.scope(function()
            return PP.endangered("arch")
        end)
        -- MEASURED OFF (Bot.TUNE.WOUNDED_LEAVE): the rule, switched on.
        table.insert(saved, { tbl = Bot.TUNE, key = "WOUNDED_LEAVE", val = Bot.TUNE.WOUNDED_LEAVE })
        Bot.TUNE.WOUNDED_LEAVE = true
        H.reset()
        local new = H.scope(function()
            return PP.endangered("arch")
        end)
        report("B3 old %s shipped %s rule %s", tostring(old), tostring(shipped), tostring(new))
        assert.is_false(old, "fixture: the old read let it walk on")
        assert.is_false(shipped, "ships off")
        assert.is_true(new)
    end)
end)

-- ===========================================================================
-- C: hidden information
-- ===========================================================================

describe("S111 C: the open hand", function()
    it("PP.opp_answers reads Andravon's Protection from the public legacy and the hand size", function()
        card_unit("a", "player2", "Armored Revenant", 0, 0)
        State._legacy_effects = State._legacy_effects or {}
        State._legacy_effects.player1 = { "Andravon's Protection", "Divine Retribution" }
        State.players.player1.hand = { "Healing Light" }
        Bot.set_level("player2", "hard")
        H.reset()
        local oa = H.scope(function()
            return PP.opp_answers("player2")
        end)
        assert.are.equal(3, oa.prevent)
        assert.is_true(oa.strike_back)
        State.players.player1.hand = {}
        H.reset()
        oa = H.scope(function()
            return PP.opp_answers("player2")
        end)
        assert.are.equal(0, oa.prevent, "an empty hand prevents nothing")
        State._legacy_effects.player1 = nil
    end)

    -- Notes H g1 R6-R7: small hits fed into Sigrith's open prevention hand,
    -- each fully prevented and answered by Divine Retribution. PLACED: a
    -- Stitched Corpse in contact with a Knight, the human holding cards.
    it("a hit a full prevention eats and strikes back at is not fed", function()
        card_unit("cor", "player2", "Stitched Corpse", 0, 0)
        card_unit("kn", "player1", "Knight of Astaris", 0, 1.5)
        State._legacy_effects = State._legacy_effects or {}
        State._legacy_effects.player1 = { "Andravon's Protection", "Divine Retribution" }
        State.players.player1.hand = { "Healing Light", "Shield of Andravos" }
        Bot.set_level("player2", "hard")
        local old, new = both("cor", "C1")
        if REPORT then
            H.reset()
            H.scope(function()
                local oa = PP.opp_answers("player2")
                local snap = PP.snapshot()
                local prof = PP.profile(snap, "cor", PP.defender({ defender_uid = "kn" }), "melee", nil, false)
                report(
                    "C1 prevent %s sb %s dmg hit %s graze %s full %s",
                    tostring(oa.prevent),
                    tostring(oa.strike_back),
                    tostring(prof and prof.dmg.hit),
                    tostring(prof and prof.dmg.graze),
                    tostring(PP.fully_prevented("cor", "kn", "attack", oa.prevent))
                )
            end)
        end
        State._legacy_effects.player1 = nil
        assert.is_true(is_attack(old[1]), "fixture: the old menu fed the hit")
        assert.is_false(is_attack(new[1]))
    end)

    it("PP.spell_proof reads Spell Immunity", function()
        card_unit("k", "player1", "Knight of Astaris", 0, 0)
        assert.is_false(PP.spell_proof("k"))
        local ok = EffectRegistry.equip_attachment("k", "Spelleater Mask")
        assert.is_true(ok)
        assert.is_true(PP.spell_proof("k"))
    end)
end)

describe("S111 C2/C3: the own hand as a plan", function()
    it("a fight spell or a reaction is worth more than its echo; a dead self-harm card is not", function()
        assert.is_true(PP.card_plan_worth("player1", "Ward of Valcaris") >= 2)
        assert.is_true(PP.card_plan_worth("player1", "Thunderous Devastation") >= 2)
        assert.are.equal(0, PP.card_plan_worth("player1", "Gift of Flesh"))
    end)

    it("no item goes on a unit about to die", function()
        card_unit("a", "player2", "Twinblades Skirmisher", 0, 0, { health = 3 })
        card_unit("b", "player2", "Armored Revenant", 6, -6)
        card_unit("e1", "player1", "Bloodfrenzy Berserker", 0, 1.5)
        card_unit("e2", "player1", "Bloodfrenzy Berserker", 1.4, 0.4)
        Bot.set_level("player2", "hard")
        Engagement.update()
        assert.is_true(PP.doomed("a"))
        assert.is_false(PP.doomed("b"))
    end)
end)

-- ===========================================================================
-- Manoeuvre (owner, step 6): a held unit repositions instead of ending idle
-- ===========================================================================

describe("S111 M: the held unit repositions", function()
    local function wall(id, x0, z0, x1, z1)
        local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
        Terrain.register_terrain({
            guid = id,
            card_name = "Wall",
            position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
            footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
            regions = { { kind = "tall", polygon = poly } },
        })
    end

    local function first_move(list)
        local v = list[1] and type(list[1].value) == "table" and list[1].value
        return (v and v.action == "move") and v.destination or nil
    end

    -- S115: these boards pin the manoeuvre with the husk goal refused; the
    -- step-9 plan_claims would not send the Crossbowman to that contested
    -- husk at all, so it is off in both reads.
    local function man_off(pk)
        Bot.TUNE_OFF[pk] = { manoeuvre = true, plan_claims = true }
    end

    -- PLACED: a 4-hp Citadel Crossbowman in the open, two enemy Archers 13"
    -- ahead (their shot reaches it), a wall 3" to its side; the husk it would
    -- walk to is beyond them. With every goal move refused it ended idle.
    local function open_board(with_wall)
        husk("h1", 0, 22)
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0, { health = 4 })
        card_unit("own", "player2", "Armored Revenant", -2.5, -1.5)
        card_unit("e1", "player1", "Deadeye Archer", -1, 13)
        card_unit("e2", "player1", "Deadeye Archer", 1.5, 13.5)
        card_unit("e3", "player1", "Armored Revenant", 0, 15)
        if with_wall then
            wall("w1", 2.5, 1.5, 5.5, 2.0)
        end
        Bot.set_level("player2", "hard")
    end

    it("the key is registered (Normal and Hard on, Easy off)", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        assert.is_true(Bot.tuned("player2", "manoeuvre"))
        assert.is_false(Bot.tuned("player1", "manoeuvre"))
    end)

    it("a held unit with nothing to do moves instead of ending idle (old: End)", function()
        open_board(true)
        activate("me")
        man_off("player2")
        local old = menu("me")
        Bot.TUNE_OFF = { player2 = { plan_claims = true } }
        local new = menu("me")
        report("M1 old: %s | new: %s", table.concat(labels(old), " | "), table.concat(labels(new), " | "))
        local d = first_move(new)
        if REPORT then
            H.reset()
            local mv = H.scope(function()
                return PP.reposition_moves("me")
            end)
            Bot.set_level("player2", "normal")
            report("M1 normal: %s", table.concat(labels(menu("me")), " | "))
            Bot.set_level("player2", "hard")
            H.reset()
            local la = Bot.legal_actions("me", { moves = true, moves_unless_attack = true })
            for _, a in ipairs(la) do
                report("M1 legal %s %s", a.kind, tostring(a.target_id))
            end
            report("M1 holding %s", tostring(H.holding("me")))
            report(
                "M1 direct %d safe_here %s lg %s",
                #mv,
                tostring(H.scope(function()
                    return PP.safe_at("me", State.units.me.position)
                end)),
                tostring(PP.last_goal and PP.last_goal.goal and PP.last_goal.goal.kind)
            )
        end
        if d then
            report("M1 new dest (%.2f, %.2f)", d[1], d[3])
        end
        assert.are.equal("end activation", old[1].label, "fixture: the old unit ended idle")
        assert.is_truthy(d, "the new unit repositions")
    end)

    it("the reposition never enters an enemy reach when a safe cell exists", function()
        open_board(false)
        Bot.TUNE_OFF = { player2 = { plan_claims = true } }
        activate("me")
        local d = first_move(menu("me"))
        assert.is_truthy(d)
        H.reset()
        assert.is_true(H.scope(function()
            return PP.safe_at("me", d)
        end))
    end)

    it("a straggler closes on its block", function()
        husk("h1", 0, 22)
        card_unit("me", "player2", "Armored Revenant", -14, -14)
        card_unit("b1", "player2", "Armored Revenant", -2, -2)
        card_unit("b2", "player2", "Armored Revenant", 0, -2.5)
        card_unit("b3", "player2", "Cabra Mauler", 2, -2)
        card_unit("e1", "player1", "Deadeye Archer", 0, 13)
        Bot.set_level("player2", "hard")
        activate("me")
        H.reset()
        local mv = H.scope(function()
            return PP.reposition_moves("me")
        end)
        assert.are.equal(1, #mv)
        local before = dist(State.units.me.position, { 0, 1, -2 })
        assert.is_true(dist(mv[1].destination, { 0, 1, -2 }) < before - 1, "closer to the block")
    end)

    it("a unit already in the best cell stays", function()
        -- behind its block, out of reach, on the line to its goal: no cell
        -- beats it by the margin with a purpose
        card_unit("me", "player2", "Armored Revenant", 0, 0)
        card_unit("b1", "player2", "Armored Revenant", -1.8, 0.5)
        card_unit("b2", "player2", "Armored Revenant", 1.8, 0.5)
        card_unit("e1", "player1", "Armored Revenant", 0, 30)
        Bot.set_level("player2", "hard")
        -- S114 amendment: this pins the S111 direction (PP.plan_dir); with
        -- "block_plan" the direction is the round plan's slot (s114 spec).
        Bot.TUNE_OFF.player2 = { block_plan = true }
        PP.plan_dir.me = { round = State.round, pos = { 0, 1, 0.2 }, game = State.units }
        activate("me")
        H.reset()
        local mv = H.scope(function()
            return PP.reposition_moves("me")
        end)
        assert.are.equal(0, #mv)
    end)

    it("a hold or stationary unit is never repositioned", function()
        card_unit("tot", "player2", "Primal Totem", 0, 0)
        card_unit("e1", "player1", "Deadeye Archer", 0, 13)
        Bot.set_level("player2", "hard")
        H.reset()
        assert.are.equal(0, #H.scope(function()
            return PP.reposition_moves("tot")
        end))
    end)
end)
