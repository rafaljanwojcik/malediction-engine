-- S105 (phase 3L step 2): DO NOT GO ALONE. The first behaviour built on the
-- S104 positional reads (Bot._PP). Owner, 2026-11-15: "It should have waited
-- and activated other units and get them closer ... not abandoning your
-- unit, not going in with just one, hiding your units from shooters until you
-- can ... you dont sacrifice queen by going in alone to strike a pawn for
-- nothing."
--
--   V. PP.commit(uid, point, action, target) -- the verdict for ending an
--      action at `point`: what it WINS now (kill value, a claim made or
--      denied, a shooter / king pinned) against what it RISKS (the chance it
--      dies before it acts again x its value, Counterattack / Riposte on the
--      charge itself) and LOCAL SUPERIORITY (own unactivated damage there vs
--      theirs). Rules 1-4 of the S105 brief (alone -> gain >= risk; a king
--      needs a wider margin and survive_now >= 0.75; a cheap unit trades up;
--      staying is never refused).
--   M. the action menu (Normal and Hard; key "lone_charge"): a charge whose
--      landing verdict is not ok is REMOVED (Frenzied keeps the least bad).
--   C. the move choice (key "move_score"): candidates are SCORED (progress,
--      exposure, cohesion, outrun), End can rank above an unsafe move, the
--      threat-range dance, and the quiet correct turns are kept.
--   D. engaged units may leave (key "leave"): Shift (2 AP, no retaliation)
--      and a move away, only when PP says so; the engine accepts the answer.
--   E. movement bugs (keys "move_fan", "no_dither"): short moves (the fan's
--      call cap, bisection, +-15 degree rays) and dithering.
--   B. board regressions from docs/progress/phase_3l_games.md.
--   F. the cost of a Hard decision on a 12-unit board.
--
-- Every unit is a REAL CARD_DB row (s104's card_unit). S105_REPORT=1 prints
-- the measured numbers.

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
local REPORT = os.getenv("S105_REPORT") ~= nil

local function report(...)
    if REPORT then
        print("S105_REPORT " .. string.format(...))
    end
end

local R = 0.75 -- every fixture base: the engine's fallback radius, explicit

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

---A square Hazardous piece with no regions (the s100 hazard fixture's door).
local function hazard(guid, cx, cz, half, level)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S105 Hazard " .. guid,
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = { { name = "Hazardous", level = level or 1 } },
    })
end

---A tall rectangle (the s100 route fixture's door: a real region polygon).
local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "S105 Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
end

local function pt(x, z)
    return { x, 1, z }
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

---The bot's action menu for the active unit, straight from Bot.action_answers
---(not Bot.decision_answers: its pcall would hide a policy error).
local function menu(uid)
    H.reset()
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

local function has_label(list, word)
    for _, a in ipairs(list) do
        if a.label == word then
            return true
        end
    end
    return false
end

local function index_of(list, word)
    for i, a in ipairs(list) do
        if a.label == word then
            return i
        end
    end
    return nil
end

---Every answer of `list` whose value is a move / shift, as { action, dest }.
local function moves_of(list)
    local out = {}
    for _, a in ipairs(list) do
        local v = type(a.value) == "table" and a.value or nil
        if v and (v.action == "move" or v.action == "shift") then
            table.insert(out, { action = v.action, dest = v.destination, label = a.label })
        end
    end
    return out
end

local function all_off(pk)
    Bot.TUNE_OFF[pk] = { lone_charge = true, move_score = true, leave = true, move_fan = true, no_dither = true }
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

-- ===========================================================================
-- V. the verdict
-- ===========================================================================

describe("S105 V: PP.commit", function()
    it("a lone charge into a group is refused; the same charge with fresh friends at hand is not", function()
        -- The bot's Berserker (7 echo) charges a Revenant among a Knight and
        -- a Priest: a chip for its life.
        card_unit("me", "player2", "Bloodfrenzy Berserker", -6, 0)
        card_unit("rev", "player1", "Armored Revenant", 6, 0)
        card_unit("kn", "player1", "Knight of Astaris", 8, 2)
        card_unit("pr", "player1", "Valcarist Priest", 8, -2)
        local landing = pt(6 - 2 * R - 0.1, 0)
        local v
        H.scope(function()
            v = PP.commit("me", landing, "charge", "rev")
        end)
        report(
            "V lone: ok=%s gain=%.2f risk=%.2f alone=%s %s",
            tostring(v.ok),
            v.gain,
            v.risk,
            tostring(v.alone),
            v.reason
        )
        assert.is_false(v.ok)
        assert.is_true(v.alone)
        assert.is_true(v.risk > v.gain)
        -- Two fresh friends who can hit the same place this round.
        card_unit("f1", "player2", "Muq'Tovor, Bodybreaker", 0, 3)
        card_unit("f2", "player2", "Cabra Mauler", 0, -3)
        H.reset()
        H.scope(function()
            v = PP.commit("me", landing, "charge", "rev")
        end)
        report("V supported: ok=%s gain=%.2f risk=%.2f alone=%s", tostring(v.ok), v.gain, v.risk, tostring(v.alone))
        assert.is_false(v.alone)
        assert.is_true(v.ok)
    end)

    it("the charge's own Counterattack swing is priced (a target without it risks less)", function()
        -- A wounded Beast: the Revenant's swing back can kill it.
        card_unit("me", "player2", "Tarok Beast", -6, 0, { health = 3 })
        card_unit("rev", "player1", "Armored Revenant", 6, 0, { exhausted = true })
        local landing = pt(6 - 2 * R - 0.1, 0)
        local with
        H.scope(function()
            with = PP.commit("me", landing, "charge", "rev")
        end)
        -- The same body without Counterattack: the Knight (DEF 13 vs 12,
        -- but no swing back), exhausted, nobody else on the board.
        State.units.rev = nil
        card_unit("kn", "player1", "Knight of Astaris", 6, 0, { exhausted = true })
        H.reset()
        local without
        H.scope(function()
            without = PP.commit("me", landing, "charge", "kn")
        end)
        report("V counter: risk with=%.3f without=%.3f", with.risk, without.risk)
        assert.is_true(with.risk > 0)
        -- S107 (amended): key "next_risk" adds next round's exposure to a
        -- charge (out.next_loss); this round's part is still 0.
        assert.are.equal(0, without.risk - (without.next_loss or 0))
    end)

    it("a king needs survive_now >= 0.75 even when it is not alone", function()
        card_unit("me", "player2", "Kar-Mamok", -6, 0, { health = 6 })
        card_unit("m1", "player1", "Cabra Mauler", 6, 0)
        card_unit("m2", "player1", "Cabra Mauler", 6, 3)
        card_unit("m3", "player1", "Muq'Tovor, Bodybreaker", 6, -3)
        -- Friends at hand: not alone.
        card_unit("f1", "player2", "Muq'Tovor, Bodybreaker", 2, 3)
        card_unit("f2", "player2", "Bloodfrenzy Berserker", 2, -3)
        local landing = pt(6 - 2 * R - 0.1, 0)
        local v
        H.scope(function()
            v = PP.commit("me", landing, "charge", "m1")
        end)
        report("V king: ok=%s survive=%.3f alone=%s %s", tostring(v.ok), v.survive, tostring(v.alone), v.reason)
        assert.is_true(v.survive < Bot.TUNE.COMMIT_KING_SURVIVE)
        assert.is_false(v.ok)
        assert.is_truthy(v.reason:find("king"))
    end)

    it("staying is never refused, however exposed", function()
        card_unit("me", "player2", "Kar-Mamok", 0, 0, { health = 2 })
        card_unit("m1", "player1", "Cabra Mauler", 1.6, 0)
        card_unit("m2", "player1", "Cabra Mauler", -1.6, 0)
        local v
        H.scope(function()
            v = PP.commit("me", State.units.me.position, "stay")
        end)
        assert.is_true(v.ok)
        assert.is_true(v.risk > 0)
    end)

    it("a cheap unit may trade up alone: a 2-echo Beast denying a claim", function()
        card_unit("b3", "player2", "Tarok Beast", -5, -3)
        card_unit("sig", "player1", "Sigrith Andravos", 8, -3)
        husk("h3", 8, -1.5)
        assert.is_true(Endgame.can_claim_relic("sig", "h3").valid, "fixture: Sigrith would claim")
        card_unit("rev", "player1", "Armored Revenant", 4, 5)
        local landing = pt(8 - 2 * R - 0.1, -3)
        local v
        H.scope(function()
            v = PP.commit("b3", landing, "charge", "sig")
        end)
        report(
            "V trade: ok=%s gain=%.2f risk=%.2f alone=%s %s",
            tostring(v.ok),
            v.gain,
            v.risk,
            tostring(v.alone),
            v.reason
        )
        assert.is_true(v.alone)
        assert.is_true(v.ok)
        -- Rule 3 itself (the pay-off read aside): a cheap unit that denies a
        -- claim is allowed even when the trade does not pay on value.
        local saved_margin = Bot.TUNE.COMMIT_ALONE_MARGIN
        Bot.TUNE.COMMIT_ALONE_MARGIN = 1000
        H.reset()
        H.scope(function()
            v = PP.commit("b3", landing, "charge", "sig")
        end)
        Bot.TUNE.COMMIT_ALONE_MARGIN = saved_margin
        assert.is_true(v.ok)
        assert.is_truthy(v.reason:find("cheap"))
        -- ... and an ordinary unit is not.
        State.units.b3 = nil
        card_unit("b3", "player2", "Boneclaw Raider", -5, -3)
        Bot.TUNE.COMMIT_ALONE_MARGIN = 1000
        H.reset()
        H.scope(function()
            v = PP.commit("b3", landing, "charge", "sig")
        end)
        Bot.TUNE.COMMIT_ALONE_MARGIN = saved_margin
        assert.is_false(v.ok)
    end)
end)

-- ===========================================================================
-- M. the action menu
-- ===========================================================================

describe("S105 M: a refused charge leaves the menu", function()
    local function board()
        card_unit("me", "player2", "Bloodfrenzy Berserker", -6, 0)
        card_unit("rev", "player1", "Armored Revenant", 6, 0)
        card_unit("kn", "player1", "Knight of Astaris", 8, 2)
        card_unit("pr", "player1", "Valcarist Priest", 8, -2)
        activate("me")
    end

    it("Normal and Hard: no 'charge rev'; Easy and TUNE_OFF keep it", function()
        for _, lvl in ipairs({ "normal", "hard" }) do
            board()
            Bot.set_level("player2", lvl)
            local list = menu("me")
            report("M %s: %s", lvl, table.concat(labels(list), " | "))
            assert.is_false(has_label(list, "charge rev"), lvl .. ": " .. table.concat(labels(list), ","))
            Bot.TUNE_OFF.player2 = { lone_charge = true }
            assert.is_true(has_label(menu("me"), "charge rev"), lvl .. " with the key off")
            Bot.TUNE_OFF = {}
            State.init()
            State.husks = {}
            State.current_phase = "action"
            Engagement.reset()
            EffectRegistry.reset()
        end
        board()
        Bot.set_level("player2", "easy")
        -- Easy's own filters may reorder; the charge is still a candidate.
        local found = false
        for _, a in ipairs(menu("me")) do
            if a.label == "charge rev" then
                found = true
            end
        end
        assert.is_true(found)
    end)

    it("a Frenzied unit keeps exactly one charge (the least bad) when every charge is refused", function()
        card_unit("me", "player2", "Paxos Gorehorn", -6, 0)
        card_unit("rev", "player1", "Armored Revenant", 6, 0)
        card_unit("kn", "player1", "Knight of Astaris", 8, 2)
        card_unit("pr", "player1", "Valcarist Priest", 8, -2)
        activate("me")
        assert.is_true(Bot.frenzied("me"), "fixture: Gorehorn is compelled")
        Bot.set_level("player2", "hard")
        local n = 0
        for _, a in ipairs(menu("me")) do
            if type(a.value) == "table" and a.value.action == "charge" then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
    end)
end)

-- ===========================================================================
-- C. the move choice
-- ===========================================================================

describe("S105 C: moves are scored and End can win", function()
    it("a relic carrier with no safe progress ends its activation instead of walking into reach", function()
        -- Three unactivated shooters 13-15" ahead: every forward step is in
        -- their reach; the carrier stands safe now.
        card_unit("me", "player2", "Bloodfrenzy Berserker", -12, 0, { attachments = { "Everkeep Reliquary" } })
        card_unit("x1", "player1", "Citadel Crossbowman", 4, 0)
        card_unit("x2", "player1", "Citadel Crossbowman", 4, 3)
        card_unit("x3", "player1", "Citadel Crossbowman", 4, -3)
        card_unit("kn", "player1", "Knight of Astaris", 8, 0)
        activate("me")
        Bot.set_level("player2", "hard")
        local list = menu("me")
        report("C carrier: %s", table.concat(labels(list), " | "))
        for _, m in ipairs(moves_of(list)) do
            local v
            H.scope(function()
                v = PP.commit("me", m.dest, "move")
            end)
            assert.is_true(v.survive >= 0.99, "an offered move into reach: survive " .. v.survive)
        end
        -- With the key off the first answer is a move toward the enemy.
        Bot.TUNE_OFF.player2 = { move_score = true }
        local old = menu("me")
        assert.are.equal("move", old[1].label)
    end)

    it("the threat-range dance: a point just outside reach beats the full step into it", function()
        -- A Revenant (SPD 5) walking at an unactivated Mauler (charge reach
        -- 12"): a full 5" step ends 11.5" (rim) from it, inside reach; a
        -- 4.25" step stays outside (85% of the progress).
        card_unit("me", "player2", "Armored Revenant", -12, 0)
        card_unit("mau", "player1", "Cabra Mauler", 6, 0)
        activate("me", 1)
        Bot.set_level("player2", "hard")
        local list = menu("me")
        local mv = moves_of(list)
        report("C dance: %s", table.concat(labels(list), " | "))
        assert.is_true(#mv > 0)
        local first = mv[1].dest
        local rim = dist(first, State.units.mau.position) - 2 * R
        report("C dance: first move to (%.2f, %.2f) rim %.2f", first[1], first[3], rim)
        assert.is_true(rim > 12 + 0.001, "the dance point is outside the Mauler's charge reach")
        assert.is_true(first[1] > -12 + 0.5, "it still makes progress")
    end)

    it("a quiet husk step is kept: a cheap unit steps into claim range when it is safe", function()
        card_unit("me", "player2", "Boneclaw Raider", -10, 0)
        husk("h1", -4, 0)
        card_unit("foe", "player1", "Cabra Mauler", 12, 10)
        activate("me", 1)
        Bot.set_level("player2", "hard")
        local mv = moves_of(menu("me"))
        assert.is_true(#mv > 0)
        local d = dist(mv[1].dest, State.husks.h1.position) - R - 0.4
        assert.is_true(d <= 1 + 0.01, "ends in claim range: " .. d)
    end)
end)

-- ===========================================================================
-- D. engaged units may leave
-- ===========================================================================

describe("S105 D: an engaged unit may leave", function()
    it("a shooter in contact with a melee enemy it cannot kill shifts away; the engine accepts it", function()
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("mau", "player1", "Cabra Mauler", 1.6, 0)
        activate("me")
        assert.is_true(Engagement.is_engaged("me"), "fixture: engaged")
        Bot.set_level("player2", "hard")
        local list = menu("me")
        report("D shift: %s", table.concat(labels(list), " | "))
        assert.are.equal("shift", list[1].label)
        local v = list[1].value
        assert.are.equal("shift", v.action)
        assert.is_true(Movement.validate_shift("me", v.destination).valid)
        -- Drive it through the engine's own door.
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        local before = { State.units.me.position[1], 1, State.units.me.position[3] }
        local choice = Bot.choose(d)
        assert.are.equal("shift", choice.action)
        State.resolve_decision(choice)
        local after = State.units.me.position
        assert.is_true(dist(before, after) > 1, "the unit moved")
        Engagement.update()
        assert.is_false(Engagement.is_engaged("me"))
        assert.is_true(State.current_activation == nil or (State.current_activation.ap or 0) == 0)
    end)

    it("with one AP the leave is a move away from a slow enemy (it provokes; the free hit is priced)", function()
        -- A Stitched Corpse (SPD 3) it cannot kill. S129 amendment (engine
        -- S128): its charge reach is 2 x SPD + melee reach = 7" (July 2026
        -- rulebook p22 CHARGE step 2: "... and is able to get in melee reach
        -- with 2x [SPD]."), so the shooter's 6" step no longer clears it; a
        -- PLACED Boosting piece under the shooter only (+2 SPD: an 8" move)
        -- keeps the board's question: one move takes it out of the reach for
        -- one free swing.
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("sc", "player1", "Stitched Corpse", 1.6, 0)
        Terrain.register_terrain({
            guid = "boost",
            card_name = "S129 Boost",
            position = { -1, 0, 0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Boosting", level = 1 } },
        })
        activate("me", 1)
        Bot.set_level("player2", "hard")
        local list = menu("me")
        report("D move away: %s", table.concat(labels(list), " | "))
        local mv = moves_of(list)
        assert.is_true(#mv >= 1)
        assert.are.equal("move", mv[1].action)
        assert.are.equal(1, index_of(list, "move"))
        assert.is_true(dist(mv[1].dest, State.units.sc.position) - 2 * R > 7)
        -- The same with a Mauler (charge reach 13" since S129): the step buys
        -- nothing against the free hit, so the shooter is not walked away.
        -- (S129: the Boosting piece goes first -- the original 6" step.)
        Terrain.reset()
        H.reset()
        State.units.sc = nil
        card_unit("mau", "player1", "Cabra Mauler", 1.6, 0)
        Engagement.update()
        assert.are.equal(0, #moves_of(menu("me")))
    end)

    it("TUNE_OFF leave: an engaged unit is offered no move and no shift (the old menu)", function()
        card_unit("me", "player2", "Citadel Crossbowman", 0, 0)
        card_unit("mau", "player1", "Cabra Mauler", 1.6, 0)
        activate("me")
        Bot.set_level("player2", "hard")
        Bot.TUNE_OFF.player2 = { leave = true }
        assert.are.equal(0, #moves_of(menu("me")))
    end)

    it("a front unit that can fight where it stands does not leave", function()
        card_unit("me", "player2", "Muq'Tovor, Bodybreaker", 0, 0)
        card_unit("b", "player1", "Tarok Beast", 1.6, 0, { health = 3 })
        activate("me")
        Bot.set_level("player2", "hard")
        assert.are.equal(0, #moves_of(menu("me")))
    end)
end)

-- ===========================================================================
-- E. movement bugs
-- ===========================================================================

---The best legal DRY point a unit can reach with one move toward `goal`:
---a 0.25" grid inside SPD, Movement.validate_move, Bot.hazard_cost = 0.
local function best_dry_point(uid, goal, spd)
    local u = State.units[uid]
    local ox, oz = u.position[1], u.position[3]
    local best, best_d = nil, math.huge
    local step = 0.25
    for ix = -spd / step, spd / step do
        for iz = -spd / step, spd / step do
            local dx, dz = ix * step, iz * step
            if dx * dx + dz * dz <= spd * spd then
                local p = { ox + dx, 1, oz + dz }
                local d = dist(p, goal)
                if d < best_d then
                    local v = Movement.validate_move(uid, p)
                    if v.valid then
                        local mv, st = Bot.hazard_cost(uid, u.position, v.path, p)
                        if mv == 0 and st == 0 then
                            best, best_d = p, d
                        end
                    end
                end
            end
        end
    end
    return best, best_d
end

describe("S105 E: movement bugs", function()
    local function short_board()
        -- Tarok Beast 3 (SPD 10) at (-13.9, 12.7) going for husk_1 at (9, 12)
        -- with a Hazardous piece across the line at (-4, 12) and the board
        -- edge 2.3" above it (F6), boxed by its own Totem and Thundersteps
        -- (F1': the real positions). PLACED: the hazard's size.
        card_unit("b3", "player2", "Tarok Beast", -13.9, 12.7)
        card_unit("totem", "player2", "Primal Totem", -11.5, 11.5)
        card_unit("thun", "player2", "Thundersteps", -14.1, 10.1, { radius = 1.18 })
        husk("h1", 9, 12)
        hazard("hz", -4, 12, 2.5, 3)
        card_unit("foe", "player1", "Cabra Mauler", 13, -13)
    end

    it("short moves: the first move ends within 1 inch of the best legal dry point", function()
        short_board()
        local goal = { position = State.husks.h1.position, radius = 0.4, kind = "husk", id = "h1" }
        local best, best_d = best_dry_point("b3", goal.position, 10)
        local new = Bot.sample_moves("b3", goal)
        Bot.TUNE_OFF.player2 = { move_fan = true, no_dither = true }
        local old = Bot.sample_moves("b3", goal)
        Bot.TUNE_OFF = {}
        local walked_new = new[1] and dist(new[1].destination, State.units.b3.position) or 0
        local walked_old = old[1] and dist(old[1].destination, State.units.b3.position) or 0
        local walked_best = dist(best, State.units.b3.position)
        report(
            "E short: best dry (%.2f,%.2f) %.2f walked, remaining %.2f; old %.2f walked; "
                .. "new %.2f walked to (%.2f,%.2f) calls %s",
            best[1],
            best[3],
            walked_best,
            best_d,
            walked_old,
            walked_new,
            new[1] and new[1].destination[1] or 0,
            new[1] and new[1].destination[3] or 0,
            tostring(Bot._last_sample and Bot._last_sample.calls)
        )
        assert.is_true(walked_old < walked_best - 1, "fixture: the old fan stopped short")
        assert.is_not_nil(new[1])
        assert.is_true(dist(new[1].destination, best) <= 1.0)
    end)

    it("dithering: Muq'Tovor is never offered a step that gains under 0.5 inch", function()
        -- F16: (-2.7, -1.8) -> (-1.9, -3.0) gained -0.31". The goal husk sits
        -- 3.19" (centre) away on the line that makes (-1.9, -3.0) the fan's
        -- +90 degree point; a tall rock blocks the straight run.
        card_unit("muq", "player2", "Muq'Tovor, Bodybreaker", -2.7, -1.8, { radius = 0.85 })
        husk("hq", -5.354, -3.570)
        rock("r1", -4.6, -2.7, -3.6, -1.2)
        card_unit("foe", "player1", "Cabra Mauler", 12, 12)
        local goal = { position = State.husks.hq.position, radius = 0.4, kind = "husk", id = "hq" }
        local o = State.units.muq.position
        Bot.TUNE_OFF.player2 = { move_fan = true, no_dither = true }
        local old = Bot.sample_moves("muq", goal)
        Bot.TUNE_OFF = {}
        local new = Bot.sample_moves("muq", goal)
        local function near(list)
            for _, m in ipairs(list) do
                if dist(m.destination, pt(-1.9, -3.0)) < 0.15 then
                    return true
                end
            end
            return false
        end
        report("E dither: old %d points (bad=%s), new %d points", #old, tostring(near(old)), #new)
        assert.is_true(near(old), "fixture: the old fan offered the backward step")
        assert.is_false(near(new))
        local c0 = dist(o, goal.position)
        for _, m in ipairs(new) do
            if not m.routed then
                assert.is_true(c0 - dist(m.destination, goal.position) >= 0.5 - 1e-6)
            end
        end
    end)

    it("the fan's budget: every call counted, searches and calls capped, refusals bisected", function()
        card_unit("me", "player2", "Boneclaw Raider", 0, 0)
        card_unit("foe", "player1", "Cabra Mauler", 12, 12)
        local goal = { position = State.units.foe.position, radius = R, kind = "enemy", id = "foe" }
        local real = Movement.validate_move
        local calls = 0
        stub(Movement, "validate_move", function()
            calls = calls + 1
            return { valid = false, reason = "spec: refused" }
        end)
        assert.are.same({}, Bot.sample_moves("me", goal))
        Movement.validate_move = real
        local s = Bot._last_sample
        assert.are.equal(Bot.TUNE.MOVE_FAN_CALLS, s.calls, "cheap refusals spend the call cap, not the search cap")
        assert.are.equal(0, s.searches)
        assert.are.equal(s.calls + (s.route_legs or 0), calls, "every call is counted")
    end)

    it("the fan's budget: each search is capped at what is left, so the expansions never overrun", function()
        card_unit("me", "player2", "Boneclaw Raider", 0, 0)
        card_unit("foe", "player1", "Cabra Mauler", 12, 12)
        local goal = { position = State.units.foe.position, radius = R, kind = "enemy", id = "foe" }
        Bot.TUNE_OFF.player2 = { route = true }
        local caps = {}
        stub(Movement, "validate_move", function(_, _, opts)
            local cap = opts and opts.node_cap
            table.insert(caps, cap or -1)
            -- every call "searched" 500 nodes (or the cap it was given)
            Movement._last_path_stats = { expansions = math.min(500, cap or 500), cap_hit = false, passes = 1 }
            return { valid = false, reason = "spec: no path" }
        end)
        Bot.sample_moves("me", goal)
        local s = Bot._last_sample
        assert.are.same({ 600, 400 }, caps, "the second search gets the 400 left; then the budget is spent")
        assert.are.equal(Bot.MOVE_EXPANSION_BUDGET, s.expansions)
        assert.are.equal(2, s.searches)
    end)

    it("no move is offered once the unit stands in claim range of its goal husk", function()
        card_unit("me", "player2", "Boneclaw Raider", 0, 0)
        husk("h", 1.9, 0)
        local goal = { position = State.husks.h.position, radius = 0.4, kind = "husk", id = "h" }
        assert.are.equal(0, #Bot.sample_moves("me", goal))
    end)
end)

-- ===========================================================================
-- B. board regressions (docs/progress/phase_3l_games.md)
-- ===========================================================================

describe("S105 B: board regressions from real games", function()
    local function game3_r3()
        -- Bot (player2, Thundersteps deck). The Berserker carries Everkeep at
        -- 10/16 hp. PLACED: Thundersteps by husk_2, the husks.
        card_unit("bers", "player2", "Bloodfrenzy Berserker", -12.4, -1.4, {
            health = 10,
            attachments = { "Everkeep Reliquary" },
        })
        card_unit("totem", "player2", "Primal Totem", -11.5, 11.5)
        card_unit("thun", "player2", "Thundersteps", -14, -6)
        card_unit("rev", "player1", "Armored Revenant", 7.4, 2.6)
        card_unit("xbow", "player1", "Citadel Crossbowman", 5.6, 2.2)
        card_unit("kn", "player1", "Knight of Astaris", 8.4, 10.3)
        card_unit("sig", "player1", "Sigrith Andravos", 12.2, 1.2)
        card_unit("pr1", "player1", "Valcarist Priest", 6.4, -1.9)
        card_unit("pr2", "player1", "Valcarist Priest", 6.3, 0.6)
        husk("husk_1", 9, 12)
        husk("husk_2", -14, -7.6)
        husk("husk_3", 13, -0.4)
    end

    it("(a) game 3 R3: the relic Berserker does not run on to (1.1, 7.1) nor charge the Revenant", function()
        game3_r3()
        -- Its second move: from the midpoint of the 16" run, with 1 AP.
        State.units.bers.position = { -5.6, 1, 2.85 }
        activate("bers", 1)
        Bot.set_level("player2", "hard")
        local list = menu("bers")
        report("(a) mid: %s", table.concat(labels(list), " | "))
        for _, m in ipairs(moves_of(list)) do
            assert.is_true(dist(m.dest, pt(1.1, 7.1)) > 3, "ran on to the enemy group")
        end
        Bot.TUNE_OFF.player2 = { move_score = true, lone_charge = true }
        local old = moves_of(menu("bers"))
        Bot.TUNE_OFF = {}
        report("(a) old first move (%.2f, %.2f)", old[1] and old[1].dest[1] or 0, old[1] and old[1].dest[3] or 0)
        -- Next round, standing at (1.1, 7.1), all fresh: no charge on the Revenant.
        State.current_activation = nil
        State.units.bers.position = { 1.1, 1, 7.1 }
        State.units.bers.exhausted = false
        activate("bers")
        local r4 = menu("bers")
        report("(a) R4: %s", table.concat(labels(r4), " | "))
        assert.is_false(has_label(r4, "charge rev"))
        Bot.TUNE_OFF.player2 = { lone_charge = true }
        assert.is_true(has_label(menu("bers"), "charge rev"), "fixture: the old menu offered it")
    end)

    it("(b) game 4 R2: the Crossbowman is not offered the charge onto the Mauler", function()
        card_unit("x4", "player2", "Citadel Crossbowman", 1.7, 5.9)
        card_unit("x2", "player2", "Citadel Crossbowman", 2.3, 4.1)
        card_unit("x3", "player2", "Citadel Crossbowman", 4.6, 5.5)
        card_unit("sig", "player2", "Sigrith Andravos", 6.3, 6.0)
        card_unit("rev", "player2", "Armored Revenant", 4.4, 9.2)
        card_unit("pri", "player2", "Valcarist Priest", 7.9, 4.5)
        card_unit("mau", "player1", "Cabra Mauler", -9.8, -0.2)
        card_unit("ts", "player1", "Thundersteps", -12.0, 3.0)
        card_unit("b1", "player1", "Tarok Beast", -11.0, -4.0)
        card_unit("b2", "player1", "Tarok Beast", -13.5, 0.5)
        card_unit("raid", "player1", "Boneclaw Raider", -9.0, -6.0)
        card_unit("tot", "player1", "Primal Totem", -14.0, -3.0)
        activate("x4")
        for _, lvl in ipairs({ "hard", "normal" }) do
            Bot.set_level("player2", lvl)
            local list = menu("x4")
            report("(b) %s: %s", lvl, table.concat(labels(list), " | "))
            assert.is_false(has_label(list, "charge mau"), lvl)
            -- S106: the old menu needs step 3's role_charge off too (a
            -- shooter's non-kill charge is a role refusal now).
            Bot.TUNE_OFF.player2 = { lone_charge = true, role_charge = true }
            assert.is_true(has_label(menu("x4"), "charge mau"), lvl .. ": fixture: the old menu offered it")
            Bot.TUNE_OFF = {}
        end
    end)

    it("(c) game 5 R4: Kar-Mamok with a relic does not walk to (9.7, 1.8)", function()
        card_unit("kar", "player2", "Kar-Mamok", 3.9, 3.3, { attachments = { "Guardian's Aegis" } })
        card_unit("sen", "player2", "Arcane Sentinel", -13.9, 12.7, { exhausted = true })
        card_unit("res", "player2", "Reckless Researcher", -8.0, -6.0, { exhausted = true, health = 6 })
        card_unit("sig", "player1", "Sigrith Andravos", 11.6, 1.0)
        card_unit("pri", "player1", "Valcarist Priest", 8.6, 0.0)
        card_unit("cmd", "player1", "Warfront Commander", 12.0, 4.5)
        card_unit("rev", "player1", "Armored Revenant", 13.0, -1.5, { exhausted = true })
        card_unit("xb", "player1", "Citadel Crossbowman", 7.0, -3.0, { exhausted = true })
        -- PLACED off the walk (S104 had it at (6.0, 3.5), in contact here).
        card_unit("kn", "player1", "Knight of Astaris", 6.0, 6.5, { exhausted = true })
        -- Its second move (the first took it from (-1.9, 4.8) to here).
        activate("kar", 1)
        Bot.set_level("player2", "hard")
        local list = menu("kar")
        report("(c): %s", table.concat(labels(list), " | "))
        for _, m in ipairs(moves_of(list)) do
            assert.is_true(dist(m.dest, pt(9.7, 1.8)) > 2, "walked into base contact with Sigrith")
        end
        -- S106: the old menu needs step 3's post off too (a carrier's post is
        -- now behind its front).
        -- S115: and no_backtrack off -- its goal lock would keep the first
        -- menu's goal for the second read of the same activation.
        Bot.TUNE_OFF.player2 = { move_score = true, post = true, no_backtrack = true }
        local old = moves_of(menu("kar"))
        assert.is_true(old[1] ~= nil and dist(old[1].dest, pt(9.7, 1.8)) < 2.5, "fixture: the old menu walked in")
    end)

    it("(d) game 3 R2: a Beast may deny Sigrith's claim; the other Beast does not charge the Revenant", function()
        -- PLACED: every position (the note gives none); Sigrith on husk_3,
        -- the Revenant among the Knight and a Priest 10" from her.
        card_unit("b3", "player2", "Tarok Beast", -5, -3)
        card_unit("b4", "player2", "Tarok Beast", -8, 8)
        card_unit("thun", "player2", "Thundersteps", -13, -12)
        card_unit("totem", "player2", "Primal Totem", -11.5, 11.5)
        card_unit("sig", "player1", "Sigrith Andravos", 8, -3)
        husk("husk_3", 8, -1.5)
        card_unit("rev", "player1", "Armored Revenant", 4, 7)
        card_unit("kn", "player1", "Knight of Astaris", 6.5, 8.5)
        card_unit("pr", "player1", "Valcarist Priest", 2.5, 9)
        Bot.set_level("player2", "hard")
        activate("b3")
        local l3 = menu("b3")
        report("(d) b3: %s", table.concat(labels(l3), " | "))
        assert.is_true(has_label(l3, "charge sig"))
        State.current_activation = nil
        activate("b4")
        local l4 = menu("b4")
        report("(d) b4: %s", table.concat(labels(l4), " | "))
        assert.is_false(has_label(l4, "charge rev"))
        -- S106: the old menu needs step 3's role_charge off too (a Swarm
        -- unit's charge into a fresh enemy is a role refusal now).
        Bot.TUNE_OFF.player2 = { lone_charge = true, role_charge = true }
        assert.is_true(has_label(menu("b4"), "charge rev"), "fixture: the old menu offered it")
    end)

    it("(e) game 4: a unit standing beside a husk it can claim just ends its activation", function()
        card_unit("pri", "player2", "Valcarist Priest", 14, 0.3)
        husk("husk_3", 14, -1)
        card_unit("sig", "player2", "Sigrith Andravos", 6, 6)
        card_unit("foe", "player1", "Cabra Mauler", -6, -6)
        card_unit("foe2", "player1", "Tarok Beast", -8, -4)
        for _, lvl in ipairs({ "hard", "normal" }) do
            State.current_activation = nil
            State.units.pri.exhausted = false
            activate("pri")
            Bot.set_level("player2", lvl)
            local list = menu("pri")
            report("(e) %s: %s", lvl, table.concat(labels(list), " | "))
            assert.are.equal(0, #moves_of(list), lvl)
            assert.are.equal("end activation", list[#list].label)
        end
    end)
end)

-- ===========================================================================
-- F. cost
-- ===========================================================================

describe("S105 F: the cost of a Hard decision", function()
    it("a 12-unit board: the action menu with every key on vs off", function()
        local foes = { "Cabra Mauler", "Tarok Beast", "Citadel Crossbowman", "Boneclaw Raider", "Armored Revenant" }
        local mine = { "Knight of Astaris", "Armored Revenant", "Valcarist Priest", "Warfront Commander" }
        for i = 1, 6 do
            card_unit("f" .. i, "player1", foes[(i - 1) % #foes + 1], -10 + 4 * i, 10)
            card_unit("o" .. i, "player2", mine[(i - 1) % #mine + 1], -10 + 4 * i, -10)
        end
        activate("o2")
        Bot.set_level("player2", "hard")
        local function timed(n)
            local t0 = os.clock()
            for _ = 1, n do
                menu("o2")
            end
            return (os.clock() - t0) / n
        end
        all_off("player2")
        local off = timed(5)
        Bot.TUNE_OFF = {}
        local on = timed(5)
        report("F cost: Hard menu %.1f ms off, %.1f ms on", off * 1000, on * 1000)
        assert.is_true(on < 2.0, "a Hard decision took " .. on .. " s")
    end)
end)
