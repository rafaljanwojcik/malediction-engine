-- S171 (agent bridge round 18b, the Lua side of reviews 15a-15d, scripts/cache/bridge_games/): docs/dev/agent_bridge.md
-- "Round 18b".
--
--   S3 / T8   kill-plan steps carry both exposure parts at the landing, and a carrier's defeat price; a crossing of
--             Hazardous terrain is worded as a crossing
--   S2 / T3   EXPOSURE states a seen free-move spell and a spell known in the enemy's hand as conditions
--   P4 / T3   the enemy's standard list: cancels / preventions once per change; "list holds" on key own units
--   P1        refused typed deploy points get `nearest`; the zone fan with the real base
--   P2        the husk route retries the rest of claim range
--   S12 S7 T6 R7 R9 J14 R5   the small facts; the Runefold menu line names no card

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"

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

describe("S171 agent bridge round 18b (Lua)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = { hc = Bot.hazard_cost, ha = Bot.hazard_at }
    end)
    after_each(function()
        Bot.hazard_cost, Bot.hazard_at = saved.hc, saved.ha
        if State then
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.deploy_state = nil
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
        end
    end
    local function board(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end
    local function step_line(text)
        for l in (text .. "\n"):gmatch("(.-)\n") do
            if l:find("^  1%. ") then
                return l
            end
        end
        return ""
    end

    it("S3 a kill-plan step whose landing only the enemies' next activations reach says so, not 'none'", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 2)
        card_unit("T", "player2", { 1.6, 1, 0 }, MAULER)
        card_unit("B", "player2", { 0, 1, 1.6 }, MAULER)
        State.units.T.exhausted = true
        State.units.B.exhausted = true
        local AV = board("player1")
        local l = step_line(AV.kill_plan("T").text)
        assert.truthy(l:find("their next activations there: ", 1, true), l)
        assert.is_nil(l:find("exposed there to: none;", 1, true), l)
        assert.is_nil(l:find("exposed there to: none$"), l)
        -- T8: a relic carrier's step names the price of its defeat
        State.units.A.attachments = { "Everlasting Heart" }
        AV = board("player1")
        local l2 = step_line(AV.kill_plan("T").text)
        assert.truthy(l2:find("its defeat: the enemy +", 1, true), l2)
        assert.truthy(l2:find("you -10", 1, true), l2)
    end)

    it("T8 a move whose route crosses Hazardous terrain but ends outside it is a crossing", function()
        base()
        card_unit("A", "player1", { -5, 1, 0 }, MAULER)
        card_unit("T", "player2", { 0, 1, 0 }, MAULER, 2)
        Bot.hazard_cost = function()
            return 3, 0
        end
        Bot.hazard_at = function()
            return 0
        end
        local AV = board("player1")
        local l = step_line(AV.kill_plan("T").text)
        assert.truthy(l:find("it crosses Hazardous terrain on the way: 3 as it enters", 1, true), l)
        assert.is_nil(l:find("it ends in Hazardous", 1, true), l)
        Bot.hazard_at = function()
            return 3
        end
        AV = board("player1")
        local l2 = step_line(AV.kill_plan("T").text)
        assert.truthy(l2:find("it ends in Hazardous terrain", 1, true), l2)
    end)

    it("S2 a free-move spell seen played is a stated condition on the exposure; never seen, none", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 7)
        card_unit("E", "player2", { 7, 1, 0 }, MAULER)
        local AV = board("player1")
        local x0 = AV.exposure("A")
        assert.truthy(x0 and x0.text, "fixture: E reaches A")
        assert.is_nil(x0.text:find("Liastrum Stride", 1, true), x0.text)
        State.players.player2.discard = { "Liastrum Stride" }
        -- S311 (triage6 E23): a seen-played copy is cast from the hand: one card in it
        State.players.player2.hand = { "Healing Light" }
        AV = board("player1")
        local x = AV.exposure("A")
        assert.truthy(x.text:find("with Liastrum Stride (seen played): " .. AV.code("E"), 1, true), x.text)
        -- it cannot pay for it: no condition
        State.players.player2.echo = 0
        AV = board("player1")
        assert.is_nil(AV.exposure("A").text:find("Liastrum Stride", 1, true))
    end)

    it("T3 a damage spell known to be in the enemy's hand is a stated condition on the exposure", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 5)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        local AV = board("player1")
        assert.is_nil(AV.exposure("A").text:find("Ravenous Swarm", 1, true))
        AV.known_top.player2 = {
            card = "Ravenous Swarm",
            round = 2,
            deck_n = 1,
            played0 = 0,
            piles0 = 0,
            shuffles0 = 0,
            by = "Chaotic Impulse",
        }
        AV._exp_cache = nil
        local t = AV.exposure("A").text
        assert.truthy(
            t:find("+ Ravenous Swarm (known in its hand: revealed by Chaotic Impulse in R2; 4 dmg", 1, true),
            t
        )
        -- still on top of its deck (not drawn): not in its hand
        State.players.player2.deck = { "X" }
        AV._exp_cache = nil
        assert.is_nil(AV.exposure("A").text:find("Ravenous Swarm", 1, true))
    end)

    local LIST = { "Ward of Valcaris", "Ward of Valcaris", "Neutralizing Ward", "Unmake", "Telekinesis", MAULER }

    it("P4 the enemy standard list's cancels / preventions, once and again when the seen count changes", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        local AV = board("player1")
        assert.is_nil(AV.view().opp.standard_list, "no list (the mod, a custom deck): nothing")
        AV.standard_deck = function(pk)
            return (pk == "player2") and LIST or nil
        end
        local s = AV.view().opp.standard_list
        assert.are.equal(
            -- S265: "still to come" (printed minus its face-up piles) in place of "seen played"
            "enemy standard list: 3 cancels / preventions (1x Neutralizing Ward, 2x Ward of Valcaris), 3 still to come",
            s
        )
        assert.is_nil(AV.view().opp.standard_list, "said once")
        State.players.player2.discard = { "Ward of Valcaris" }
        local s2 = AV.view().opp.standard_list
        assert.truthy(s2 and s2:find(", 2 still to come", 1, true), tostring(s2))
    end)

    it("P4 list holds: the standard-list cards that can defeat or move a key own unit, once a round", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 10)
        card_unit("O", "player1", { -8, 1, 0 }, MAULER, 10)
        State.units.A.attachments = { "Everlasting Heart" }
        local AV = board("player1")
        AV.standard_deck = function(pk)
            return (pk == "player2") and LIST or nil
        end
        local tr = table.concat(AV.traits("A"), " | ")
        assert.truthy(tr:find("Telekinesis (moves a unit)", 1, true), tr)
        assert.truthy(tr:find("Unmake (10 damage, any unit)", 1, true), tr)
        assert.is_nil(tr:find("Ward of Valcaris", 1, true), tr)
        assert.is_nil(table.concat(AV.traits("A"), " | "):find("list holds", 1, true), "once a round")
        -- not a carrier, denier or claimer: nothing
        assert.is_nil(table.concat(AV.traits("O"), " | "):find("list holds", 1, true))
        -- a new round; Unmake's only copy seen played; a unit Unmake cannot kill
        State.round = 4
        State.players.player2.discard = { "Unmake" }
        local tr2 = table.concat(AV.traits("A"), " | ")
        assert.is_nil(tr2:find("Unmake", 1, true), tr2)
        assert.truthy(tr2:find("Telekinesis", 1, true), tr2)
        State.round = 5
        State.players.player2.discard = {}
        State.units.A.health, State.units.A.max_health = 11, 11
        assert.is_nil(table.concat(AV.traits("A"), " | "):find("Unmake", 1, true))
    end)

    it("P1 a refused typed deploy point gets the nearest legal one; the zone fan uses the real base", function()
        base()
        State.round = 1
        State.current_phase = "deploy"
        State.deploy_state = { staged = { player1 = { { card_name = MAULER } } } }
        State.deployment_zone = { player1 = 1, player2 = 2 }
        local AV = board("player1")
        local zp = AV.zone_points("player1", 1, 2)
        assert.are.equal(2, #zp)
        assert.is_true(AV.place_ok("player1", 1, { zp[1][1], 1.1, zp[1][2] }))
        local res = AV.query({ op = "check_place", target = { zp[1][1] * 0.55, zp[1][2] * 0.55 } })
        assert.truthy(res.refused, AV.json(res))
        assert.truthy(res.nearest and res.nearest.x, AV.json(res))
        assert.is_true(AV.place_ok("player1", 1, { res.nearest.x, 1.1, res.nearest.z }))
        assert.truthy(res.refused:find("nearest legal point for it", 1, true), res.refused)
        local ok = AV.query({ op = "check_place", target = { zp[1][1], zp[1][2] } })
        assert.is_nil(ok.nearest)
    end)

    it("P2 a husk whose 0.6-inch ring is all bases is reached within the rest of claim range", function()
        base()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("A", "player1", { -6, 1, 0 }, MAULER)
        local AV = board("player1")
        local calls = {}
        local real = AV.reach_spot
        AV.reach_spot = function(uid, tx, tz, stop, moves, step)
            calls[#calls + 1] = stop
            if #calls == 1 then
                return { left = 99, moves = 0 }
            end
            return real(uid, tx, tz, stop, moves, step)
        end
        local x = AV.husk_reach("A", "husk_1")
        assert.are.equal(2, #calls)
        assert.is_true(calls[2] - calls[1] > 0.3, "the second try is the rest of claim range")
        assert.is_true(x.could == true, AV.json(x))
        -- both fail: the unit is named, not left out
        AV.reach_spot = function()
            return { left = 99, moves = 0 }
        end
        local y = AV.husk_reach("A", "husk_1")
        assert.is_true(y.no_route == true, AV.json(y))
        assert.truthy(AV.husk_race().text:find("no legal path to claim range this round", 1, true))
    end)

    it("S12 the attacker's AT STAKE at a pending-damage prompt is net of the target's reductions", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 1.6, 1, 0 }, MAULER)
        local AV = board("player1")
        local real = Templates.reduced_for
        Templates.reduced_for = function(_, d)
            return d - 1
        end
        local st = AV.prompt_stakes({
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "A", target_id = "T", pending_damage = 9 },
        })
        Templates.reduced_for = real
        assert.are.equal(8, st.damage)
        assert.are.equal(9, st.pending)
    end)

    it("S7 Ark's Vision: a looked-at non-spell no longer where it was is not put on top", function()
        base()
        local AV = board("player1")
        State.players.player1.deck = { "Unmake", "X", MAULER }
        local s = AV.legacy_prompt_info("player1", "arks_vision", { cards = { MAULER, "Unmake" } })
        assert.truthy(s:find(MAULER .. " is no longer where you looked at it", 1, true), s)
        State.players.player1.deck = { MAULER, "Unmake" }
        local s2 = AV.legacy_prompt_info("player1", "arks_vision", { cards = { MAULER, "Unmake" } })
        assert.is_nil(s2:find("no longer where", 1, true), s2)
    end)

    it("R7 a full prevention whose Divine Retribution the ally cannot use says why", function()
        base()
        card_unit("D", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 10, 1, 0 }, MAULER)
        local AV = board("player1")
        State._legacy_effects = { player1 = { "Divine Retribution" } }
        local t = AV.retribution_tail({ source = "attack", source_unit_id = "E" }, "D")
        assert.truthy(t:find("Divine Retribution not offered", 1, true), t)
        State.units.E.position = { 1.6, 1, 0 }
        Engagement.update()
        assert.are.equal("", AV.retribution_tail({ source = "attack", source_unit_id = "E" }, "D"))
        State._legacy_effects = {}
        State.units.E.position = { 10, 1, 0 }
        Engagement.update()
        assert.are.equal("", AV.retribution_tail({ source = "attack", source_unit_id = "E" }, "D"))
    end)

    it("R5 SPELLS IN HAND for a side ahead at the shared short Refresh: no 'race need (1)'", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 20, 1, 0 }, MAULER, 1)
        State.players.player1.hand = { "Unmake" }
        local AV = board("player1")
        local ids = { "A", "T" }
        local rows = AV.spell_sums("player1", ids, { me = { need = 30, decided_at = { round = 9, need = 0 } } })
        for _, r in ipairs(rows) do
            assert.is_nil(r.text:find("race need (1)", 1, true), r.text)
        end
        State.units.T.health = 50
        local rows2 = AV.spell_sums("player1", ids, { me = { need = 30, decided_at = { round = 9, need = 0 } } })
        assert.are.equal(0, #rows2)
    end)

    it("the other seat's Runefold menu line names no card; the pick names the one played", function()
        base()
        local AV = board("player1")
        State.players.player2.discard = { "Twin Flames", "Liastrum Stride" }
        local d = { type = "action_choose_action", player_key = "player2", context = {} }
        local t = AV.opp_answer_text(
            d,
            "runefold Twin Flames",
            { action = "legacy", legacy_name = "Runefold Acquisition" },
            "runefold Twin Flames"
        )
        assert.are.equal("runefold (a spell from its discard)", t)
        assert.is_nil(t:find("Twin Flames", 1, true))
    end)
    it("T6 a free-position skill prompt says any legal point is accepted, with its free hits", function()
        base()
        card_unit("P", "player1", { 0, 1, 0 }, MAULER, 1)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "P", ap_remaining = 2 }
        local AV = board("player1")
        local d = {
            type = "action_select_skill_position",
            player_key = "player1",
            context = { unit_id = "P", skill_name = "Teleport" },
        }
        local res = AV._l.describe({ pk = "player1", kind = "decision", decision = d })
        assert.truthy(tostring(res.info):find("any point on the battlefield", 1, true), tostring(res.info))
        assert.truthy(tostring(res.info):find("LETHAL possible", 1, true), tostring(res.info))
    end)

    it("R9 the race defeats list carries the need its entries were judged against (after the claims now)", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 1.6, 1, 0 }, MAULER)
        State.players.player1.mastery = 20
        local AV = board("player1")
        local hv = { { id = "husk_1", mine = { AV.code("A") }, theirs = {}, deny_mine = {} } }
        local r = AV.race("player1", { "A", "T" }, hv)
        assert.are.equal(10, r.me.defeats_need, AV.json(r.me))
    end)

    it("J14 Writhing Pain in hand: the kill plan's figure with it cast first", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("T", "player2", { 1.6, 1, 0 }, MAULER, 8)
        State.players.player1.hand = { "Writhing Pain" }
        local AV = board("player1")
        local t = AV.kill_plan("T").text
        local a, b = t:match("cumulative kill (%d+)%%"), t:match("cast first in [^:]+: cumulative kill (%d+)%%")
        assert.truthy(b, t)
        assert.is_true(tonumber(b) > tonumber(a), t)
    end)
end)
