-- S100 stage 2 (per-seeker tuning, part A): three HARD-ONLY levers for the two
-- weak seekers' dead cards (docs/progress/phase_3k.md F5).
--
--   react_rush   Rush of Salvation answers a declared attack on a Seeker, a
--                relic carrier or a unit whose death wins the opponent the game,
--                when an ally's run lowers the expected loss (H.value) by
--                Bot.TUNE.RUSH_MIN_GAIN. The plan carries the absorber and its
--                run points into the engine's own two slot prompts.
--   react_mirror Arcane Mirroring answers an enemy's 1-AP attack when an ally's
--                mirrored attack scores Bot.TUNE.MIRROR_MIN_SCORE (H.score). The
--                plan carries the ally into slot 1; the granted attack prompt is
--                the existing granted-attack answer.
--   cheap_items  an item past the Hard reserve is bought when it does not delay
--                the cheapest unit card in hand (echo left + next round's income
--                still pays it, or nothing in hand is payable next round anyway);
--                Goredrinker Axe avoids a Seeker bearer and prefers Frenzied /
--                Single Minded, Tear of Gold prefers a Regeneration bearer.
--
-- Each key off (Bot.TUNE_OFF[pk][key]) answers exactly as before; Normal and
-- Easy never take these branches. Every unit and card is a REAL CARD_DB row and
-- the reactions run through the real windows (Actions.perform_attack).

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

local RUSH = "Rush of Salvation" -- swift, 3 echo, attack_declared
local MIRROR = "Arcane Mirroring" -- swift, 3 echo, action_resolved
local RAIDER = "Boneclaw Raider" -- unit, 12 HP, ACC 2, POW 4/2, melee, SPD 6
local GRIZA = "Griza, Lingering Wound" -- seeker, 14 HP, DEF 16
local KINSHIP = "Disgraced Kinship" -- unit, 3 echo, 10 HP, SPD 6
local GREED = "Tragedy of Greed" -- unit, 3 echo, 8 HP
local GOREHORN = "Paxos Gorehorn" -- unit, 3 echo, 12 HP, ACC 3, POW 4/2, Frenzied
local KARMAMOK = "Kar-Mamok" -- seeker, POW 6/4
local SEKTAKAR = "Sek'Takar, Scarred Arsonist" -- unit, 9 echo, POW 5/3
local WRONGED = "Tragedy of the Wronged" -- unit, 7 echo
local DEFILER = "Barrow Defiler" -- unit, 8 echo
local TEAR = "Tear of Gold" -- item, 1 echo, Empower Healing
local LANTERN = "Umberland Lantern" -- item, 3 echo
local AXE = "Goredrinker Axe" -- item, 1 echo, Berserk 2, Recoil 1
local PENITENT = "Revalis Penitent" -- unit, Bestow Regeneration 2
local MUQ = "Muq'Tovor, Bodybreaker" -- unit, Regeneration

local saved = {}
local said

-- S100 fix round (A): REACT_RUSH and CHEAP_ITEMS SHIP FALSE (measured neutral
-- or worse). Every example that exercises a lever turns its switch on itself
-- (the describe's before_each); the file-level after_each puts the shipped
-- values back, so no example can leak a switch into another.
local SWITCHES = { "REACT_RUSH", "REACT_MIRROR", "CHEAP_ITEMS" }
local shipped = {}
for _, k in ipairs(SWITCHES) do
    shipped[k] = Bot.TUNE[k]
end

local function lever_on(...)
    for _, k in ipairs({ ... }) do
        Bot.TUNE[k] = true
    end
end

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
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
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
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

---Activate a player1 (HUMAN) unit: the bot (player2) reacts on its turn.
local function activate_human(uid)
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

---Answer every bot-seat prompt with the bot's own first answer (Bot.choose),
---recording the types; stops at a player1 prompt or nothing pending.
local function drive_bot(max)
    local seen = {}
    for _ = 1, max or 10 do
        local d = State.pending_decision
        if not d or d.player_key ~= "player2" then
            break
        end
        table.insert(seen, d.type)
        local v = Bot.choose(d)
        if v == Bot.NIL then
            v = nil
        end
        State.resolve_decision(v)
    end
    return seen
end

local asked
local function watch()
    asked = {}
    stub(SpellsSwift, "bot_reaction_chooser", function(pk, ctx)
        local name = Bot.reaction_choice(pk, ctx)
        table.insert(asked, { window = ctx.window_type, name = name or "<nil>" })
        return name
    end)
end

local function names_for(window)
    local out = {}
    for _, a in ipairs(asked) do
        if a.window == window then
            table.insert(out, a.name)
        end
    end
    return out
end

local function reset_world()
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
    Phases._pending_position_spell = nil
    Phases._move_continuation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.round = 4
    if Bot._P then
        Bot._P.cache = nil
    end
end

before_each(function()
    _tts_mock.snapshot()
    reset_world()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._running = true
    Bot.set_level("player2", "hard")
    UI_Decision.hide()
    -- d20 = 15 for every roll: Raider (ACC 2) vs DEF 16 grazes, vs DEF 11 hits.
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    watch()
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    for _, k in ipairs(SWITCHES) do
        Bot.TUNE[k] = shipped[k]
    end
    Bot._running = false
    Bot.stop()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    State.deploy_state = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- ===========================================================================
-- Lever 1: Rush of Salvation
-- ===========================================================================

---The melee board: the human's Raider swings at the bot's `defender` card
---(adjacent), the bot's Disgraced Kinship stands 3" off to the side.
local function rush_board(defender_card, defender_hp)
    card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("D", "player2", { 1.6, 1, 0 }, defender_card, defender_hp)
    card_unit("B", "player2", { 4, 1, 3 }, KINSHIP)
    State.players.player2.hand = { RUSH }
    activate_human("A")
    assert.is_true(Combat.validate_melee_attack("A", "D").valid, "PRECONDITION: the swing is legal")
end

local function rush_verdict()
    local real = Spells.can_play_spell
    Spells.can_play_spell = function()
        return { valid = true }
    end
    local ok, a = pcall(function()
        return Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "attack_declared",
                trigger_context = { attacker_id = "A", target_id = "D", attack_type = "melee" },
                available_swifts = { RUSH },
            },
        })[1]
    end)
    Spells.can_play_spell = real
    assert(ok, a)
    return a and a.value.card_name or "<nil>"
end

---The react_rush plan for the board's declared swing (A on D):
---{ unit_pick, points } or nil when the bot declines. `extra` merges into
---the trigger context.
local function rush_plan(extra)
    local real = Spells.can_play_spell
    Spells.can_play_spell = function()
        return { valid = true }
    end
    local tctx = { attacker_id = "A", target_id = "D", attack_type = "melee" }
    for k, v in pairs(extra or {}) do
        tctx[k] = v
    end
    local ok, plan = pcall(function()
        local a = Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = { window_type = "attack_declared", trigger_context = tctx, available_swifts = { RUSH } },
        })[1]
        if not a then
            return nil
        end
        a.before()
        local p = Bot._cast_plan and Bot._cast_plan.point_plan
        Bot._cast_plan = nil
        return p
    end)
    Spells.can_play_spell = real
    assert(ok, plan)
    return plan
end

---A square Hazardous piece (the real register_terrain door; s100_bot_hazard).
local function hazard(guid, cx, cz, half, level)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Noxious Test",
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = { { name = "Hazardous", level = level } },
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function swing()
    local out = { calls = 0 }
    Actions.perform_attack("A", "D", "melee", function(r)
        out.calls = out.calls + 1
        out.result = r
    end)
    return out
end

describe("S100 react_rush -- Rush of Salvation absorbs an attack on a Seeker", function()
    before_each(function()
        lever_on("REACT_RUSH")
    end)

    it("a wounded Seeker: the bot plays it, drives both slots, and the ally takes the damage", function()
        rush_board(GRIZA, 4)
        local res = swing()
        assert.are.same({ RUSH }, names_for("attack_declared"))
        -- The walk: slot 1 (the absorber), slot 2 (the run's point).
        local seen = drive_bot()
        assert.are.same({ "action_select_spell_target", "action_select_spell_slot_position" }, seen)
        assert.are.equal(1, res.calls, "the attack completed")
        assert.is_true(res.result.valid)
        assert.are.equal(4, State.units.D.health, "the Seeker took nothing")
        assert.is_true(State.units.B.health < 10, "the absorber bled")
        -- B ran to a point nearby the Seeker
        local rim = Movement.to_inches(Movement.distance(State.units.B.position, State.units.D.position))
            - Movement.base_radius_of(State.units.B)
            - Movement.base_radius_of(State.units.D)
        assert.is_true(rim <= Config.ENGAGEMENT_RANGE + 0.001, "nearby the defender: " .. rim)
        assert.are.equal(17, State.players.player2.echo)
        assert.are.equal(0, count(State.players.player2.hand, RUSH))
        assert.are.equal(1, count(State.players.player2.discard, RUSH))
    end)

    it("the planned absorber and points are legal answers to the engine's own checks", function()
        rush_board(GRIZA, 4)
        swing()
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d.type)
        assert.are.same({ target_id = "B" }, Bot.choose(d))
        State.resolve_decision(Bot.choose(d))
        d = State.pending_decision
        assert.are.equal("action_select_spell_slot_position", d.type)
        local answers = Bot.decision_answers(d)
        local points = 0
        -- (A compelled slot also lists BOT2-c's battlefield centre, LAST.)
        assert.are_not.equal("battlefield centre", answers[1].label)
        for _, a in ipairs(answers) do
            if type(a.value) == "table" and a.value.destination and a.label ~= "battlefield centre" then
                points = points + 1
                local okc, why = d.context.check(a.value.destination)
                assert.is_true(okc, "a planned point the door refuses: " .. tostring(a.label) .. " " .. tostring(why))
            end
        end
        assert.is_true(points >= 1)
    end)

    it("a full-health Seeker is not worth the card (the expected loss is too small)", function()
        rush_board(GRIZA)
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("a cheap unit in the same danger is not protected (not a Seeker, carrier or game loss)", function()
        rush_board(GREED, 2)
        assert.are.equal("<nil>", rush_verdict())
        local res = swing()
        assert.are.same({ "<nil>" }, names_for("attack_declared"))
        assert.are.equal(1, res.calls)
        assert.are.equal(1, count(State.players.player2.hand, RUSH))
    end)

    it("a relic carrier qualifies (a cheap unit carrying Umbral Cloak)", function()
        rush_board(GREED, 2)
        State.units.D.attachments = { "Umbral Cloak" }
        assert.are.equal(RUSH, rush_verdict())
    end)

    it("a unit whose death wins the opponent the game qualifies (and the reserve is not kept)", function()
        rush_board(GREED, 2)
        State.players.player1.mastery = 38
        assert.is_true(Bot.kill_value("D", nil, "A") >= Bot.KILL_WIN_BONUS, "precondition: a game-losing kill")
        assert.are.equal(RUSH, rush_verdict())
    end)

    it("the deploy reserve: kept for a Seeker, not for a game-losing kill", function()
        rush_board(GRIZA, 4)
        State.round = 1
        table.insert(State.players.player2.hand, SEKTAKAR)
        State.players.player2.echo = 6
        assert.are.equal(5, Bot.echo_reserve("player2"), "precondition: 9 less round 2's 4")
        assert.are.equal("<nil>", rush_verdict(), "6 - 3 < 5: the Seeker's Rush keeps the reserve")
        State.players.player1.mastery = 38
        assert.are.equal(RUSH, rush_verdict(), "a game-losing kill spends it")
    end)

    it("the absorber's own loss and the overflow are priced: a 2-HP Custodian for a 1-HP Seeker declines", function()
        rush_board(GRIZA, 1)
        -- Swap the absorber for a Brighthold Custodian (5 echo) at full health.
        State.units.B = nil
        card_unit("B", "player2", { 4, 1, 3 }, "Brighthold Custodian")
        assert.are.equal(RUSH, rush_verdict(), "precondition: a healthy absorber saves the Seeker")
        -- At 2 HP it dies to every class, and a hit's overflow (4 - 2) still
        -- kills the Seeker: H.value 12.5 before, ~7 + ~4.4 after.
        State.units.B.health = 2
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("an ally inside the card's reach whose ring points are all out of its 2x SPD declines", function()
        card_unit("A", "player1", { 0, 1, -5 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, -5 }, GRIZA, 4)
        -- 14.3" from the Seeker: inside slot 1's reach (12 + 2.5), but every
        -- ring point (2.0" centre) is 12.3"+ away.
        card_unit("B", "player2", { 1.6, 1, 9.3 }, KINSHIP)
        State.players.player2.hand = { RUSH }
        activate_human("A")
        local slot1 = Spells.DEFINITIONS[RUSH].target_slots[1]
        local tctx = { attacker_id = "A", target_id = "D", attack_type = "melee" }
        assert.is_true(slot1.candidate_filter("B", {}, {}, "player2", tctx), "precondition: slot 1 offers B")
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("unaffordable: 2 echo declines", function()
        rush_board(GRIZA, 4)
        State.players.player2.echo = 2
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("no ally can reach: declines", function()
        rush_board(GRIZA, 4)
        State.units.B.position = { 30, 1, 30 }
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("key off, Normal and Easy: declined, the old answer", function()
        rush_board(GRIZA, 4)
        assert.are.equal(RUSH, rush_verdict(), "precondition: Hard with the key plays it")
        Bot.TUNE_OFF.player2 = { react_rush = true }
        assert.are.equal("<nil>", rush_verdict())
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "normal")
        assert.are.equal("<nil>", rush_verdict())
        Bot.set_level("player2", "easy")
        assert.are.equal("<nil>", rush_verdict())
    end)

    it("the spare status flips with the key (Hard), Normal unchanged", function()
        assert.is_false(Bot.dead_for("player2", RUSH), "Hard with the key: playable, not spare")
        Bot.TUNE_OFF.player2 = { react_rush = true }
        assert.is_true(Bot.dead_for("player2", RUSH), "key off: the M7 spare reaction")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "normal")
        assert.is_false(Bot.dead_for("player2", RUSH), "Normal: Bot.m6_dead_spell, as before")
    end)

    -- Fix round B1: the engine re-asks the SAME window with the SAME context
    -- after a reaction resolves (spells_swift.lua after_reactive), and the
    -- resolver has written damage_absorber_id into it. One absorb per attack.
    it("two Rush in hand: one is played, the chain re-check declines the second", function()
        rush_board(GRIZA, 4)
        State.players.player2.hand = { RUSH, RUSH }
        local res = swing()
        drive_bot()
        assert.are.equal(1, res.calls, "the attack completed")
        assert.are.equal(4, State.units.D.health, "the Seeker took nothing")
        assert.are.equal(17, State.players.player2.echo, "one Rush paid, not two")
        assert.are.equal(1, count(State.players.player2.hand, RUSH))
        assert.are.equal(1, count(State.players.player2.discard, RUSH))
    end)

    it("a context that already names an absorber is declined", function()
        rush_board(GRIZA, 4)
        assert.is_not_nil(rush_plan(), "precondition: the bare context plays it")
        assert.is_nil(rush_plan({ damage_absorber_id = "B", absorb_for_id = "D" }))
    end)

    -- Fix round B2: the run fires on_move_resolved (spells_swift.lua), so a
    -- Hazardous tick hits the absorber; a lethal one leaves no absorb.
    describe("Hazardous terrain on the run", function()
        ---A 1-HP Griza; the Kinship 5" off; a piece of `level` over the
        ---defender's whole ring (the Kinship's base starts off it, so every
        ---run ENTERS it).
        local function hazard_board(level)
            rush_board(GRIZA, 1)
            State.units.B.position = { 4, 1, 5 }
            Engagement.update()
            hazard("haz", 1.6, 0, 3, level)
        end

        local function ticks(plan)
            local out = {}
            for _, p in ipairs(plan.points) do
                table.insert(out, (Bot.hazard_cost("B", State.units.B.position, nil, p)))
            end
            return out
        end

        it("a lethal tick on every point: declined; the hazard key off: played (the old plan)", function()
            hazard_board(10)
            Bot.TUNE_OFF.player2 = { hazard = true }
            local old = rush_plan()
            assert.is_not_nil(old, "precondition: without the hazard read the run is planned")
            for _, mv in ipairs(ticks(old)) do
                assert.is_true(Bot.hazard_lethal("B", mv), "precondition: every point's tick kills: " .. mv)
            end
            Bot.TUNE_OFF.player2 = nil
            assert.is_nil(rush_plan())
        end)

        it("a non-lethal tick is priced into the absorber's health: 8 of 10 leaves too little", function()
            hazard_board(8)
            Bot.TUNE_OFF.player2 = { hazard = true }
            local old = rush_plan()
            assert.is_not_nil(old, "precondition: a healthy Kinship saves the 1-HP Seeker")
            for _, mv in ipairs(ticks(old)) do
                assert.are.equal(8, mv, "precondition: every point ticks 8")
            end
            Bot.TUNE_OFF.player2 = nil
            assert.is_nil(rush_plan(), "a 2-HP absorber dies and the overflow kills the Seeker")
        end)

        it("a lethal piece under the nearest point alone: that point is dropped, the rest kept", function()
            rush_board(GRIZA, 4)
            local old = rush_plan()
            assert.is_true(#old.points >= 2, "precondition: more than one point")
            local p = old.points[1]
            hazard("haz", p[1], p[3], 0.05, 10)
            local mv = Bot.hazard_cost("B", State.units.B.position, nil, p)
            assert.is_true(Bot.hazard_lethal("B", mv), "precondition: the nearest point's tick kills")
            local plan = rush_plan()
            assert.is_not_nil(plan)
            -- S185 (amended on purpose): a kept point is non-lethal on the route the run WALKS
            -- (Bot.route_hazard_cost); a point whose chord crosses the piece may now walk round it
            for _, q in ipairs(plan.points) do
                local mvq = Bot.route_hazard_cost("B", q, Bot.rush_move_opts("B"))
                assert.is_false(Bot.hazard_lethal("B", mvq))
            end
            assert.is_true(#plan.points >= 1)
            assert.are_not.same(p, plan.points[1])
        end)

        it("a mild tick still plays, and the planned points are all non-lethal", function()
            hazard_board(1)
            local plan = rush_plan()
            assert.is_not_nil(plan)
            for _, mv in ipairs(ticks(plan)) do
                assert.is_false(Bot.hazard_lethal("B", mv))
            end
        end)
    end)
end)

-- ===========================================================================
-- Lever 2: Arcane Mirroring
-- ===========================================================================

---The human's Raider swings at the bot's Kinship; the bot's Gorehorn stands
---next to the Raider, whose health is `raider_hp`.
local function mirror_board(raider_hp)
    card_unit("A", "player1", { 0, 1, 0 }, RAIDER, raider_hp)
    card_unit("D", "player2", { 1.6, 1, 0 }, KINSHIP)
    card_unit("G", "player2", { -1.6, 1, 0 }, GOREHORN)
    State.players.player2.hand = { MIRROR }
    activate_human("A")
end

local function mirror_verdict()
    local real = Spells.can_play_spell
    Spells.can_play_spell = function()
        return { valid = true }
    end
    local ok, a = pcall(function()
        return Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "action_resolved",
                trigger_context = {
                    actor_id = "A",
                    action_type = "attack",
                    attack_type = "melee",
                    target_id = "D",
                    ap_cost = 1,
                },
                available_swifts = { MIRROR },
            },
        })[1]
    end)
    Spells.can_play_spell = real
    assert(ok, a)
    return a and a.value.card_name or "<nil>"
end

describe("S100 react_mirror -- Arcane Mirroring repeats an enemy attack", function()
    before_each(function()
        lever_on("REACT_MIRROR")
    end)

    it("a mirrored attack that kills: played, the ally is picked, the granted attack is answered", function()
        -- 4 HP: the Gorehorn's hit (4) kills, the Kinship's (3) would not --
        -- and the Kinship, just hit, is the ally Normal's ranking names.
        mirror_board(4)
        local res = swing()
        assert.are.same({ MIRROR }, names_for("action_resolved"))
        assert.are.equal("G", State.pending_decision and Bot.choose(State.pending_decision).target_id)
        local seen = drive_bot()
        assert.are.same({ "action_select_spell_target", "action_granted_attack_target" }, seen)
        assert.is_nil(State.units.A, "the Gorehorn's mirrored swing killed the Raider")
        assert.are.equal(1, res.calls, "the human's attack completed")
        assert.are.equal(17, State.players.player2.echo)
        assert.are.equal(1, count(State.players.player2.discard, MIRROR))
    end)

    -- Fix round B1's sibling check: the chain re-check re-asks this window
    -- too. A second Mirroring is a SECOND real attack (no shared context
    -- field like Rush's absorber), re-scored on the live board -- here the
    -- first one killed the actor, so the window has no actor left.
    it("two Mirroring in hand: the first kills, the second is not played", function()
        mirror_board(4)
        State.players.player2.hand = { MIRROR, MIRROR }
        local res = swing()
        drive_bot()
        assert.is_nil(State.units.A)
        assert.are.equal(1, res.calls)
        assert.are.equal(17, State.players.player2.echo)
        assert.are.equal(1, count(State.players.player2.hand, MIRROR))
    end)

    it("a mirrored swing worth little is not played (full-health Raider)", function()
        mirror_board()
        assert.are.equal("<nil>", mirror_verdict())
    end)

    it("a mirrored MOVE or skill is not played", function()
        mirror_board(2)
        local real = Spells.can_play_spell
        Spells.can_play_spell = function()
            return { valid = true }
        end
        local a = Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "action_resolved",
                trigger_context = { actor_id = "A", action_type = "move", ap_cost = 1 },
                available_swifts = { MIRROR },
            },
        })[1]
        Spells.can_play_spell = real
        assert.is_nil(a)
    end)

    it("unaffordable, key off, Normal, Easy: declined", function()
        mirror_board(2)
        assert.are.equal(MIRROR, mirror_verdict(), "precondition")
        State.players.player2.echo = 2
        assert.are.equal("<nil>", mirror_verdict())
        State.players.player2.echo = 20
        Bot.TUNE_OFF.player2 = { react_mirror = true }
        assert.are.equal("<nil>", mirror_verdict())
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "normal")
        assert.are.equal("<nil>", mirror_verdict())
        Bot.set_level("player2", "easy")
        assert.are.equal("<nil>", mirror_verdict())
    end)

    it("the spare status flips with the key", function()
        assert.is_false(Bot.dead_for("player2", MIRROR))
        Bot.TUNE_OFF.player2 = { react_mirror = true }
        assert.is_true(Bot.dead_for("player2", MIRROR))
        -- the other key does not touch it
        Bot.TUNE_OFF.player2 = { react_rush = true }
        assert.is_false(Bot.dead_for("player2", MIRROR))
    end)
end)

-- ===========================================================================
-- Lever 3: cheap items
-- ===========================================================================

local function hand(...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players.player2.hand, c)
    end
end

local function items_of(plan)
    local out = {}
    for _, e in ipairs(plan) do
        table.insert(out, e.item .. "@" .. tostring(e.target_id))
    end
    return out
end

describe("S100 cheap_items -- the Hard item reserve does not starve a cheap item", function()
    before_each(function()
        lever_on("CHEAP_ITEMS")
        card_unit("k1", "player2", { -10, 1, -10 }, KINSHIP)
        card_unit("k2", "player2", { -12, 1, -10 }, GREED)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER)
    end)

    it("the measured Griza case: r4, 6 echo, a 7-echo unit in hand -> the Tear is bought", function()
        State.round = 4
        hand(TEAR, WRONGED)
        State.players.player2.echo = 6
        assert.are.equal(7, Bot._H.item_reserve("player2"), "precondition: the reserve the log showed")
        local plan = Bot.equip_plan("player2")
        assert.are.equal(1, #plan)
        assert.are.equal(TEAR, plan[1].item)
        Bot.TUNE_OFF.player2 = { cheap_items = true }
        assert.are.same({}, Bot.equip_plan("player2"), "key off: today's plan, nothing")
    end)

    it("an item that delays the unit is not bought: r1, 6 echo, an 8-echo unit -> Tear yes, Lantern no", function()
        State.round = 1
        hand(LANTERN, TEAR, DEFILER)
        State.players.player2.echo = 6
        -- Lantern: 6 - 3 + 4 = 7 < 8 (delays); Tear: 6 - 1 + 4 = 9 >= 8.
        local plan = Bot.equip_plan("player2")
        assert.are.equal(1, #plan)
        assert.are.equal(TEAR, plan[1].item)
        -- The boundary: 5 - 1 + 4 = 8 pays the 8 exactly -> bought.
        State.players.player2.echo = 5
        plan = Bot.equip_plan("player2")
        assert.are.equal(1, #plan)
        assert.are.equal(TEAR, plan[1].item)
        -- One short: 4 - 1 + 4 = 7 < 8 and 4 + 4 = 8 pays it -> not bought.
        State.players.player2.echo = 4
        assert.are.same({}, Bot.equip_plan("player2"))
    end)

    it("no unit in hand is payable next round even keeping everything: the item is bought", function()
        State.round = 1
        hand(LANTERN, SEKTAKAR)
        State.players.player2.echo = 3
        -- 3 + 4 = 7 < 9: the Sek'Takar waits either way.
        local plan = Bot.equip_plan("player2")
        assert.are.same({ LANTERN }, { plan[1] and plan[1].item })
        Bot.TUNE_OFF.player2 = { cheap_items = true }
        assert.are.same({}, Bot.equip_plan("player2"))
    end)

    it("Normal and Easy are unchanged", function()
        State.round = 4
        hand(TEAR, WRONGED)
        State.players.player2.echo = 6
        Bot.set_level("player2", "normal")
        assert.are.same({}, Bot.equip_plan("player2"), "Normal keeps its reserve")
    end)
end)

describe("S100 the Bot.TUNE switches", function()
    it("REACT_RUSH / REACT_MIRROR / CHEAP_ITEMS false turn each key off", function()
        lever_on("REACT_RUSH", "REACT_MIRROR", "CHEAP_ITEMS")
        for _, k in ipairs({ "react_rush", "react_mirror", "cheap_items" }) do
            assert.is_true(Bot.tuned("player2", k), "precondition " .. k)
        end
        Bot.TUNE.REACT_RUSH = false
        assert.is_false(Bot.tuned("player2", "react_rush"))
        assert.is_true(Bot.tuned("player2", "react_mirror"))
        Bot.TUNE.REACT_MIRROR = false
        assert.is_false(Bot.tuned("player2", "react_mirror"))
        assert.is_true(Bot.tuned("player2", "cheap_items"))
        Bot.TUNE.CHEAP_ITEMS = false
        assert.is_false(Bot.tuned("player2", "cheap_items"))
    end)
end)

describe("S100 cheap_items -- the bearer fits", function()
    before_each(function()
        lever_on("CHEAP_ITEMS")
    end)

    it("Goredrinker Axe: not the Seeker (Recoil); a Frenzied melee unit first", function()
        card_unit("kar", "player2", { -10, 1, -10 }, KARMAMOK)
        card_unit("gore", "player2", { -12, 1, -10 }, GOREHORN)
        card_unit("sek", "player2", { -14, 1, -10 }, SEKTAKAR)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER)
        State.players.player2.hand = { AXE }
        State.players.player2.echo = 5
        assert.are.same({ AXE .. "@gore" }, items_of(Bot.equip_plan("player2")))
        Bot.TUNE_OFF.player2 = { cheap_items = true }
        assert.are.same({ AXE .. "@kar" }, items_of(Bot.equip_plan("player2")), "today: the hardest hitter")
        -- Without the Frenzied unit: the Sek'Takar, never the Seeker.
        Bot.TUNE_OFF.player2 = nil
        State.units.gore = nil
        assert.are.same({ AXE .. "@sek" }, items_of(Bot.equip_plan("player2")))
    end)

    it("Tear of Gold: a bearer with Regeneration first", function()
        card_unit("k1", "player2", { -10, 1, -10 }, KINSHIP)
        -- The Penitent stands farther from the enemy than k2 (the caster
        -- role's order), and its aura is for OTHER allies only.
        card_unit("pen", "player2", { 11.5, 1, -10 }, PENITENT)
        card_unit("k2", "player2", { 10, 1, -10 }, GREED)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER)
        State.players.player2.hand = { TEAR }
        State.players.player2.echo = 5
        local with = items_of(Bot.equip_plan("player2"))
        Bot.TUNE_OFF.player2 = { cheap_items = true }
        local without = items_of(Bot.equip_plan("player2"))
        assert.are.same({ TEAR .. "@k1" }, without, "today: the caster role, farthest from the enemy")
        assert.are.same({ TEAR .. "@k2" }, with, "the Penitent's Regeneration 2 reaches k2")
    end)

    -- Fix round B5a: the bearer's OWN Regeneration (no Bestow aura anywhere).
    it("Tear of Gold: a bearer with its own Regeneration first", function()
        card_unit("k1", "player2", { -10, 1, -10 }, KINSHIP)
        card_unit("muq", "player2", { 8, 1, -10 }, MUQ)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER)
        assert.is_truthy(EffectRegistry.has_skill("muq", "Regeneration"), "precondition: Muq'Tovor regenerates")
        assert.is_true(Bot._M7.regenerates("player2", "muq"))
        assert.is_false(Bot._M7.regenerates("player2", "k1"))
        State.players.player2.hand = { TEAR }
        State.players.player2.echo = 5
        local with = items_of(Bot.equip_plan("player2"))
        Bot.TUNE_OFF.player2 = { cheap_items = true }
        assert.are.same({ TEAR .. "@k1" }, items_of(Bot.equip_plan("player2")), "precondition: the caster role")
        assert.are.same({ TEAR .. "@muq" }, with)
    end)
end)

-- ===========================================================================
-- Fix round A: the shipped defaults (measured in the match harness)
-- ===========================================================================

describe("S100 the shipped defaults -- REACT_RUSH and CHEAP_ITEMS off", function()
    it("REACT_RUSH ships false: Rush of Salvation is not played and is spare again", function()
        assert.is_false(Bot.TUNE.REACT_RUSH)
        assert.is_false(Bot.tuned("player2", "react_rush"))
        rush_board(GRIZA, 4)
        assert.are.equal("<nil>", rush_verdict())
        local res = swing()
        assert.are.same({ "<nil>" }, names_for("attack_declared"))
        assert.are.equal(1, res.calls)
        assert.are.equal(1, count(State.players.player2.hand, RUSH))
        assert.are.equal(20, State.players.player2.echo)
        assert.is_true(Bot.dead_for("player2", RUSH), "the M7 spare reaction, as before the lever")
    end)

    it("CHEAP_ITEMS ships false: the Hard item reserve and bearer fits are as before", function()
        assert.is_false(Bot.TUNE.CHEAP_ITEMS)
        assert.is_false(Bot.tuned("player2", "cheap_items"))
        card_unit("k1", "player2", { -10, 1, -10 }, KINSHIP)
        card_unit("k2", "player2", { -12, 1, -10 }, GREED)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER)
        State.round = 4
        hand(TEAR, WRONGED)
        State.players.player2.echo = 6
        assert.are.same({}, Bot.equip_plan("player2"), "the reserve keeps the Tear, as before")
        State.units.k1, State.units.k2 = nil, nil
        card_unit("kar", "player2", { -10, 1, -10 }, KARMAMOK)
        card_unit("gore", "player2", { -12, 1, -10 }, GOREHORN)
        State.players.player2.hand = { AXE }
        State.players.player2.echo = 5
        assert.are.same({ AXE .. "@kar" }, items_of(Bot.equip_plan("player2")), "the hardest hitter, as before")
    end)

    it("REACT_MIRROR stays on (measured 67 vs 60)", function()
        assert.is_true(Bot.TUNE.REACT_MIRROR)
        assert.is_false(Bot.dead_for("player2", MIRROR))
    end)
end)
