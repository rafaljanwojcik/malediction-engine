-- S294: the connector's information faults of the 120-game plan run (step 4 triage, groups 1-12), the halves in
-- lua/agent_view.lua (the bridge's halves: scripts/agent_bridge/tests/test_s294_info_faults.py). Every fixture unit
-- is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S294_VIEW") or "lua/agent_view.lua"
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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

describe("S294 group 1: 'move toward X all' judges every later leg before the first is sent", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        State.husks = { husk_1 = { position = { 0, 1, 22 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        return view("player1")
    end

    -- g060p2 row 53 / g019p2 row 46: the later leg was checked only as a typed move after leg 1's AP was spent
    it("1a. each later leg carries the typed move's own check, judged from the leg before it", function()
        local AV = board()
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_true(#(res.legs or {}) >= 2, AV.json(res))
        local l2 = res.legs[2]
        assert.is_table(l2.check, AV.json(res))
        assert.is_true(l2.check.valid, AV.json(l2.check))
        -- sent to the ten-thousandth: the point checked is the point core.py sends
        assert.are.equal(l2.x, math.floor(l2.x * 10000 + 0.5) / 10000)
        assert.are.same({ 0, 1, 0 }, State.units.m.position, "the unit is put back")
        assert.is_number(res.final_claim_rim, AV.json(res))
    end)

    it("1b. check_move `from` judges a point from another place and puts the unit back", function()
        local AV = board()
        local far = AV.query({ op = "check_move", unit = "m", target = { 0, 12 } })
        assert.is_false(far.valid, "PRECONDITION: 12 inches is past one move: " .. AV.json(far))
        local from = AV.query({ op = "check_move", unit = "m", target = { 0, 12 }, from = { 0, 8 } })
        assert.is_true(from.valid, AV.json(from))
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    it("1c. a last leg under half an inch is dropped (no tiny paid move queued)", function()
        local AV = board()
        AV.toward_all = function()
            return {
                legs = {
                    { x = 0, z = 5, moved = 5, left = 0.3 },
                    { x = 0, z = 5.3, moved = 0.3, left = 0 },
                },
                x = 0,
                z = 5.3,
                left = 0,
                moves = 2,
                moves_left = 0,
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "e", all = true })
        assert.are.equal(1, #res.legs, AV.json(res))
        assert.are.equal(5, res.z)
        assert.are.equal(1, res.moves_left)
    end)
end)

describe("S294 group 2: HUSKS and 'move toward husk_N all' use one route", function()
    before_each(fresh)
    after_each(teardown)

    local function board(epos, hz, epos2)
        State.husks = { husk_1 = { position = { 0, 1, hz or 9 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", epos or { 14, 1, -14 }, MASHR)
        if epos2 then
            card_unit("e2", "player2", epos2, MASHR)
        end
        activate("m")
        return view("player1")
    end

    -- g101p2: "every route ends engaged" while HUSKS said in claim range after moves (an engaged unit cannot claim)
    -- (pass 3: the husk near the end of m's two moves, an enemy on each side of the nearest landing: every claim-range
    -- point m can reach is engaged. With one enemy and moves to spare a free landing exists: "2a free landing".)
    it("2a. a route whose last landing is engaged with an enemy is no claim", function()
        local AV = board(nil, 12.4)
        local hr0 = AV.husk_reach("m", "husk_1")
        assert.truthy(hr0 and hr0.could and hr0.via and hr0.via.legs_exact, AV.json(hr0))
        local fin = hr0.via.legs_exact[#hr0.via.legs_exact]
        teardown()
        fresh()
        AV = board({ fin.x + 1.6, 1, fin.z }, 12.4, { fin.x - 1.6, 1, fin.z })
        assert.are.equal(2, #AV.engaged_at("m", { fin.x, 1.1, fin.z }), "PRECONDITION: the landing is engaged")
        local hr = AV.husk_reach("m", "husk_1")
        assert.is_falsy(hr.could, AV.json(hr))
        assert.truthy(tostring(hr.why):find("ends engaged with E", 1, true), AV.json(hr))
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    -- pass 3 (s282 b10p_s24 row 83): the nearest landing engaged, a claim-range landing engaged with nobody within the
    -- same moves: the route goes there
    it("2a free landing. one enemy beside the nearest landing, moves to spare: a free landing is the route", function()
        local AV = board()
        local hr0 = AV.husk_reach("m", "husk_1")
        local fin0 = hr0.via.legs_exact[#hr0.via.legs_exact]
        teardown()
        fresh()
        AV = board({ fin0.x + 1.6, 1, fin0.z })
        assert.are.equal(1, #AV.engaged_at("m", { fin0.x, 1.1, fin0.z }), "PRECONDITION: the nearest is engaged")
        local hr = AV.husk_reach("m", "husk_1")
        assert.truthy(hr.could and hr.via and hr.via.legs_exact, AV.json(hr))
        local fin = hr.via.legs_exact[#hr.via.legs_exact]
        assert.are.same({}, AV.engaged_at("m", { fin.x, 1.1, fin.z }), AV.json(hr))
        assert.is_true(Movement.to_inches(math.sqrt(fin.x ^ 2 + (fin.z - 9) ^ 2)) <= 0.75 + 0.4 + 1.01, AV.json(hr))
        assert.are.equal("E1", hr.via.free_of)
        assert.are.same({ 0, 1, 0 }, State.units.m.position)
    end)

    it("2a control. with the enemy far the route is a claim, its exact legs sent", function()
        local AV = board()
        local hr = AV.husk_reach("m", "husk_1")
        assert.truthy(hr.could and hr.via.legs_exact and hr.via.legs_exact[1].moved, AV.json(hr))
        assert.is_nil(hr.via.notes, AV.json(hr))
    end)

    -- g101p1 rows 21-27 / g107p1: the husks line's route and the move's own walk differed
    it("2b. 'move toward husk_1 all' follows the husks line's route (exact points)", function()
        local AV = board()
        AV.husk_reach = function()
            return {
                could = true,
                via = {
                    moves = 2,
                    legs_exact = { { x = -2.12345, z = 4, moved = 4.5 }, { x = 0.1, z = 7.3, moved = 4 } },
                },
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_true(res.husk_route, AV.json(res))
        assert.are.equal(-2.12345, res.legs[1].x)
        assert.are.equal(0.1, res.legs[2].x)
        assert.is_table(res.legs[2].check, AV.json(res))
    end)

    it("2b control. a husks route through Hazardous terrain is not followed (the move's own dry walk is)", function()
        local AV = board()
        AV.husk_reach = function()
            return {
                could = true,
                via = {
                    moves = 2,
                    hazard = 3,
                    legs_exact = { { x = -2, z = 4, moved = 4.5 }, { x = 0, z = 7, moved = 4 } },
                },
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1", all = true })
        assert.is_nil(res.husk_route, AV.json(res))
    end)

    it("2c. the husks entry names what the route takes", function()
        local AV = board()
        local real = AV.husk_reach
        AV.husk_reach = function(uid, hid)
            local x = real(uid, hid)
            if x and x.via then
                x.via.notes = { "through Hazardous 3" }
            end
            return x
        end
        local v = AV.view(nil, true)
        local h = v.husks and v.husks[1]
        assert.truthy(h and h.could_notes, AV.json(h))
        assert.are.equal("M1 through Hazardous 3", h.could_notes[1])
    end)
end)

describe(
    "S294 group 3: a deploy / Ambush point inside a terrain piece it cannot leave is said CLOSED POCKET",
    function()
        before_each(fresh)
        after_each(teardown)

        local PROWLER = "Duskwood Prowler" -- Ambush

        local function board()
            card_unit("E", "player2", { 10, 1, 0 }, MASHR)
            State.terrain_pieces = {
                {
                    card_name = "Deathshroud Mire",
                    position = { 0, 1, 0 },
                    radius = 3,
                    skills = { { name = "Concealing" } },
                },
            }
            local AV = view("player1")
            AV._leave_cache = nil
            return AV
        end

        -- g016p1 row 30 / g014p1: Ambush points in the small Mire, no note (or "its check budget is spent")
        it("3a. no route out within 2 moves: the piece's name, kept for the piece", function()
            local AV = board()
            local calls = 0
            AV.route = function()
                calls = calls + 1
                return nil, "no path"
            end
            assert.are.equal("Deathshroud Mire", AV.pocket_closed("player1", PROWLER, 0.5, 0.5, 0.75))
            assert.are.equal(8, calls)
            assert.are.equal("Deathshroud Mire", AV.pocket_closed("player1", PROWLER, -0.5, 0.2, 0.75))
            assert.are.equal(8, calls, "the second point in the same piece is answered from the cache")
            assert.is_nil(State.units.__ab_pocket_probe, "the probe unit is taken off")
            assert.is_nil(AV.pocket_closed("player1", PROWLER, 20, 20, 0.75), "a point in no piece")
        end)

        it("3a control. a route out within 2 moves: no pocket", function()
            local AV = board()
            AV.route = function()
                return { len = 5, pts = {} }
            end
            assert.is_nil(AV.pocket_closed("player1", PROWLER, 0.5, 0.5, 0.75))
        end)

        -- pass 2: the REAL small Mire of g014p1 / g016p1 (Deathshroud Mire, the 5.4" x 7.3" texture variant, at
        -- (-12,0) yaw 0: its regions land where g016p1 row 17's TERRAIN line puts them -- tall (-13.1,-2.7) r1.1,
        -- (-10.6,-1) r2.7, (-11.9,2.6) r2), the harness's captured footprint (scripts/bot_match/terrain_fixture.lua)
        local function real_mire(cx, cz)
            State.terrain_pieces = {}
            local rec = nil
            for _, list in pairs(Game.TERRAIN) do
                for _, r in ipairs(list) do
                    if r.card_name == "Deathshroud Mire" and math.abs(r.bounds[1] - 5.3539) < 0.01 then
                        rec = r
                    end
                end
            end
            assert(rec, "fixture drift: no small Deathshroud Mire in terrain_fixture.lua")
            local base = Geometry.make_footprint(rec.polygons, { 0, 0 }, rec.probe_rotation_y or 0)
            Terrain.register_terrain({
                guid = "mire_small",
                card_name = "Deathshroud Mire",
                position = { cx, 0, cz },
                footprint = Geometry.transform_footprint(base, { cx, cz }, 0),
                rotation_y = 0,
                texture_url = rec.image,
            })
            local AV = view("player1")
            AV._leave_cache = nil
            return AV
        end

        it(
            "3c. real geometry: the Ambush points (-12,0), (-12,1), (-12.7,0.7) in the small Mire are a pocket",
            function()
                local AV = real_mire(-12, 0)
                for _, p in ipairs({ { -12, 0 }, { -12, 1 }, { -12.7, 0.7 } }) do
                    AV._leave_cache = nil
                    assert.are.equal("Deathshroud Mire", AV.pocket_closed("player1", PROWLER, p[1], p[2], 0.75))
                end
                assert.is_nil(State.units.__ab_pocket_probe)
            end
        )

        it(
            "3c control. real geometry: the same piece mid-board (no board edge closing its west side) is open",
            function()
                local AV = real_mire(0, 0)
                assert.is_nil(AV.pocket_closed("player1", PROWLER, 0, 0, 0.75))
            end
        )

        it("3b. the Ambush staging note says it", function()
            local AV = board()
            AV.place_ok_entry = function(_, _, p)
                return math.abs(p[1]) < 0.01 and math.abs(p[3]) < 0.01
            end
            AV.route = function()
                return nil, "no path"
            end
            local note = AV.ambush_stage_note("player1", PROWLER)
            assert.truthy(
                note and note:find("CLOSED POCKET: no way out of Deathshroud Mire within 2 moves from here", 1, true),
                note
            )
        end)
    end
)

describe("S294 group 4: 'move to reach X ranged' searches only the ranged kind and says its kind", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        activate("m")
        stub(Bot._PP, "reach", function()
            return { can_melee = true, melee = 1, can_shoot = true, rng = 8 }
        end)
        return view("player1")
    end

    -- g053p2 row 68: "'move to reach E4 ranged': no legal move: melee attack on E4: ... ; path blocked by M3 ..."
    it("4a. the wanted kind only, and an engine refusal is prefixed with its kind", function()
        local AV = board()
        local kinds = {}
        AV.attack_spot = function(_, _, kind)
            kinds[#kinds + 1] = kind
            return nil, 'path blocked by M3 (Conclave Artillerist) -- no path within 6"'
        end
        local rp = AV.reach_point("m", "e", "ranged")
        assert.are.same({ "ranged" }, kinds)
        assert.are.equal(
            "ranged attack on " .. AV.code("e") .. ': path blocked by M3 (Conclave Artillerist) -- no path within 6"',
            rp.error
        )
    end)

    it("4a control. no kind asked: both are searched, melee first, each reason prefixed once", function()
        local AV = board()
        local kinds = {}
        AV.attack_spot = function(_, eid, kind)
            kinds[#kinds + 1] = kind
            if kind == "melee" then
                return nil, "melee attack on " .. AV.code(eid) .. ': it is 11.8" away rim to rim'
            end
            return nil, "path blocked by M3"
        end
        local rp = AV.reach_point("m", "e")
        assert.are.same({ "melee", "ranged" }, kinds)
        local c = AV.code("e")
        local melee = "melee attack on " .. c .. ': it is 11.8" away rim to rim'
        assert.are.equal(melee .. "; ranged attack on " .. c .. ": path blocked by M3", rp.error)
    end)

    -- g066p2 "moved 1 inch and stayed engaged" / g081p2 "ends engaged though a free spot existed"
    it("4c. a ranged landing engaged with an enemy gives way to an unengaged one", function()
        local AV = board()
        local calls = 0
        AV.attack_spot = function(_, _, _, _, _, _, _, _, _, _, _, extra)
            calls = calls + 1
            if extra then
                return extra({ 5, 1.1, 5 }) and { x = 5, z = 5, q = { 5, 5, 3 }, hazard = 0 } or nil
            end
            return { x = 1, z = 1, q = { 1, 1, 1 }, hazard = 0 }
        end
        AV.engaged_at = function(_, dest)
            return (dest[1] == 1) and { "E2" } or {}
        end
        local rp = AV.reach_point("m", "e", "ranged")
        assert.are.equal(5, rp.x, AV.json(rp))
        assert.are.equal(2, calls)
    end)

    it("4c control. an unengaged first landing is kept (one search)", function()
        local AV = board()
        local calls = 0
        AV.attack_spot = function()
            calls = calls + 1
            return { x = 1, z = 1, q = { 1, 1, 1 }, hazard = 0 }
        end
        AV.engaged_at = function()
            return {}
        end
        local rp = AV.reach_point("m", "e", "ranged")
        assert.are.equal(1, rp.x)
        assert.are.equal(1, calls)
    end)

    it("4b. the reach_point query passes the asked kind", function()
        local AV = board()
        local kinds = {}
        AV.attack_spot = function(_, _, kind)
            kinds[#kinds + 1] = kind
            return nil, "too far"
        end
        AV.query({ op = "reach_point", unit = "m", target = "e", kind = "ranged" })
        assert.are.equal("ranged", kinds[1])
        assert.is_nil(({ melee = true })[kinds[1]])
    end)
end)

describe("S294 group 5: AT STAKE after an enemy action is never LETHAL for a unit that survived", function()
    before_each(fresh)
    after_each(teardown)

    local function window(tgt, att, dmg)
        return {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "action_resolved",
                available_swifts = { "Arcane Mirroring" },
                trigger_context = { attacker_id = att, target_id = tgt, result = { hit = true, damage = dmg } },
            },
        }
    end

    -- g099p2 row 101: "AT STAKE: M4 hp 2, worth 3, damage 5 (LETHAL) ... window: after an enemy action" (alive at 2)
    it("5a. the damage has landed: not lethal at hp 2, the window's hp said", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 2)
        card_unit("e", "player2", { 0, 1, 2 }, MASHR)
        local AV = view("player1")
        local st = AV.prompt_stakes(window("m", "e", 5))
        assert.is_falsy(st.lethal, AV.json(st))
        assert.is_true(st.post_damage, AV.json(st))
        assert.is_nil(st.damage, AV.json(st))
    end)

    it("5a control. a unit the action left at 0 hp is LETHAL", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 0)
        card_unit("e", "player2", { 0, 1, 2 }, MASHR)
        local AV = view("player1")
        local st = AV.prompt_stakes(window("m", "e", 5))
        assert.is_true(st.lethal, AV.json(st))
    end)
end)

describe("S294 group 6: a spell's damage on a Spell Immunity unit counts 0 (its owner may ignore it)", function()
    before_each(fresh)
    after_each(teardown)

    local GUARDIAN = "Gateway Guardian" -- Spell Immunity 1

    -- g014p2 / g023p2 / g055p2: Unmake counted as a sure kill on an immune Seeker
    it("6a. the health a spell takes is 0, the figure if not ignored beside it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player2", { 0, 1, 2.2 }, GUARDIAN, 3)
        local AV = view("player1")
        local got, _, if_not = AV.spell_damage_on("g", 10)
        assert.are.equal(0, got)
        assert.is_true((tonumber(if_not) or 0) >= 3, tostring(if_not))
    end)

    it("6a control. no Spell Immunity: the spell's damage counts", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player2", { 0, 1, 2.2 }, MASHR, 3)
        local AV = view("player1")
        assert.are.equal(10, (AV.spell_damage_on("g", 10)))
    end)

    it("6b. the kill plan's spell line says 0 if it is ignored", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player2", { 0, 1, 2.2 }, GUARDIAN, 1)
        activate("m")
        State.players.player1.hand = { "Twin Flames" }
        local AV = view("player1")
        local kp = AV.kill_plan("g")
        local text = type(kp) == "table" and kp.text or tostring(kp)
        assert.truthy(text:find("Twin Flames (2): takes 0 if its owner ignores it (Spell Immunity; ", 1, true), text)
    end)

    it("6c. a castable-kill sum leaves the immune unit out", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player2", { 0, 1, 2.2 }, GUARDIAN, 1)
        activate("m")
        State.players.player1.hand = { "Twin Flames" }
        local AV = view("player1")
        local ok, res = pcall(AV.spell_sums, "player1", { "g" })
        local txt = ok and AV.json(res) or tostring(res)
        assert.is_true(ok, txt)
        assert.is_nil(txt:find('"kill":true', 1, true), txt)
    end)
end)

describe("S294 group 7: the Relentless Surge prompt names the attacks its 3-inch move opens", function()
    before_each(fresh)
    after_each(teardown)

    local function surge()
        State.players.player1.hand = { "Healing Light" }
        return { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
    end

    -- g039p2: the Surge landing was taken with no word on which landing opens a charge or attack
    it("7a. an enemy out of reach now and in reach after 3 inches is named with a landing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 4.5 }, MASHR)
        local AV = view("player1")
        assert.is_false(AV.attack_ok_from("m", "e", nil, "melee"), "PRECONDITION: no melee attack now")
        local info = info_of(AV, surge())
        assert.truthy(
            info:find("RELENTLESS SURGE: the 3\" move brings into M1's attack reach: E1 melee from (", 1, true),
            info
        )
    end)

    it("7a control. an enemy too far for 3 inches: none", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 9 }, MASHR)
        local AV = view("player1")
        local info = info_of(AV, surge())
        assert.truthy(info:find("RELENTLESS SURGE: no enemy M1 cannot attack now comes into its reach", 1, true), info)
    end)
end)

describe("S294 pass 2 group 7: Relentless Surge's 3-inch move in the enemy EXPOSURE and the kill plan", function()
    before_each(fresh)
    after_each(teardown)

    -- the first distance (along z) at which `att` can make no attack on `tgt` (its own reach just falls short)
    local function just_out_of_reach(AV, att, tgt)
        local tz = State.units[tgt].position[3]
        for d = 4, 30, 0.5 do
            State.units[att].position = { 0, 1, tz - d }
            Engagement.update()
            AV._rc = {}
            local plan, why = AV.attack_plan(att, tgt)
            if not plan then
                assert(d > 4, "fixture: no attack even at 4 inches: " .. tostring(why))
                return d
            end
        end
        error("fixture: always in reach")
    end

    -- g042p1: the enemy's Surge (Storm's Eye) not in EXPOSURE
    it("7b. the enemy's Surge is a condition on the exposure figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        card_unit("e2", "player2", { 4, 1, 0 }, MASHR) -- in reach: the exposure figure exists
        State._legacy_effects = { player2 = { "Storm's Eye" } }
        State.players.player2.hand = { "Healing Light" }
        local AV = view("player1")
        assert.is_true(AV.has_legacy("player2", "Relentless Surge"), "PRECONDITION: Storm's Eye has the Surge")
        just_out_of_reach(AV, "e", "m")
        AV._exp_cache = nil
        local xp = AV.exposure("m")
        local txt = xp and xp.text or ""
        assert.truthy(txt:find("with Relentless Surge (", 1, true), txt)
    end)

    it("7b control. with an empty hand there is no Surge (no card to discard)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        card_unit("e2", "player2", { 4, 1, 0 }, MASHR) -- in reach: the exposure figure exists
        State._legacy_effects = { player2 = { "Storm's Eye" } }
        State.players.player2.hand = {}
        local AV = view("player1")
        just_out_of_reach(AV, "e", "m")
        AV._exp_cache = nil
        local xp = AV.exposure("m")
        assert.is_nil((xp and xp.text or ""):find("Relentless Surge", 1, true))
    end)

    -- g017p2 / g020p1 / g024p1: the own kill plan read reach only from where each unit stands
    it("7c. the kill plan names a unit the Surge brings into reach", function()
        card_unit("a", "player1", { -20, 1, -20 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        State._legacy_effects = { player1 = { "Storm's Eye" } }
        State.players.player1.hand = { "Healing Light" }
        activate("a")
        local AV = view("player1")
        just_out_of_reach(AV, "m", "e")
        local kp = AV.kill_plan("e")
        local text = type(kp) == "table" and tostring(kp.text) or tostring(kp)
        local want = "RELENTLESS SURGE (discard a card as it activates; not in the chance above): M"
        assert.truthy(text:find(want, 1, true), text)
    end)

    it("7c control. no card in hand: no Surge line", function()
        card_unit("a", "player1", { -20, 1, -20 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        State._legacy_effects = { player1 = { "Storm's Eye" } }
        activate("a")
        local AV = view("player1")
        just_out_of_reach(AV, "m", "e")
        local kp = AV.kill_plan("e")
        local text = type(kp) == "table" and tostring(kp.text) or tostring(kp)
        assert.is_nil(text:find("RELENTLESS SURGE", 1, true), text)
    end)
end)

describe("S294 pass 2 group 8: Graft's extra attack by an ally within 3 inches of a grafter", function()
    before_each(fresh)
    after_each(teardown)

    local GRAFTER = "Chimer Fleshgrafter" -- Graft

    -- g099p2 / g114p2 / g116p2: the enemy's Graft attack was in no EXPOSURE count
    it("8a. the enemy's Graft is a COULD clause on the exposure, with its own kill figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 4)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("g", "player2", { 0, 1, 4.2 }, GRAFTER)
        State.units.e1.exhausted = true -- spent: only Graft makes it attack again
        State.players.player2.discard = { MASHR }
        local AV = view("player1")
        assert.is_true(Movement.is_within("g", "e1", 3), "PRECONDITION: e1 within 3 inches of the grafter")
        local ga = AV.graft_attacks("player2", "m")
        assert.are.equal(1, #ga, AV.json(ga))
        assert.are.equal("e1", ga[1].ally)
        AV._exp_cache = nil
        local xp = AV.exposure("m")
        local txt = xp and xp.text or ""
        assert.truthy(
            txt:find(
                "COULD with Graft: "
                    .. AV.code("g")
                    .. " (1 AP, banishing a unit card from its discard) has "
                    .. AV.code("e1"),
                1,
                true
            ),
            txt
        )
    end)

    it("8a control. no unit card to banish (empty discard, empty hand): no Graft", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 4)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("g", "player2", { 0, 1, 4.2 }, GRAFTER)
        State.units.e1.exhausted = true
        State.players.player2.hand = {}
        local AV = view("player1")
        assert.are.equal(0, #AV.graft_attacks("player2", "m"))
    end)

    -- g113p2: the own kill plan left out the Graft attack
    it("8b. the own kill plan names the Graft attack", function()
        card_unit("g", "player1", { 0, 1, -4.2 }, GRAFTER)
        card_unit("m", "player1", { 0, 1, -1.6 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        State.units.m.exhausted = true
        State.players.player1.hand = { MASHR }
        activate("g")
        local AV = view("player1")
        local kp = AV.kill_plan("e")
        local text = type(kp) == "table" and tostring(kp.text) or tostring(kp)
        assert.truthy(
            text:find(
                "COULD with Graft: "
                    .. AV.code("g")
                    .. " (1 AP, banishing a unit card from its hand) has "
                    .. AV.code("m"),
                1,
                true
            ),
            text
        )
    end)
end)

describe("S294 pass 2 display faults (rules checks)", function()
    before_each(fresh)
    after_each(teardown)

    -- A6 (g054p2): the absorb line named only what the absorber suffered, so the share it took seemed to vanish
    it("D-A6. the absorb line says the share taken off the target beside what the absorber suffers", function()
        card_unit("T", "player1", { 0, 1, 0 }, MASHR, 6)
        card_unit("M", "player1", { 1.6, 1, 0 }, "Akhenzan Shieldmage", 12) -- Resistance 1
        local AV = view("player1")
        local w = AV.opp_answer_text({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "M", target_id = "T", damage = 3, source_label = "Protection Lv 1" },
        }, "me", { absorb = true }, "me {..}")
        -- (S341 R39: the share leads, what it suffers follows)
        assert.truthy(w:find("absorbs 3 of the damage for ", 1, true), w)
        assert.truthy(w:find("it suffers 2 after its reductions", 1, true), w)
    end)

    -- C5 (g032p1): Relentless Surge's move offered only "decline" and said no other answer was accepted
    it("D-C5. a point prompt with only a decline row says a typed point answers it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = { type = "action_granted_move", player_key = "player1", context = { unit_id = "m", max_inches = 3 } }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {
            { code = "1", label = "decline", kind = "decline" },
        })
        s = type(s) == "table" and table.concat(s, " | ") or tostring(s)
        assert.is_nil(s:find("ONLY decline", 1, true), s)
        assert.truthy(s:find("a typed point answers this prompt ('move X,Z', up to 3\") besides decline", 1, true), s)
    end)

    it("D-C5 control. a non-point prompt with only a decline row keeps its ONLY line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = { type = "swift_reaction", player_key = "player1", context = { available_swifts = {} } }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {
            { code = "1", label = "decline", kind = "decline" },
        })
        s = type(s) == "table" and table.concat(s, " | ") or tostring(s)
        assert.truthy(s:find("ONLY decline", 1, true), s)
    end)

    -- D11 (g023p2): the Corpse Explosion preview said DEFEATED for a Spell Immunity enemy, which then ignored it
    it(
        "D-D11. the area preview tags a Spell Immunity unit and says its defeat is unless it ignores the spell",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, MASHR)
            card_unit("g", "player2", { 1.6, 1, 0 }, "Gateway Guardian", 1) -- Spell Immunity
            card_unit("e", "player2", { -1.6, 1, 0 }, MASHR, 1)
            local AV = view("player1")
            local f = AV.area_facts("player1", "Corpse Explosion", "a")
            assert.truthy(f and f.text, "PRECONDITION: Corpse Explosion has an area preview")
            local c = AV.code("g")
            assert.truthy(f.text:find(c .. " (Spell Immunity: may ignore)", 1, true), f.text)
            assert.truthy(f.text:find("DEFEATED unless it ignores the spell", 1, true), f.text)
            assert.truthy(f.text:find(AV.code("e") .. " 3 (hp 1 -> 0: DEFEATED, +", 1, true), "control: " .. f.text)
        end
    )

    -- C6 (g028p1): Brutal Outburst's +3 ACC on E2, cast in Red's activation, counted in E2's later attacks
    it("D-C6. an activation buff on a non-active enemy is not in its exposure figure", function()
        card_unit("a", "player1", { -10, 1, -10 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("a")
        local AV = view("player1")
        AV._exp_cache = nil
        local before = AV.exposure("m")
        assert.truthy(before and before.now, "PRECONDITION: e attacks m this round")
        Spells.arm_activation_effect(
            "damage_and_buff",
            { target_id = "e", buff_stat = "acc", buff_value = 3, spell_name = "Brutal Outburst" }
        )
        assert.are.equal(
            (tonumber(Combat.effective_stat("e", "acc")) or 0),
            (tonumber(State.units.e.stats.acc) or 0) + 3,
            "PRECONDITION: the buff is live"
        )
        AV._exp_cache = nil
        local after = AV.exposure("m")
        assert.are.equal(before.now.mean, after.now.mean, after.text)
        assert.are.equal(
            (tonumber(Combat.effective_stat("e", "acc")) or 0),
            (tonumber(State.units.e.stats.acc) or 0) + 3,
            "the buff is put back"
        )
    end)

    -- C1 (g069p1): "wounded allies out of its reach (nearby = 1")" for Heal, whose reach is RNG (1" floor)
    it("D-C1. Heal's refusal states its RNG reach, not nearby", function()
        card_unit("p", "player1", { 0, 1, 0 }, "Valcarist Priest")
        card_unit("m", "player1", { 0, 1, 16 }, MASHR, 2)
        activate("p")
        local AV = view("player1")
        local rng = tonumber(Combat.effective_stat("p", "rng")) or 0
        assert.is_true(rng > 1, "PRECONDITION: the priest has a range")
        local why = tostring(AV.skill_useless("p", "Heal"))
        assert.is_nil(why:find('nearby = 1"', 1, true), why)
        assert.truthy(why:find("out of its reach (" .. AV.num(math.max(1, rng)) .. '" = its RNG)', 1, true), why)
    end)

    -- B16 (g111p1: "X = 4" in the note, "X = 5" when it resolved after a Syphon discard paid for it)
    it("D-B16. the Whispers note says X is counted as it resolves", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.hand = { JonruSpells.WHISPERS }
        State.players.player1.discard = { MASHR, MASHR }
        local AV = view("player1")
        local notes = AV.jonru_notes("player1") or {}
        local n = tostring(notes[JonruSpells.WHISPERS])
        assert.truthy(n:find("X = 2 (your discard pile", 1, true), n)
        assert.truthy(
            n:find("X is counted as it resolves: a card discarded to pay for it (Syphon, Harvest) adds 1", 1, true),
            n
        )
    end)

    -- group 16 (g060p2 / g071p2 / g076p1 / g091p1): "its targets are not shown" while the window named them
    local function cast_window(targets)
        return {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "spell_play",
                available_swifts = { "Neutralizing Ward" },
                trigger_context = { player_key = "player2", card_name = "Twin Flames", targets = targets },
            },
        }
    end

    it("G16. a counter window whose context names the targets says them", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local s = info_of(AV, cast_window({ "m" }))
        assert.truthy(s:find("THE ENEMY IS CASTING Twin Flames (channel, 2) on M1", 1, true), s)
        assert.is_nil(s:find("targets are not shown", 1, true), s)
    end)

    it("G16 control. no targets in the context: said so", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local s = info_of(AV, cast_window({}))
        assert.truthy(s:find("its targets are not shown in this window", 1, true), s)
    end)

    it("D-A6 control. no reduction on the absorber: no extra clause", function()
        card_unit("T", "player1", { 0, 1, 0 }, MASHR, 6)
        card_unit("M", "player1", { 1.6, 1, 0 }, MASHR, 6)
        local AV = view("player1")
        local w = AV.opp_answer_text({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "M", target_id = "T", damage = 3, source_label = "Protection Lv 1" },
        }, "me", { absorb = true }, "me {..}")
        assert.truthy(w:find("absorbs 3 damage", 1, true), w)
        assert.is_nil(w:find("it takes", 1, true), w)
    end)
end)

describe("S294 pass 2: a counter-spell inside a free cast is priced by SpellsSwift.reaction_cost", function()
    before_each(fresh)
    after_each(teardown)

    -- g055p2 / g049p1: Runefold Ward shown and charged at 0 inside a free cast's window (printed 4)
    local function setup()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        activate("m")
        State.current_activation._free_next_spell = "player1"
        return view("player1")
    end

    it("P1. in a reaction window the price is the engine's reaction price, not the free cast's 0", function()
        local AV = setup()
        assert.is_function(SpellsSwift.reaction_cost, "PRECONDITION: the engine has reaction_cost")
        local want = SpellsSwift.reaction_cost("player1", "Runefold Ward")
        assert.is_true(want > 0, "PRECONDITION: Runefold Ward costs echo as a reaction")
        assert.are.equal(want, (AV.spell_price("player1", "Runefold Ward", true)))
        assert.are.equal(0, (AV.spell_price("player1", "Runefold Ward")), "control: a cast of its own is free")
    end)

    it("P2. the swift window row's label: the reaction price, and the parts of a price after the (N)", function()
        local AV = setup()
        assert.are.equal(
            "cast Runefold Ward (" .. SpellsSwift.reaction_cost("player1", "Runefold Ward") .. ")",
            AV.offer_label("player1", "Runefold Ward", true)
        )
        -- B16 (g108p2 row 78: "cast Lobotomy (6)" with no word that 3 of it was Disruptor)
        AV.spell_price = function()
            return 6, "3 + 3 Disruptor (E3)"
        end
        assert.are.equal("cast Lobotomy (6) [3 + 3 Disruptor (E3)]", AV.offer_label("player1", "Lobotomy", true))
    end)

    it("P1 control. an engine without reaction_cost: the old reading, no error", function()
        local AV = setup()
        stub(SpellsSwift, "reaction_cost", nil)
        assert.are.equal(0, (AV.spell_price("player1", "Runefold Ward", true)))
    end)
end)

describe("S294 group 9: the attacks still to come count Fang of the Damned's free attack", function()
    before_each(fresh)
    after_each(teardown)

    -- g029p1 row 60 (persist prompt): "E4 has 0 more attacks after this one this activation (0 AP left)"
    it("9a. 0 AP left but Fang ready: 1 more, the free attack named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.2 }, MASHR)
        equip("e", "Fang of the Damned")
        activate("e")
        State.current_activation.ap_remaining = 0
        local AV = view("player1")
        assert.is_true(AV.fang_ready("e"), "PRECONDITION: Fang ready")
        local n, txt = AV.more_attacks("e", "m")
        assert.are.equal(1, n, txt)
        assert.truthy(txt:find("Fang of the Damned's free attack", 1, true), txt)
    end)

    it("9a control. Fang used this activation: 0 more", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.2 }, MASHR)
        equip("e", "Fang of the Damned")
        activate("e")
        State.current_activation.ap_remaining = 0
        State.current_activation.fang_used = true
        local AV = view("player1")
        local n, txt = AV.more_attacks("e", "m")
        assert.are.equal(0, n, txt)
        assert.is_nil(txt:find("Fang", 1, true), txt)
    end)
end)

describe("S294 group 10: odds 'not legal from here' are profiled at the landing (Aura of Fear there)", function()
    before_each(fresh)
    after_each(teardown)

    -- g027p1 / g106p2 / g107p2: the odds line's acc missed the -2 of Aura of Fear at the landing
    it("10a. the acc is the landing's, and the line says so", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 7.6 }, "Tormented Head") -- Aura of Fear
        activate("m")
        local AV = view("player1")
        local plan = AV.attack_plan("m", "e")
        assert.truthy(plan and plan.via ~= "now", "PRECONDITION: an attack after a move or charge")
        local here = AV._l and AV._l.profile and AV._l.profile("m", "e", plan.kind) or nil
        local there = AV.profile_at("m", "e", plan)
        assert.truthy(there, "PRECONDITION: a profile at the landing")
        local res = AV.odds("m", "e")
        local txt = type(res) == "table" and tostring(res.text) or tostring(res)
        assert.truthy(txt:find("acc " .. tostring(there.acc) .. " at the landing", 1, true), txt)
        assert.truthy(txt:find(" from here) vs def", 1, true), "the aura at the landing changes the acc: " .. txt)
        if here then
            assert.is_true(there.acc < here.acc, "PRECONDITION: the aura lowers acc at the landing")
        end
    end)
end)

describe("S294 group 12: each revealed bid is recorded once", function()
    before_each(fresh)
    after_each(teardown)

    -- g001p1 row 158: "Disciple of Anush-Vah (3, R1, setup); Disciple of Anush-Vah (3, R1); ..."
    it("12a. a bid banished through the event is one entry, with its role", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        stub(Endgame, "claim_relic", Endgame.claim_relic) -- install_claim_log wraps it; put back after
        stub(Events, "fire", Events.fire) -- and wraps Events.fire
        AV._claim_hooked = nil
        AV.install_claim_log()
        AV.journal_register()
        AV.bids = { player1 = {}, player2 = {} }
        Events.fire("on_card_banished", { player_key = "player2", card_name = "Healing Light", source = "bid" })
        local n = #AV.bids.player2
        assert.is_true(n >= 1, "PRECONDITION: the bid is recorded")
        assert.are.equal(1, n, AV.json(AV.bids.player2))
    end)

    it("12a control. with only the journal's observer, the bid is still recorded once", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.journal_register()
        AV.bids = { player1 = {}, player2 = {} }
        Events.fire("on_card_banished", { player_key = "player2", card_name = "Healing Light", source = "bid" })
        assert.are.equal(1, #AV.bids.player2, AV.json(AV.bids.player2))
    end)
end)

describe("S294 pass 3: Chaotic Impulse with no activation says why no spell is offered", function()
    before_each(fresh)
    after_each(teardown)

    local function fire_peek(AV, src)
        stub(Endgame, "claim_relic", Endgame.claim_relic)
        stub(Events, "fire", Events.fire)
        AV._claim_hooked = nil
        AV.C.log = {}
        AV.install_claim_log()
        AV.journal_register()
        Events.fire("on_cards_peeked", { player_key = "player2", cards = { "Healing Light" }, source = src })
        local found_log, found_j = false, false
        for _, l in ipairs(AV.C.log) do
            found_log = found_log or tostring(l):find("no activation is in progress", 1, true) ~= nil
        end
        for _, l in ipairs(AV.journal_events("player1")) do
            found_j = found_j or tostring(l):find("no activation is in progress", 1, true) ~= nil
        end
        return found_log, found_j, AV.json(AV.C.log)
    end

    it("CI1. a Chaotic Impulse reveal outside an activation names the reason, never the card", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        State.current_activation = nil
        local lg, jn, dump = fire_peek(AV, "chaotic_impulse")
        assert.is_true(lg, dump)
        assert.is_true(jn, dump)
        for _, l in ipairs(AV.C.log) do
            -- the peek comes before Ark's Vision may draw the card: the line must not name it
            assert.is_nil(tostring(l):find("Healing Light", 1, true), dump)
        end
    end)

    it("CI1 control. during an activation, or another peek, no such line", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        State.current_activation = { unit_id = "m", ap_remaining = 2, ap = 2 }
        local lg, jn, dump = fire_peek(AV, "chaotic_impulse")
        assert.is_false(lg, dump)
        assert.is_false(jn, dump)
        teardown()
        fresh()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        AV = view("player1")
        State.current_activation = nil
        lg, jn, dump = fire_peek(AV, "molechs_augury")
        assert.is_false(lg, dump)
        assert.is_false(jn, dump)
    end)
end)

describe("S294 pass 3 group 15: the STANDOFF line says why the clock gives the result, and what mill can do", function()
    before_each(fresh)
    after_each(teardown)

    local function so_of(AV, first_short, m, o)
        State.players.player1.mastery, State.players.player2.mastery = m, o
        State.round = 5
        AV.attack_record = function()
            return { last = {}, since = 1, n = { player1 = 0, player2 = 3 } }
        end
        AV.clock = function()
            return {
                first_short = first_short,
                me = { short_round = first_short == "me" and 12 or 14 },
                opp = { short_round = first_short == "opp" and 12 or 14 },
            }
        end
        return AV.standoff("player1")
    end

    -- g043p1 row 33: "as things stand: you win (mastery you 0, enemy 10)" read as false
    it("G15a. a win behind on mastery says it is the enemy's deck running out first", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local so = so_of(AV, "opp", 0, 10)
        assert.are.equal("you win", so.result)
        assert.truthy(so.text:find("only because the enemy's deck runs out first", 1, true), so.text)
        assert.truthy(so.text:find("as things stand: you win (mastery you 0, enemy 10)", 1, true), so.text)
    end)

    it("G15a control. a win that the score agrees with, and both short, get no such clause", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local so = so_of(AV, "opp", 20, 10)
        assert.is_nil(so.text:find("only because", 1, true), so.text)
        so = so_of(AV, "both", 0, 10)
        assert.is_nil(so.text:find("only because", 1, true), so.text)
    end)

    it("G15b. a loss ahead on mastery says your deck runs out first", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local so = so_of(AV, "me", 20, 10)
        assert.are.equal("you lose", so.result)
        assert.truthy(so.text:find("only because your deck runs out first", 1, true), so.text)
    end)

    -- g105p1 / g109p1 / g117p1: mill moved the deck end with no warning
    it("G15c. a unit with Unnerve or Mind Drain on the table: mill can move the deck end", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 0 }, "Tormented Head")
        local AV = view("player1")
        local so = so_of(AV, "opp", 0, 10)
        assert.truthy(so.text:find("mill can move the deck end: " .. AV.code("e") .. " (Unnerve", 1, true), so.text)
        assert.truthy(so.text:find("your deck", 1, true), so.text)
    end)

    it("G15c control. no mill unit: no mill clause", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local so = so_of(AV, "opp", 0, 10)
        assert.is_nil(so.text:find("mill", 1, true), so.text)
    end)
end)

describe("S294 pass 3 group 23: a Thunderous Devastation push is not labelled Knockback", function()
    before_each(fresh)
    after_each(teardown)

    -- g026p1 / g031p1: "KNOCKBACK 5 from Brutal Charge" on Thunderous Devastation's push (X = the damage dealt)
    it("G23a. the push prompt with no pending damage (spells.lua's Devastation raiser) names the spell", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        local AV = view("player1")
        -- the spell's push handler armed on m, as Spells._effect_builders.thunderous_devastation registers it
        Events.on("on_attack_resolved", function() end, { source_id = "spell:thunderous_devastation:m" })
        local t = AV.CHOICE_INFO.knockback_decision(
            { pk = "player1" },
            {},
            { attacker_id = "m", target_id = "e", max_inches = 3 }
        )
        assert.truthy(t and t:find("Thunderous Devastation", 1, true), tostring(t))
        assert.truthy(t:find("up to 3", 1, true), tostring(t))
        assert.is_nil(t:find("KNOCKBACK", 1, true), tostring(t))
    end)

    it("G23a control. a Knockback prompt (pending damage given, registry.lua) keeps its KNOCKBACK label", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 1.6, 1, 0 }, MASHR)
        local AV = view("player1")
        local t = AV.CHOICE_INFO.knockback_decision(
            { pk = "player1" },
            {},
            { attacker_id = "m", target_id = "e", max_inches = 2, pending_damage = 3 }
        )
        assert.truthy(t and t:find("^KNOCKBACK"), tostring(t))
    end)
end)
