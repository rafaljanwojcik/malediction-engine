-- S311: the connector's information faults of the step 6 triage (planeval4, triage6.md), the halves in
-- lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row. Rules text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S311_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6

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

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

-- =====================================================================
-- P4 (g000p1 R8, trail line 185): "STOPPED at step 1 ('end'): M10 ends where the enemy's summed attacks reach its hp:
-- EXPOSURE M10: next round (their next activations) there: ... together kill 100%; (no next round: the R9 Refresh
-- ends the game ...)": the end stop read the next-round part of a round that is never played.
-- =====================================================================
describe("S311 P4: the exposure's defeatable flag drops the next round when there is none", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        State.units.e.exhausted = true -- it attacks only at its next activation
        activate("m")
        return view("player1")
    end

    it("P4 control. with a next round, the next activations' kill makes it defeatable", function()
        local AV = board()
        AV.no_next_round = function()
            return nil
        end
        local xp = AV.exposure("m")
        assert.is_table(xp, "PRECONDITION: an exposure")
        assert.is_nil(xp.now, AV.json(xp))
        assert.is_table(xp["next"], AV.json(xp))
        assert.is_true(xp.defeatable, AV.json(xp))
    end)

    it("P4. no next round (the next Refresh ends the game): not defeatable on the next part", function()
        local AV = board()
        AV.no_next_round = function()
            return 4
        end
        local xp = AV.exposure("m")
        assert.is_table(xp, "PRECONDITION: an exposure")
        assert.is_table(xp["next"], AV.json(xp))
        assert.is_nil(xp.defeatable, AV.json(xp))
    end)
end)

-- =====================================================================
-- H11 (g012p2 R6): HUSKS "ENEMY CAN DENY your claim: E7 (engaged with M6 now) denies M6's claim only, M9's claim
-- unopposed"; E7 then shifted out of the engagement to within 1" of the husk and denied every claim.
-- Rules 6.5 Shift (2 AP): "Trace LoS to a chosen destination point within SPD ... Move to that point in a straight
-- line"; "Does NOT provoke retaliation". Endgame.can_claim_relic step 5: an enemy within 1" of the husk stops a claim.
-- =====================================================================
describe("S311 H11: the deny check tries a shift to within 1 inch of the husk", function()
    before_each(fresh)
    after_each(teardown)

    local function board(exhausted)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m6", "player1", { 2.0, 1, 0 }, MASHR) -- claims; E7 engaged with it
        card_unit("m9", "player1", { -2.0, 1, 0 }, MASHR) -- claims, on the other side
        card_unit("e7", "player2", { 4.0, 1, 0 }, MASHR) -- 3.6" rim from the husk, engaged with M6
        State.units.e7.exhausted = exhausted or nil
        Engagement.update()
        local AV = view("player1")
        AV.code("m6")
        AV.code("m9")
        AV.reach_spot = function()
            return nil -- (the move route is not the thing under test)
        end
        AV.attack_plan = function()
            return nil
        end
        -- (S331: the deny check's own charge / move-and-engage search too: no attack at all here)
        AV.engage_plan = function()
            return nil
        end
        assert.is_true(Engagement.is_engaged_with("e7", "m6"), "PRECONDITION: E7 engaged with M6")
        return AV
    end

    it("H11. a unit with 2 AP shifts to the husk: it denies every claim, none unopposed", function()
        local AV = board(false)
        local s = table.concat(AV.husk_deny("husk_1", { "m6", "m9" }), " | ")
        assert.truthy(s:find('E1 (within 1" of it after a shift)', 1, true), s)
        assert.is_nil(s:find("unopposed", 1, true), s)
        assert.are.same({ 4.0, 1, 0 }, State.units.e7.position)
    end)

    it("H11 control. an exhausted unit cannot shift: M1's claim only, M2 unopposed", function()
        local AV = board(true)
        local s = table.concat(AV.husk_deny("husk_1", { "m6", "m9" }), " | ")
        assert.truthy(s:find("denies M1's claim only", 1, true), s)
        assert.truthy(s:find("M2's claim unopposed", 1, true), s)
    end)
end)

-- =====================================================================
-- H1 (g009p1 R3 l53, g019p1 R5 l84): "after this move M4 can no longer deny husk_4 this round (the end-phase claim by
-- E4 ...; it is the last unit of yours that can)" while the same reply said "M4 (charge on E1) denies E1's claim only,
-- E4's claim unopposed": a husk one claimer takes unopposed is not denied by stopping another claimer.
-- =====================================================================
describe("S311 H1: a denier of one claim only, beside an unopposed claim, is no 'last denier'", function()
    before_each(fresh)
    after_each(teardown)

    local function board(two)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 10, 1, 5 }, MASHR)
        card_unit("e", "player2", { 1.3, 1, 0 }, MASHR) -- claims
        if two then
            card_unit("e2", "player2", { -1.3, 1, 0 }, MASHR) -- claims too
        end
        activate("m")
        local AV = view("player1")
        AV.reach_spot = function()
            return nil
        end
        -- M1 charges E1 from where it stands (z < 8), landing engaged with it 1.5" from the husk
        AV.attack_plan = function(a, t)
            local p = State.units[a] and State.units[a].position
            if a == "m" and t == "e" and p and p[3] < 8 then
                return { via = "move", kind = "melee", n = 1, x = 2.55, z = 0 }
            end
            return nil
        end
        -- (S331: the deny check's own charge / move-and-engage search: M1's attack above is its only one here)
        AV.engage_plan = function()
            return nil
        end
        return AV
    end

    it("H1 control. the only claimer is stopped by M1 alone: the end stop and the move stop", function()
        local AV = board(false)
        assert.truthy(AV.last_denier_stop("player1", "m"), "the last denier stop")
        local st = AV.denier_move_stop("player1", "m", { 10, 1, 12 })
        assert.is_table(st, "the move stop")
        assert.are.equal("husk_1", st.husk)
    end)

    it("H1. E2's claim is unopposed: neither stop fires", function()
        local AV = board(true)
        local dn = table.concat(AV.husk_deny("husk_1", { "e", "e2" }), " | ")
        assert.truthy(dn:find("claim unopposed", 1, true), "PRECONDITION: " .. dn)
        assert.is_nil(AV.last_denier_stop("player1", "m"))
        assert.is_nil(AV.denier_move_stop("player1", "m", { 10, 1, 12 }))
    end)
end)

-- =====================================================================
-- H13 (g006p1 R5 l123/l126): HUSKS "COULD with Relentless Surge" for a husk no route reaches (then "NO CLOSER, 18.9"
-- by path"). Relentless Surge (Storm's Eye): "... that ally moves up to 3 inches."
-- =====================================================================
describe("S311 H13: no route to the husk: a 3-inch move is no 'COULD'", function()
    before_each(fresh)
    after_each(teardown)

    it("H13. the route search finds no path: Relentless Surge is not offered as a way there", function()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 6, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        State._legacy_effects = { player1 = { "Storm's Eye" } }
        State.players.player1.legacy_card = "Storm's Eye"
        State.players.player1.hand = { "Healing Light" }
        activate("m")
        local AV = view("player1")
        assert.is_true(AV.has_legacy("player1", "Relentless Surge"), "PRECONDITION: the Surge")
        AV.reach_spot = function()
            return { left = 99, moves = 0 }
        end
        local x = AV.husk_reach("m", "husk_1")
        assert.is_true(x.no_route, AV.json(x))
        local w = table.concat(x.with or {}, " | ")
        assert.is_nil(w:find("Relentless Surge", 1, true), w)
        -- control: a route that ends 2.5" short of claim range is covered by the 3" move
        AV.reach_spot = function()
            return { left = 2.9, moves = 2, x = 3, z = 0 }
        end
        AV._rc = {}
        AV._ext_memo = nil
        local x2 = AV.husk_reach("m", "husk_1")
        local w2 = table.concat(x2.with or {}, " | ")
        assert.truthy(w2:find("Relentless Surge", 1, true), AV.json(x2))
    end)
end)

-- =====================================================================
-- H6c (g000p1 R8 l182 'charge E5'; prev g011p2 a 1-hp unit lost): a charge whose path crosses Hazardous terrain got
-- no stop (only the row's WARNING, which a plan step never shows); the unit took 3. Rules 9 Hazardous: damage as the
-- unit enters it; a charge's move is a move.
-- =====================================================================
describe("S311 H6c: a charge that crosses Hazardous terrain is a stop", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hp)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, hp)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.exposure_stop = function()
            return nil
        end
        return AV
    end

    it("H6c. 3 damage on the way: the stop names it and the hp", function()
        local AV = board(5)
        stub(Bot, "hazard_cost", function()
            return 3, 0
        end)
        local st = AV.move_stops("m", { 0, 1.1, 4.6 }, { kind = "charge", target = "e" })
        local s = AV.json(st)
        assert.truthy(s:find("charge crosses Hazardous terrain: 3 damage as it enters (hp 5 -> 2)", 1, true), s)
    end)

    it("H6c. lethal on the way: the stop says it is defeated before it attacks", function()
        local AV = board(2)
        stub(Bot, "hazard_cost", function()
            return 3, 0
        end)
        local st = AV.move_stops("m", { 0, 1.1, 4.6 }, { kind = "charge", target = "e" })
        local s = AV.json(st)
        assert.truthy(s:find("(hp 2 -> 0: DEFEATED before it attacks)", 1, true), s)
    end)

    it("H6c control. a dry charge: no Hazardous stop; a move keeps core's own once-a-round check", function()
        local AV = board(5)
        local st = AV.move_stops("m", { 0, 1.1, 4.6 }, { kind = "charge", target = "e" })
        assert.is_nil(AV.json(st):find("Hazardous", 1, true), AV.json(st))
        stub(Bot, "hazard_cost", function()
            return 3, 0
        end)
        local st2 = AV.move_stops("m", { 0, 1.1, 4.6 }, { kind = "move" })
        assert.is_nil(AV.json(st2):find("Hazardous", 1, true), AV.json(st2))
    end)
end)

-- =====================================================================
-- E2 (g012p2 R5-R7, line 111): "STOPPED ... M6 ends where the enemy's summed attacks reach its hp: EXPOSURE M6: ...
-- together kill 100%" while M1 (Martyr's Vexillum) stood within 3" and absorbed every hit. Martyr's Vexillum (the
-- engine's _register_martyrs_vexillum): the bearer absorbs damage dealt to an ally within 3"; damage past its health
-- goes on to the target. The kill plan already counts it (AB.swings_kill_defended); EXPOSURE did not.
-- =====================================================================
describe("S311 E2: EXPOSURE counts the unit's absorbers", function()
    before_each(fresh)
    after_each(teardown)

    local function board(vex)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("v", "player1", { -2, 1, 0 }, MASHR)
        if vex then
            State.units.v.attachments = { "Martyr's Vexillum" }
        end
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        activate("m")
        return view("player1")
    end

    it("E2 control. no absorber: the enemy's attacks kill it and it is defeatable", function()
        local AV = board(false)
        local xp = AV.exposure("m")
        assert.is_table(xp and xp.now, AV.json(xp))
        assert.is_true(xp.now.pkill > 0.9, AV.json(xp))
        assert.is_true(xp.defeatable, AV.json(xp))
    end)

    it("E2. Martyr's Vexillum within 3 inches: the kill is the absorbed one, named, and no stop", function()
        local AV = board(true)
        local xp = AV.exposure("m")
        assert.is_table(xp and xp.now, AV.json(xp))
        assert.is_true(xp.now.pkill < 0.5, AV.json(xp))
        assert.truthy(xp.text:find("Martyr's Vexillum", 1, true), xp.text)
        assert.truthy(xp.text:find("if none absorbs", 1, true), xp.text)
        assert.is_nil(xp.defeatable, AV.json(xp))
    end)
end)

-- =====================================================================
-- E6 (g002p2 R6 line 123/125): kill plan step 1 M7 (Kar-Mamok, Shielded 2) "rest of this round: 5 attacks, kill 1%",
-- after the charge "... together kill 65%". Shielded: "-N per damage while this unit is refreshed"; an activation
-- exhausts the unit at its start (actions.lua), so a step's unit is exhausted for the rest of this round.
-- =====================================================================
describe("S311 E6: a kill-plan step's exposure reads its unit as exhausted this round", function()
    before_each(fresh)
    after_each(teardown)

    local KAR = "Kar-Mamok"

    local function board()
        card_unit("a", "player1", { 12, 1, -12 }, MASHR)
        card_unit("k", "player1", { 0, 1, 0 }, KAR, 3)
        card_unit("e", "player2", { 0, 1, 2.2 }, MASHR)
        card_unit("e2", "player2", { 2.2, 1, 0 }, MASHR)
        activate("a")
        return view("player1")
    end

    it("E6. the step's 'rest of this round' kill is the exhausted one (Shielded off)", function()
        local AV = board()
        local _, land = AV.kill_step_exposure("k", { via = "now" }, {})
        assert.is_table(land and land.now, AV.json(land))
        State.units.k.exhausted = true
        AV._exp_cache = nil
        AV._rc = {}
        local ex = AV.exposure("k")
        State.units.k.exhausted = false
        assert.is_true(ex.now.pkill > 0.2, "PRECONDITION: exhausted, it can fall: " .. AV.json(ex))
        assert.are.equal(ex.now.kill, land.now.kill, AV.json(land) .. " || " .. AV.json(ex))
        assert.is_false(State.units.k.exhausted)
    end)

    it("E6 control. its plain exposure (it stays refreshed) keeps Shielded", function()
        local AV = board()
        local plain = AV.exposure("k")
        State.units.k.exhausted = true
        AV._exp_cache = nil
        AV._rc = {}
        local ex = AV.exposure("k")
        State.units.k.exhausted = false
        assert.is_true(plain.now.pkill < ex.now.pkill, AV.json(plain) .. " || " .. AV.json(ex))
    end)
end)

-- =====================================================================
-- E20 (g006p2 R4/R5 line 84): STATS M4 "DEFEATED (acting once through Last Wail; ... a retaliation never defeats it
-- again ...)" and the same reply's option "together kill 100% on hp 1; LETHAL possible: its defeat the enemy +8".
-- Owner ruling (S272/S276, the view's own Last Wail words): a free hit BEFORE its action leaves it at 1 health and it
-- finishes the action.
-- =====================================================================
describe("S311 E20: a Last Wail unit's free hits are never LETHAL", function()
    before_each(fresh)
    after_each(teardown)

    local function board(wail)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.last_wail_of = function(uid)
            return wail and uid == "m"
        end
        assert.is_true(Engagement.is_engaged("m"), "PRECONDITION: engaged")
        return AV
    end

    it("E20 control. an ordinary unit at 1 hp: LETHAL possible", function()
        local AV = board(false)
        local fh = AV.free_hit_fact("m", "move")
        assert.is_table(fh)
        assert.is_true(fh.kill > 0, AV.json(fh))
        assert.truthy(fh.text:find("LETHAL possible", 1, true), fh.text)
    end)

    it("E20. in its Last Wail: kill 0, no LETHAL, and why", function()
        local AV = board(true)
        local fh = AV.free_hit_fact("m", "move")
        assert.is_table(fh)
        assert.are.equal(0, fh.kill)
        assert.is_nil(fh.text:find("LETHAL", 1, true), fh.text)
        assert.truthy(fh.text:find("Last Wail", 1, true), fh.text)
    end)
end)

-- =====================================================================
-- E7 (g001p2 R6 line 208): WIN BY DEFEATS "two together: E7 3 + E6 6 -> you 41 (E7 kill ~70% by M8; E6 kill ~70% by
-- M8; both by M8: both in reach now, 2 AP, so not every attack on each)": each 70% was M8's two-attack kill on that
-- target alone, while its 2 AP make one attack on each.
-- =====================================================================
describe("S311 E7: a pair both by one unit prices each target with its attacks split", function()
    before_each(fresh)
    after_each(teardown)

    it("E7. each kill in the pair is the one-attack kill, not the two-attack one", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR, 2)
        card_unit("e2", "player2", { 1.6, 1, 0 }, MASHR, 2)
        activate("m")
        local AV = view("player1")
        AV.code("e1")
        AV.code("e2")
        local w = AV.defeat_worth("e1").worth
        State.players.player1.mastery = 40 - w - 1 -- one defeat short, two enough
        State.players.player2.mastery = 0
        local ids = { "e1", "e2", "m" }
        local plan = AV.attack_plan("m", "e1")
        assert.are.equal(2, plan.n, "PRECONDITION: two attacks on E1 alone")
        local one = {}
        for k, v in pairs(plan) do
            one[k] = v
        end
        one.n = 1
        local k1 = AV.swings_kill(AV.plan_swings("m", "e1", one), 2)
        local k2 = AV.swings_kill(AV.plan_swings("m", "e1", plan), 2)
        assert.are_not.equal(
            AV.kill_band(AV.pct_n(k1)),
            AV.kill_band(AV.pct_n(k2)),
            "PRECONDITION: the two figures differ"
        )
        local wd = AV.win_defeats("player1", ids)
        assert.is_table(wd, "a win-by-defeats line")
        local t = wd.text
        assert.truthy(t:find("both by M1", 1, true), t)
        assert.truthy(t:find(string.format("E1 kill ~%d%% by M1", AV.kill_band(AV.pct_n(k1))), 1, true), t)
    end)
end)

-- =====================================================================
-- E18 (g015p2 R6 line 155): "target M3 (Deadeye Archer) (M3 is defeated (+3 to the enemy); hits E3 3, E7 3)", then
-- "enemy mastery 42/40" (it was at 39): no word that the sacrifice hands the enemy the win, and no stop. Corpse
-- Explosion: "... That ally is defeated." Rules 10: 40 or more and strictly ahead at the end of the End Phase wins.
-- =====================================================================
describe("S311 E18: an own defeat that takes the enemy to its win is said and is harm", function()
    before_each(fresh)
    after_each(teardown)

    local function board(opp_m)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("m")
        local AV = view("player1")
        local worth = Combat.defeat_mastery(MASHR)
        State.players.player1.mastery = 30
        State.players.player2.mastery = opp_m(worth)
        return AV, worth
    end

    it("E18. the anchor's worth takes the enemy to 40 and ahead: the totals and harm", function()
        local AV, worth = board(function(w)
            return 40 - w + 1
        end)
        local f = AV.area_facts("player1", "Corpse Explosion", "m")
        assert.is_table(f)
        local o = 40 - worth + 1
        assert.truthy(
            f.text:find(string.format("the enemy %d -> %d: 40 or more and ahead of your 30", o, o + worth), 1, true),
            f.text
        )
        assert.is_true(f.harm, AV.json(f))
    end)

    it("E18 control. far from its win: no totals, no harm", function()
        local AV = board(function()
            return 10
        end)
        local f = AV.area_facts("player1", "Corpse Explosion", "m")
        assert.is_nil(f.text:find("40 or more", 1, true), f.text)
        assert.is_nil(f.harm, AV.json(f))
    end)
end)

-- =====================================================================
-- E9 (g020p1 R4 line 103, g005p2 R2 line 59): "'move toward husk_5 all': move 2 of 2 ... (where it stands now: kill
-- 82% next round ...)": the later leg is judged from the earlier leg's end (S294 `from`), so "now" named that point.
-- =====================================================================
describe("S311 E9: a later leg's exposure stop names the earlier leg's end, not 'where it stands now'", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 3, 1, 4 }, MASHR, 1)
        card_unit("e", "player2", { 12, 1, 12 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.exposure = function(_, x)
            if x then
                return { hp = 1, now = { pkill = 0.8, mean = 5 }, text = "EXPOSURE M1 at (5,5): ..." }
            end
            return { hp = 1, now = { pkill = 0.1, mean = 0.5 }, text = "EXPOSURE M1: ..." }
        end
        return AV
    end

    it("E9. from_leg: 'after the earlier move (at (3,4))'", function()
        local AV = board()
        local st = AV.exposure_stop("m", { 5, 1.1, 5 }, 0, { kind = "move", from_leg = true })
        assert.is_table(st)
        assert.truthy(st.text:find("(after the earlier move, at (3,4): kill 10% this round", 1, true), st.text)
        assert.is_nil(st.text:find("where it stands now", 1, true), st.text)
    end)

    it("E9 control. a first move keeps 'where it stands now'", function()
        local AV = board()
        local st = AV.exposure_stop("m", { 5, 1.1, 5 }, 0, { kind = "move" })
        assert.truthy(st.text:find("(where it stands now: kill 10% this round", 1, true), st.text)
    end)
end)

-- =====================================================================
-- E23 (prev g017p1 lines 75, 82, 84, enemy hand 0): "COULD with ... Adrenaline Rush (seen played: discard)": a spell
-- seen played can be cast again only from the hand; with no card in hand none can be cast this round.
-- =====================================================================
describe("S311 E23: a seen-played spell needs a card in the enemy's hand", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hand)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        activate("m")
        State.players.player2.discard = { "Liastrum Stride", "Valorous Command" }
        State.players.player2.hand = hand
        return view("player1")
    end

    local function names(list)
        local t = {}
        for _, x in ipairs(list) do
            t[#t + 1] = tostring(x.name)
        end
        return table.concat(t, " | ")
    end

    it("E23 control. a card in hand: the seen-played move spell and grant are conditions", function()
        local AV = board({ "Healing Light" })
        assert.truthy(names(AV.exposure_conds("player2")):find("Liastrum Stride", 1, true))
        assert.truthy(names(AV.public_grants("player2")):find("Valorous Command", 1, true))
    end)

    it("E23. an empty hand: neither", function()
        local AV = board({})
        local c = names(AV.exposure_conds("player2"))
        assert.is_nil(c:find("Liastrum Stride", 1, true), c)
        local g = names(AV.public_grants("player2"))
        assert.is_nil(g:find("Valorous Command", 1, true), g)
    end)
end)

-- =====================================================================
-- L5 (g010p2 l.178): the Necrophage INFO read "This unit gains all the abilities of the banished unit until the end of
-- its" (AB.skill_text cut at 150 characters); the pilots then took skills that ended with the activation.
-- =====================================================================
describe("S311 L5: the Necrophage INFO carries the whole skill text", function()
    before_each(fresh)
    after_each(teardown)

    it("L5. 'until the end of its activation.' is in the INFO", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Barrow Defiler")
        local AV = view("player1")
        local info = AV.CHOICE_INFO.necrophage({ pk = "player1" }, {}, { unit_id = "m" })
        assert.truthy(info:find("until the end of its activation.", 1, true), info)
    end)
end)

-- =====================================================================
-- L6 (g001p2 l.104): the Death's Whisper prompt never named the card it shows (only "ABOUT <card>: [skills]").
-- Death's Whisper: "Whenever a unit within 6 inches of this unit is defeated, look at the top card of your deck. You
-- may place it on the bottom of your deck."
-- =====================================================================
describe("S311 L6: the Death's Whisper INFO names the top card and the unit", function()
    before_each(fresh)
    after_each(teardown)

    it("L6. 'the top card of your deck: Mashr (unit)' and the bearer", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Epitaph Librarian")
        local AV = view("player1")
        local d = { type = "deaths_whisper", player_key = "player1", context = { card = MASHR } }
        local info = info_of(AV, d)
        assert.truthy(info:find("the top card of your deck: Mashr (unit)", 1, true), info)
        assert.truthy(info:find("DEATH'S WHISPER (your M1 (Epitaph Librarian))", 1, true), info)
    end)
end)

-- =====================================================================
-- L10 (g004p2 l.201): "GONE (defeated or removed): M8" and in the same reply "ACTIVE M8 ap 1 spd 4: E5 0.8" attack
-- now" while M8's defeat was resolving (a Death's Whisper prompt inside it).
-- =====================================================================
describe("S311 L10: no ACTIVE block for an active unit whose defeat is resolving", function()
    before_each(fresh)
    after_each(teardown)

    it("L10. _defeating (no Last Wail): no v.active; standing: v.active", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        activate("m")
        local AV = view("player1")
        local v = AV.view("m")
        assert.is_table(v.active, "PRECONDITION: the active block")
        State.units.m._defeating = true
        State.units.m.health = 0
        AV._rc = {}
        local v2 = AV.view("m")
        assert.is_nil(v2.active, AV.json(v2.active))
    end)
end)

-- =====================================================================
-- L4 (g000p2 l.209, g002p1 l.94/99/106): "DECISION #104 ability_choice unit M6 / SALVAGE THE FLESH (M6 (...))" with
-- M4 active, and options "Jonru's Collector (9/12) | Jonru's Collector (10/12)" with no codes. The engine names the
-- most wounded ally as the prompt's unit (its default); the options are allies by id.
-- =====================================================================
describe("S311 L4: Salvage the Flesh names no subject unit and codes each ally option", function()
    before_each(fresh)
    after_each(teardown)

    it("L4. the INFO has no unit subject; each row and label carries the ally's code", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("b", "player1", { 3, 1, 0 }, MASHR, 4)
        card_unit("c", "player1", { 6, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.code("c")
        AV.code("a")
        AV.code("b")
        activate("c")
        local d = {
            type = "ability_choice",
            player_key = "player1",
            unit_id = "a",
            context = {
                unit_id = "a",
                source = "Salvage the Flesh",
                card_name = "Malwat Cauldron",
                text = "Salvage the Flesh: you banished 1 card(s); an ally you own recovers 2 health.",
                options = { { key = "a", label = "Mashr (3/6)" }, { key = "b", label = "Mashr (4/6)" } },
                default = "a",
            },
        }
        local info = AV.CHOICE_INFO.ability_choice({ pk = "player1" }, d, d.context)
        assert.truthy(info:find("SALVAGE THE FLESH (Malwat Cauldron)", 1, true), info)
        assert.is_nil(info:find("SALVAGE THE FLESH (M2", 1, true), info)
        assert.truthy(info:find("M2 Mashr (3/6) / M3 Mashr (4/6)", 1, true), info)
        local rows = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        local labels = {}
        for _, o in ipairs(rows) do
            labels[#labels + 1] = tostring(o.label)
        end
        local s = table.concat(labels, " | ")
        assert.truthy(s:find("M2 Mashr (3/6)", 1, true), s)
        assert.truthy(s:find("M3 Mashr (4/6)", 1, true), s)
    end)
end)

-- =====================================================================
-- L8 (g012p1 l.117): "[OPP] action_choose_action -> relic everkeep Reaper's Edge" / "[OPP] everkeep_reliquary ->
-- answered" while the claim was Martyr's Vexillum: the menu row's tail is the bot heuristic's own pick (S270), and the
-- face-up display claim had no words.
-- =====================================================================
describe("S311 L8: the opponent's Everkeep lines name the relic really claimed", function()
    before_each(fresh)
    after_each(teardown)

    it("L8. the menu line has no planned relic; the claim names the relic and the display", function()
        local AV = view("player1")
        local d1 = { type = "action_choose_action", player_key = "player2", context = {} }
        local w1 = AV.opp_answer_text(
            d1,
            "relic everkeep Reaper's Edge",
            { action = "relic", relic_button = "everkeep" },
            "relic everkeep Reaper's Edge"
        )
        assert.is_nil(tostring(w1):find("Reaper's Edge", 1, true), tostring(w1))
        assert.truthy(tostring(w1):find("Everkeep", 1, true), tostring(w1))
        local d2 = { type = "everkeep_reliquary", player_key = "player2", context = {} }
        local w2 = AV.opp_answer_text(d2, "answered", { relic_name = "Martyr's Vexillum" }, "answered")
        assert.truthy(tostring(w2):find("claims Martyr's Vexillum from the relic display", 1, true), tostring(w2))
    end)
end)

-- =====================================================================
-- L31-Witchcraft (prev g000p1): the Trample Through preview omitted Witchcraft. Witchcraft: "During this unit's
-- activation, whenever a unit suffers damage from a spell you play, it suffers 1 extra damage. While this unit's health
-- is lower than or equal to half its HP, increase that damage by 1." (engine: templates.lua witchcraft handler).
-- =====================================================================
describe("S311 L31: Witchcraft counts in the spell damage previews", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hp)
        card_unit("w", "player1", { 0, 1, 0 }, "Woe-Caster Shaman", hp)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("w")
        return view("player1")
    end

    it("L31. Witchcraft +1 (above half health)", function()
        local AV = board(nil)
        local lv, by, name = AV.empower_now("player1")
        assert.are.equal(1, lv)
        assert.are.equal("w", by)
        local got, _, of = AV.spell_damage_empowered("e", 2, lv, by, name)
        assert.are.equal(3, got)
        assert.truthy(of:find("Witchcraft", 1, true), of)
    end)

    it("L31. Witchcraft +2 at half health or lower", function()
        local max = Bridge._map_card_stats(CARD_DB["Woe-Caster Shaman"]).hp
        local AV = board(math.floor(max / 2))
        local lv = AV.empower_now("player1")
        assert.are.equal(2, lv)
    end)
end)

-- =====================================================================
-- H6b, the Lua half (g008p2 R1 l30): 'move toward husk_N all' took the husks line's route through Hazardous 3 and
-- printed only "WARNING: M2 crosses Hazardous 3"; M2 lost 3 hp. The toward-all reply carried no `hazard` / `hp` for
-- its first leg (the single move's check_move reply does), so the once-a-round Hazardous stop never ran.
-- =====================================================================
describe("S311 H6b: 'move toward ... all' carries its first leg's Hazardous damage and the hp", function()
    before_each(fresh)
    after_each(teardown)

    local function board(dmg)
        State.husks = { husk_1 = { position = { 0, 1, 9 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward_all = function()
            return {
                legs = { { x = 0, z = 4, moved = 4, left = 4.2 }, { x = 0, z = 7.7, moved = 3.7, left = 0 } },
                x = 0,
                z = 7.7,
                left = 0,
                moves = 2,
                moves_left = 0,
            }
        end
        AV.husk_reach = function()
            return nil
        end
        stub(Bot, "hazard_cost", function(_, _, _, dest)
            if dest and dest[3] and math.abs(dest[3] - 4) < 0.01 then
                return dmg, 0
            end
            return 0, 0
        end)
        return AV
    end

    it("H6b. the first leg crosses Hazardous 3: hazard 3 and hp on the reply", function()
        local AV = board(3)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.are.equal(3, res.hazard, AV.json(res))
        assert.are.equal(State.units.m.health, res.hp)
    end)

    it("H6b control. a dry first leg: no hazard", function()
        local AV = board(0)
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_nil(res.hazard, AV.json(res))
    end)
end)

-- =====================================================================
-- E10 (g018p1 R1-R7 lines 50-51, g023p1): SPELLS IN HAND "E1 (hp 5): Liastrum Discharge 2 + Twin Flames 2 = 4 (1
-- short)": the conditional damage was read at its base, and an own Empower Spell unit still to activate was not said.
-- Liastrum Discharge: "Deal 2 damage ... If a hit was scored against it during this activation, deal 4 damage
-- instead." Empower Spell: +N to spell damage during the bearer's own activation.
-- =====================================================================
describe("S311 E10: SPELLS IN HAND reads the conditional damage and names a later Empower", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 3 }, MASHR, 4)
        activate("m")
        State.players.player1.hand = { "Liastrum Discharge" }
        return view("player1")
    end

    it("E10a. a hit scored on it this activation: Discharge 4, a kill", function()
        local AV = board()
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil), "PRECONDITION: no kill at the base 2")
        State.current_activation.hits_scored_against = { e = 1 }
        local rows = AV.spell_sums("player1", { "e", "m" }, nil)
        assert.is_table(rows[1], "a row")
        assert.truthy(rows[1].text:find("Liastrum Discharge 4", 1, true), rows[1].text)
        assert.is_true(rows[1].kill)
    end)

    it("E10b. an own Empower Spell unit still to activate is named beside the sum", function()
        local AV = board()
        card_unit("s", "player1", { -6, 1, -6 }, "Conclave Scholar")
        State.units.e.health = 3
        local rows = AV.spell_sums("player1", { "e", "m", "s" }, { me = { need = 1 } })
        assert.is_table(rows[1], "a row (its defeat meets the need)")
        local want = "in " .. AV.code("s") .. "'s activation (Empower Spell"
        assert.truthy(rows[1].text:find(want, 1, true), rows[1].text)
    end)
end)

-- =====================================================================
-- H8 (g016p1 R1 l58, g004p1 R1 l35/l40): "no route reaches it from here ... the goal has free end points", while a
-- menu move (or a Dreadful Command move) to a nearby point found a route on from there: the route lattice missed a
-- narrow gap from where the unit stands, and the only rescue tried the straight-line point.
-- =====================================================================
describe("S311 H8: no route from where it stands: a route on from one of the move's own legal points", function()
    before_each(fresh)
    after_each(teardown)

    local function board(route_anywhere)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward_straight = function()
            return { error = "no legal point toward it", moved = 0 }
        end
        AV.own_blockers = function()
            return nil
        end
        AV.route = function(uid)
            local p = State.units[uid].position
            if route_anywhere and (math.abs(p[1]) + math.abs(p[3])) > 0.5 then
                return { len = 9 }
            end
            return nil, "no path", true
        end
        return AV
    end

    it("H8. a legal point of this move has a route on: the move goes there", function()
        local AV = board(true)
        local res = AV._toward_raw("m", 0, 14, nil, 1)
        assert.is_nil(res.no_closer, AV.json(res))
        assert.is_number(res.x, AV.json(res))
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    it("H8 control. no route from anywhere: no route reaches it", function()
        local AV = board(false)
        local res = AV._toward_raw("m", 0, 14, nil, 1)
        assert.is_true(res.no_closer, AV.json(res))
    end)
end)

-- =====================================================================
-- L21 (triage6 LOW): the granted-action INFO said "this grant also takes a shift" and then the generic "a grant worded
-- 'an action that costs up to 2 AP' ... may charge or shift, any other grant may not" beside it.
-- =====================================================================
describe("S311 L21: the generic charge-or-shift sentence only when the grant lists neither", function()
    before_each(fresh)
    after_each(teardown)

    local function info(ctx_extra)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        local AV = view("player1")
        local ctx = { unit_id = "m", ap_budget = 2 }
        for k, v in pairs(ctx_extra) do
            ctx[k] = v
        end
        local d = { type = "action_granted_ap_choose", player_key = "player1", unit_id = "m", context = ctx }
        return info_of(AV, d)
    end

    it("L21. a shift listed: no generic sentence", function()
        local s = info({ can_shift = true })
        assert.truthy(s:find("this grant also takes a shift", 1, true), s)
        assert.is_nil(s:find("any other grant may not", 1, true), s)
    end)

    it("L21 control. neither listed: the generic sentence", function()
        local s = info({})
        assert.truthy(s:find("any other grant may not", 1, true), s)
    end)
end)

-- =====================================================================
-- R19 (prev g016p1 l55): `rules Bombardment` printed "(skill, cost 0 AP)" from SKILL_DB; the engine charges 1
-- (APSkills.DEFINITIONS["Bombardment"].ap_cost = 1; decisions.md: a skill with no stated cost costs 1 AP).
-- =====================================================================
describe("S311 R19: the card query's skill cost is the engine's", function()
    before_each(fresh)
    after_each(teardown)

    it("R19. Bombardment costs 1 AP; a passive keeps its 0", function()
        local AV = view("player1")
        assert.are.equal("1 AP", AV.query({ op = "card", name = "Bombardment" }).cost)
        assert.are.equal("0 AP", AV.query({ op = "card", name = "Necrophage" }).cost)
    end)
end)

-- =====================================================================
-- E11 (g020p2 R6/R7 lines 101, 103): "!!! ONE DEFEAT TAKES THE ENEMY TO 40 ...; attackable this round: none": an alarm
-- with no attacker this round (it came back when an attacker appeared, line 106).
-- =====================================================================
describe("S311 E11: ONE DEFEAT with nobody to attack this round is a plain fact, not an alarm", function()
    before_each(fresh)
    after_each(teardown)

    local function race(exhausted)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        State.units.e.exhausted = exhausted or nil
        activate("m")
        State.players.player1.mastery = 12
        State.players.player2.mastery = 40 - Combat.defeat_mastery(MASHR)
        local AV = view("player1")
        return AV.race("player1", { "e", "m" }, {}), AV
    end

    it("E11. attackable this round: none: no '!!!' and no alarm entry", function()
        local r = race(true)
        local t = r.me.one_defeat and r.me.one_defeat.text
        assert.is_string(t)
        assert.truthy(t:find("attackable this round: none", 1, true), t)
        assert.is_nil(t:find("!!!", 1, true), t)
        assert.is_nil(r.me.alarm and r.me.alarm.one_defeat)
    end)

    it("E11 control. an attacker this round: the alarm", function()
        local r = race(false)
        local t = r.me.one_defeat and r.me.one_defeat.text
        assert.truthy(t:find("^!!! ONE DEFEAT"), t)
    end)
end)

-- =====================================================================
-- H14 (g013p1 R1/R3): "COULD with Dreadful Command" with no word of its trigger. Dreadful Command: "During an ally's
-- activation, whenever you play a damage-dealing spell, a non-Seeker, Fallen ally you own may perform an attack or a
-- move after that spell resolves".
-- =====================================================================
describe("S311 H14: a COULD line names Dreadful Command's trigger", function()
    before_each(fresh)
    after_each(teardown)

    it("H14. the condition beside the grant's name", function()
        local AV = view("player1")
        local w = AV.EXT_WHEN["Dreadful Command"]
        assert.truthy(w and w:find("damage-dealing spell", 1, true), tostring(w))
    end)
end)

-- =====================================================================
-- R3a, the view half (g018p2 R7; engine fix S312 R3a): Guardian's Aegis ("Resistance 1 skill is active for this unit
-- and all nearby allies") does not stack on the unit's own Resistance (game_rules.md: "If a unit has the same ability
-- twice ...: only the instance with the highest modifier applies"), and two bearers give it once. The view's
-- modifier list and its activation-damage reading agreed with the old engine.
-- =====================================================================
describe("S311 R3a: the view's Guardian's Aegis follows the highest-instance rule", function()
    before_each(fresh)
    after_each(teardown)

    local function applied(mods)
        local t = {}
        for _, m in ipairs(mods) do
            if m.applied and m.name:find("^Guardian's Aegis") then
                t[#t + 1] = m.name
            end
        end
        return t
    end

    it("R3a. own Resistance 1: the aura is listed as not applied", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("s", "player1", { 2.4, 1, 0 }, "Akhenzan Shieldmage")
        assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
        local AV = view("player2")
        local mods = AV.damage_mods("s")
        assert.are.equal(0, #applied(mods), AV.json(mods))
        assert.truthy(AV.json(mods):find("Guardian's Aegis", 1, true), AV.json(mods))
    end)

    it("R3a. no own Resistance, two bearers: one aura applied", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("h", "player1", { 4.8, 1, 0 }, "Boneclaw Raider")
        card_unit("n", "player1", { 2.4, 1, 0 }, "Boneclaw Raider")
        assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
        assert.is_true((EffectRegistry.equip_attachment("h", "Guardian's Aegis")))
        local AV = view("player2")
        assert.are.equal(1, #applied(AV.damage_mods("n")), AV.json(AV.damage_mods("n")))
    end)
end)
