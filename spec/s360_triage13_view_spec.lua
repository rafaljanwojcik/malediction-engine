-- S360: step 13 triage (planeval13, TRIAGE13.md) rows owned by lua/agent_view.lua: M1 (Lua half), M2-M8, M10-M16
-- (menu-row half). Every fixture unit is a REAL CARD_DB row; card text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S360_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S360_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; hp 12, SPD 6

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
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
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    APSkills.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.deploy_state = nil
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    Engagement.update()
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV._exp_cache = nil
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function enemy_list(AV, list)
    AV.standard_deck = function(pk)
        if pk == "player2" then
            return list
        end
        return {}
    end
end

-- =====================================================================
-- M1 (Lua half; 004 / 005 / 007 / 009 / 017 / 019 / 020 / 023): no-roll damage spells (Twin Flames: "Choose up to
-- two enemies. Deal 2 damage to each of them."; Liastrum Decimation: "Deal X damage to an enemy. If X is 6 or
-- greater, deal X+2 damage instead."; Unmake: "Deal 10 damage to a unit.") are named by kind; the owner has not
-- decided on a kill FIGURE, so none is made. The Seeker's / a carrier's line gets the hidden hand's channel tail.
-- =====================================================================
describe("S360 M1: no-roll damage spells in the not-counted tail", function()
    before_each(fresh)
    after_each(teardown)

    local function board(seeker)
        card_unit("m", "player1", { 0, 1, 0 }, seeker or "Thundersteps")
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        card_unit("e2", "player2", { 6, 1, 12 }, MASHR)
        State.players.player2.hand = { "Healing Light", "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, { "Twin Flames", "Twin Flames", "Liastrum Decimation", "Unmake", "Healing Light" })
        return AV
    end

    it("M1. the kinds by the card text, with their amounts", function()
        local AV = board()
        assert.are.equal(" (no-roll damage 2)", AV.no_roll_damage_kind("Twin Flames", "player2"))
        assert.are.equal(" (no-roll damage 2-4)", AV.no_roll_damage_kind("Liastrum Discharge", "player2"))
        assert.are.equal(" (no-roll damage 10)", AV.no_roll_damage_kind("Unmake", "player2") or "echo<5?")
        assert.are.equal(
            " (no-roll damage X, up to its echo 5; X+2 when X is 6 or more)",
            AV.no_roll_damage_kind("Liastrum Decimation", "player2")
        )
        -- an ally's damage is no enemy damage (Somber Surrender: "Deal any amount of damage to an ally you own")
        assert.is_nil(AV.no_roll_damage_kind("Somber Surrender", "player2"))
        -- a unit card is no spell
        assert.is_nil(AV.no_roll_damage_kind(MASHR, "player2"))
    end)

    it("M1. the echo gate: Unmake (5) at echo 4 is not named", function()
        local AV = board()
        State.players.player2.echo = 4
        assert.is_nil(AV.no_roll_damage_kind("Unmake", "player2"))
        assert.is_string(AV.no_roll_damage_kind("Twin Flames", "player2"))
    end)

    it("M1. a seen-played Twin Flames with copies left is in 'not counted', named by kind, no figure", function()
        local AV = board()
        AV.played = { player1 = {}, player2 = { ["Twin Flames"] = 1 } }
        local c = AV.extra_attack_caveat("player2", false)
        assert.is_string(c)
        assert.truthy(c:find("not counted: the enemy's Twin Flames (no-roll damage 2)", 1, true), c)
        assert.is_nil(c:find("kill", 1, true), c)
    end)

    it("M1. the Seeker's EXPOSURE lists the unseen damage spells of the printed list", function()
        local AV = board()
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.truthy(x.text:find("Unmake (no-roll damage 10)", 1, true), x.text)
        assert.truthy(
            x.text:find("Liastrum Decimation (no-roll damage X, up to its echo 5; X+2 when X is 6 or more)", 1, true),
            x.text
        )
    end)

    it("M1. the enemy's active unit has its channel: the Seeker's line has the hidden-hand tail", function()
        board()
        activate("e")
        local AV = view("player1")
        enemy_list(AV, { "Twin Flames", "Healing Light" })
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        local tail = "+ one channel from a hidden hand (echo 5): no-roll damage not counted"
        assert.truthy(x.text:find(tail, 1, true), x.text)
        assert.are.equal(tail, x.hidden_channel)
    end)

    it("M1 control. a plain unit's line has no tail", function()
        board(MASHR)
        activate("e")
        local AV = view("player1")
        enemy_list(AV, { "Twin Flames", "Healing Light" })
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_nil(x.text:find("hidden hand", 1, true), x.text)
    end)

    it("M1 control. the channel played and no other enemy to act: no tail", function()
        board()
        activate("e")
        State.units.e2.exhausted = true
        State.current_activation.channel_played = true
        local AV = view("player1")
        enemy_list(AV, { "Twin Flames", "Healing Light" })
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_nil(x.text:find("hidden hand", 1, true), x.text)
    end)

    it("M1 control. a printed list with no damage channel: no tail; an empty hand: no tail", function()
        board()
        activate("e")
        local AV = view("player1")
        enemy_list(AV, { "Healing Light", "Healing Light" })
        assert.is_nil(AV.hidden_channel_tail("player2", "player1"))
        enemy_list(AV, { "Twin Flames" })
        assert.is_string(AV.hidden_channel_tail("player2", "player1"))
        State.players.player2.hand = {}
        assert.is_nil(AV.hidden_channel_tail("player2", "player1"))
    end)
end)

-- =====================================================================
-- M10 (004 p2): the exposure stop gates on the worst figure WITH the public damage spell the line prints ("+ Twin
-- Flames (in its discard: Runefold Acquisition ...): together kill N%"; Runefold Acquisition: "You may play basic or
-- elite spells from your discard pile by spending 1 extra echo").
-- =====================================================================
describe("S360 M10: the exposure stop counts the public damage spell's figure", function()
    before_each(fresh)
    after_each(teardown)

    local function board(runefold)
        card_unit("m", "player1", { 0, 1, -20 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2 }, MASHR)
        State._legacy_effects = { player2 = runefold and { "Runefold Acquisition" } or {} }
        State.players.player2.discard = { "Twin Flames" }
        State.players.player2.echo = 5
        activate("m")
        return view("player1")
    end

    it("M10. attacks 1%, with Twin Flames 40%: the landing stops, the spell's figure said", function()
        local AV = board(true)
        local land = AV.exposure("m", 0, 0.4)
        assert.is_true(land.now.pkill < AV.EXPOSURE_STOP_KILL, "PRECONDITION: the attacks alone make no stop")
        local st = AV.exposure_stop("m", { 0, 1.1, 0.4 }, 0, { kind = "move" })
        assert.is_table(st, "no stop")
        -- S362 (review, M10): the figure once, in the landing text; the reason names the spell
        assert.truthy(st.text:find("+ Twin Flames (in its discard", 1, true), st.text)
        assert.truthy(st.text:find("at the landing with Twin Flames (its figure above)", 1, true), st.text)
        local _, n40 = st.text:gsub("kill 40%%", "")
        assert.are.equal(1, n40, st.text)
        assert.are.equal(40, st.kill_spell)
    end)

    it("M10 control. no Runefold Acquisition (the discard copy cannot be cast): no stop", function()
        local AV = board(false)
        assert.is_nil(AV.exposure_stop("m", { 0, 1.1, 0.4 }, 0, { kind = "move" }))
    end)
end)

-- =====================================================================
-- M13 (013 p2): Focused Blast ("This unit performs a ranged attack with +6 RNG that deals 5 extra damage.") gained by
-- Mad Jonru (printed RNG 0) is never "does nothing now" while the engine's own target check (APSkills.
-- skill_attack_type, the RNG bonus applied) offers an enemy.
-- =====================================================================
describe("S360 M13: a skill attack's reach is the engine's (RNG + the skill's bonus)", function()
    before_each(fresh)
    after_each(teardown)

    local function board(dz)
        card_unit(
            "j",
            "player1",
            { 0, 1, 0 },
            "Mad Jonru, Starving Maw",
            nil,
            { { name = "Focused Blast", level = 1 } }
        )
        card_unit("e", "player2", { 0, 1, dz }, MASHR)
        activate("j")
        return view("player1")
    end

    it('M13. an enemy 3.5" away (RNG 0 + 6): offered, not useless', function()
        local AV = board(5.5)
        assert.are.equal("ranged", (APSkills.skill_attack_type("j", "Focused Blast", "e")), "PRECONDITION: the engine")
        assert.is_nil(AV.skill_useless("j", "Focused Blast"))
    end)

    it("M13 control. an enemy out of RNG 6: still 'no enemy in reach'", function()
        local AV = board(14)
        assert.is_nil((APSkills.skill_attack_type("j", "Focused Blast", "e")), "PRECONDITION: the engine refuses")
        assert.is_string(AV.skill_useless("j", "Focused Blast"))
    end)
end)

-- =====================================================================
-- M14 (003 p1): Chimer Improvement ("During this activation, an ally gains Resistance 2") on a unit whose Helm of
-- Wrath Resistance 2 is on ("active only when unit's health is lower than or equal than half HP"): same-name
-- abilities do not stack, so the mode adds nothing there.
-- =====================================================================
describe("S360 M14: Chimer Improvement's Resistance mode on a unit that has Resistance 2", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hp)
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, hp)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        local ok, why = EffectRegistry.equip_attachment("m", "Helm of Wrath", "helm_guid")
        assert(ok, "PRECONDITION: equipped: " .. tostring(why))
        State.players.player1.hand = { "Chimer Improvement" }
        return view("player1")
    end

    it("M14. Helm's Resistance on (6/12): the cast note and the mode prompt say it adds nothing to M1", function()
        local AV = board(6)
        assert.are.equal(2, AV.live_level("m", "Resistance"), "PRECONDITION: Helm's Resistance 2 is on")
        local want = "Resistance 2: no effect on " .. AV.code("m") .. " (already has Resistance 2: Helm of Wrath)"
        assert.are.equal(want, AV.chimer_resistance_words("player1"))
        local jn = AV.jonru_notes("player1")
        assert.truthy(jn["Chimer Improvement"]:find(want, 1, true), jn["Chimer Improvement"])
        local d = {
            type = "action_select_spell_slot_mode",
            player_key = "player1",
            context = { card_name = "Chimer Improvement", options = {} },
        }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
        s = type(s) == "table" and table.concat(s, " | ") or tostring(s)
        assert.truthy(s:find("CHIMER IMPROVEMENT: " .. want, 1, true), s)
    end)

    it("M14 control. Helm's Resistance off (full health): no such note", function()
        local AV = board(nil)
        assert.are.equal(0, AV.live_level("m", "Resistance"), "PRECONDITION: off above half HP")
        assert.is_nil(AV.chimer_resistance_words("player1"))
    end)
end)

-- =====================================================================
-- M16 (menu-row half; 023 p2): a 'move toward' row whose landing is no nearer its goal by path is not offered; one
-- farther in a straight line but nearer by path says both inside its one bracket.
-- =====================================================================
describe("S360 M16: 'move toward' rows that end no nearer", function()
    before_each(fresh)
    after_each(teardown)

    it("M16. the real toward answer on an open board is nearer: kept, its tail unchanged", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 20 }, MASHR)
        local AV = view("player1")
        local tw = AV.toward("m", 0, 20, nil, AV.goal_stop("m", "e"))
        assert.is_number(tw.x, AV.json(tw))
        local n = AV.toward_row_nearer("m", 0, 20, tw)
        assert.is_table(n)
        assert.is_true(n.straight)
        assert.are.equal(' (ends 8" from E1)', AV.toward_tail(' (ends 8" from E1)', n))
    end)

    it("M16. by path no nearer (a route that leaves as much as it had): dropped; NO CLOSER: dropped", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        assert.is_false(AV.toward_row_nearer("m", 0, 20, { x = 1, z = 1, path_left = 15, left = 15 }))
        assert.is_false(AV.toward_row_nearer("m", 0, 20, { x = 0, z = 2, no_closer = true }))
        -- a straight estimate (no route) whose landing is farther in a straight line
        assert.is_false(AV.toward_row_nearer("m", 0, 20, { x = 0, z = -3, left = 20 }))
    end)

    it("M16. farther in a straight line, nearer by path: both said inside the one bracket", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local n = AV.toward_row_nearer("m", 0, 5, { x = 0, z = -2, path_left = 18, left = 12 })
        assert.are.same({ gain = 6 }, n)
        assert.are.equal(
            ' (ends 7" from E1, rim to rim; farther in a straight line, 6" nearer by path)',
            AV.toward_tail(' (ends 7" from E1, rim to rim)', n)
        )
    end)
end)

-- =====================================================================
-- M11 (004 p1, 005 p2): Stance ("Whenever this unit activates, choose one for it to get until the end of the
-- activation: * +2 ACC. * +2 SPD.") on a unit still to activate: its walk reads SPD + 2, said as a COULD.
-- =====================================================================
describe("S360 M11: an unactivated Stance unit's +2 SPD", function()
    before_each(fresh)
    after_each(teardown)

    local KNIGHT = "Knight of the Takras" -- Stance 2, SPD 5

    local function board(exhausted)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("c", "player2", { 0, 1, 0.9 }, MASHR)
        card_unit("k", "player1", { 0, 1, -13.5 }, KNIGHT)
        State.units.k.exhausted = exhausted or nil
        return view("player1")
    end

    it("M11. a Knight still to act: SPD 7, and a 2-move deny walk only Stance makes is named so", function()
        local AV = board(false)
        assert.are.equal(5, Combat.effective_stat("k", "spd"), "PRECONDITION: printed SPD 5")
        -- S362 (review M-a): the +2 is its coming activation's (AB.moves_left), not its SPD now (AB.spd_of)
        assert.are.equal(5, AV.spd_of("k"))
        assert.are.equal(7, select(2, AV.moves_left("k")))
        local dn = AV.husk_deny("husk_1", { "c" })
        local t = table.concat(dn, " | ")
        assert.truthy(t:find(AV.code("k") .. ' (within 1" of it after 2 moves (COULD with Stance', 1, true), t)
    end)

    it("M11 control. the Knight exhausted (activated): base SPD, and no deny", function()
        local AV = board(true)
        assert.are.equal(5, AV.spd_of("k"))
        local t = table.concat(AV.husk_deny("husk_1", { "c" }), " | ")
        assert.is_nil(t:find(AV.code("k") .. " (within", 1, true), t)
    end)

    it("M11 control. the Knight acting now: no bonus read (its choice is made)", function()
        board(false)
        activate("k")
        local AV = view("player1")
        assert.are.equal(0, AV.stance_spd("k"))
    end)
end)

-- =====================================================================
-- M12 (010 p1): a free hit's on-hit push (Momentum Weaver: Knockback 5, "Whenever this unit scores a hit, it may push
-- the defender up to 5 inches") with its hit chance, and the husk's 1" it takes the unit out of.
-- =====================================================================
describe("S360 M12: the free hitter's Knockback rider", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hitter)
        State.husks = { husk_1 = { position = { 1.4, 1, 0 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("w", "player2", { 0, 1, 1.6 }, hitter)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "w"), "PRECONDITION: engaged")
        return view("player1")
    end

    it("M12. a Knockback 5 free hitter: the push and the husk it leaves are said", function()
        local AV = board("Momentum Weaver")
        local fh = AV.free_hit_fact("m", "move")
        assert.is_table(fh, "PRECONDITION: a free hit")
        assert.truthy(fh.text:find("'s Knockback 5 may push it up to 5\"", 1, true), fh.text)
        assert.truthy(fh.text:find("out of husk_1's 1\"", 1, true), fh.text)
        assert.truthy(fh.text:find("on a hit (", 1, true), fh.text)
    end)

    it("M12 control. a free hitter with no push: no rider", function()
        local AV = board(MASHR)
        local fh = AV.free_hit_fact("m", "move")
        assert.is_table(fh, "PRECONDITION: a free hit")
        assert.is_nil(fh.text:find("Knockback", 1, true), fh.text)
    end)
end)

-- =====================================================================
-- M6 (015 p1): a cast from a choice (Reclaim Spell's offer, Expropriate's replay, Spell Recall's pick, Runefold's
-- pick, an unpaid target prompt) gets the BLOODBOIL warning a menu cast row gets (Bloodboil: a spell played lets the
-- enemy discard a card for a free melee attack on the caster's active unit).
-- =====================================================================
describe("S360 M6: BLOODBOIL on casts from a choice", function()
    before_each(fresh)
    after_each(teardown)

    local saved_walks
    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        State._legacy_effects = { player2 = { "Bloodboil" } }
        State.players.player2.hand = { "Healing Light" }
        activate("m")
        saved_walks = Phases._deferred_walks
        Phases._deferred_walks = {}
        return view("player1")
    end
    after_each(function()
        if saved_walks then
            Phases._deferred_walks = saved_walks
            saved_walks = nil
        end
    end)

    local function info(AV, d)
        return tostring(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
    end

    it("M6. Reclaim Spell's offer and Spell Recall's pick carry it", function()
        local AV = board()
        assert.is_string(AV.bloodboil_warning("player1"), "PRECONDITION: Bloodboil is open")
        for _, d in ipairs({
            { type = "ability_choice", player_key = "player1", context = { source = "Reclaim Spell", options = {} } },
            { type = "action_select_skill_discard_spell", player_key = "player1", context = {} },
            { type = "runefold_pick", player_key = "player1", context = {} },
            { type = "action_select_spell_target", player_key = "player1", context = { card_name = "Twin Flames" } },
        }) do
            assert.truthy(info(AV, d):find("BLOODBOIL: a spell cast now", 1, true), d.type .. ": " .. info(AV, d))
            assert.is_string(AV.choice_cast_warning({ pk = "player1" }, d, d.context))
        end
    end)

    it("M6 control. a target prompt of a paid cast, and an unrelated choice: no warning", function()
        local AV = board()
        Phases._deferred_walks = { [{}] = { pk = "player1", paid = true, card_name = "Twin Flames" } }
        local d =
            { type = "action_select_spell_target", player_key = "player1", context = { card_name = "Twin Flames" } }
        assert.is_nil(info(AV, d):find("BLOODBOIL", 1, true), info(AV, d))
        local d2 = { type = "ability_choice", player_key = "player1", context = { source = "Swap attachments" } }
        assert.is_nil(AV.choice_cast_warning({ pk = "player1" }, d2, d2.context))
    end)
end)

-- =====================================================================
-- M15 (019 p2, 014 p1): the enemy's counters still to come: Neutralizing Ward ("As a channel is played, cancel it
-- before resolving its effects.") on the seat's channel cast rows, Speak no Evil ("... spells cannot be played") on
-- its COULD-with-a-spell lines. Public facts only (its printed list less the copies seen).
-- =====================================================================
describe("S360 M15: the enemy's counters still to come", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, { "Neutralizing Ward", "Neutralizing Ward", "Speak no Evil", "Healing Light" })
        return AV
    end

    it("M15. Neutralizing Ward 2 to come; one seen in the discard leaves 1", function()
        local AV = board()
        assert.are.equal(
            "Neutralizing Ward (2 of its list to come)",
            AV.counter_words(AV.enemy_counters("player1", "cancel", true))
        )
        State.players.player2.discard = { "Neutralizing Ward" }
        assert.are.equal(
            "Neutralizing Ward (1 of its list to come)",
            AV.counter_words(AV.enemy_counters("player1", "cancel", true))
        )
        assert.are.equal("Speak no Evil (1 of its list to come)", AV.counter_words(AV.enemy_counters("player1", "ban")))
    end)

    it("M15 control. no echo for it, an empty hand, or every copy seen: none", function()
        local AV = board()
        State.players.player2.echo = 2
        assert.are.same({}, AV.enemy_counters("player1", "cancel", true))
        State.players.player2.echo = 5
        State.players.player2.hand = {}
        assert.are.same({}, AV.enemy_counters("player1", "cancel", true))
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.discard = { "Neutralizing Ward", "Neutralizing Ward" }
        assert.are.same({}, AV.enemy_counters("player1", "cancel", true))
    end)

    it("M15. a seat's own COULD-with-a-spell line names the Speak no Evil that stops it", function()
        local AV = board()
        AV.public_extenders = function(pk)
            if pk == "player1" then
                return { { name = "Liastrum Stride", from = "in your hand", kind = "move" } }
            end
            return {}
        end
        AV.extender_ok = function()
            return true
        end
        local w = AV.could_with("player1", "m", 13)
        assert.are.equal(1, #w, AV.json(w))
        assert.truthy(w[1]:find("; a Speak no Evil (1 of its list to come) stops it)", 1, true), w[1])
    end)
end)

-- =====================================================================
-- M3 (000 p2): an enemy's Knockback push ("it may push the defender up to N inches") that slides the unit into
-- Hazardous terrain (Noxious Fleshgardens: Hazardous 3): the damage is said with the push, and the figure there is
-- read on the hp it is left with.
-- =====================================================================
describe("S360 M3: a Knockback push into Hazardous", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hazard)
        if hazard then
            Terrain.register_terrain({
                guid = "fg",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, -3.5 },
                radius = 1.0,
                regions = {},
                skills = { { name = "Hazardous", level = 3 } },
            })
        end
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps")
        card_unit("w", "player2", { 0, 1, 4 }, "Momentum Weaver")
        return view("player1")
    end

    it("M3. the push's slide crosses Hazardous 3: said, with the hp it leaves", function()
        local AV = board(true)
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_string(x.forced, x.text)
        local hp = State.units.m.health
        assert.truthy(
            x.forced:find(string.format("can end in Hazardous (+3 damage: hp %d -> %d)", hp, hp - 3), 1, true),
            x.forced
        )
        assert.truthy(x.forced:find("COULD with Knockback 5 from " .. AV.code("w"), 1, true), x.forced)
    end)

    it("M3 control. no Hazardous piece and no new attacker: no push line", function()
        local AV = board(false)
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_nil(x.forced, x.text)
    end)
end)

-- =====================================================================
-- M4 (022 p2): Relocate (Behemoth Khuyakine; "Place this unit anywhere within 12 inches of its current position
-- ignoring obstacles. Deal 2 damage to each other nearby unit.") on the Seeker's / a carrier's EXPOSURE line.
-- =====================================================================
describe("S360 M4: Relocate's reach and blast on a Seeker line", function()
    before_each(fresh)
    after_each(teardown)

    local function board(dz, seeker)
        card_unit("m", "player1", { 0, 1, 0 }, seeker or "Thundersteps", 2)
        card_unit("b", "player2", { 0, 1, dz }, "Behemoth Khuyakine")
        card_unit("e", "player2", { 6, 1, 2 }, MASHR)
        return view("player1")
    end

    it("M4. a Behemoth 13\" away: its Relocate's 2 damage is named", function()
        local AV = board(13)
        local x = AV.exposure("m")
        assert.is_table(x, "PRECONDITION: an exposure")
        assert.is_string(x.relocate, x.text)
        assert.truthy(
            x.relocate:find("COULD with Relocate: " .. AV.code("b") .. ' (2 AP) placed within 12"', 1, true),
            x.relocate
        )
        assert.truthy(x.relocate:find("2 to " .. AV.code("m") .. " (hp 2)", 1, true), x.relocate)
        assert.truthy(x.relocate:find("together kill 100%", 1, true), x.relocate)
    end)

    it("M4 control. out of 12\" + nearby: none; a plain unit's line: none", function()
        local AV = board(20)
        local x = AV.exposure("m")
        assert.is_nil(x and x.relocate, x and x.text)
    end)

    it("M4 control. a plain unit's line: none", function()
        local AV = board(13, MASHR)
        local x = AV.exposure("m")
        assert.is_nil(x and x.relocate, x and x.text)
    end)
end)

-- =====================================================================
-- M7 (018 p2, 009 p1): one enemy claim takes it to 40 and is held by a single denier the enemy can move
-- (Telekinesis: "Place a unit anywhere within 5 inches of its current position ignoring obstacles."; a Knockback push;
-- the enemy's Spell Recall casting the seat's own discarded Telekinesis): a softer alarm naming how.
-- =====================================================================
describe("S360 M7: a winning claim held by one movable denier", function()
    before_each(fresh)
    after_each(teardown)

    local function board(list, em)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("f", "player2", { 0, 1, 1.8 }, MASHR)
        State.players.player1.mastery = 22
        State.players.player2.mastery = em or 30
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, list)
        local hv = {
            {
                id = "husk_6",
                mine = {},
                deny_mine = {},
                theirs = { AV.code("f") },
                deny_theirs = { AV.code("m") .. ' (within 1" of it now)' },
            },
        }
        return AV, AV.race("player1", { "m", "f" }, hv)
    end

    it("M7. a Telekinesis to come on the enemy's list: '!! ONE ENEMY CLAIM TAKES IT TO 40'", function()
        local AV, rc = board({ "Telekinesis", "Telekinesis", "Healing Light" })
        assert.is_nil(rc.me.claim_win, "PRECONDITION: the claim is deniable")
        local c = rc.me.claim_one_denier
        assert.is_table(c, AV.json(rc.me))
        assert.are.equal(40, c.mastery)
        assert.truthy(c.text:find("^!! ONE ENEMY CLAIM TAKES IT TO 40"), c.text)
        assert.truthy(
            c.text:find(
                "husk_6 by "
                    .. AV.code("f")
                    .. ", held only by "
                    .. AV.code("m")
                    .. ' (within 1" of it now): '
                    .. AV.code("m")
                    .. " COULD be moved by Telekinesis (their list, 2 to come)",
                1,
                true
            ),
            c.text
        )
        assert.truthy(rc.me.one_defeat.text:find("!! ONE ENEMY CLAIM", 1, true))
    end)

    it("M7. the seat's own discarded Telekinesis and an enemy with Spell Recall", function()
        board({ "Healing Light" })
        State.players.player1.discard = { "Telekinesis" }
        card_unit("s", "player2", { 8, 1, 8 }, MASHR, nil, { { name = "Spell Recall", level = 1 } })
        local AV = view("player1")
        enemy_list(AV, { "Healing Light" })
        local mv = AV.denier_movers("player1", "m")
        assert.truthy(
            table
                .concat(mv, "; ")
                :find("Telekinesis (your discard, via their Spell Recall: " .. AV.code("s") .. ")", 1, true),
            AV.json(mv)
        )
    end)

    it("M7 control. nothing on the list moves a unit: no alarm; the claim short of 40: no alarm", function()
        local AV, rc = board({ "Healing Light" })
        assert.is_nil(rc.me.claim_one_denier, AV.json(rc.me))
    end)

    it("M7 control. the claim short of 40: no alarm", function()
        local AV, rc = board({ "Telekinesis" }, 20)
        assert.is_nil(rc.me.claim_one_denier, AV.json(rc.me))
    end)
end)

-- =====================================================================
-- M2 (021 p1, 022 p2): EXPOSURE judged an enemy's charge with the other enemies standing; one still to act that moves
-- first opens the lane. The plan with the enemies still to act lifted, and which one alone opens it.
-- =====================================================================
describe("S360 M2: a charge lane another enemy still to act blocks", function()
    before_each(fresh)
    after_each(teardown)

    local function board(blockers, exhausted)
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps", 4)
        card_unit("e4", "player2", { 0, 1, 11 }, MASHR)
        for i, p in ipairs(blockers) do
            card_unit("b" .. i, "player2", { p[1], 1, p[2] }, MASHR)
            State.units["b" .. i].exhausted = exhausted or nil
        end
        return view("player1")
    end

    it(
        "M2. one blocker still to act: 'COULD if E1 moves first: E2 melee x1 (charge) ... blocked now by E1 only'",
        function()
            local AV = board({ { 0, 2.0 } })
            assert.is_nil(AV.attack_plan("e4", "m"), "PRECONDITION: no charge lane now")
            local x = AV.exposure("m")
            assert.is_table(x, "PRECONDITION: an exposure")
            local want = "COULD if "
                .. AV.code("b1")
                .. " moves first: "
                .. AV.code("e4")
                .. " melee x1 (charge) on "
                .. AV.code("m")
                .. " (blocked now by "
                .. AV.code("b1")
                .. " only)"
            assert.truthy(tostring(x.lane_open):find(want, 1, true), x.text)
            assert.truthy(x.text:find(want, 1, true), x.text)
        end
    )

    it("M2 control. the blocker has activated (exhausted): it moves no more, no such line", function()
        local AV = board({ { 0, 2.0 } }, true)
        local x = AV.exposure("m")
        assert.is_nil(x and x.lane_open, x and x.text)
    end)
end)

-- =====================================================================
-- M5 (010 p2): the seat's own Amblis Transposition ("Swap the positions of two units that are within 10 inches from
-- each other ignoring obstacles.") putting an ENEMY next to its Seeker is read before it is sent (query op
-- check_spell_move): the Seeker's EXPOSURE with the enemy at its landing, a stop like a move's.
-- =====================================================================
describe("S360 M5: a swap or place of an enemy read before the cast", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, "Thundersteps", 4)
        card_unit("o", "player1", { 0, 1, 2.5 }, MASHR)
        card_unit("e", "player2", { 0, 1, 26 }, MASHR)
        return view("player1")
    end

    it("M5. swapping own M2 with E1 puts E1 beside the Seeker: a stop with the figure", function()
        local AV = board()
        assert.is_nil(AV.attack_plan("e", "m"), "PRECONDITION: E1 cannot attack the Seeker now")
        local res = AV.query({ op = "check_spell_move", swap = { AV.code("o"), AV.code("e") } })
        assert.is_table(res.stops, AV.json(res))
        local t = res.stops[1].text
        assert.truthy(t:find("after the move " .. AV.code("e") .. " can attack " .. AV.code("m"), 1, true), t)
        assert.truthy(t:find("(now 0%)", 1, true), t)
        assert.are.equal("exposure", res.stops[1].kind)
        -- put back
        assert.are.same({ 0, 1, 26 }, State.units.e.position)
    end)

    it("M5. a place of the enemy far from every unit of the seat: no stop", function()
        local AV = board()
        local res = AV.query({ op = "check_spell_move", unit = AV.code("e"), target = { 0, 30 } })
        assert.is_true(res.ok, AV.json(res))
        assert.is_nil(res.stops, AV.json(res))
    end)
end)

-- =====================================================================
-- M8 (014 p1): a husk the seat opens (its Demanifest on a carrier: "Return a non-Seeker unit ... It loses any equipped
-- relic.") or one standing open at the End Phase, which a unit the enemy deploys fresh next round can claim from its
-- zone (its fastest listed unit, two moves, straight line).
-- =====================================================================
describe("S360 M8: a husk a fresh enemy deploy claims next round", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        State.players.player2.standard_list = { MASHR, MASHR, "Healing Light" }
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("e", "player2", { 12, 1, -12 }, MASHR)
        return view("player1")
    end

    it("M8. a husk 7.7\" from the enemy's zone: claimable next round by a fresh deploy (SPD 6)", function()
        local AV = board()
        local w = AV.fresh_deploy_reach("player2", -5, -5, 0.4)
        assert.is_string(w)
        assert.truthy(
            w:find("claimable next round by a fresh deploy: its fastest listed unit (SPD 6) from its zone", 1, true),
            w
        )
        assert.is_nil(AV.fresh_deploy_reach("player2", 10, 10, 0.4))
    end)

    it("M8. the End Phase's husk rows carry it; the action phase's do not", function()
        local AV = board()
        State.husks = { husk_1 = { position = { -5, 1, -5 }, active = true } }
        -- S362 (review LOW): said only where that claim takes the enemy to the win total (30 + 10)
        State.players.player2.mastery = 30
        State.current_phase = "end_phase"
        local v = AV.view(nil, true)
        local row = nil
        for _, h in ipairs(v.husks or {}) do
            if h.id == "husk_1" then
                row = h
            end
        end
        assert.is_table(row, AV.json(v.husks))
        assert.is_string(row.fresh_deploy, AV.json(row))
        State.current_phase = "action"
        AV = view("player1")
        v = AV.view(nil, true)
        for _, h in ipairs(v.husks or {}) do
            assert.is_nil(h.fresh_deploy)
        end
    end)
end)

describe("S360 M8: Demanifest's target row on an enemy carrier", function()
    before_each(fresh)
    after_each(teardown)

    it("M8. the carrier's row says its husk is claimable next round by a fresh deploy", function()
        State.deployment_zone = { player1 = 1, player2 = 4 }
        State.players.player2.standard_list = { MASHR }
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("c", "player2", { -5, 1, -5 }, RAIDER)
        local ok = EffectRegistry.equip_attachment("c", "Helm of Wrath", "helm_guid")
        assert(ok, "PRECONDITION: the enemy unit carries a relic")
        local AV = view("player1")
        AV.bot_answers = function()
            return { { label = AV.code("c"), value = { target_id = "c" } } }
        end
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = "Demanifest", valid_targets = { "c" } },
        }
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.target == AV.code("c") then
                row = o
            end
        end
        assert.is_table(row, "no row")
        assert.truthy(
            tostring(row.text):find("its relic's husk at (-5,-5): claimable next round by a fresh deploy", 1, true),
            tostring(row.text)
        )
    end)
end)

-- the action menu's rows (the S341 R46 shape: the bot's own list holds only 'end', so the view adds its rows)
local function menu_rows(AV, uid)
    AV.bot_answers = function()
        return { { label = "end activation", value = "end" } }
    end
    local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = uid } }
    return AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
end

describe("S360 M15 / M16: the action menu's rows", function()
    before_each(fresh)
    after_each(teardown)

    it("M15. a channel cast row says the enemy may still hold Neutralizing Ward", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        activate("a")
        State.players.player1.hand = { "Twin Flames" }
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, { "Neutralizing Ward", "Neutralizing Ward", "Healing Light" })
        local row = nil
        for _, o in ipairs(menu_rows(AV, "a")) do
            if o.kind == "spell" and o.card == "Twin Flames" then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: castable")
        assert.truthy(
            tostring(row.text):find("the enemy may still hold Neutralizing Ward (2 of its list to come)", 1, true),
            tostring(row.text)
        )
    end)

    it("M16. a 'move toward' answer that ends no nearer by path is not offered as a row", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 20 }, MASHR)
        activate("a")
        local AV = view("player1")
        local function toward_rows()
            local n = 0
            for _, o in ipairs(menu_rows(AV, "a")) do
                if o.kind == "move" and tostring(o.label):find("^move toward " .. AV.code("e")) then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(1, toward_rows(), "PRECONDITION: the open board's row")
        -- (the route answer replaced by one that leaves as much as it had: the drop is the row's own test)
        AV.toward = function()
            return { x = 0.5, z = 0.5, path_left = 15, left = 15 }
        end
        assert.are.equal(0, toward_rows())
    end)
end)
