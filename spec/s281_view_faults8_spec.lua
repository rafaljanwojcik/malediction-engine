-- S281: the faults of the Griza baseline on the fixed build (run 7, b7p: Griza vs the Normal bot's Polinore; the later
-- reports b9p_s16 / l9p_s16; docs/dev/agent_bridge.md "The faults of the Griza baseline on the fixed build
-- (2026-12-22)"): the items whose fix is in lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row; decisions are
-- the engine's own or built with the fields its raiser sets. Positions: F4 (b7p_s7 R8), gap 11 (b7p_s6 R4) and gap 26
-- (b7p_s3 R7) start from the recorded positions (attachments mostly left out; a rim set on purpose is said where it
-- is); F6, F16, gap 3a, gap 14, item a and the controls stand on invented positions. A line of effect a case needs
-- blocked is stubbed (Movement.unit_point_in_loe), not built from terrain. The Python halves: scripts/agent_bridge/
-- tests/test_faults8.py.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MAULER = "Cabra Mauler"
local GRIZA = "Griza, Lingering Wound" -- Soul Sacrifice, Spirit Master
local GREED = "Tragedy of Greed"
local DEFILER = "Barrow Defiler"
local SCHOLAR = "Conclave Scholar"
local WEAVER = "Momentum Weaver" -- a shooter (rng 10)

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
        State.players[pk].echo = 10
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
    State.deploy_state = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    Engagement.update()
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV._exp_cache = nil
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function window(unit_id)
    return {
        type = "proactive_swift_window",
        player_key = "player1",
        context = { unit_id = unit_id, available_swifts = { "Somber Surrender" } },
    }
end

-- =========================================================================
describe("S281 F4: the quiet-point guard wakes for a hit or low Seeker or carrier, enemy activation", function()
    before_each(fresh)
    after_each(teardown)

    -- b7p_s7 R8 (decisions 217-220): Griza (13.1,13.7) at 9/14, then 6, then 3, with Somber Surrender passed at every
    -- quiet point; Conclave Scholar 14 (10.761,6.994) shot her for 3, then Momentum Weaver 5 (7.466,4.146) was next.
    -- The recorded positions and cards (attachments left out: Boots of Celerity, Tear of Gold, Everlasting Heart).
    local function r8(griza_hp, active)
        card_unit("G", "player1", { 13.1, 1, 13.7 }, GRIZA, griza_hp)
        card_unit("S14", "player2", { 10.761, 1, 6.994 }, SCHOLAR)
        card_unit("W5", "player2", { 7.466, 1, 4.146 }, WEAVER)
        card_unit("S13", "player2", { 5.659, 1, 10.354 }, SCHOLAR)
        State.units[active].exhausted = true
        State.current_activation = { unit_id = active, ap_remaining = 2, ap = 2 }
        State.players.player1.hand = { "Somber Surrender" }
    end

    local function kill_of(AV, eid, uid)
        local plan = AV.attack_plan(eid, uid)
        assert.truthy(plan, "PRECONDITION: " .. eid .. " can attack " .. uid)
        local pr = AV.profile_at(eid, uid, plan)
        return AV.swings_kill(AV.plan_swings(eid, uid, plan, pr), State.units[uid].health)
    end

    -- damage dealt through the engine's own pipeline while `by` is the active unit (the view's damage record)
    local function hit(AV, uid, n, ctx)
        AV.attack_watch_ensure()
        Combat.apply_damage(uid, n, ctx)
    end

    it("F4. b7p_s7 R8 decision 217: Griza at 9/14, not hit this activation, under the 10% bar: no stake", function()
        r8(9, "S14")
        local AV = view("player1")
        assert.truthy(kill_of(AV, "S14", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        assert.is_nil(AV.quiet_guard(window("S14")))
    end)

    it("F4. b7p_s7 R8 decision 218: Griza lost 3 to the unit activating: at stake under the bar", function()
        r8(9, "S14")
        local AV = view("player1")
        hit(AV, "G", 3, { source = "attack", source_unit_id = "S14" })
        assert.are.equal(6, State.units.G.health, "PRECONDITION: the hit landed")
        assert.truthy(kill_of(AV, "S14", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: still under 10%")
        local qg = AV.quiet_guard(window("S14"))
        assert.truthy(qg, "a Seeker hit this activation is no stake")
        assert.are.same({ AV.code("G") }, qg.units)
        assert.is_true(qg.carrier_seeker)
        assert.truthy(
            qg.text:find(
                AV.code("G") .. " (Seeker, hp 6) lost 3 health this activation; can be attacked by " .. AV.code("S14"),
                1,
                true
            ),
            qg.text
        )
    end)

    it("F4. b7p_s7 R8 decision 216: Griza 13 -> 9 by Polinore (above half): at stake, its attack listed", function()
        r8(13, "S14")
        card_unit("P4", "player2", { 6.772, 1, -0.496 }, "Polinore, Prime Archivist")
        State.units.S14.exhausted = false
        State.units.P4.exhausted = true
        -- (its Hunter's Bow is left out: 2 AP, a move then the shot, as the reach check needs without it)
        State.current_activation = { unit_id = "P4", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        hit(AV, "G", 4, { source = "attack", source_unit_id = "P4" })
        assert.are.equal(9, State.units.G.health, "PRECONDITION: the hit landed")
        assert.truthy(kill_of(AV, "P4", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        local qg = AV.quiet_guard(window("P4"))
        assert.truthy(qg)
        assert.truthy(
            qg.text:find(
                AV.code("G") .. " (Seeker, hp 9) lost 4 health this activation; can be attacked by " .. AV.code("P4"),
                1,
                true
            ),
            qg.text
        )
    end)

    it("F4 control. a unit whose defeat takes the enemy to 40, at half health, keeps the 10% bar", function()
        -- (the half-health rule is the Seeker's and a carrier's only) an Akhenzan Shieldmage at 6/12 that a Conclave
        -- Scholar's one shot (3) cannot defeat
        card_unit("K", "player1", { 0, 1, 0 }, "Akhenzan Shieldmage", 6)
        card_unit("E", "player2", { 10, 1, 0 }, SCHOLAR)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        State.players.player2.mastery = 40 - Combat.defeat_mastery("Akhenzan Shieldmage")
        local AV = view("player1")
        assert.truthy(State.units.K.health * 2 <= State.units.K.max_health, "PRECONDITION: half health")
        assert.truthy(kill_of(AV, "E", "K") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        assert.is_nil(AV.quiet_guard(window("E")))
    end)

    it("F4. l9p_s16: spell damage from a unit that cannot attack her is a stake too (any source)", function()
        r8(9, "S13")
        State.units.S13.position = { -14, 1, -14 }
        local AV = view("player1")
        assert.is_nil(AV.attack_plan("S13", "G"), "PRECONDITION: S13 cannot attack G")
        assert.is_nil(AV.quiet_guard(window("S13")), "PRECONDITION: no stake before the damage")
        hit(AV, "G", 2, { source = "spell", source_unit_id = "S13" })
        local hp = State.units.G.health
        assert.truthy(hp < 9, "PRECONDITION: the spell's damage landed")
        local qg = AV.quiet_guard(window("S13"))
        assert.truthy(qg, "spell damage this activation is no stake")
        local want = AV.code("G") .. " (Seeker, hp " .. hp .. ") lost " .. (9 - hp) .. " health this activation"
        assert.truthy(qg.text:find(want, 1, true), qg.text)
        assert.is_nil(qg.text:find("can be attacked", 1, true), qg.text)
    end)

    it("F4. damage in an earlier activation this round is not this activation's", function()
        r8(9, "S14")
        local AV = view("player1")
        hit(AV, "G", 1, { source = "attack", source_unit_id = "S14" })
        -- S14's activation ends; S13 activates (8/14: above half, not hit since)
        State.units.S13.exhausted = true
        State.current_activation = { unit_id = "S13", ap_remaining = 2, ap = 2 }
        assert.truthy(kill_of(AV, "S13", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        assert.is_nil(AV.quiet_guard(window("S13")))
    end)

    it("F4. b7p_s7 R8 decision 220 shape: at half health or less and the unit activating can attack it", function()
        r8(8, "S14")
        local AV = view("player1")
        assert.truthy(kill_of(AV, "S14", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10% at 8")
        assert.is_nil(AV.quiet_guard(window("S14")), "8/14 is above half")
        State.units.G.health = 7
        AV = view("player1")
        assert.truthy(kill_of(AV, "S14", "G") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10% at 7")
        local qg = AV.quiet_guard(window("S14"))
        assert.truthy(qg, "7/14 is half")
        assert.truthy(
            qg.text:find(AV.code("G") .. " (Seeker, hp 7) can be attacked by " .. AV.code("S14"), 1, true),
            qg.text
        )
        -- a low Seeker the unit activating cannot attack is none
        State.units.S14.position = { -14, 1, -14 }
        AV = view("player1")
        assert.is_nil(AV.quiet_guard(window("S14")))
    end)

    it("F4. never with no castable, payable swift, whatever was hit", function()
        r8(9, "S14")
        local AV = view("player1")
        hit(AV, "G", 3, { source = "attack", source_unit_id = "S14" })
        local d = window("S14")
        d.context.available_swifts = {}
        assert.is_nil(AV.quiet_guard(d))
    end)

    it("F4 control. a unit whose defeat takes the enemy to 40 keeps the 10% bar", function()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        State.players.player2.mastery = 40 - Combat.defeat_mastery(MAULER)
        local AV = view("player1")
        assert.is_nil(AV.quiet_guard(window("E")))
        -- hit this activation: still the bar (the damage rule is the Seeker's and a carrier's only)
        AV.attack_watch_ensure()
        Combat.apply_damage("K", 1, { source = "attack", source_unit_id = "E" })
        assert.truthy(AV.lost_this_activation("K") > 0, "PRECONDITION: the hit is recorded")
        assert.truthy(kill_of(AV, "E", "K") < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        assert.is_nil(AV.quiet_guard(window("E")))
    end)

    it("F4 own activation: the enemies still to act together at 10% or more this round", function()
        -- hp 9: each Mauler alone kills 0.25% (under the bar), the two together 80% this round (measured)
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA, 9)
        card_unit("F", "player2", { 1.6, 1, 0 }, MAULER)
        card_unit("H", "player2", { -1.6, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "G", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        local x = AV.exposure("G")
        local now = x and x.now and x.now.pkill or 0
        assert.truthy(now >= AV.EXPOSURE_STOP_KILL, "PRECONDITION: summed " .. tostring(now))
        local qg = AV.quiet_guard(window("G"))
        assert.truthy(qg, "summed " .. tostring(now))
        assert.truthy(qg.text:find("this round", 1, true), qg.text)
        -- a full-health Seeker one Mauler alone can barely scratch: no stake in the seat's own activation
        fresh()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("F", "player2", { 1.6, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "G", ap_remaining = 2, ap = 2 }
        AV = view("player1")
        local x2 = AV.exposure("G")
        assert.truthy((x2 and x2.now and x2.now.pkill or 0) < AV.EXPOSURE_STOP_KILL, "PRECONDITION: under 10%")
        assert.is_nil(AV.quiet_guard(window("G")))
    end)
end)

-- =========================================================================
describe("S281 F6: the ranged reach of an exhausted shooter", function()
    before_each(fresh)
    after_each(teardown)

    it("F6. b7p_s7: an activated enemy shooter is sent `exhausted` (core.py says it has no move)", function()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("E", "player2", { 12, 1, 0 }, WEAVER)
        card_unit("F", "player2", { -12, 1, 0 }, WEAVER)
        State.units.E.exhausted = true
        local AV = view("player1")
        local res = AV.threats()
        local by = {}
        for _, e in ipairs(res.ranged_reach or {}) do
            by[e.id] = e
        end
        local e, f = by[AV.code("E")], by[AV.code("F")]
        assert.is_table(e, AV.json(res.ranged_reach or {}))
        assert.is_true(e.exhausted)
        assert.are.equal(e.rng, e.move_reach)
        assert.is_nil(f.exhausted)
        assert.truthy(f.move_reach > f.rng)
    end)

    it("F6. (review L15) the shooter activating now is exhausted by the engine, yet can still move first", function()
        -- the engine exhausts a unit at its activation START; with 2 AP left it can move, then shoot: not "exhausted:
        -- no move this round" (core.py's label), its reach after one move instead; with 1 AP left, no move first
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("E", "player2", { 12, 1, 0 }, WEAVER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap = 2, ap_remaining = 2 }
        local AV = view("player1")
        local function row()
            for _, e in ipairs(AV.threats().ranged_reach or {}) do
                if e.id == AV.code("E") then
                    return e
                end
            end
        end
        local e = row()
        assert.is_table(e)
        assert.is_nil(e.exhausted, AV.json(e))
        assert.truthy(e.move_reach > e.rng, AV.json(e))
        State.current_activation.ap = 1
        State.current_activation.ap_remaining = 1
        e = row()
        assert.is_nil(e.exhausted, AV.json(e))
        assert.are.equal(e.rng, e.move_reach, AV.json(e))
    end)
end)

-- =========================================================================
describe("S281 gap 3a: the unit active now says whether it has played its channel", function()
    before_each(fresh)
    after_each(teardown)

    it("gap 3a fix round. the active enemy unit's row carries channel_played (core.py counts its channel)", function()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("E", "player2", { 8, 1, 0 }, SCHOLAR)
        card_unit("F", "player2", { -8, 1, 0 }, SCHOLAR)
        -- the engine's activation record (Actions._begin_activation_commit: channel_played starts false)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap = 2, ap_remaining = 2, channel_played = false }
        local AV = view("player1")
        local function rows()
            local by = {}
            for _, r in ipairs(AV.view(nil, false).units) do
                by[r.id] = r
            end
            return by
        end
        local r = rows()
        assert.is_true(r[AV.code("E")].active)
        assert.is_false(r[AV.code("E")].channel_played)
        assert.is_nil(r[AV.code("F")].channel_played)
        assert.is_nil(r[AV.code("G")].channel_played)
        State.current_activation.channel_played = true
        assert.is_true(rows()[AV.code("E")].channel_played)
    end)
end)

-- =========================================================================
describe("S281 F16: a goal whose base crosses the board edge", function()
    before_each(fresh)
    after_each(teardown)

    it("F16. b7p_s5: 'move toward 11,14' for a flyer at (13,10): the goal point, not a blocked line", function()
        -- (the recorded base was 1.2"; this fixture's standee-less base is 0.8": the goal is set 0.5" nearer the edge)
        card_unit("m", "player1", { 13, 1, 10 }, DEFILER)
        local AV = view("player1")
        local r = AV.toward_straight("m", 11, 14.5)
        local base = AV.num(math.floor(Movement.base_radius_of(State.units.m) * 10 + 0.5) / 10)
        assert.are.equal(
            "the goal point puts the base over the board edge (base " .. base .. '")',
            r.stopped,
            AV.json(r)
        )
    end)

    it("F16 control. a point short of the goal behind a unit is still a blocked straight line", function()
        card_unit("m", "player1", { 0, 1, 0 }, DEFILER)
        card_unit("o", "player1", { 0, 1, 3 }, MAULER)
        local AV = view("player1")
        local r = AV.toward_straight("m", 0, 4)
        assert.truthy(tostring(r.stopped or r.error):find("the straight line is blocked", 1, true), AV.json(r))
    end)
end)

-- =========================================================================
describe("S281 gap 11: the HUSKS line's nearest own unit just outside deny range", function()
    before_each(fresh)
    after_each(teardown)

    local function husk_at(x, z)
        State.husks = { husk_6 = { position = { x, 1, z }, active = true } }
    end

    -- b7p_s6 R4 (decision 106): husk_6 at (-5.05,3.195), the seat's Brighthold Custodian due west of it (-7.132,3.195)
    -- and Epher, the Setting Sun at (-7.004,5.162); the rims below are set on that line (this fixture's bases are not
    -- the recorded standees')
    local HX, HZ = -5.05, 3.195
    local CUSTODIAN, EPHER = "Brighthold Custodian", "Epher, the Setting Sun"
    local function west_of_husk(id, card, rim, dz)
        card_unit(id, "player1", { 0, 1, 0 }, card)
        local r = Movement.base_radius_of(State.units[id]) + Endgame.husk_radius(nil)
        State.units[id].position = { HX - r - rim, 1, HZ + (dz or 0) }
    end
    local function no_loe_for(id)
        local real = Movement.unit_point_in_loe
        stub(Movement, "unit_point_in_loe", function(uid, ...)
            if uid == id then
                return false
            end
            return real(uid, ...)
        end)
    end

    it("gap 11. b7p_s6: 'nearest: you 1\"' at 1.04\" rim to rim: the hundredths and 'denies nothing'", function()
        husk_at(HX, HZ)
        west_of_husk("c", CUSTODIAN, 1.04)
        card_unit("e", "player2", { HX + 2, 1, HZ }, MAULER)
        local AV = view("player1")
        local v = AV.view(nil, false)
        local h = v.husks[1]
        assert.are.equal(1.04, h.mine_rim, AV.json(h))
        assert.are.equal('not within 1": denies nothing', h.mine_note)
    end)

    it('gap 11. within 1" but no line of effect: "no line of effect: denies nothing"', function()
        husk_at(HX, HZ)
        west_of_husk("c", CUSTODIAN, 0.97)
        no_loe_for("c")
        local AV = view("player1")
        local h = AV.view(nil, false).husks[1]
        assert.are.equal(0.97, h.mine_rim, AV.json(h))
        assert.are.equal("no line of effect: denies nothing", h.mine_note)
    end)

    it('gap 11 nit. another unit of yours within 1" with line of effect denies it: no note', function()
        -- the nearest (0.97", no line of effect) denies nothing, Epher at 0.99" does
        husk_at(HX, HZ)
        west_of_husk("c", CUSTODIAN, 0.97)
        card_unit("p", "player1", { 0, 1, 0 }, EPHER)
        local rp = Movement.base_radius_of(State.units.p) + Endgame.husk_radius(nil) + 0.99
        State.units.p.position = { HX, 1, HZ + rp }
        no_loe_for("c")
        assert.is_true(Movement.is_within_position("p", { HX, 1, HZ }, 1, Endgame.husk_radius(nil)), "PRECONDITION")
        local AV = view("player1")
        local h = AV.view(nil, false).husks[1]
        assert.is_nil(h.mine_note, AV.json(h))
    end)

    it('gap 11 control. a unit within 1" carries no note, and a rim far from 1" stays a tenth', function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        local r = Movement.base_radius_of(State.units.m) + Endgame.husk_radius(nil)
        husk_at(r + 0.98, 0)
        local AV = view("player1")
        local h = AV.view(nil, false).husks[1]
        assert.is_nil(h.mine_note, AV.json(h))
        fresh()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        husk_at(r + 2.04, 0)
        AV = view("player1")
        h = AV.view(nil, false).husks[1]
        assert.is_nil(h.mine_note, AV.json(h))
        assert.are.equal(2, h.mine_rim)
    end)
end)

-- =========================================================================
describe("S281 gap 14: the swap source picker names the units it leaves out", function()
    before_each(fresh)
    after_each(teardown)

    it("gap 14. b7p_s4 s4:2190: an already swapped attachment's unit is named with the engine's reason", function()
        State.current_phase = "deploy"
        card_unit("a", "player1", { 0, 1, 0 }, MAULER)
        card_unit("b", "player1", { 1.7, 1, 0 }, MAULER)
        card_unit("c", "player1", { 0, 1, 1.7 }, MAULER)
        State.units.a.attachments = { "Feral Gauntlets" }
        State.units.b.attachments = { "Tear of Gold" }
        State.units.c.attachments = {}
        State.deploy_state = { swapped = { player1 = { [Phases._swap_ledger_key("a", 1)] = true }, player2 = {} } }
        local rows = Phases.swap_sources_verdict("player1")
        local ok_b = false
        for _, r in ipairs(rows) do
            ok_b = ok_b or (r.unit_id == "b" and r.status == "ok")
        end
        assert.is_true(ok_b, "PRECONDITION: b is offered")
        local AV = view("player1")
        local d = { type = "deploy_swap_source", player_key = "player1", context = { valid_targets = { "b" } } }
        local pi = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
        local info = type(pi) == "table" and table.concat(pi, "\n") or tostring(pi)
        local want = "NOT LISTED: " .. AV.code("a") .. " (already swapped Feral Gauntlets this deploy phase)"
        assert.truthy(info:find(want, 1, true), info)
        assert.truthy(info:find("each attachment may be swapped once per deploy phase", 1, true), info)
        -- a unit carrying nothing is no part of it
        assert.is_nil(info:find(AV.code("c") .. " (", 1, true), info)
    end)
end)

-- =========================================================================
describe("S281 gap 26: Pact of Demise's target says whether you can deny the husk it leaves", function()
    before_each(fresh)
    after_each(teardown)

    -- b7p_s3 R7 (decisions 171-173): Tragedy of Greed (1.03,5.994), engaged, cast Pact of Demise on the carrier
    -- Conclave Scholar 3 (2.783,7.176, Everlasting Heart); the seat's others: Brighthold Custodian 7 (-13.501,13.456)
    -- refreshed, Griza (-11,12) and Tragedy of the Wronged (-6.576,8.776) exhausted; the enemy's Conclave Scholar 16
    -- (6.225,9.526) free to reclaim. E1 reclaimed the husk for the final 41-33. Recorded positions and cards.
    local function s3()
        card_unit("a", "player1", { 1.03, 1, 5.994 }, GREED)
        card_unit("t", "player2", { 2.783, 1, 7.176 }, SCHOLAR)
        State.units.t.attachments = { "Everlasting Heart" }
        card_unit("r", "player2", { 6.225, 1, 9.526 }, SCHOLAR)
        card_unit("c", "player1", { -13.501, 1, 13.456 }, "Brighthold Custodian")
        card_unit("g", "player1", { -11, 1, 12 }, GRIZA)
        card_unit("w", "player1", { -6.576, 1, 8.776 }, "Tragedy of the Wronged")
        State.units.g.exhausted = true
        State.units.w.exhausted = true
        State.units.a.exhausted = true
        State.current_activation = { unit_id = "a", ap = 0, ap_remaining = 0 }
    end
    local function rim_from_t(id, rim)
        local r = Movement.base_radius_of(State.units[id]) + Endgame.husk_radius(nil)
        State.units[id].position = { 2.783 - r - rim, 1, 7.176 }
    end
    local function no_loe_for(id)
        local real = Movement.unit_point_in_loe
        stub(Movement, "unit_point_in_loe", function(uid, ...)
            if uid == id then
                return false
            end
            return real(uid, ...)
        end)
    end

    it("gap 26. b7p_s3 decision 171: nothing of yours can reach it: 'none of yours can deny it'", function()
        s3()
        local AV = view("player1")
        local t = AV.pact_reclaim_words("t", "player1")
        assert.truthy(t:find(AV.code("r"), 1, true), t)
        assert.truthy(t:find('none of yours can deny it (none within 1" of it now', 1, true), t)
    end)

    it("gap 26 control. a unit of yours with moves that reach it is named", function()
        s3()
        State.units.c.position = { -4, 1, 7.176 }
        local AV = view("player1")
        local t = AV.pact_reclaim_words("t", "player1")
        assert.truthy(t:find(AV.code("c") .. ' could still move within 1" of it to deny it', 1, true), t)
    end)

    it('gap 26. (review L10) an exhausted unit within 1" with no line of effect cannot move to deny it', function()
        s3()
        rim_from_t("w", 0.9)
        no_loe_for("w")
        local AV = view("player1")
        local t = AV.pact_reclaim_words("t", "player1")
        assert.is_nil(t:find(AV.code("w") .. " could still move", 1, true), t)
        assert.is_nil(t:find(AV.code("w") .. ' (within 1" now', 1, true), t)
        assert.truthy(
            t:find(
                "none of yours can deny it ("
                    .. AV.code("w")
                    .. ' within 1" of it with no line of effect and no move left)',
                1,
                true
            ),
            t
        )
    end)

    it('gap 26 nit. a unit with moves within 1" but no line of effect: it must move', function()
        s3()
        rim_from_t("c", 0.9)
        no_loe_for("c")
        local AV = view("player1")
        local t = AV.pact_reclaim_words("t", "player1")
        assert.truthy(
            t:find(AV.code("c") .. ' (within 1" now, no line of effect: it must move) could still move', 1, true),
            t
        )
    end)

    it("gap 26. (review L11) a unit acting through its Last Wail is removed before the End Phase: no denier", function()
        -- Griza casts the Pact through her Last Wail (one action, then removed); her moves would reach the husk
        s3()
        State.units.g.position = { -4, 1, 7.176 }
        State.units.g.exhausted = true
        Legacies._last_wail_active = true
        State.current_activation =
            { unit_id = "g", ap = 2, ap_remaining = 2, granted_actions = { { last_wail = true, unit_id = "g" } } }
        local AV = view("player1")
        assert.is_true(AV.last_wail_of("g"), "PRECONDITION: Griza acts through her Last Wail")
        local n = AV.moves_left("g")
        assert.truthy(n > 0, "PRECONDITION: moves left")
        local t = AV.pact_reclaim_words("t", "player1")
        assert.is_nil(t:find(AV.code("g") .. " ", 1, true), t)
        assert.truthy(t:find("none of yours can deny it", 1, true), t)
        Legacies._last_wail_active = false
    end)
end)

-- =========================================================================
describe("S281 item a: a channel left out after the activation's channel says the engine's reason", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "item a. b9p_s16 R3: the second Dilemma of Fate is 'already played a channel this activation', not echo",
        function()
            card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
            card_unit("e", "player2", { 10, 1, 0 }, MAULER)
            State.players.player1.echo = 0
            State.players.player1.hand = { "Dilemma of Fate" }
            Actions.begin_activation("g")
            State.current_activation.channel_played = true
            State.current_activation.channels_played_from_hand = 1
            local chk = Spells.can_play_spell("player1", "Dilemma of Fate")
            assert.are.equal(
                "already played a channel this activation",
                chk.reason,
                "PRECONDITION: the engine's refusal"
            )
            local AV = view("player1")
            local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "g" } }
            State.pending_decision = d
            AV.options({ pk = "player1", kind = "decision", decision = d })
            local g = AV.json(AV.cur.gated or {})
            assert.truthy(g:find("already played a channel this activation", 1, true), g)
            assert.is_nil(g:find("echo 0", 1, true), g)
        end
    )

    it("item a. a channel the engine allows (Soul Sacrifice pays) with no target now: no echo price", function()
        -- (review L6) price 3 above echo 0, the engine says valid (health pays), not offered for want of a target:
        -- its own NOT OFFERED line (no_target), never "costs 3, echo 0"
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        State.players.player1.echo = 0
        State.players.player1.hand = { "Liastrum Discharge" }
        Actions.begin_activation("g")
        assert.is_true(Spells.can_play_spell("player1", "Liastrum Discharge").valid, "PRECONDITION: engine-valid")
        local AV = view("player1")
        assert.truthy(AV.spell_price("player1", "Liastrum Discharge") > 0, "PRECONDITION: a price above echo 0")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "g" } }
        State.pending_decision = d
        AV.options({ pk = "player1", kind = "decision", decision = d })
        local g = AV.json(AV.cur.gated or {})
        assert.is_nil(g:find("Liastrum Discharge", 1, true), g)
        assert.are.same({ "Liastrum Discharge" }, AV.cur.no_target)
    end)

    it("item a nit. the engine allows it and the menu still does not offer it: said in one line", function()
        card_unit("g", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER)
        State.players.player1.echo = 0
        State.players.player1.hand = { "Dilemma of Fate" }
        Actions.begin_activation("g")
        -- the menu's own check refuses it, the gate's later check allows it (a state that changed in between)
        local real = Spells.can_play_spell
        local n = 0
        stub(Spells, "can_play_spell", function(seat, card, ...)
            if card == "Dilemma of Fate" then
                n = n + 1
                if n == 1 then
                    return { valid = false, reason = "insufficient echo" }
                end
            end
            return real(seat, card, ...)
        end)
        local AV = view("player1")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "g" } }
        State.pending_decision = d
        AV.options({ pk = "player1", kind = "decision", decision = d })
        local g = AV.json(AV.cur.gated or {})
        assert.truthy(g:find("the engine allows it now, but this menu does not offer it", 1, true), g)
    end)

    it("item a control. no channel yet and no Soul Sacrifice bearer: the price against the echo", function()
        card_unit("k", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER)
        State.players.player1.echo = 0
        State.players.player1.hand = { "Dilemma of Fate" }
        Actions.begin_activation("k")
        local AV = view("player1")
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "k" } }
        State.pending_decision = d
        AV.options({ pk = "player1", kind = "decision", decision = d })
        local g = AV.json(AV.cur.gated or {})
        assert.truthy(g:find("costs 3", 1, true) and g:find("echo 0", 1, true), g)
    end)
end)
