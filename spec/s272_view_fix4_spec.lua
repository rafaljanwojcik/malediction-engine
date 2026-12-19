-- S272 fix round 4: view faults left open by the first builder (scratchpad fix4\\b2_view.txt items 2-6).
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S272_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, HP 6
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12, POW 4/2
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1
local CUSTODIAN = "Brighthold Custodian" -- Distract, DEF 11, HP 10
local GAUNTLETS = "Feral Gauntlets" -- Rend 3, Accuracy 2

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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function ids_sorted()
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    return ids
end

local function row_of(AV, a, t)
    for _, r in ipairs(AV.shot_rows("player1", ids_sorted())) do
        if r.unit == AV.code(a) and r.target == AV.code(t) then
            return r
        end
    end
    return nil
end

---A tall terrain obstacle (an octagon round (cx, cz), radius r): a recorded board's "tall @(x,z) rR".
local function tall(guid, cx, cz, r)
    local poly = {}
    for k = 0, 7 do
        local a = k * math.pi / 4
        poly[#poly + 1] = { cx + r * math.cos(a), cz + r * math.sin(a) }
    end
    Terrain.register_terrain({
        guid = guid,
        card_name = "S272 tall " .. guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local CLS = { "crit_hit", "hit", "graze", "crit_graze" }

---The kill chance of two swings of `pr` (the first at dmg, the second at dmg_next) on `hp`, Rend `rend` paid on the
---second hit (both swings hits or critical hits): enumerated, independent of the view's dynamic programs.
local function two_swings_kill(pr, hp, rend)
    local k = 0
    for _, c1 in ipairs(CLS) do
        local p1 = pr.p[c1] or 0
        local d1 = pr.dmg[c1] or 0
        if d1 >= hp then
            k = k + p1
        else
            for _, c2 in ipairs(CLS) do
                local p2 = pr.p[c2] or 0
                local hit1 = c1 == "hit" or c1 == "crit_hit"
                local hit2 = c2 == "hit" or c2 == "crit_hit"
                local d2 = (pr.dmg_next or pr.dmg)[c2] or 0
                if hit1 and hit2 then
                    d2 = d2 + rend
                end
                if d1 + d2 >= hp then
                    k = k + p1 * p2
                end
            end
        end
    end
    return k
end

describe("S272 fix4: Protection used up, in the kill plan as in BEST SHOTS (item 3)", function()
    before_each(fresh)
    after_each(teardown)

    it("P1. the kill plan's PROTECTION reads the engine's protection_uses for the active step", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR, 4)
        card_unit("s", "player2", { 2.6, 1, 1.4 }, SHIELDMAGE)
        activate("a")
        local AV = view("player1")
        local kp0 = AV.kill_plan("e")
        assert.is_not_nil(kp0.absorbed_kill, "PRECONDITION: the plan counts the Shieldmage's absorb: " .. kp0.text)
        State.current_activation.protection_uses = { s = 1 }
        AV = view("player1")
        local kp = AV.kill_plan("e")
        local r = row_of(AV, "a", "e")
        assert.is_nil(r.absorbers, "PRECONDITION: BEST SHOTS drops the spent absorber")
        assert.is_nil(kp.absorbed_kill, kp.text)
        assert.truthy(kp.text:find("used up its absorbs in the activation now", 1, true), kp.text)
        -- the two agree on the kill chance
        assert.are.equal(r.kill, AV.pct_n(kp.plan[#kp.plan].p_kill))
    end)
end)

describe("S272 fix4: a move off a husk the unit alone holds back (item 4, h3a_s8)", function()
    before_each(fresh)
    after_each(teardown)

    it("H1. the kill plan step and BEST SHOTS say the claim it opens, with the mastery", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("c", "player2", { 10, 1, 1.6 }, MASHR)
        card_unit("a", "player1", { 10, 1, -1.4 }, RAIDER)
        card_unit("e", "player2", { 10, 1, -8.6 }, MASHR, 2)
        State.players.player2.mastery = 10
        activate("a")
        local AV = view("player1")
        local sd = AV.sole_denier("a")
        assert.is_table(sd, "PRECONDITION: a alone holds back c's claim of h1")
        local plan = AV.attack_plan("a", "e")
        assert.is_table(plan, "PRECONDITION: a can attack e this round")
        assert.is_true(plan.via ~= "now" and plan.x ~= nil, "PRECONDITION: after a move or a charge")
        local kp = AV.kill_plan("e")
        assert.truthy(kp.text:find("LEAVES A HUSK", 1, true), kp.text)
        assert.truthy(kp.text:find("h1", 1, true), kp.text)
        assert.truthy(kp.text:find("+10 at the end phase (the enemy 10 -> 20)", 1, true), kp.text)
        local r = row_of(AV, "a", "e")
        assert.truthy(r.leaves_husk, AV.json(r))
        local bs = AV.best_shots("player1", ids_sorted())
        assert.truthy(tostring(bs.legend):find("h1", 1, true), tostring(bs.legend))
    end)

    it("H1 control. an attack from where it stands leaves nothing", function()
        State.husks.h1 = { husk_id = "h1", position = { 10, 1, 0 }, active = true }
        card_unit("c", "player2", { 10, 1, 1.6 }, MASHR)
        card_unit("a", "player1", { 10, 1, -1.4 }, RAIDER)
        card_unit("e", "player2", { 11.4, 1, -2.4 }, MASHR, 2)
        activate("a")
        local AV = view("player1")
        assert.is_table(AV.sole_denier("a"), "PRECONDITION")
        local r = row_of(AV, "a", "e")
        assert.are.equal("now", r.via)
        assert.is_nil(r.leaves_husk)
        assert.is_nil(AV.kill_plan("e").text:find("LEAVES A HUSK", 1, true))
    end)
end)

describe("S272 fix4: Rend earned inside the plan's own attacks (item 5)", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. two attacks by a Rend 3 unit: the second hit's +3 is priced (enumerated)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, CUSTODIAN, 10)
        activate("a")
        local AV = view("player1")
        local plan = AV.attack_plan("a", "e")
        assert.are.equal(2, plan.n, "PRECONDITION: two attacks now")
        local pr = AV.profile_at("a", "e", plan)
        local want = two_swings_kill(pr, 10, 3)
        local without = two_swings_kill(pr, 10, 0)
        assert.is_true(want > without + 0.01, "PRECONDITION: Rend matters at hp 10")
        local r = row_of(AV, "a", "e")
        assert.are.equal(AV.pct_n(want), r.kill, AV.json(r))
        local kp = AV.kill_plan("e")
        assert.are.equal(AV.pct_n(want), AV.pct_n(kp.plan[#kp.plan].p_kill), kp.text)
    end)

    it("R2. one hit already in: only the NEXT hit pays (not every later swing)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        equip("a", GAUNTLETS)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER, 12)
        activate("a")
        State.current_activation.melee_hits = { e = 1 }
        local AV = view("player1")
        local plan = AV.attack_plan("a", "e")
        assert.are.equal(2, plan.n)
        -- the rend-free profile: as with no hit in
        State.current_activation.melee_hits = {}
        local pr = AV.profile_at("a", "e", plan)
        State.current_activation.melee_hits = { e = 1 }
        -- with one hit in, the first further hit pays
        local k = 0
        for _, c1 in ipairs(CLS) do
            local p1 = pr.p[c1] or 0
            local hit1 = c1 == "hit" or c1 == "crit_hit"
            local d1 = (pr.dmg[c1] or 0) + (hit1 and 3 or 0)
            if d1 >= 12 then
                k = k + p1
            else
                for _, c2 in ipairs(CLS) do
                    local hit2 = c2 == "hit" or c2 == "crit_hit"
                    local d2 = ((pr.dmg_next or pr.dmg)[c2] or 0) + ((not hit1 and hit2) and 3 or 0)
                    if d1 + d2 >= 12 then
                        k = k + p1 * (pr.p[c2] or 0)
                    end
                end
            end
        end
        local r = row_of(AV, "a", "e")
        assert.are.equal(AV.pct_n(k), r.kill, AV.json(r))
    end)
end)

local GRIZA = "Griza, Lingering Wound"
local GREED = "Tragedy of Greed"
local KIN = "Disgraced Kinship"
local WRONGED = "Tragedy of the Wronged" -- Draining Presence
local AURIC = "Auric Evenhand"

describe("S272 fix4 item 2: cover for the first builder's fixes", function()
    before_each(fresh)
    after_each(teardown)

    it("T1. Pact of Demise: a unit with moves left that reaches the husk is named (b3p_s9)", function()
        -- b3p_s9: "no unit of theirs can reclaim its husk", then E8 moved there and claimed it the same round
        card_unit("t", "player2", { 0, 1, 0 }, MASHR)
        card_unit("a", "player1", { 1.6, 1, 0 }, MASHR)
        card_unit("m", "player2", { 0, 1, 8 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local w = tostring(AV.pact_reclaim_words("t", "player1"))
        assert.truthy(w:find("could still move there before the End Phase", 1, true), w)
        assert.truthy(w:find(AV.code("m"), 1, true), w)
        assert.is_nil(w:find("no unit of theirs can reclaim", 1, true), w)
    end)

    it("T2. Rush of Salvation: a landing found where the record said none (h3p_s7 R5, its positions)", function()
        -- h3p_s7 L120: "target M3 (Griza, Lingering Wound): no legal landing found nearby M2 (12 points probed by
        -- the card's own check)"; L121 the card's own picker then listed (14,12.2) and (14,11.7)
        card_unit("m1", "player1", { -3, 1, 13.8 }, KIN)
        card_unit("m2", "player1", { 14, 1, 14 }, GREED, 2)
        card_unit("m3", "player1", { 13.3, 1, 11.4 }, GRIZA, 11)
        card_unit("e3", "player2", { 12.6, 1, 13.4 }, SHIELDMAGE)
        Engagement.update()
        local AV = view("player1")
        local tc = { target_id = "m2", attacker_id = "e3" }
        local p, n = AV.rush_reach("m3", tc, "player1")
        assert.is_table(p, "no landing found (" .. tostring(n) .. " probed)")
        -- the printed point (a tenth) is the one the card's own check passes
        assert.are.equal(p.x, math.floor(p.x * 10 + 0.5) / 10)
        assert.are.equal(p.z, math.floor(p.z * 10 + 0.5) / 10)
        local pf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[2].position_filter
        assert.is_true(pf({ p.x, 1.1, p.z }, { "m3" }, nil, "player1", tc) and true or false)
    end)

    it("T3. 'closed in': a unit with a legal off-axis move is not closed in (h3p_s1 R1, its positions)", function()
        -- h3p_s1 L25: "M3: closed in: no legal move of its SPD 6.0\" in any direction (units near: M1, M2, M4;
        -- terrain)"; L30 'reach M3' listed "a move to (13.8,-10)" and L32 M3 moved 5.3"
        State.husks.husk_2 = { husk_id = "husk_2", position = { 12, 1, -9 }, active = true }
        card_unit("m1", "player1", { 12, 1, -11.4 }, KIN, 7)
        card_unit("m2", "player1", { 10.8, 1, -13.8 }, KIN)
        card_unit("m3", "player1", { 13.2, 1, -13.2 }, GRIZA)
        card_unit("m4", "player1", { 14.1, 1, -10.1 }, GREED)
        card_unit("e1", "player2", { -12.3, 1, 11.1 }, RAIDER)
        local AV = view("player1")
        assert.is_nil(AV.route_out("m3"))
    end)

    it(
        "T4. nearest_place: the point given is on the tenth grid and fits when typed back (triage #14, h3p_s2)",
        function()
            -- h3p_s2 L20: "(14.4,9.6) cannot take the unit ...; nearest legal point for it: (14.4,9.9), 0.3\" away;
            -- 'place 14.4,9.8' is the nearest point that fits": one point (z 9.85) through two rounders. The deploy
            -- door's edge there is stood in for by its z (legal from 9.849 up, the edge the record shows).
            local AV = view("player1")
            stub(AV, "place_ok", function(_, _, p)
                return p[3] >= 9.849 and p[3] <= 14.25
            end)
            local np = AV.nearest_place("player1", 1, 14.4, 9.6)
            assert.is_table(np)
            assert.are.equal(np.z, math.floor(np.z * 10 + 0.5) / 10, "not on the tenth grid: " .. tostring(np.z))
            -- both rounders (Lua half-up, Python's %.1f) print it as it is, and it fits
            assert.are.equal(string.format("%.1f", np.z), AV.num(np.z))
            assert.is_true(AV.place_ok("player1", 1, { tonumber(string.format("%.1f", np.x)), 1.1, np.z }))
        end
    )

    it("T5. snap_move_rows: a listed move point is accepted when typed back (triage #14)", function()
        card_unit("b", "player1", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 5, 1, 0 }, MASHR)
        card_unit("e", "player2", { -12, 1, 12 }, RAIDER)
        activate("m")
        local AV = view("player1")
        -- a point 1.505" from b's centre at 20 degrees: legal exactly, not at its tenths (1.4, 0.5)
        local dx, dz = 1.505 * math.cos(math.rad(20)), 1.505 * math.sin(math.rad(20))
        local exact = AV.vm("m", { dx, 1, dz })
        local tenth = AV.vm("m", { 1.4, 1, 0.5 })
        assert.is_true(exact.valid == true, "PRECONDITION: the row's own point is legal")
        assert.is_false(tenth.valid == true, "PRECONDITION: its tenths are not")
        local out = {
            { kind = "move", x = 1.4, z = 0.5, send = { destination = { dx, 1, dz } } },
        }
        AV.snap_move_rows({ type = "action_choose_action" }, out)
        local o = out[1]
        local typed = AV.vm("m", { tonumber(string.format("%.1f", o.x)), 1, tonumber(string.format("%.1f", o.z)) })
        assert.is_true(typed.valid == true, "the printed point " .. tostring(o.x) .. "," .. tostring(o.z))
        assert.are.equal(o.x, o.send.destination[1])
        assert.are.equal(o.z, o.send.destination[3])
    end)

    it("T6. deploy order: the enemy's 'opponent first' is said from the reader's side (b3a_s6 L18)", function()
        local AV = view("player1")
        AV.C.log = { "[OPP] deploy_order -> opponent first" }
        AV.C.log_seat = { "player2" }
        AV.log_mark = 0
        local ev = table.concat(AV.events(), "\n")
        assert.truthy(ev:find("the enemy chose: YOU deploy first", 1, true), ev)
    end)

    it("T7. exposure: an enemy capped to 1 AP by Draining Presence says why it makes one attack", function()
        card_unit("w", "player1", { 0, 1, 0 }, WRONGED)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local ex = AV.exposure("w")
        local txt = AV.json(ex)
        assert.truthy(txt:find("AP cap: Draining Presence of " .. AV.code("w"), 1, true), txt)
    end)

    it("T8. kill plan: an exhausted target is named for its next activation (h3a_s10)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("t", "player2", { 1.6, 1, 0 }, AURIC)
        State.units.t.exhausted = true
        activate("a")
        local AV = view("player1")
        local kp = AV.kill_plan("t")
        assert.truthy(
            kp.text:find("(the target, if it survives: at its next activation, next round)", 1, true),
            kp.text
        )
    end)

    it(
        "T9. item 6 (h3p_s5 L64 'kill-plan E5' 0%): Griza's move then Spirit Master through the charging Spirit",
        function()
            -- the record's board at L59/L64 (Starcast Halls' five tall obstacles; the other enemies left out): the
            -- master's first AP is the move into 6" with line of effect, so ONE Spirit Master attack (not two)
            tall("a", 0.2, -0.2, 1)
            tall("b", -0.3, -3.3, 1.2)
            tall("c", 4, 0.9, 1)
            tall("d", -2, 3, 0.9)
            tall("e", -3.8, 0.1, 1.3)
            card_unit("m1", "player1", { 7.2, 1, 8.3 }, KIN, 7)
            card_unit("m2", "player1", { 4.9, 1, -0.5 }, GREED, 8)
            card_unit("m3", "player1", { 8, 1, 4.5 }, GRIZA, 8)
            card_unit("e5", "player2", { -1, 1, -1.5 }, "Spellbound Gargoyle", 8)
            local AV = view("player1")
            local kp = AV.kill_plan("e5")
            local sm = nil
            for _, st in ipairs(kp.plan) do
                if st.unit == AV.code("m3") then
                    sm = st
                end
            end
            assert.is_table(sm, kp.text)
            assert.are.equal("Spirit Master", sm.skill, kp.text)
            assert.are.equal(1, sm.attacks, kp.text)
            assert.is_true(sm.p_kill > 0, kp.text)
        end
    )
end)
