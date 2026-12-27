-- live_setup_g1 (2026-12-06, Opus on Blue vs the Normal bot): the agent view's faults found in that game
-- (docs/dev/agent_bridge.md "Live game live_setup_g1").
--
--   F3   'move to reach E5 ranged' refused "destination overlaps obstacle Astarian Pathways" while a legal spot to
--        shoot from existed (the move to (3.1,-4.1), then the attack, was legal): the reach planner tried only the
--        40 spots that move the least, every one of them on the terrain piece
--   F4a  a two-move reach (a husk's claim range) ignored a Boosting piece the first move ends on (+2 SPD on the next
--        move): M4 was told it could not get to husk_2 and then did
--   F4e  a Divine Retribution counter-attack's roll line in the agent's EVENTS says what it is, as the game log
--        does (Combat.resolve_attack's opts.log_tag)

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local AMBUSHER = "Farsight Ambusher" -- spd 6, rng 12
local REVENANT = "Armored Revenant"
local MAULER = "Cabra Mauler" -- spd 6

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function region_rect(guid, name, x0, z0, x1, z1, kind)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local cx, cz = (x0 + x1) / 2, (z0 + z1) / 2
    Terrain.register_terrain({
        guid = guid,
        card_name = name,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = kind, polygon = poly } },
        skills = {},
    })
end

describe("S194 live_setup_g1 (Lua view)", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
        Terrain.reset()
        Engagement.reset()
    end)
    after_each(function()
        Terrain.reset()
        State.pending_decision = nil
        State.current_activation = nil
        _tts_mock.restore()
    end)

    local function av(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player2"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    it("F3. a reach spot past an obstacle is found (the 40 checked spots no longer all stand on it)", function()
        card_unit("M3", "player2", { 4.5, 1.1, 0 }, AMBUSHER)
        card_unit("E5", "player1", { -12, 1.1, 0 }, REVENANT)
        -- a terrain piece across the line to the target: every spot in range that moves the least stands on it;
        -- the legal ones are round its corners, near the rim of the 6" move
        region_rect("ap", "Astarian Pathways", -1, -3, 1, 3, "short")
        local AV = av("player2")
        -- precondition (the live game's 'move 3.1,-4.1' then 'attack E5'): a spot to shoot from exists
        local okv, v = pcall(Movement.validate_move, "M3", { 0.5, 1.1, -4.25 })
        assert.is_true(okv and v and v.valid, "fixture: the corner spot is a legal move: " .. tostring(v and v.reason))
        assert.is_true(AV.attack_ok_from("M3", "E5", { 0.5, 1.1, -4.25 }, "ranged"), "fixture: and in range")
        local rp = AV.reach_point("M3", "E5")
        assert.is_nil(rp.error, "a legal spot exists: " .. tostring(rp.error))
        assert.are.equal("ranged", rp.attack_type)
        local okv2, v2 = pcall(Movement.validate_move, "M3", { rp.x, 1.1, rp.z })
        assert.is_true(okv2 and v2 and v2.valid, "the spot found is legal")
        assert.is_true(AV.attack_ok_from("M3", "E5", { rp.x, 1.1, rp.z }, "ranged"), "and the attack is legal there")
    end)

    it("F3b. with no legal spot, the obstacle is still the reason given", function()
        card_unit("M3", "player2", { 4.5, 1.1, 0 }, AMBUSHER)
        card_unit("E5", "player1", { -12, 1.1, 0 }, REVENANT)
        region_rect("ap", "Astarian Pathways", -1, -14, 1, 14, "short")
        local AV = av("player2")
        local rp = AV.reach_point("M3", "E5")
        -- faults of runs 10-11 (item 1; amended on purpose): the block is named; its fix round (amended on purpose):
        -- this piece's block is its whole footprint, so no "not the whole piece" tail
        -- (S341 R25: with no nearer point, the way out follows the obstacle's words)
        local head = "destination overlaps the short block @(0,0) r14 of Astarian Pathways"
        assert.are.equal(head, rp.error:sub(1, #head), rp.error)
        assert.truthy(
            rp.error:find("; boxed in: no legal point nearer " .. AV.code("E5") .. " within this move", 1, true),
            rp.error
        )
    end)

    it("F4a. a husk two moves away is reachable when the first move ends on a Boosting piece", function()
        card_unit("M4", "player2", { 0, 1.1, 0 }, MAULER)
        card_unit("E1", "player1", { 0, 1.1, -20 }, MAULER)
        local poly = { { 4, -3 }, { 7, -3 }, { 7, 3 }, { 4, 3 } }
        Terrain.register_terrain({
            guid = "ap",
            card_name = "Astarian Pathways",
            position = { 5.5, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 5.5, 0 }, 0),
            skills = { { name = "Boosting", level = 1 } },
        })
        State.husks = { husk_2 = { position = { 15, 1.1, 0 }, active = true } }
        local AV = av("player2")
        -- preconditions, the engine's own: 6" onto the piece, then 7.25" (SPD 8 there) to claim range
        assert.are.equal(6, AV.spd_of("M4"))
        local v1 = Movement.validate_move("M4", { 6, 1.1, 0 })
        assert.is_true(v1.valid, "fixture: the first move: " .. tostring(v1.reason))
        local u = State.units.M4
        local old = u.position
        u.position = { 6, 1.1, 0 }
        assert.are.equal(8, AV.spd_of("M4"), "fixture: Boosting there")
        local v2 = Movement.validate_move("M4", { 13.3, 1.1, 0 })
        u.position = old
        assert.is_true(v2.valid, "fixture: the second move: " .. tostring(v2.reason))
        local x = AV.husk_reach("M4", "husk_2")
        assert.is_true(x.could, "two moves reach claim range with the boost")
        -- and without the piece's skill, they do not (12" of moves, 13.25" to go)
        State.terrain_pieces[1].skills = {}
        Terrain.reset()
        local AV2 = av("player2")
        local x2 = AV2.husk_reach("M4", "husk_2")
        assert.is_not_true(x2.could)
    end)

    it("F4e. a tagged attack's roll line carries the tag, also after on_attack_result rewrites it", function()
        card_unit("M", "player1", { 0, 1.1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1.1, 0 }, REVENANT)
        local AV = av("player2")
        AV.install("player2")
        Combat.resolve_attack("M", "E", "melee", 12, { log_tag = "Divine Retribution" })
        Combat.resolve_attack("M", "E", "melee", 12)
        local lines = {}
        for _, s in ipairs(AV.journal_events("player2")) do
            if s:find("d20=", 1, true) then
                lines[#lines + 1] = s
            end
        end
        assert.are.equal(2, #lines, table.concat(lines, " | "))
        assert.truthy(lines[1]:find("Divine Retribution: ", 1, true), lines[1])
        assert.is_nil(lines[2]:find("Divine Retribution", 1, true), "an untagged attack: " .. lines[2])
        -- the result seam rewrites the line it noted (S190): the tag stays
        AV.journal_reset()
        local r = Combat.resolve_attack("M", "E", "melee", 12, { log_tag = "Divine Retribution" })
        Events.fire("on_attack_result", { attacker_id = "M", target_id = "E", attack_type = "melee", result = r })
        local after = {}
        for _, s in ipairs(AV.journal_events("player2")) do
            if s:find("d20=", 1, true) then
                after[#after + 1] = s
            end
        end
        assert.are.equal(1, #after, table.concat(after, " | "))
        assert.truthy(after[1]:find("Divine Retribution: ", 1, true), after[1])
    end)
end)
