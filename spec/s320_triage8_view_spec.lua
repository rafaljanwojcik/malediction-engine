-- S320: the step 8 triage (triage8.md) items owned by lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row.
-- Rules text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S320_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; hp 12, SPD 6, POW 4/2

local saved = {}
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
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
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

-- =====================================================================
-- H1 (g001p1 R6, g005p1 R5/R6: grazes dealt 0, "kill 65%"; g004p2 R8: EXPOSURE 96% read as 1%): Chimer Improvement
-- ("Choose an ally. During this activation, it gains Resistance 2 or Berserk 2"; jonru_spells.lua ungrants it at the
-- on_activation_end of the activation in progress) counts for every attack of THAT activation, and for none later.
-- =====================================================================
describe("S320 H1: Chimer Improvement's grant lives for the activation in progress, whoever's", function()
    before_each(fresh)
    after_each(teardown)

    it("H1a. a defender buffed during the attacker's activation keeps Resistance in that attacker's figures", function()
        card_unit("r", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("r")
        assert.is_true(JonruSpells.chimer_grant("player2", "e", "Resistance"))
        local AV = view("player1")
        local base
        do
            local plan = AV.attack_plan("r", "e")
            assert.is_table(plan, "PRECONDITION: r attacks e")
            -- the board view's suspension keeps the defender's grant
            local undo = AV.suspend_activation_grants()
            assert.truthy(EffectRegistry.has_skill("e", "Resistance"))
            local pr = AV.profile_at("r", "e", plan)
            undo()
            base = pr
        end
        assert.is_table(base)
        -- Resistance 2 on POW 4/2: hit 2, graze 0
        assert.are.equal(2, base.dmg.hit, AV.json(base.dmg))
        assert.are.equal(0, base.dmg.graze, AV.json(base.dmg))
    end)

    it("H1a control. an attacker acting LATER meets no grant (AB.foreign_spell_clear)", function()
        card_unit("r", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("r2", "player1", { 3, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("r")
        assert.is_true(JonruSpells.chimer_grant("player2", "e", "Resistance"))
        local AV = view("player1")
        local undo = AV.foreign_spell_clear("r2", nil, "e")
        assert.is_falsy(EffectRegistry.has_skill("e", "Resistance"))
        undo()
        assert.truthy(EffectRegistry.has_skill("e", "Resistance"), "back after")
    end)

    it("H1b. the ACTIVE unit's own grant is left out of the later activations' exposure", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, RAIDER)
        activate("a")
        assert.is_true(JonruSpells.chimer_grant("player1", "a", "Resistance"))
        local AV = view("player1")
        local undo = AV.activation_effects_off()
        assert.is_falsy(EffectRegistry.has_skill("a", "Resistance"), "a later activation: no grant")
        undo()
        assert.truthy(EffectRegistry.has_skill("a", "Resistance"), "back after")
        local x1 = AV.exposure("a")
        assert.is_table(x1)
        assert.is_table(x1["next"], AV.json(x1))
        local m1 = x1["next"].mean
        EffectRegistry.ungrant_skill("a", JonruSpells.chimer_source("a", "Resistance"))
        assert.is_falsy(EffectRegistry.has_skill("a", "Resistance"), "PRECONDITION: ungranted")
        AV._exp_cache = nil
        local x2 = AV.exposure("a")
        assert.are.equal(x2["next"].mean, m1)
    end)
end)

-- =====================================================================
-- H2 (g004p2 l83 own_activation_swift, l306 proactive_swift_window: "ranged x2", then the free attack was given):
-- before on_activation_start the activation's Single Minded flag is not set (templates.lua set_flag), and
-- Actions.sm_free_attack_available read it; "It may perform a free action of that kind" (SKILL_DB).
-- =====================================================================
describe("S320 H2: Single Minded's free attack counts before the activation-start triggers", function()
    before_each(fresh)
    after_each(teardown)

    it("H2. at the activation-start step the active unit's reach context has the free attack", function()
        card_unit("u", "player1", { 0, 1, 0 }, "Liastrum Mindcage")
        activate("u")
        local act = State.current_activation
        act.single_minded = false
        act.sm_free_used = false
        act.sm_choice = nil
        act.start_triggers_pending = true
        local AV = view("player1")
        local c = AV.reach_ctx("u")
        assert.is_true(c.sm)
        assert.is_true(c.sm_free)
    end)

    it("H2 control. after the start, with the flag unset (a mid-activation gain): no free attack", function()
        card_unit("u", "player1", { 0, 1, 0 }, "Liastrum Mindcage")
        activate("u")
        local act = State.current_activation
        act.single_minded = false
        act.start_triggers_pending = nil
        local AV = view("player1")
        local c = AV.reach_ctx("u")
        assert.is_falsy(c.sm_free)
    end)
end)

-- =====================================================================
-- H3 (g014p2 R2: Thunderous Devastation refused "M2 can attack no enemy"; g014p1 R2: E3's Dash-then-charge missing
-- from EXPOSURE): Dash ("During this unit's activation, it may perform a free move.") keeps both AP, and a charge
-- (2 AP) from where the free move ends is legal.
-- =====================================================================
describe("S320 H3: the free (Dash) move then a charge", function()
    before_each(fresh)
    after_each(teardown)

    it("H3a. a refreshed Dash unit out of charge reach: the plan is the free move then a charge", function()
        card_unit("r", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        local AV = view("player1")
        local p = AV.attack_plan("r", "m")
        assert.is_table(p, "no plan")
        assert.are.equal("charge", p.via)
        assert.is_table(p.dash)
        local xp = AV.exposure("m")
        assert.is_table(xp, "E's Dash-then-charge reaches EXPOSURE")
    end)

    it("H3b. the active Dash unit: AB.attackable names the enemy (the cast warning's test)", function()
        card_unit("r", "player1", { 0, 1, -8 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 9.5 }, MASHR)
        activate("r")
        local AV = view("player1")
        assert.is_true(Actions.has_free_move(), "PRECONDITION: Dash's free move open")
        local can = AV.attackable("r")
        assert.are.equal(1, #can, AV.json(can))
    end)

    it("H3 control. without Dash, the same enemy is out of reach", function()
        card_unit("r", "player2", { 0, 1, -8 }, MASHR)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        local AV = view("player1")
        assert.is_nil(AV.attack_plan("r", "m"))
    end)
end)

-- =====================================================================
-- M3 / (d) (g008p1 l196 "17" ... is 17"", 003p2 16/16, 019p2 9/9): the move-and-attack lens had a 0.05" slack of its
-- own, so a target just inside SPD + reach got no spot and the refusal printed rounded figures with no comparison.
-- =====================================================================
describe("S320 M3: the move-and-attack spot uses the engine's bounds, no slack", function()
    before_each(fresh)
    after_each(teardown)

    it("M3. a target 0.03 inside SPD + reach gets a spot", function()
        card_unit("r", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        local ru = Movement.base_radius_of(State.units.r)
        local re = Movement.base_radius_of(State.units.e)
        State.units.e.position = { 0, 1, 6 + 1 - 0.03 + ru + re }
        local AV = view("player1")
        local hit, why = AV.attack_spot("r", "e", "melee", 1, 6, 0, 0, 0, State.units.e.position[3], ru, re)
        assert.is_table(hit, tostring(why))
    end)

    it("M3 words. a target past it: hundredths and 'more than'", function()
        card_unit("r", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        local ru = Movement.base_radius_of(State.units.r)
        local re = Movement.base_radius_of(State.units.e)
        State.units.e.position = { 0, 1, 6 + 1 + 0.03 + ru + re }
        local AV = view("player1")
        local hit, why = AV.attack_spot("r", "e", "melee", 1, 6, 0, 0, 0, State.units.e.position[3], ru, re)
        assert.is_nil(hit)
        assert.truthy(tostring(why):find('7.03" away rim to rim, more than one move', 1, true), tostring(why))
    end)
end)

-- =====================================================================
-- H4 (g014p1 l52: "M2: next round ... with Relentless Surge ...: E1 melee x1 after its move", E1 still to activate; it
-- then surged, charged and killed): Relentless Surge (Storm's Eye: "Whenever you activate an ally you own, you may
-- discard a card. If you do, that ally moves up to 3 inches.") belongs to every activation still to come, this
-- round's too, even when no enemy attacks without a move.
-- =====================================================================
describe("S320 H4: a Relentless Surge threat of an enemy still to activate is in this round's part", function()
    before_each(fresh)
    after_each(teardown)

    it("H4. no plain attack this round; the Surge move gives one: the part is there", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 0, 1, 16 }, MASHR)
        State._legacy_effects = { player2 = { "Storm's Eye" } }
        State.players.player2.legacy_card = "Storm's Eye"
        State.players.player2.hand = { "Healing Light" }
        local AV = view("player1")
        assert.is_true(AV.has_legacy("player2", "Relentless Surge"), "PRECONDITION: the Surge")
        assert.is_nil(AV.attack_plan("e", "m"), "PRECONDITION: no attack without the Surge")
        local xp = AV.exposure("m")
        assert.is_table(xp, "no exposure")
        assert.is_table(xp.now, AV.json(xp))
        assert.truthy(xp.text:find("Relentless Surge", 1, true), xp.text)
        assert.truthy(xp.text:find("this round", 1, true), xp.text)
    end)
end)

-- =====================================================================
-- H5 (g012p2 R5 "YOU CAN DENY ... M2" then "ends 0.4" short"; g015p2 R1 0.02" short): a route counted as reaching claim
-- range must END in it by the engine's own predicate (endgame.lua _unit_nearby_husk: Movement.is_within_position,
-- HUSK_CLAIM_RANGE 1" rim to rim, line of effect), never by the route search's 0.4" allowance.
-- =====================================================================
describe("S320 H5: 'can claim after N moves' only when the last landing is in claim range", function()
    before_each(fresh)
    after_each(teardown)

    local function setup(land_x)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 8, 1, 0 }, MASHR)
        card_unit("e", "player2", { -14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.reach_spot = function()
            return { left = 0.3, moves = 1, x = land_x, z = 0, legs = { { x = land_x, z = 0, moved = 8 - land_x } } }
        end
        return AV
    end

    it("H5. a landing 0.4 past claim range: no 'could', the shortfall said", function()
        local AV0 = setup(4)
        local h = State.husks.husk_1
        local ok, short = AV0.claim_at("m", h, { x = 4, z = 0 })
        assert.is_false(ok)
        -- the landing just past claim range: claim range edge + 0.4
        local edge = 4 - short
        AV0.reach_spot = function()
            return { left = 0.3, moves = 1, x = edge + 0.4, z = 0, legs = { { x = edge + 0.4, z = 0, moved = 3 } } }
        end
        local x = AV0.husk_reach("m", "husk_1")
        assert.is_nil(x.could, AV0.json(x))
        assert.truthy(tostring(x.why):find('0.40" short', 1, true), AV0.json(x))
        -- control: the landing on the edge claims
        AV0.reach_spot = function()
            return { left = 0.3, moves = 1, x = edge - 0.01, z = 0, legs = { { x = edge - 0.01, z = 0, moved = 3 } } }
        end
        AV0._rc = {}
        local x_in = AV0.husk_reach("m", "husk_1")
        assert.is_true(x_in.could, AV0.json(x_in))
    end)
end)

-- =====================================================================
-- H6 (g012p1 R4: a charge on a 1-hp Spirit; its Last Wail action killed the 4-hp Seeker). SKILL_DB "Last Wail":
-- "Whenever a Spirit ally you own is defeated, before removing it from the battlefield, you may have it perform an
-- action that costs up to 2 AP." (Ihreniv's Legacy.)
-- =====================================================================
describe("S320 H6: a kill on an enemy Spirit prices its Last Wail strike back", function()
    before_each(fresh)
    after_each(teardown)

    local function setup(legacy)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 2)
        card_unit("s", "player2", { 0, 1, 3 }, "Tragedy of Greed", 1)
        State._legacy_effects = { player2 = { legacy } }
        activate("m")
        return view("player1")
    end

    it("H6. the step's stop names the Spirit's one action and its kill chance", function()
        local AV = setup("Ihreniv")
        assert.is_true(AV.has_legacy("player2", "Last Wail"), "PRECONDITION: Last Wail")
        local st = AV.exposure_stop("m", { 0, 1, 1.55 }, 0, { kind = "move", target = "s" })
        assert.is_table(st, "no stop")
        assert.truthy(tostring(st.text):find("Last Wail", 1, true), tostring(st.text))
        assert.truthy((st.wail_kill or 0) > 0.1, AV.json(st))
    end)

    it("H6 control. no Last Wail on the enemy's Legacy: no such term", function()
        local AV = setup("Storm's Eye")
        local w = AV.last_wail_strike("m", "s", { 0, 1, 1.55 })
        assert.is_nil(w)
    end)
end)

-- =====================================================================
-- Fix brief (deck thinning): "first Refresh short moves from R13 to R12 (the enemy's: R9)" printed in R2. The Refresh
-- rounds are said only when the deck end is within 2 rounds (core.py / game_plan DECK_END_NEAR); else the cards only.
-- =====================================================================
describe("S320 deck_take_fact: the Refresh rounds only near the deck end", function()
    before_each(fresh)
    after_each(teardown)

    local function fact(round, sr, opp_sr)
        State.round = round
        local AV = view("player1")
        AV.clock = function()
            return { me = { deck = 9, short_round = sr }, opp = { short_round = opp_sr } }
        end
        AV.short_round = function()
            return sr - 1
        end
        return AV.deck_take_fact("player1", 1)
    end

    it("far. R2, deck end R13 / enemy R9: only the cards taken", function()
        assert.are.equal("DECK: this takes 1 card off your deck (9 -> 8)", fact(2, 13, 9))
    end)

    it("near. R7, the enemy's deck end R9: the Refresh rounds are said", function()
        local f = fact(7, 13, 9)
        assert.truthy(f:find("moves from R13 to R12 (the enemy's: R9)", 1, true), f)
    end)
end)

-- =====================================================================
-- L-V1 (g012p1 l104: "deployed_tragedy_of_the_wronged_13: move to ..."): a unit deployed and removed between two of
-- the seat's views was named by its raw engine id (coded() knew only units on the board or coded before).
-- =====================================================================
describe("S320 L-V1: a unit deployed and gone between two views is coded", function()
    before_each(fresh)
    after_each(teardown)

    it("L-V1. the deploy is noted; the line codes the vanished id", function()
        local AV = view("player1")
        AV.note_deployed({ unit_id = "deployed_tragedy_of_the_wronged_13", owner = "player2", card_name = "Tragedy" })
        local line = AV.coded("deployed_tragedy_of_the_wronged_13: move to (1,2)")
        assert.is_nil(line:find("deployed_", 1, true), line)
        assert.truthy(line:find("^E%d+ %(Tragedy%)"), line)
    end)
end)

-- =====================================================================
-- M6 (g023p2 R1: "Tarok Beast (SPD 10): husk_4 ... husk_1" in ROUND-1 CLAIM REACH): Clumsy, "This unit cannot equip
-- attachments" (Endgame.can_claim_relic step 7 refuses a Clumsy claimer): it claims nothing.
-- =====================================================================
describe("S320 M6: a Clumsy unit is no round-1 claimer", function()
    before_each(fresh)
    after_each(teardown)

    it("M6. the deploy_place claim reach says it cannot claim", function()
        State.round = 1
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        State.deploy_state = { staged = { player1 = { { card_name = "Tarok Beast" } } } }
        local AV = view("player1")
        assert.is_true(AV.card_clumsy("Tarok Beast"), "PRECONDITION: Clumsy printed")
        assert.is_false(AV.card_clumsy(MASHR))
        AV.setup_purposes_here = function()
            return true
        end
        stub(Bridge, "_zone_id_for", function()
            return 1
        end)
        local t = AV.deploy_place_claims("player1", {})
        assert.truthy(tostring(t):find("Tarok Beast (SPD 10): cannot claim (Clumsy)", 1, true), tostring(t))
    end)
end)

-- =====================================================================
-- M8 (g021p2 R11: the pilot ignored with M12 and lost the "+7 to you" the row listed). game_rules.md sec. 16 (FAQ):
-- "Spell Immunity + Corpse Explosion: If the chosen unit ignores the spell, neither the AoE damage nor the defeat
-- occurs."
-- =====================================================================
describe("S320 M8: an anchor with Spell Immunity: ignoring voids the whole spell", function()
    before_each(fresh)
    after_each(teardown)

    it("M8. Corpse Explosion on a Gateway Guardian says the ignore voids the area damage too", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Gateway Guardian")
        card_unit("e", "player2", { 0, 1, 2.5 }, MASHR, 2)
        local AV = view("player1")
        local f = AV.area_facts("player1", "Corpse Explosion", "g")
        assert.is_table(f)
        assert.truthy(f.text:find("voids the WHOLE spell", 1, true), f.text)
    end)

    it("M8 control. an anchor without Spell Immunity: no such words", function()
        card_unit("g", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 2.5 }, MASHR, 2)
        local AV = view("player1")
        local f = AV.area_facts("player1", "Corpse Explosion", "g")
        assert.is_nil(f.text:find("voids", 1, true), f.text)
    end)
end)

-- =====================================================================
-- M2 (g008p2 twice, g010p1: Dual Spell lost after a runefold cast). docs/decisions.md: "Runefold Acquisition then
-- Dual Spell: a discard cast uses the activation's one channel; Dual Spell needs a first channel from hand."
-- =====================================================================
describe("S320 M2: the runefold row warns that it uses the activation's channel", function()
    before_each(fresh)
    after_each(teardown)

    it("M2. a payable channel in hand: the warning names it", function()
        State.players.player1.hand = { "Twin Flames" }
        local AV = view("player1")
        local n = AV.runefold_channel_note("player1")
        assert.truthy(tostring(n):find("Twin Flames", 1, true), tostring(n))
        assert.truthy(tostring(n):find("no Dual Spell", 1, true), tostring(n))
    end)

    it("M2 control. no channel in hand (or none payable): no warning", function()
        State.players.player1.hand = { "Twin Flames" }
        State.players.player1.echo = 0
        local AV = view("player1")
        assert.is_nil(AV.runefold_channel_note("player1"))
    end)
end)

-- =====================================================================
-- M5 (b) g006p1 R6 "You lose at the R12 Refresh ... though you lead 34 to 22"; (c) g011p1 / g022p1 SPELLS IN HAND "its
-- defeat alone meets your race need (1)" while RACE said needs 40. A deck end more than 2 rounds away (core.py /
-- game_plan DECK_END_NEAR) decides nothing about this step.
-- =====================================================================
describe("S320 M5: far deck-end verdicts are not said", function()
    before_each(fresh)
    after_each(teardown)

    local function sums(round)
        State.round = round
        State.players.player1.hand = { "Twin Flames" }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4 }, MASHR)
        local AV = view("player1")
        local race = { me = { need = 40, decided_at = { round = 12, need = 1 } } }
        local rows = AV.spell_sums("player1", { "e", "m" }, race)
        local t = {}
        for _, r in ipairs(rows) do
            t[#t + 1] = tostring(r.text)
        end
        return table.concat(t, " | ")
    end

    it("M5c far. R6, the deck end R12: no 'race need (1)'", function()
        local t = sums(6)
        assert.is_nil(t:find("race need", 1, true), t)
    end)

    it("M5c near. R11: the deck end's need, named", function()
        local t = sums(11)
        assert.truthy(t:find("meets your race need at the R12 Refresh (1)", 1, true), t)
    end)

    it("M5b. ahead and losing on the clock with the deck end far: no risk words", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.round = 6
        local AV = view("player1")
        AV.deck_end_standing = function()
            return { result = "you lose", from_clock = true, m = 34, o = 22, deck_end = 12 }
        end
        AV.race_mastery = function()
            return 34, 22, ""
        end
        assert.is_nil(AV.losing_risk_words("m", { kind = "charge" }))
        State.round = 11
        assert.truthy(tostring(AV.losing_risk_words("m", { kind = "charge" })):find("R12", 1, true))
    end)
end)

-- =====================================================================
-- M12 (view half): a typed 'place X,Z' gets the listed points' CLOSED POCKET check (core.py stops on `pocket`).
-- Mind Harvest (owner ruling 2026-12-26): the enemy deploys it by the normal deploy rules.
-- =====================================================================
describe("S320 M12 / Mind Harvest", function()
    before_each(fresh)
    after_each(teardown)

    it("M12. check_place carries the pocket words", function()
        State.current_phase = "deploy"
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        local AV = view("player1")
        AV.pocket_closed = function()
            return "Mire of Test"
        end
        local res = AV.query({ op = "check_place", target = { 0, 0 } })
        assert.are.equal("CLOSED POCKET: no way out of Mire of Test within 2 moves from here", res.pocket, AV.json(res))
        AV.pocket_closed = function()
            return nil
        end
        assert.is_nil(AV.query({ op = "check_place", target = { 0, 0 } }).pocket)
    end)

    it("Mind Harvest. the row says where the enemy deploys it", function()
        local AV = view("player1")
        local t = AV.pick_gain(MASHR, { card_name = "Mind Harvest" })
        assert.truthy(t:find("in its own deployment zone or at a reinforcement point", 1, true), t)
    end)
end)
