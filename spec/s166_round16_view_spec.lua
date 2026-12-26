-- S166 (agent bridge round 16, the Lua side: reviews 13a-13d in scripts/cache/bridge_games/): the seat's view facts
-- (lua/agent_view.lua). docs/dev/agent_bridge.md "Round 16 -- the Lua side".
--
--   G1 E5     the damage a unit suffers by activating: STATS, the unit-pick row (and its stop), kill plans, RACE
--   G3        every skill of a unit, compact
--   E2        Distract in the modifiers, odds and kill plans (a stated condition)
--   E3        Draining Presence caps a unit not yet active at 1 AP in kill plans and reach
--   E4 F6     kill_plan all carries the figure
--   E1 (view) the after-Distract figure is the engine's

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAPTOR = "Bloodfeast Raptor" -- Dire 3
local PENITENT = "Revalis Penitent" -- Noxious Fumes 2, Decaying 2
local CUSTODIAN = "Brighthold Custodian" -- Distract
local TRAGEDY = "Tragedy of the Wronged" -- Draining Presence
local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"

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

local function skill_level(card_name, skill)
    for _, s in ipairs(CARD_DB[card_name].skills or {}) do
        if s.name == skill then
            return s.level
        end
    end
    return nil
end

describe("S166 agent bridge round 16 (Lua view facts)", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
    end

    local function av(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        return AV
    end

    it("fixtures: the card skills these examples rest on", function()
        assert.are.equal(3, skill_level(RAPTOR, "Dire"))
        assert.truthy(skill_level(PENITENT, "Decaying"))
        assert.truthy(skill_level(PENITENT, "Noxious Fumes"))
        assert.truthy(skill_level(CUSTODIAN, "Distract"))
        assert.truthy(skill_level(TRAGEDY, "Draining Presence"))
    end)

    it("G1. a 3-hp unit engaged with a Dire-3 enemy: DEFEATED on activation, in STATS and on its pick row", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 3)
        card_unit("A2", "player1", { -10, 1, -10 }, MAULER)
        card_unit("R", "player2", { 1.6, 1, 0 }, RAPTOR)
        local AV = av("player1")
        local ad = AV.activation_damage("A")
        assert.truthy(ad and ad.lethal, AV.json(ad))
        assert.are.equal(3, ad.dmg)
        assert.truthy(ad.text:find("Dire of " .. AV.code("R") .. " 3", 1, true), ad.text)
        assert.truthy(ad.text:find("hp 3 -> DEFEATED", 1, true), ad.text)
        local worth = Combat.defeat_mastery(MAULER)
        assert.truthy(ad.text:find("+" .. worth .. " to the enemy", 1, true), ad.text)
        local v = AV.view(false)
        local row = nil
        for _, u in ipairs(v.units) do
            if u.id == AV.code("A") then
                row = u
            end
        end
        assert.truthy(table.concat(row.traits, "|"):find("on activation: Dire", 1, true), AV.json(row.traits))
        -- not lethal at 4 hp, and no Dire for a unit not engaged
        State.units.A.health = 4
        assert.is_nil(AV.activation_damage("A").lethal)
        assert.truthy(AV.activation_damage("A").text:find("hp 4 -> 1", 1, true))
        assert.is_nil(AV.activation_damage("A2"))
        State.units.A.health = 3
        -- the unit pick: the fact before the pick, and a stop (another unit can be picked)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        AV.bot_answers = function()
            return {
                { label = "activate A", value = { unit_id = "A" } },
                { label = "activate A2", value = { unit_id = "A2" } },
            }
        end
        local d = { type = "action_select_unit", player_key = "player1", context = {} }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local ra = nil
        for _, o in ipairs(opts) do
            if o.target and AV.uid_of(o.target) == "A" then
                ra = o
            end
        end
        assert.truthy(ra, AV.json(opts))
        -- round 17 (review14d M12): the fact is the row's `on_activation` only (core.py renders it), not its text too
        assert.is_nil(ra.text and ra.text:find("DEFEATED", 1, true), AV.json(ra))
        assert.truthy(ra.stops and #ra.stops == 1, AV.json(ra))
        assert.truthy(ra.on_activation and ra.on_activation:find("DEFEATED", 1, true) and ra.on_activation_lethal)
    end)

    it("G1. kill plans: a unit its activation damage defeats is no step, said with the fact", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 3)
        card_unit("R", "player2", { 1.6, 1, 0 }, RAPTOR)
        local AV = av("player1")
        local kp = AV.kill_plan("R")
        assert.are.equal(0, #kp.plan, kp.text)
        assert.truthy(kp.text:find("none of your units", 1, true), kp.text)
        State.units.A.health = 10
        AV._rc = {}
        local kp2 = AV.kill_plan("R")
        assert.are.equal(1, #kp2.plan, kp2.text)
        assert.truthy(kp2.text:find("on activation: Dire", 1, true), kp2.text)
    end)

    it(
        'E5. Decaying on an own 1-hp unit; Noxious Fumes of an enemy within 6"; RACE counts the certain defeat',
        function()
            base()
            card_unit("P", "player2", { 0, 1, 0 }, PENITENT, 1)
            card_unit("M", "player1", { 4, 1, 0 }, MAULER, 8)
            local AV = av("player2")
            local ad = AV.activation_damage("P")
            assert.truthy(ad and ad.lethal, AV.json(ad))
            assert.truthy(ad.text:find("Decaying", 1, true), ad.text)
            local fumes = skill_level(PENITENT, "Noxious Fumes")
            local am = AV.activation_damage("M")
            assert.truthy(
                am and am.text:find("Noxious Fumes of " .. AV.code("P") .. " " .. fumes, 1, true),
                AV.json(am)
            )
            assert.are.equal(8 - fumes, am.after)
            local v = AV.view(false)
            local certain = v.race and v.race.opp and v.race.opp.certain
            assert.truthy(certain and certain[1] and certain[1].unit == AV.code("P"), AV.json(v.race))
        end
    )

    it("G3. the STATS skills line lists every printed skill, levels where they matter", function()
        base()
        card_unit("R", "player2", { 1.6, 1, 0 }, RAPTOR)
        local AV = av("player1")
        local s = AV.skills_line("R")
        assert.truthy(s and s:find("Dire 3", 1, true), tostring(s))
        for _, sk in ipairs(CARD_DB[RAPTOR].skills) do
            assert.truthy(s:find(sk.name, 1, true), sk.name .. " in " .. s)
        end
        local v = AV.view(false)
        for _, u in ipairs(v.units) do
            if u.id == AV.code("R") then
                assert.are.equal(s, u.skills)
            end
        end
    end)

    it("E2. Distract: a modifier, the odds' DISTRACT line, the kill plan's condition", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("A2", "player1", { 0, 1, -1.9 }, MAULER)
        card_unit("C", "player2", { 1.7, 1, 0 }, CUSTODIAN, 7)
        local AV = av("player1")
        local mods = AV.damage_mods("C")
        local found = false
        for _, m in ipairs(mods) do
            if m.name == "Distract of " .. AV.code("C") and m.applied == false then
                found = true
            end
        end
        assert.is_true(found, AV.json(mods))
        local od = AV.odds("A", "C")
        assert.truthy(od.text:find("DISTRACT: " .. AV.code("C"), 1, true), od.text)
        -- at 1 hp every hit kills; Distract turns the one hit into a 1-damage graze that still kills, so take 2 hp:
        -- a plain hit (2+) kills, the converted one (1) does not
        State.units.C.health = 2
        local od2 = AV.odds("A", "C")
        local plain = od2.text:match("this one attack: mean dmg [%d%.]+, kills (%d+)%%")
        local dk = od2.text:match("the kill chance if it does: plain (%d+)%%")
        assert.truthy(plain and dk and tonumber(dk) < tonumber(plain), od2.text)
        State.units.C.health = 7
        local kp = AV.kill_plan("C")
        assert.truthy(kp.text:find("DISTRACT:", 1, true), kp.text)
        assert.truthy(kp.distract_kill and kp.kill and kp.distract_kill < kp.kill, AV.json(kp))
        -- one hit converted to 1 damage on a 4-hp unit: the plan's kill with Distract is the chance of two
        -- or more hits landing later; never the plain figure
        State.units.C.exhausted = true
        AV._rc = {}
        local kp2 = AV.kill_plan("C")
        assert.is_falsy(kp2.text:find("DISTRACT:", 1, true), kp2.text)
        local mods2 = AV.damage_mods("C")
        local na = false
        for _, m in ipairs(mods2) do
            if m.note == "not available: exhausted" and m.name:find("Distract", 1, true) then
                na = true
            end
        end
        assert.is_true(na, AV.json(mods2))
    end)

    it("E2. swings_kill_distract: a lethal hit becomes the critical-graze damage", function()
        local AV = (function()
            base()
            return av("player1")
        end)()
        local sw = { p = { crit_hit = 0, hit = 1, graze = 0, crit_graze = 0 }, dmg = { hit = 5, crit_graze = 1 } }
        assert.are.equal(1, AV.swings_kill({ sw }, 5))
        assert.are.equal(0, AV.swings_kill_distract({ sw }, 5, 1))
        assert.are.equal(1, AV.swings_kill_distract({ sw, sw }, 5, 1))
        local sm = { p = { hit = 1 }, dmg = { hit = 10, crit_graze = 6 } }
        assert.are.equal(1, AV.swings_kill_distract({ sm }, 6, 1), "Smite's 5 still lands on the graze")
    end)

    it(
        "E3. a unit engaged with Draining Presence, not yet active: one attack in the kill plan, the cap named",
        function()
            base()
            card_unit("K", "player1", { 0, 1, 0 }, MAULER)
            card_unit("T", "player2", { 1.7, 1, 0 }, TRAGEDY)
            local AV = av("player1")
            local kp = AV.kill_plan("T")
            assert.are.equal(1, #kp.plan, kp.text)
            assert.are.equal(1, kp.plan[1].attacks, kp.text)
            assert.truthy(kp.text:find("AP cap: Draining Presence of " .. AV.code("T"), 1, true), kp.text)
        end
    )

    it("E4 / F6. kill_plan all prints the plan's own figure", function()
        base()
        -- S320 (triage8 H3): Mauler attackers (no Dash): a Raider's free move then a charge reaches C (6 + 12 + 1)
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("A2", "player1", { -1, 1, -1.5 }, MAULER)
        card_unit("B", "player2", { 2.5, 1, 0 }, MAULER, 3)
        card_unit("C", "player2", { -12, 1, 12 }, RAIDER)
        local AV = av("player1")
        local kp = AV.kill_plan("B")
        local r = AV.query({ op = "kill_plan", target = "ALL" })
        local pct = string.format("%d%%", math.floor(kp.kill * 100 + 0.5))
        assert.truthy(r.text:find(AV.code("B") .. ": kill " .. pct, 1, true), r.text)
        assert.truthy(r.text:find(AV.code("C") .. ": none of your units", 1, true), r.text)
    end)

    it("E6. the only denier of a husk: its STATS line, and RACE counts the claims its defeat opens", function()
        base()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("D", "player1", { -1.3, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.3, 1, 0 }, MAULER)
        State.players.player1.mastery, State.players.player2.mastery = 10, 25
        local AV = av("player1")
        local sd = AV.sole_denier("D")
        assert.truthy(sd, "D alone holds back E's claim")
        assert.are.equal(10, sd.gain)
        local worth = Combat.defeat_mastery(MAULER)
        assert.are.equal(25 + worth + 10, sd.to)
        assert.truthy(sd.text:find("husk_1 by " .. AV.code("E"), 1, true), sd.text)
        assert.truthy(table.concat(AV.traits("D"), "|"):find("only denier", 1, true))
        -- a second denier: no one is the only one
        card_unit("D2", "player1", { 0, 1, 1.3 }, MAULER)
        Engagement.update()
        assert.is_nil(AV.sole_denier("D"))
    end)

    it("H2. both decks short at one Refresh: the race needs the enemy's total + 1 there", function()
        base()
        State.round = 6
        local d1, d2 = {}, {}
        for i = 1, 6 do
            d1[i], d2[i] = RAIDER, RAIDER
        end
        State.players.player1.deck, State.players.player2.deck = d1, d2
        State.players.player1.mastery, State.players.player2.mastery = 20, 20
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 1.7, 1, 0 }, MAULER)
        local AV = av("player1")
        assert.are.equal("both", AV.clock("player1").first_short, "precondition")
        local rc = AV.race("player1", { "A", "B" }, {})
        assert.are.equal(1, rc.me.decided_at.need)
        local found = false
        for _, x in ipairs(rc.me.defeats) do
            found = found or x.target == AV.code("B")
        end
        assert.is_true(found, AV.json(rc.me))
    end)

    it("E8. the bot's plan marker never reaches a label or the other seat's line", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 1.7, 1, 0 }, MAULER)
        local AV = av("player1")
        assert.are.equal("target B", AV.strip_planned("planned B"))
        assert.are.equal("Twin Flames", AV.strip_planned("planned Twin Flames"))
        AV.bot_answers = function()
            return { { label = "planned B", value = { target_id = "B" } } }
        end
        local d = { type = "action_select_spell_target", player_key = "player1", context = {} }
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            assert.is_nil(tostring(o.label):find("planned", 1, true), o.label)
        end
        local w = AV.opp_answer_text(d, "planned B", { target_id = "B" }, "planned B {target_id=B}", function()
            return false
        end)
        assert.is_nil(tostring(w):find("planned", 1, true), tostring(w))
    end)

    it("G10 / F13. Chaotic Bargain's face-up discard and a runefold pick are told by card", function()
        base()
        local AV = av("player1")
        local no = function()
            return false
        end
        local yes = function()
            return true
        end
        local pick = { type = "action_choose_action", player_key = "player2", context = {} }
        AV.opp_answer_text(pick, "cast Chaotic Bargain", { action = "spell", card_name = "Chaotic Bargain" }, "x", no)
        local d = {
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { card_name = "Chaotic Bargain" },
        }
        local w = AV.opp_answer_text(d, "Twin Flames", { card_name = "Twin Flames" }, "Twin Flames {card_name=x}", yes)
        assert.truthy(tostring(w):find("discards Twin Flames  [revealed]", 1, true), tostring(w))
        local rp = { type = "runefold_pick", player_key = "player2", context = {} }
        local w2 =
            AV.opp_answer_text(rp, "Twin Flames", { card_name = "Twin Flames" }, "Twin Flames {card_name=x}", yes)
        assert.truthy(tostring(w2):find("plays from its discard Twin Flames", 1, true), tostring(w2))
    end)

    it("D11. knockback / pull: the giving-up row (value 0) comes last", function()
        base()
        local AV = av("player1")
        for _, ty in ipairs({ "knockback_decision", "pull_decision" }) do
            local zero = (ty == "knockback_decision") and "no push" or "no pull"
            AV.bot_answers = function()
                return { { label = zero, value = 0 }, { label = "1 inch", value = 1 } }
            end
            local dd = { type = ty, player_key = "player1", context = {} }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = dd })
            assert.are.equal(zero, opts[#opts].label, AV.json(opts))
        end
    end)

    it("H10. one attack on a refreshed Persist unit: 0% with Persist used", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("P", "player2", { 1.7, 1, 0 }, "Dead-at-Arms", 1)
        local AV = av("player1")
        local od = AV.odds("A", "P")
        assert.truthy(od.text:find("kills 0% with Persist used", 1, true), od.text)
        State.units.P.exhausted = true
        local od2 = AV.odds("A", "P")
        assert.is_nil(od2.text:find("with Persist used", 1, true), od2.text)
    end)

    it("F2. the enemy's Legacy in the view; a Runefold enemy's discard spell is castable from there", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 3)
        card_unit("B", "player2", { 20, 1, 20 }, MAULER)
        State.players.player2.legacy_card = "Runefold Gauntlet"
        State._legacy_effects = { player2 = { "Runefold Gauntlet" } }
        State.players.player2.discard = { "Liastrum Discharge" }
        State.players.player2.echo = 5
        local AV = av("player1")
        local v = AV.view(false)
        assert.are.equal("Runefold Gauntlet", v.opp.legacy and v.opp.legacy.card)
        local ex = table.concat(AV.spell_exposure("player2") or {}, " | ")
        local rfc = CARD_DB["Liastrum Discharge"].echo_cost + 1
        assert.truthy(
            ex:find("castable from there in its activations, Runefold Acquisition, " .. rfc .. " echo", 1, true),
            ex
        )
        assert.is_nil(ex:find("a copy may be in its hand", 1, true), ex)
    end)

    it("G2. Trample Through: each listed point names what the shift passes over", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("S", "player2", { 3, 1, 0.3 }, RAIDER, 3)
        local AV = av("player1")
        local vic = Spells.trample_victims("A", State.units.A.position, { 6, 1.1, 0 })
        assert.are.same({ "S" }, vic)
        assert.are.same({}, Spells.trample_victims("A", State.units.A.position, { 0, 1.1, 6 }))
        AV.bot_answers = function()
            return {
                { label = "point a", value = { destination = { 6, 1.1, 0 } } },
                { label = "point b", value = { destination = { 0, 1.1, 6 } } },
            }
        end
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = { card_name = "Trample Through", unit_id = "A" },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local a, b = nil, nil
        for _, o in ipairs(opts) do
            if o.label == "point a" then
                a = o
            elseif o.label == "point b" then
                b = o
            end
        end
        local want = "passes over: " .. AV.code("S") .. " 3 (hp 3 -> DEFEATED"
        assert.truthy(a and a.text and a.text:find(want, 1, true), AV.json(a))
        assert.truthy(b and b.text and b.text:find("passes over: no unit", 1, true), AV.json(b))
    end)

    it("H5. ending the last unit that can deny an enemy claim this round stops ('end!' ends it)", function()
        base()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("E", "player2", { 1.3, 1, 0 }, MAULER)
        card_unit("M", "player1", { -4, 1, 0 }, MAULER)
        local AV = av("player1")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("M")
        AV._rc = {}
        local st = AV.last_denier_stop("player1", "M")
        assert.truthy(st and st:find("last unit that can deny husk_1", 1, true), tostring(st))
        -- a second own unit still to act that can deny it too: no stop
        card_unit("M2", "player1", { -4, 1, 2 }, MAULER)
        Engagement.update()
        AV._rc = {}
        assert.is_nil(AV.last_denier_stop("player1", "M"))
    end)

    it("H7. the own units closed in are a view fact every action view (AB.route_out)", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("A2", "player1", { 5, 1, 0 }, MAULER)
        local AV = av("player1")
        AV.route_out = function(uid)
            return (uid == "A") and "closed in: no legal move" or nil
        end
        AV._closed_cache = nil
        local v = AV.view(false)
        assert.are.equal(1, #(v.me.closed_in or {}), AV.json(v.me.closed_in))
        assert.are.equal(AV.code("A"), v.me.closed_in[1].id)
        State.units.A.exhausted = true
        AV._closed_cache = nil
        assert.is_nil(AV.view(false).me.closed_in)
    end)

    it("F7. a move toward of the own Seeker or a carrier names who can attack it where it lands", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 20, 1, 0 }, MAULER)
        local AV = av("player1")
        AV.exposed_at = function()
            return { "E1 (ranged, after a move)" }
        end
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("A")
        local r = AV.query({ op = "toward", unit = AV.code("A"), target = { 5, 0 } })
        -- round 17 (review14a J6): every unit's landing names who can attack it there, not only a Seeker / carrier
        assert.are.same({ "E1 (ranged, after a move)" }, r.exposed)
        State.units.A.attachments = { "Everlasting Heart" }
        local r2 = AV.query({ op = "toward", unit = AV.code("A"), target = { 5, 0 } })
        assert.are.same({ "E1 (ranged, after a move)" }, r2.exposed)
    end)

    it("F3. the runefold row says Molech's Augury reveals the top card next", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        local AV = av("player1")
        State._legacy_effects = { player1 = { "Runefold Gauntlet" } }
        AV.runefold_cards = function()
            return { { name = "Twin Flames", cost = 3 } }
        end
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("A")
        AV.bot_answers = function()
            return {
                { label = "runefold", value = { action = "legacy", legacy_name = "Runefold Acquisition" } },
                { label = "end activation", value = "end" },
            }
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "A" } }
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            if tostring(o.label):find("^runefold") then
                row = o
            end
        end
        assert.truthy(
            row and row.text and row.text:find("Molech's Augury reveals your top card", 1, true),
            AV.json(row)
        )
    end)

    it("H6. two heals resolving at once (the engine's em-dash labels): the order is immaterial", function()
        base()
        local AV = av("player1")
        local dash = " " .. string.char(226, 128, 148) .. " "
        local ctx = {
            options = {
                { label = "Regeneration" .. dash .. "Vorendal, the Dreadheart", value = "a" },
                { label = "Martyr's Vexillum", value = "b" },
            },
        }
        assert.is_true(AV.order_immaterial(ctx))
        ctx.options[2].label = "Decaying" .. dash .. "X"
        assert.is_nil(AV.order_immaterial(ctx))
    end)

    it("E1 (view). the Distract prompt's after figure is the engine's (1 + the attack's named extra)", function()
        base()
        card_unit("C", "player2", { 1.7, 1, 0 }, CUSTODIAN)
        local AV = av("player2")
        local st = AV.prompt_stakes({
            type = "distract",
            player_key = "player2",
            context = { target_id = "C", damage = 10, after_distract = 6 },
        })
        assert.are.equal(6, st and st.after_reaction and st.after_reaction.damage, AV.json(st))
    end)
end)
