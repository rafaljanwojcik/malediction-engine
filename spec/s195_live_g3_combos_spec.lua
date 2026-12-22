-- live_g3 (2026-12-06, Opus on Blue/Auric vs the Normal bot): 'combos M6' listed "spell on it: Rebounding Throw" for
-- a melee unit (RNG 0) with Feral Gauntlets, while the action menu said "NOT OFFERED (no valid target now)" and the
-- cast was refused. The engine then followed S31 fix round F17 (the thrower needed RNG above 0); `combos` read the
-- card's first filter alone ("allies") and never the rest of the cast's slots. The owner's ruling of 2026-12-06 lets
-- an RNG 0 thrower throw (the card's 6 inches); combos keeps the whole-cast check.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local AURIC = "Auric Evenhand" -- rng 0
local MAULER = "Cabra Mauler"
local AMBUSHER = "Farsight Ambusher" -- rng 12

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

describe("S195 live_g3 (Lua view): combos and Rebounding Throw", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 6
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

    local function av()
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player2"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    local function setup(thrower_card)
        card_unit("M6", "player2", { 0, 1.1, 0 }, thrower_card)
        card_unit("E1", "player1", { 4.5, 1.1, 0 }, MAULER, 2)
        State.units.M6.attachments = { "Feral Gauntlets" }
        State.players.player2.hand = { "Rebounding Throw" }
        State.players.player2.echo = 13
    end

    -- AMENDED 2026-12-06 by the owner's ruling (docs/decisions.md, "Rebounding Throw": "it should allow it even for
    -- melee only units"): M6 (Auric, RNG 0, Feral Gauntlets) now throws at E1 4.5" away, and combos says so. The
    -- whole-cast check stays: a thrower whose RNG is printed '-' gets "spell on it, not now".
    it("a melee thrower (RNG 0) is listed for Rebounding Throw; a printed '-' RNG thrower is not", function()
        setup(AURIC)
        local AV = av()
        local def = Spells.DEFINITIONS["Rebounding Throw"]
        assert.is_false(Combat.validate_ranged_attack("M6", "E1").valid, "fixture: M6 has no ranged attack of its own")
        assert.is_true(AV.spell_has_targets("player2", def, "M6"), "the card's 6 inches: M6 throws")
        local text = tostring(AV.combos("M6").text)
        assert.truthy(text:find("spell on it: Rebounding Throw", 1, true), text)
        -- a thrower that can never make a ranged attack (RNG printed '-'), and no other thrower
        State.units.M6.card_name = "Paxos Gorehorn"
        assert.is_true(Combat.printed_stat_is_null("M6", "rng"), "fixture: RNG '-'")
        AV._rc = {}
        assert.is_false(AV.spell_has_targets("player2", def))
        text = tostring(AV.combos("M6").text)
        assert.is_nil(text:find("spell on it: Rebounding Throw", 1, true), text)
        assert.truthy(text:find("spell on it, not now: Rebounding Throw", 1, true), text)
        assert.truthy(text:find("printed '-'", 1, true), text)
    end)

    it(
        "the deploy equip prompt says when Hammerhaft's Heritage draws (after the step, FAQ WILL OF THE FORGE)",
        function()
            local AV = av()
            local d = { type = "deploy_equip_select", player_key = "player2" }
            local function info()
                return tostring(AV.prompt_info({ pk = "player2", kind = "decision" }, d, {}, {}) or "")
            end
            assert.is_nil(info():find("Hammerhaft", 1, true), "no legacy, no line")
            State._legacy_effects = { player2 = { "Will of the Forge" } }
            assert.is_true(AV.has_legacy("player2", "Hammerhaft's Heritage"), "fixture: the legacy carries the skill")
            local t = info()
            -- S278 (faults7 gap 39): "or at once when nothing is left to equip" added
            assert.truthy(
                t:find("after this deploy step ends (after 'done', or at once when nothing is left to equip)", 1, true),
                t
            )
            assert.is_nil(
                tostring(AV.prompt_info({ pk = "player1", kind = "decision" }, d, {}, {}) or ""):find("Hammerhaft"),
                "the other seat's prompt: its own legacy only"
            )
        end
    )

    -- PR #35's board (seed 3, test_console.TestConsoleRound3): reach promised M5 an attack after its free (Dash) move,
    -- and 'move to reach E2!' stopped "the free move (Dash) leg to (-1.2,5.8) is refused by the move check (exceeds
    -- speed)". The leg ends at the unit's full SPD; it was stored rounded to 0.1, and the rounded point can lie past
    -- the SPD (the menu's own free move offered (-1.2,6))
    it("a Dash leg reach promises passes the move check as it is sent (rounded)", function()
        local tried, with_dash = 0, 0
        for k = 0, 11 do
            State.init()
            State.round = 3
            State.current_phase = "action"
            local a = 2 * math.pi * k / 12 + 0.13
            local ux, uz = 0.04 + 0.01 * k, 0.03
            card_unit("M1", "player2", { ux, 1.1, uz }, "Boneclaw Raider")
            card_unit("E1", "player1", { ux + math.cos(a) * 11, 1.1, uz + math.sin(a) * 11 }, MAULER)
            local AV = av()
            AV._rc = {}
            local okr, x = pcall(AV.reach_one, "M1", "E1", AV.reach_ctx("M1"), true, true)
            local am = okr and type(x) == "table" and x.after_move or nil
            tried = tried + 1
            if am and am.dash then
                with_dash = with_dash + 1
                local v = Movement.validate_move("M1", { am.dash.x, 1.1, am.dash.z })
                assert.is_true(
                    v.valid,
                    string.format("k=%d: the leg (%s,%s): %s", k, am.dash.x, am.dash.z, tostring(v.reason))
                )
                assert.is_nil(AV.dash_route_refusal("M1", am.dash, am), "k=" .. k)
            end
        end
        assert.is_true(with_dash >= 6, "fixture: reach takes the Dash leg (" .. with_dash .. " of " .. tried .. ")")
    end)

    -- PR #35's board (seed 11, test_console.TestConsoleRound3 test_place_near_lands_next_to_the_unit): 'place near M1'
    -- stopped "place near M1 at (10.9,-7.9): closes in your M1 (no legal move once placed here)": the point farthest
    -- from the enemy was taken whatever it did to M1, while other points next to M1 boxed in nothing
    it("place near takes a point that boxes in no own unit when one exists", function()
        card_unit("M1", "player2", { 0, 1.1, 0 }, MAULER)
        card_unit("E1", "player1", { 20, 1.1, 0 }, MAULER)
        State.current_phase = "deploy"
        State.deploy_state = { staged = { player2 = { { card_name = MAULER } } } }
        local AV = av()
        AV.place_ok = function()
            return true
        end
        -- M1 is boxed in by a unit placed on its far (-x) side only: the side the old pick preferred
        AV.can_leave = function(uid)
            local pr = State.units.__ab_deploy_probe
            if uid == "M1" and pr then
                return pr.position[1] > -0.5
            end
            return true
        end
        AV._leave_cache = nil
        local res = AV.place_near("M1", 1)
        assert.is_nil(res.error, AV.json(res))
        assert.is_nil(res.closes_in, AV.json(res))
        assert.is_true(res.x > -0.5, AV.json(res))
        -- every point boxes it in: the farthest one is still given, with the words
        AV.can_leave = function(uid)
            return not (uid == "M1" and State.units.__ab_deploy_probe)
        end
        AV._leave_cache = nil
        res = AV.place_near("M1", 1)
        assert.are.same({ AV.code("M1") }, res.closes_in)
        assert.is_true(res.x < -1, AV.json(res))
    end)

    it("a ranged thrower in range is still listed", function()
        setup(AMBUSHER)
        local AV = av()
        assert.is_true(Combat.validate_ranged_attack("M6", "E1").valid, "fixture: M6 can shoot E1")
        local res = AV.combos("M6")
        local text = tostring(res.text or table.concat(res.lines or {}, "\n"))
        assert.truthy(text:find("spell on it: Rebounding Throw", 1, true), text)
    end)
end)
