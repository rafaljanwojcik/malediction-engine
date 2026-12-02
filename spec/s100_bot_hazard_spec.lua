-- S100: the bot reads Hazardous terrain.
--
-- Measured (200 Hard vs Normal harness games): units took a Hazardous tick
-- 6.87 times a game, and lua/bot.lua never read the skill. This pins:
--   C. Bot.hazard_cost(uid, origin, path, dest) mirrors the engine's own
--      Hazardous reads (terrain.lua _register_hazardous): entering at the
--      landing, crossing along the path / chord, starting on the piece is free
--      to leave, Flying is immune, the activation ledger, the level of the
--      piece (a string skill is level 1).
--   S. Bot.sample_moves ranks by remaining + HAZARD_INCHES x (move + STAY x
--      stay), drops a lethal candidate when a non-lethal one exists, keeps
--      it (flagged) when it is the only one, never prices a husk's claim
--      range off, and with Bot.TUNE_OFF[pk].hazard -- or at an Easy seat --
--      answers exactly as before.
--   M. The menu: a lethal move / charge is not offered; Hard prices a
--      charge's hazard on its own scale.
--   D. Deploy points: off a Hazardous piece when a point off it exists.
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Boneclaw Raider DEF 12, HP 12, SPD 6, melee 4/2, echo 6.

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
local H = Bot._H

local RAIDER = "Boneclaw Raider"
-- Not in CARD_DB: no card regions, so the piece is never an obstacle (the
-- s63 fixture's convention) -- every chord across it stays a legal move.
local PIECE = "Noxious Test"
local DEAD = "Corpse Explosion" -- a spell the bot never casts (Bot.SPELL_EXCLUDED)

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, health, extra_skills)
    local card = CARD_DB[RAIDER]
    assert(card, "fixture drift: no CARD_DB row for " .. RAIDER)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = RAIDER,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A square Hazardous piece (the real register_terrain door).
local function hazard(guid, cx, cz, half, level, skills)
    Terrain.register_terrain({
        guid = guid,
        card_name = PIECE,
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = skills or { { name = "Hazardous", level = level } },
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function activate(uid)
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
end

local function menu_labels(uid)
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function index_of(list, word)
    for i, w in ipairs(list) do
        if w == word then
            return i
        end
    end
    return nil
end

---{x, z} of each sample, rounded (the comparison key).
local function points(list)
    local out = {}
    for _, m in ipairs(list) do
        table.insert(out, string.format("%.2f,%.2f", m.destination[1], m.destination[3]))
    end
    return out
end

local function on_piece(entry, p, r)
    local fp = Terrain._ensure_footprint(entry)
    return Geometry.circle_overlaps_footprint(Movement.xz_point(p), Movement.to_tts(r), fp)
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
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 0
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.HAZARD_AVOID = true
    Combat._die_override = nil
    Combat._die_override_persist = false
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.HAZARD_AVOID = true
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S100 C -- Bot.hazard_cost mirrors the engine's Hazardous reads", function()
    it("no Hazardous piece on the board: 0, 0 (a Boosting piece is not one)", function()
        card_unit("me", "player1", { -6, 1, 0 })
        local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
        assert.are.same({ 0, 0 }, { mv, st })
        hazard("boost", 0, 0, 1, nil, { "Boosting" })
        mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
        assert.are.same({ 0, 0 }, { mv, st })
    end)

    for _, level in ipairs({ 2, 5 }) do
        it("Hazardous " .. level .. ": entering ticks on the move AND at the next activation start", function()
            hazard("haz", 0, 0, 1, level)
            card_unit("me", "player1", { -6, 1, 0 })
            local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
            assert.are.same({ level, level }, { mv, st })
        end)

        it("Hazardous " .. level .. ": a straight run ACROSS ticks on the move only", function()
            hazard("haz", 0, 0, 1, level)
            card_unit("me", "player1", { -6, 1, 0 })
            local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 6, 1, 0 })
            assert.are.same({ level, 0 }, { mv, st })
        end)
    end

    it("a string skill is Hazardous 1", function()
        hazard("haz", 0, 0, 1, nil, { "Hazardous" })
        card_unit("me", "player1", { -6, 1, 0 })
        local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
        assert.are.same({ 1, 1 }, { mv, st })
    end)

    it("starting ON the piece: leaving is free, shuffling within it pays only the stay", function()
        hazard("haz", 0, 0, 2, 4)
        card_unit("me", "player1", { 0, 1, 0 })
        local mv, st = Bot.hazard_cost("me", { 0, 1, 0 }, nil, { 6, 1, 0 })
        assert.are.same({ 0, 0 }, { mv, st }, "leaving")
        mv, st = Bot.hazard_cost("me", { 0, 1, 0 }, nil, { 1, 1, 0 })
        assert.are.same({ 0, 4 }, { mv, st }, "shuffling")
    end)

    it("a witness path that goes around the piece does not cross it; the chord does", function()
        hazard("haz", 0, 0, 1, 3)
        card_unit("me", "player1", { -6, 1, 0 })
        local around = { { -6, 1, 0 }, { -6, 1, 5 }, { 6, 1, 5 }, { 6, 1, 0 } }
        local mv = Bot.hazard_cost("me", { -6, 1, 0 }, around, { 6, 1, 0 })
        assert.are.equal(0, mv, "the curved path")
        mv = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 6, 1, 0 })
        assert.are.equal(3, mv, "the chord")
    end)

    it("Flying is immune (move and stay)", function()
        hazard("haz", 0, 0, 1, 3)
        card_unit("me", "player1", { -6, 1, 0 }, nil, { { name = "Flying" } })
        assert.is_truthy(EffectRegistry.has_skill("me", "Flying"), "fixture: the unit flies")
        local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
        assert.are.same({ 0, 0 }, { mv, st })
    end)

    it("the ledger: a piece already claimed this activation costs no move tick (the stay still counts)", function()
        hazard("haz", 0, 0, 1, 3)
        hazard("haz2", 0, 4, 1, 2)
        card_unit("me", "player1", { -6, 1, 0 })
        card_unit("foe", "player2", { 14, 1, 14 })
        activate("me")
        State.current_activation.hazardous_applied["haz:me"] = true
        local mv, st = Bot.hazard_cost("me", { -6, 1, 0 }, nil, { 0, 1, 0 })
        assert.are.same({ 0, 3 }, { mv, st }, "haz is claimed")
        mv = Bot.hazard_cost("me", { -6, 1, 4 }, nil, { 0, 1, 4 })
        assert.are.equal(2, mv, "haz2 is not")
    end)

    it("never throws on garbage", function()
        hazard("haz", 0, 0, 1, 3)
        card_unit("me", "player1", { -6, 1, 0 })
        local ok, mv, st = pcall(Bot.hazard_cost, "me", { 0 / 0, 1, 0 }, { 1, 2 }, { "x" })
        assert.is_true(ok)
        assert.are.same({ 0, 0 }, { mv, st })
        ok = pcall(Bot.hazard_cost, "nobody", nil, nil, nil)
        assert.is_true(ok)
    end)
end)

-- =========================================================================
---S105 amendment: switch Bot.TUNE keys off for one describe (restored by
---the file's after_each through `saved`).
local function s105_off(...)
    for _, key in ipairs({ ... }) do
        table.insert(saved, { tbl = Bot.TUNE, key = key, val = Bot.TUNE[key] })
        Bot.TUNE[key] = false
    end
end

describe("S100 S -- the sampler prices the hazard", function()
    -- me at (-8, 0) walks for foe at (8, 0); the full straight run (6") lands
    -- on a piece centred at (-3, 0).
    -- S105 amendment: these pin the S100 fan's exact points (7 rays x 1 /
    -- 0.66 / 0.33, the +-90 side steps); the S105 fan (key "move_fan": +-15
    -- rays, bisection) and the dither floor (key "no_dither": a side step
    -- gains under 0.5") give other points. The hazard price itself is
    -- unchanged; its S105 cover is spec/s105_dont_go_alone_spec.lua E.
    before_each(function()
        s105_off("MOVE_FAN", "NO_DITHER")
    end)
    local function board(level, health)
        hazard("haz", -3, 0, 1, level)
        card_unit("me", "player1", { -8, 1, 0 }, health)
        card_unit("foe", "player2", { 8, 1, 0 })
        activate("me")
    end

    it("the lever on: the straight run onto the piece is not first; off: exactly the old answer", function()
        board(3)
        Bot.TUNE_OFF.player1 = { hazard = true }
        local old = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.same({ "-2.00,0.00", "-2.80,3.00", "-2.80,-3.00" }, points(old), "fixture: the old fan")
        assert.is_nil(old[1].hazard, "the old shape: no new fields")
        Bot.TUNE_OFF = {}
        local new = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(Bot.MOVE_KEEP, #new)
        for _, m in ipairs(new) do
            assert.are.equal(0, m.hazard + m.hazard_stay, "every kept point is dry: " .. points({ m })[1])
        end
        assert.are.same({ "-2.80,3.00", "-2.80,-3.00", "-5.00,5.20" }, points(new))
    end)

    it("a hazard costs HAZARD_INCHES per point: a cheap one is still taken when the detour is longer", function()
        board(1)
        Bot.TUNE.HAZARD_INCHES = 0.25
        local new = Bot.sample_moves("me", Bot.move_goal("me"))
        Bot.TUNE.HAZARD_INCHES = 1.5
        assert.are.equal("-2.00,0.00", points(new)[1], "1 + 1 at 0.25 = 0.5in < the 1.2in detour")
        assert.are.same({ 1, 1 }, { new[1].hazard, new[1].hazard_stay })
    end)

    it("the stay counts at HAZARD_STAY: a 1-point piece at 0.75in a point", function()
        board(1)
        Bot.TUNE.HAZARD_INCHES = 0.75
        local with_stay = points(Bot.sample_moves("me", Bot.move_goal("me")))[1]
        Bot.TUNE.HAZARD_STAY = 0
        local move_only = points(Bot.sample_moves("me", Bot.move_goal("me")))[1]
        Bot.TUNE.HAZARD_INCHES, Bot.TUNE.HAZARD_STAY = 1.5, 1.0
        assert.are.equal("-2.80,3.00", with_stay, "(1 + 1) x 0.75 = 1.5in > the 1.2in detour")
        assert.are.equal("-2.00,0.00", move_only, "1 x 0.75 = 0.75in < the 1.2in detour")
    end)

    it("an Easy seat is unchanged (Easy's handicap keeps walking in)", function()
        board(3)
        Bot.set_level("player1", "easy")
        local easy = points(Bot.sample_moves("me", Bot.move_goal("me")))
        Bot.TUNE.HAZARD_AVOID = false
        assert.are.same(points(Bot.sample_moves("me", Bot.move_goal("me"))), easy)
        assert.are.equal("-2.00,0.00", easy[1], "Easy still takes the run onto the piece")
        assert.is_false(Bot.tuned("player1", "hazard"))
    end)

    it("Bot.tuned: Normal and Hard on, Easy off, TUNE_OFF per seat and key", function()
        assert.is_true(Bot.tuned("player1", "hazard"))
        Bot.set_level("player1", "hard")
        assert.is_true(Bot.tuned("player1", "hazard"))
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.is_false(Bot.tuned("player1", "hazard"))
        assert.is_true(Bot.tuned("player2", "hazard"), "the other seat keeps it")
        assert.is_true(Bot.tuned("player1", "other_key"))
        Bot.TUNE.HAZARD_AVOID = false
        assert.is_false(Bot.tuned("player2", "hazard"), "the global switch")
        Bot.set_level("player1", "easy")
        Bot.TUNE_OFF = {}
        assert.is_false(Bot.tuned("player1", "hazard"))
    end)
end)

-- =========================================================================
describe("S100 S -- a lethal tick", function()
    -- me at (-12, 0) with 3 HP walks for foe at (14, 0); a Hazardous 3 piece
    -- covers x >= -10.5, so every forward point kills; the +-90 points are dry.
    -- S105 amendment: the dry +-90 points gain nothing toward the foe, so
    -- the S105 dither floor (key "no_dither") drops them; these pin the
    -- S100 fan (see the describe above).
    before_each(function()
        s105_off("MOVE_FAN", "NO_DITHER")
    end)
    local function board()
        hazard("haz", 0, 0, 10.5, 3)
        card_unit("me", "player1", { -12, 1, 0 }, 3)
        card_unit("foe", "player2", { 14, 1, 0 })
        activate("me")
    end

    it("is dropped when a non-lethal candidate exists", function()
        board()
        local new = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#new > 0)
        for _, m in ipairs(new) do
            assert.is_falsy(m.lethal, points({ m })[1])
        end
        Bot.TUNE_OFF.player1 = { hazard = true }
        local old = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal("-6.00,0.00", points(old)[1], "fixture: the old answer walks in and dies")
    end)

    it("is kept, flagged, when it is the only one -- and the menu then offers no move", function()
        board()
        table.insert(saved, { tbl = Bot, key = "MOVE_SAMPLE_CALLS", val = Bot.MOVE_SAMPLE_CALLS })
        Bot.MOVE_SAMPLE_CALLS = 3
        local new = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(3, #new)
        for _, m in ipairs(new) do
            assert.is_true(m.lethal)
        end
        assert.is_false(index_of(menu_labels("me"), "move") ~= nil, "no lethal move on the menu")
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.is_not_nil(index_of(menu_labels("me"), "move"), "the old menu walks in")
    end)

    it("a granted move that kills the mover is not offered (decline is)", function()
        board()
        table.insert(saved, { tbl = Bot, key = "MOVE_SAMPLE_CALLS", val = Bot.MOVE_SAMPLE_CALLS })
        Bot.MOVE_SAMPLE_CALLS = 3
        local d = { type = "action_granted_move", player_key = "player1", context = { unit_id = "me" } }
        local function granted()
            local n = 0
            for _, a in ipairs(Bot.decision_answers(d)) do
                if a.label == "granted move" then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(0, granted())
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.are.equal(3, granted(), "fixture: the old answer walks in")
    end)

    -- S100 fix round (finding 1): a move the bot would then decline is not
    -- worth paying for, nor handing out. With 3 sample calls the 3" (and 6")
    -- fan keeps only the lethal forward points; with the full 10 the +-90
    -- points are dry.
    it("Relentless Surge pays no card for a move whose every sample kills the mover", function()
        board()
        table.insert(saved, { tbl = Bot, key = "MOVE_SAMPLE_CALLS", val = Bot.MOVE_SAMPLE_CALLS })
        Bot.MOVE_SAMPLE_CALLS = 3
        State.players.player1.hand = { DEAD }
        assert.is_not_nil(Bot.spell_exclusion(DEAD), "fixture: a dead card")
        local d =
            { type = "relentless_surge", player_key = "player1", context = { unit_id = "me", card_name = RAIDER } }
        assert.are.equal("decline", Bot.choose(d))
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.are.same({ card_name = DEAD }, Bot.choose(d), "fixture: the old answer pays")
        Bot.TUNE_OFF = {}
        Bot.MOVE_SAMPLE_CALLS = 10
        assert.are.same({ card_name = DEAD }, Bot.choose(d), "a dry 3in point exists: it pays")
    end)

    it("a grant hands no move to an ally whose every move kills it", function()
        board()
        table.insert(saved, { tbl = Bot, key = "MOVE_SAMPLE_CALLS", val = Bot.MOVE_SAMPLE_CALLS })
        Bot.MOVE_SAMPLE_CALLS = 3
        local function commanded(kind)
            local d = { type = kind, player_key = "player1", context = { eligible = { "me" }, entries = { "me" } } }
            for _, a in ipairs(Bot.decision_answers(d)) do
                if a.label == "command me" then
                    return true
                end
            end
            return false
        end
        assert.is_false(commanded("dreadful_command"), "attack-or-move")
        assert.is_false(commanded("command_beast"), "move")
        Bot.TUNE_OFF.player1 = { hazard = true }
        assert.is_true(commanded("dreadful_command"), "fixture: the old answer commands it")
        assert.is_true(commanded("command_beast"), "fixture: the old answer commands it")
        Bot.TUNE_OFF = {}
        Bot.MOVE_SAMPLE_CALLS = 10
        assert.is_true(commanded("dreadful_command"), "a dry point exists")
    end)
end)

-- =========================================================================
describe("S100 S -- a husk on a hazard is still the goal", function()
    it("a point in the husk's claim range is not priced off the husk", function()
        hazard("haz", -1, 0, 1.5, 3)
        State.husks.h = { guid = "g_h", position = { -1, 1, 0 }, active = true }
        card_unit("me", "player1", { -8, 1, 0 })
        card_unit("foe", "player2", { 0, 1, 15 })
        activate("me")
        local goal = Bot.move_goal("me")
        assert.are.equal("husk", goal.kind, "fixture: the husk is the goal")
        local new = Bot.sample_moves("me", goal)
        assert.are.equal("-2.65,0.00", points(new)[1])
        assert.are.equal(3, new[1].hazard, "it does pay the tick")
    end)
end)

-- =========================================================================
describe("S100 M -- charges across a hazard", function()
    -- me at (0, 0); two identical foes at (8, +-4); a piece sits on the chord
    -- to "a" only.
    -- S105 amendment: both charges land beside two fresh foes with no
    -- support -- lone charges the S105 verdict (key "lone_charge") refuses.
    -- These pin the HAZARD filter on charges, so the verdict is off.
    before_each(function()
        s105_off("LONE_CHARGE")
    end)
    local function board(level, health)
        card_unit("me", "player1", { 0, 1, 0 }, health)
        card_unit("a", "player2", { 8, 1, 4 })
        card_unit("b", "player2", { 8, 1, -4 })
        hazard("haz", 4, 2, 0.75, level)
        activate("me")
    end

    it("Normal: a charge whose run kills the charger is not offered", function()
        board(4, 4)
        local n = menu_labels("me")
        assert.is_nil(index_of(n, "charge a"))
        assert.is_not_nil(index_of(n, "charge b"))
        Bot.TUNE_OFF.player1 = { hazard = true }
        local old = menu_labels("me")
        assert.is_not_nil(index_of(old, "charge a"), "fixture: the old menu offers it")
    end)

    it("Normal: a survivable crossing is still offered, in Normal's order", function()
        board(2)
        local n = menu_labels("me")
        assert.is_true(index_of(n, "charge a") < index_of(n, "charge b"))
    end)

    it("Hard: the crossing is priced off the charge's score, so the dry charge ranks first", function()
        board(2)
        Bot.set_level("player1", "hard")
        local h = menu_labels("me")
        assert.is_true(index_of(h, "charge b") < index_of(h, "charge a"), table.concat(h, " | "))
        Bot.TUNE_OFF.player1 = { hazard = true }
        local old = menu_labels("me")
        assert.is_true(index_of(old, "charge a") < index_of(old, "charge b"), "fixture: a tie keeps Normal's order")
    end)

    it("Frenzied: a lethal charge stays when it is the only charge", function()
        board(4, 4)
        State.units.b = nil
        stub(Bot, "frenzied", function()
            return true
        end)
        local n = menu_labels("me")
        assert.are.equal("charge a", n[1])
    end)
end)

-- =========================================================================
describe("S100 D -- deploy points", function()
    it("Normal: the first zone point on a hazard gives way to a dry one", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local first = Bot.deploy_points("player2", RAIDER, 3)
        assert.is_true(#first == 3, "fixture: three zone points")
        local entry = hazard("haz", first[1][1], first[1][3], 0.3, 3)
        local new = Bot.deploy_points("player2", RAIDER, 3)
        assert.are.equal(3, #new)
        for _, p in ipairs(new) do
            assert.is_false(on_piece(entry, p, 0.75))
        end
        Bot.TUNE_OFF.player2 = { hazard = true }
        assert.are.same(first, Bot.deploy_points("player2", RAIDER, 3), "off: the old points")
    end)

    it("Hard: the best anchor point on a hazard gives way to a dry one", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        State.husks.h = { guid = "g_h", position = { 0, 1, 0 }, active = true }
        Bot.set_level("player2", "hard")
        local entry0 = { card_name = RAIDER }
        local top = H.deploy_candidates("player2", entry0, 1.0)[1]
        assert.is_truthy(top, "fixture: a candidate")
        local entry = hazard("haz", top[1], top[3], 0.3, 2)
        local new = H.deploy_candidates("player2", entry0, 1.0)[1]
        assert.is_false(on_piece(entry, new, 1.0))
        Bot.TUNE_OFF.player2 = { hazard = true }
        assert.are.same(top, H.deploy_candidates("player2", entry0, 1.0)[1])
    end)

    -- S100 fix round (finding 4).
    it("no standee: the wet test reads the card's real base radius, not the 0.75in fallback", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local first = Bot.deploy_points("player2", RAIDER, 3)
        assert.is_true(#first == 3, "fixture: three zone points")
        local r = Bot._P.card_radius(RAIDER)
        assert.is_true(r > 1.0, "fixture: no standee -> the measured family, " .. r)
        -- a piece whose edge is 0.95in from the first point: clear of a
        -- 0.75in base, under a real one
        local half = 0.3
        local entry = hazard("haz", first[1][1] + half + Movement.to_tts(0.95), first[1][3], half, 3)
        assert.is_false(on_piece(entry, first[1], 0.75), "fixture: dry at the fallback")
        assert.is_true(on_piece(entry, first[1], r), "fixture: wet at the real radius")
        local new = Bot.deploy_points("player2", RAIDER, 3)
        assert.are.equal(3, #new)
        for _, p in ipairs(new) do
            assert.is_false(on_piece(entry, p, r))
        end
    end)

    it("a wet point inside an active husk's claim range is not demoted (the move rule)", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local r = 1.0
        local hr = Placement.HUSK_BASE_RADIUS or 0.4
        local p_claim = { 0, 1.1, 0 }
        local p_dry = { 0, 1.1, 8 }
        local p_wet = { 8, 1.1, 0 }
        -- the husk's rim 0.5in from p_claim's base
        State.husks.h = { guid = "g_h", position = { Movement.to_tts(r + hr + 0.5), 1, 0 }, active = true }
        hazard("haz", 0, 0, 0.3, 3)
        hazard("haz2", 8, 0, 0.3, 3)
        local got = Bot._dry_points_first("player2", RAIDER, { p_claim, p_wet, p_dry }, r)
        assert.are.same({ p_claim, p_dry, p_wet }, got, "the claim point keeps its place; the other wet one goes back")
        State.husks.h.active = false
        got = Bot._dry_points_first("player2", RAIDER, { p_claim, p_wet, p_dry }, r)
        assert.are.same({ p_dry, p_claim, p_wet }, got, "an inactive husk claims nothing")
        State.husks.h.active = true
        Bot.TUNE_OFF.player2 = { hazard = true }
        got = Bot._dry_points_first("player2", RAIDER, { p_claim, p_wet, p_dry }, r)
        assert.are.same({ p_claim, p_wet, p_dry }, got, "off: the list unchanged")
    end)

    it("Normal deploy: a wet zone point in a husk's claim range keeps its place", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local first = Bot.deploy_points("player2", RAIDER, 3)
        assert.is_true(#first == 3, "fixture: three zone points")
        local r = Bot._P.card_radius(RAIDER)
        local hr = Placement.HUSK_BASE_RADIUS or 0.4
        -- the husk beyond the first point, away from the corner, its rim
        -- 0.5in from that base
        local cx, cz = first[1][1], first[1][3]
        local len = math.sqrt(cx * cx + cz * cz)
        local off = Movement.to_tts(r + hr + 0.5)
        State.husks.h = { guid = "g_h", position = { cx - cx / len * off, 1, cz - cz / len * off }, active = true }
        local with_husk = Bot.deploy_points("player2", RAIDER, 3)
        assert.are.same(first[1], with_husk[1], "fixture: the husk leaves the first point legal and first")
        hazard("haz", cx, cz, 0.3, 3)
        assert.are.same(first[1], Bot.deploy_points("player2", RAIDER, 3)[1])
        State.husks.h.active = false
        assert.are_not.same(first[1], Bot.deploy_points("player2", RAIDER, 3)[1], "fixture: no claim -> demoted")
    end)
end)
