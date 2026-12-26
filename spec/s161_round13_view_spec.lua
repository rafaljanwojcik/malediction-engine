-- S161 (agent bridge round 13, the Lua side: review10a-d in scripts/cache/bridge_games/): the seat's view facts
-- (lua/agent_view.lua) and the console's enemy deck list (scripts/agent_bridge/bridge.lua).
-- docs/dev/agent_bridge.md "Round 13 -- the Lua side (view)".
--
--   U2 / X9   the deck-clock end: decided by the totals (net to the enemy's total), every attackable enemy with its
--             worth, what is held at that Refresh, "the same result" beside the exposure
--   U3 / X5   a carrier's husk: the owner's own claim back, the net in plain numbers, the kill plan's CARRIER line
--   X4        the kill plan's turn order (alternation, the Frenzied order)
--   T7 / U5   the absorbers at a damage spell's target; Rush of Salvation's reach; no point found said plainly
--   T4 / W10  a grant's scope (Hit and Run its bearer after a kill; Rush of Salvation never; Last Wail a Spirit)
--   T6        the deck clock's takers (Barter nets 0, Call to Arms 1, Rewrite Destiny 0)
--   B16 (10)  an opening hand not drawn yet counts in setup
--   W6, W7    Empower Spell in spell damage; a push / pull's landing and Hazardous terrain; the hazard stop's words
--   T9        a move point the engine nudges is judged where the engine lands it
--   X10, W4   'place near' away from the enemy, the Frenzied and Death Throes facts at a point
--   prompts   Ark's Vision; public slot choices; Dilemma labels; Caldera's Fist; push / bid words; the raw re-prompt;
--             a retaliation offer and Entrap; Entrap's grant; Overwatch; the dead "first unit"; the neutral order;
--             an area spell that hits nothing; position spells seen; the damage-order pick; a pull's bearer
--   ruling 24 the enemy's standard deck list
--   cost      no husk line once none is open; an empty kill plan in one line; the kill plan's notes once

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local RELIC = "Everlasting Heart"
local EXEMPLAR = "Truestone Exemplar" -- Protection 2
local BOAR = "Cursehost Boar" -- Death Throes 3, hp 6
local PAXOS = "Paxos Gorehorn" -- Frenzied
local SCHOLAR = "Conclave Scholar" -- Empower Spell 1
local SKIRMISHER = "Twinblades Skirmisher" -- Hit and Run
local SENTINEL = "Arcane Sentinel" -- Overwatch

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

local function text_of(x)
    if type(x) == "table" then
        return table.concat(x, "\n")
    end
    return tostring(x)
end

local function ids()
    local out = {}
    for uid in pairs(State.units) do
        out[#out + 1] = uid
    end
    table.sort(out)
    return out
end

local function deck_of(n, card)
    local d = {}
    for i = 1, n do
        d[i] = card or RAIDER
    end
    return d
end

describe("S161 agent bridge round 13 (Lua view facts)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved.hazard_at, saved.hazard_cost = Bot.hazard_at, Bot.hazard_cost
    end)
    after_each(function()
        Bot.hazard_at, Bot.hazard_cost = saved.hazard_at, saved.hazard_cost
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

    -- A (player1) at the centre; B (player2) in melee reach of it; C (player2) far away
    local function board(me)
        State.init()
        State.round = 10
        State.current_phase = "action"
        State._legacy_effects = {}
        -- S320 (triage8 H3): A is no Dash unit (a Raider's free move then a charge reaches C: 6 + 12 + 1)
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 2.5, 1, 0 }, MAULER)
        card_unit("C", "player2", { -12, 1, 12 }, RAIDER)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        return AV
    end

    it(
        "U2 / X9. both decks short at one Refresh, behind: the gap to the enemy's total and every attackable enemy",
        function()
            local AV = board("player1")
            State.players.player1.deck = deck_of(6)
            State.players.player2.deck = deck_of(6)
            State.players.player1.mastery, State.players.player2.mastery = 20, 35
            State.players.player1.hand = { MAULER, "Unmake" }
            State.players.player1.echo = 12
            local ck = AV.clock("player1")
            assert.are.equal("both", ck.first_short, "precondition: both short together")
            local rc = AV.race("player1", ids(), {})
            -- catches: the gap to 40 (20) in place of the enemy's total
            assert.are.equal(16, rc.me.decided.net)
            assert.truthy(
                rc.me.decided.text:find("+16 net to be ahead there (+15 to draw)", 1, true),
                rc.me.decided.text
            )
            -- B is worth less than the 20 to 40, and is listed all the same, with its worth and its attacker
            local worth = Combat.defeat_mastery(MAULER)
            assert.is_true(worth < 20, "precondition: no single kill reaches 40")
            assert.are.equal(1, #rc.me.attackable, AV.json(rc.me))
            assert.are.equal(AV.code("B"), rc.me.attackable[1].target)
            assert.are.equal(worth, rc.me.attackable[1].worth)
            assert.truthy(table.concat(rc.me.attackable[1].by, ","):find(AV.code("A"), 1, true))
            assert.are.equal(1, rc.me.attackable_rest)
            assert.truthy(rc.me.held.text:find("you hold 1 unit in hand (" .. MAULER, 1, true), rc.me.held.text)
            assert.truthy(rc.me.held.text:find("12 echo, 2 cards", 1, true), rc.me.held.text)
            assert.truthy(rc.opp.same_result:find("the enemy reaching 40 before the R", 1, true), rc.opp.same_result)
            -- ahead: none of it (catches: the gate `m < o` dropped)
            State.players.player1.mastery = 36
            local rc2 = AV.race("player1", ids(), {})
            assert.is_nil(rc2.me.decided)
            assert.is_nil(rc2.me.attackable)
            assert.is_nil(rc2.opp.same_result)
            -- level: AMENDED S163 (live drive 1, L3): a level shared short Refresh is a draw as things stand, so the
            -- plain clock line says it and none of the alarm block is built (it was: decided net 1 and the list; the
            -- first live view showed that block at 0-0 in setup). The owner's rule: the alarm is for a seat the clock
            -- is against (short first, or behind at a shared short Refresh).
            -- AMENDED AGAIN S166 (round 16, review13d H1, the v30 ten-round 20-20 standoff): level at a shared short
            -- Refresh builds the block again ("+1 net to be ahead there (+0 to draw)"); setup and 0-0 in round 1 stay
            -- silent (the L3 case, below)
            State.players.player1.mastery = 35
            local rc3 = AV.race("player1", ids(), {})
            assert.are.equal(1, rc3.me.decided.net)
            assert.truthy(rc3.me.decided.text:find("+1 net to be ahead there (+0 to draw)", 1, true))
            State.players.player1.mastery, State.players.player2.mastery = 0, 0
            local r0 = State.round
            State.round = 1
            local rc4 = AV.race("player1", ids(), {})
            assert.is_nil(rc4.me.decided)
            State.round = r0
        end
    )

    it("U2. the seat short first: the attackable list and the same result, no 'decided' line", function()
        local AV = board("player1")
        State.players.player1.deck = deck_of(2)
        State.players.player2.deck = deck_of(20)
        State.players.player1.mastery, State.players.player2.mastery = 30, 10
        assert.are.equal("me", AV.clock("player1").first_short, "precondition")
        local rc = AV.race("player1", ids(), {})
        assert.is_nil(rc.me.decided)
        assert.are.equal(AV.code("B"), rc.me.attackable[1].target)
        assert.truthy(rc.opp.same_result, "short first: a loss there whatever the totals")
        -- the enemy short first: nothing
        State.players.player1.deck = deck_of(20)
        State.players.player2.deck = deck_of(2)
        local rc2 = AV.race("player1", ids(), {})
        assert.is_nil(rc2.me.attackable)
    end)

    it("U3 / X5. an enemy carrier's husk: the owner's own units claim it back, the net in numbers", function()
        local AV = board("player1")
        card_unit("K", "player2", { 10, 1, 0 }, RAIDER)
        State.units.K.attachments = { RELIC }
        -- F 1.6" from K's centre: 0.45" from a husk's base there (Raider 0.75, husk 0.4): in claim range
        card_unit("F", "player2", { 10, 1, 1.6 }, RAIDER)
        Engagement.update()
        local t, sp = AV.carrier_spot_text("K")
        assert.are.same({ AV.code("F") }, sp.reclaim)
        -- catches: only the seat's claim said ("your claim there now DENIED by F")
        -- (round 14: the compact CARRIERS wording, one reclaim clause and the net)
        assert.truthy(t:find("their reclaim: " .. AV.code("F") .. " (+10 back at the end phase", 1, true), t)
        assert.truthy(t:find('unless a unit of yours is within 1" then: none', 1, true), t)
        local rc = AV.race("player1", ids(), {})
        local ct = rc.me.carriers[1].text
        assert.truthy(ct:find("(net 0 if reclaimed)", 1, true), ct)
        -- an engaged owner unit cannot claim (Endgame.can_claim_relic step 4): not a reclaimer
        card_unit("G", "player1", { 10, 1, 3.1 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("F"), "precondition: F engaged with G")
        local _, sp2 = AV.carrier_spot_text("K")
        assert.are.same({}, sp2.reclaim)
        -- a seat unit within 1" of the spot is named as the one there now
        assert.are.equal(AV.code("G"), (sp2.foe[1] or sp2.foe_nearest or {}).id)
    end)

    it("X5. the kill plan on a carrier names the reclaim and the plan's units ending at the husk", function()
        local AV = board("player1")
        card_unit("K", "player2", { 10, 1, 0 }, RAIDER, 1)
        State.units.K.attachments = { RELIC }
        card_unit("F", "player2", { 10, 1, 1.6 }, RAIDER)
        -- M in base contact with K on the side away from F (F stays unengaged, so it may claim)
        card_unit("M", "player1", { 11.6, 1, -0.6 }, MAULER)
        Engagement.update()
        assert.is_false(Engagement.is_engaged("F"), "precondition: F is free to claim")
        local kp = AV.kill_plan("K").text
        assert.truthy(kp:find("  CARRIER: its defeat gives you +", 1, true), kp)
        assert.truthy(kp:find("if it claims it back: you +", 1, true), kp)
        assert.truthy(kp:find("your plan's units ending within 1\" of that husk: " .. AV.code("M"), 1, true), kp)
    end)

    it("X4. the kill plan states the enemy activations between steps and the Frenzied order", function()
        local AV = board("player1")
        card_unit("P", "player1", { -10, 1, -10 }, PAXOS)
        card_unit("D", "player1", { 2.5, 1, 1.6 }, RAIDER)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local to = AV.turn_order("player1", { "A", "D" })
        -- P (Frenzied) activates first: A is the seat's 2nd activation, D its 3rd; the enemy (B, C) has 2 left
        assert.are.same({ AV.code("P") }, to.forced[1])
        assert.are.equal(1, to.before[1])
        assert.are.equal(2, to.before[2])
        -- catches: the enemy's count not capped by the units it has left
        State.units.C.exhausted = true
        local to2 = AV.turn_order("player1", { "A", "D" })
        assert.are.equal(1, to2.before[2])
        State.units.C.exhausted = false
        -- P exhausted: no forced unit; A at once (the seat is next), one enemy activation before D
        State.units.P.exhausted = true
        local to3 = AV.turn_order("player1", { "A", "D" })
        assert.is_nil(to3.forced[1])
        assert.are.equal(0, to3.before[1])
        assert.are.equal(1, to3.before[2])
        -- the kill plan's step line says it
        local kp = AV.kill_plan("B").text
        assert.truthy(kp:find("turn order: 1 enemy activation before this step", 1, true), kp)
    end)

    -- S276 (run 5, A): the cumulative % assumes every step's unit is alive and in place at its turn; a step with an
    -- enemy activation before it says the plan's kill without its swings
    it("X4b. a step after an enemy activation says the kill if its unit falls first", function()
        local AV = board("player1")
        card_unit("P", "player1", { -10, 1, -10 }, PAXOS)
        card_unit("D", "player1", { 2.5, 1, 1.6 }, RAIDER)
        card_unit("F", "player1", { 2.5, 1, -1.6 }, RAIDER)
        State.units.B.health = 14
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.units.P.exhausted = true
        Engagement.update()
        local r = AV.kill_plan("B")
        local kp = r.text
        local steps = {}
        for line in kp:gmatch("[^\n]+") do
            if line:match("^  %d+%. ") then
                steps[#steps + 1] = line
            end
        end
        local n = #r.plan
        assert.are.equal(3, n, "PRECONDITION: three steps: " .. kp)
        assert.are.equal(0, r.plan[1].enemy_before, "PRECONDITION: the first step goes at once")
        assert.is_true((r.plan[n].enemy_before or 0) > 0, "PRECONDITION: an enemy activation before the last")
        local function pc(x)
            return AV.pct_n(x) .. "%"
        end
        -- the first step: no enemy before it, no clause
        assert.is_nil(steps[1]:find("falls first", 1, true), steps[1])
        -- the last step: without its swings the plan reads the step before's figure
        local last = "if " .. r.plan[n].unit .. " falls first: kill " .. pc(r.plan[n - 1].p_kill)
        assert.truthy(steps[n]:find(last, 1, true), steps[n])
        -- a middle step: the plan's kill without ITS swings (steps 1 and 3), not the step before's figure
        if (r.plan[2].enemy_before or 0) > 0 then
            local k2 = tonumber(steps[2]:match("if " .. r.plan[2].unit .. " falls first: kill (%d+)%%"))
            assert.truthy(k2, steps[2])
            assert.is_true(k2 > AV.pct_n(r.plan[1].p_kill), steps[2])
        end
        -- the fixed note says what the % assumes
        assert.truthy(
            kp:find("the % assumes every step's unit is still alive and the target still in reach", 1, true),
            kp
        )
        assert.is_nil(kp:find("the % is not changed by it", 1, true), kp)
    end)

    it("X4c. a one-step plan says no 'falls first', even after an enemy activation", function()
        local AV = board("player1")
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        local r = AV.kill_plan("B")
        assert.are.equal(1, #r.plan, "PRECONDITION: one step: " .. r.text)
        assert.is_true((r.plan[1].enemy_before or 0) > 0, "PRECONDITION: an enemy activation first: " .. r.text)
        assert.is_nil(r.text:find("falls first", 1, true), r.text)
    end)

    it("X4d. with Persist ready on the target, the 'falls first' kill uses Persist as the headline does", function()
        local AV = board("player1")
        card_unit("B", "player2", { 2.5, 1, 0 }, "Deadeye Archer", 8)
        card_unit("D", "player1", { 2.5, 1, 1.6 }, RAIDER)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        assert.is_true(AV.persist_ready("B"), "PRECONDITION: B can Persist")
        local r = AV.kill_plan("B")
        local n = #r.plan
        assert.are.equal(2, n, "PRECONDITION: two steps: " .. r.text)
        assert.is_true((r.plan[2].enemy_before or 0) > 0, "PRECONDITION: an enemy activation before step 2")
        local p1 = r.plan[1]
        assert.are_not.equal(AV.pct_n(p1.p_kill), AV.pct_n(p1.kill_no_persist), "PRECONDITION: Persist matters")
        local line = r.text:match("\n  2%. [^\n]*")
        assert.truthy(line:find("falls first: kill " .. AV.pct_n(p1.p_kill) .. "%", 1, true), line)
    end)

    it("T7. a damage spell's target row names the Protection absorber; W6 Empower Spell is added", function()
        local AV = board("player1")
        card_unit("X", "player2", { 4.1, 1, 0 }, EXEMPLAR)
        Engagement.update()
        assert.is_true(#AV.protection_absorbers("B") > 0, "precondition: X may absorb for B")
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = "Twin Flames", valid_targets = { "B" }, max_targets = 2 },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local row = nil
        for _, o in ipairs(opts) do
            if o.target == AV.code("B") then
                row = o
            end
        end
        assert.truthy(row, AV.json(opts))
        assert.truthy(tostring(row.text):find("PROTECTION " .. AV.code("X") .. " (Protection 2", 1, true), row.text)
        assert.truthy(tostring(row.text):find("may absorb it (their choice)", 1, true), row.text)
        -- W6: the active caster's Empower Spell, after the target's reductions
        card_unit("S", "player1", { -3, 1, 0 }, SCHOLAR)
        State.current_activation = { unit_id = "S", ap_remaining = 2, granted_actions = {} }
        AV.cur.full_item = nil
        local opts2 = AV.options({ pk = "player1", kind = "decision", decision = d })
        local row2 = nil
        for _, o in ipairs(opts2) do
            if o.target == AV.code("B") then
                row2 = o
            end
        end
        -- catches: the card's number alone ("takes 2 of 2")
        assert.truthy(
            tostring(row2.text):find("takes 3 of 2+1 (Empower Spell, " .. AV.code("S") .. ")", 1, true),
            row2.text
        )
        local got = AV.spell_damage_empowered("B", 2, 1, "S")
        assert.are.equal(3, got)
        -- the kill plan's cards line too
        State.players.player1.hand = { "Twin Flames" }
        State.players.player1.echo = 10
        local kp = AV.kill_plan("B").text
        assert.truthy(kp:find("Twin Flames (2): takes 3 of 2+1 (Empower Spell", 1, true), kp)
        assert.truthy(kp:find("PROTECTION " .. AV.code("X") .. " may absorb it", 1, true), kp)
    end)

    it(
        "U5. Rush of Salvation: who can end nearby the defender; no point found is said, never the bot's centre",
        function()
            local AV = board("player1")
            card_unit("R", "player1", { 4, 1, -4 }, RAIDER)
            card_unit("Q", "player1", { -14, 1, -14 }, RAIDER)
            local tc = { target_id = "A" }
            local pt = AV.rush_reach("R", tc, "player1", 12)
            assert.truthy(pt, 'R is 16" of move from A')
            local def = Spells.DEFINITIONS["Rush of Salvation"]
            assert.is_true(def.target_slots[2].position_filter({ pt.x, 1.1, pt.z }, { "R" }, nil, "player1", tc))
            local none, n = AV.rush_reach("Q", tc, "player1", 12)
            assert.is_nil(none)
            -- S272: two rings of 12 (and the engine's own sampler's point, when it finds one)
            assert.is_true(n >= 24, tostring(n))
            -- the target rows say it
            local d = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = { card_name = "Rush of Salvation", valid_targets = { "R", "Q" }, trigger_context = tc },
            }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local by = {}
            for _, o in ipairs(opts) do
                if o.target then
                    by[o.target] = o
                end
            end
            assert.truthy(
                tostring(by[AV.code("R")].text):find("can end nearby " .. AV.code("A"), 1, true),
                AV.json(opts)
            )
            assert.truthy(tostring(by[AV.code("Q")].text):find("no legal landing shown nearby", 1, true), AV.json(opts))
            -- the position prompt with no legal point by its own check: cancel only, said
            local pd = {
                type = "action_select_spell_slot_position",
                player_key = "player1",
                context = {
                    unit_id = "Q",
                    card_name = "Rush of Salvation",
                    check = function()
                        return false
                    end,
                },
            }
            local po = AV.full_options({ pk = "player1", kind = "decision", decision = pd })
            assert.are.equal(1, #po, AV.json(po))
            assert.are.equal("cancel", po[1].kind)
            assert.truthy(po[1].text:find("NO LEGAL POINT FOUND for " .. AV.code("Q"), 1, true), po[1].text)
        end
    )

    it(
        "T4 / W10. a grant's scope: Hit and Run its bearer after a kill, Rush of Salvation never, Last Wail a Spirit",
        function()
            local AV = board("player1")
            card_unit("H", "player2", { 6, 1, 6 }, SKIRMISHER)
            local hr = nil
            for _, e in ipairs(AV.public_extenders("player2")) do
                if e.name == "Hit and Run" then
                    hr = e
                end
            end
            assert.truthy(hr, "precondition: Hit and Run is a public extender of H")
            -- catches: every unit of the seat credited with it
            assert.is_false(AV.extender_ok(hr, "B"))
            assert.is_true(AV.extender_ok(hr, "H"))
            assert.are.equal("after a kill", AV.EXT_WHEN["Hit and Run"])
            assert.is_false(AV.extender_ok({ name = "Rush of Salvation", kind = "move" }, "B"))
            assert.is_false(AV.extender_ok({ name = "Last Wail", kind = "move" }, "B"))
            assert.is_false(EffectRegistry.unit_has_subtype("B", "Spirit"), "precondition: B is no Spirit")
            -- an effect with no scope of its own still passes
            assert.is_true(AV.extender_ok({ name = "Forced March", kind = "move" }, "B"))
        end
    )

    it("T6. the clock's takers: Barter nets 0, Rewrite Destiny reorders, Call to Arms takes 1", function()
        local AV = board("player1")
        State.players.player1.hand = { "Barter", "Call to Arms", "Rewrite Destiny" }
        -- S278 (faults7 #14): Call to Arms takes its item only when an item is in the deck
        table.insert(State.players.player1.deck, "Horned Helmet")
        local tk = table.concat(AV.draw_effects("player1", true), "|")
        assert.truthy(tk:find("Call to Arms (in your hand)", 1, true), tk)
        -- catches: "search your deck" / "top two cards of your deck" read as a taker
        assert.is_nil(tk:find("Barter", 1, true), tk)
        assert.is_nil(tk:find("Rewrite Destiny", 1, true), tk)
        assert.are.equal(1, AV.DECK_TAKE["Call to Arms"].n)
    end)

    it("B16 (10). in setup an opening hand still to draw comes off the deck before any Refresh", function()
        local AV = board("player1")
        State.round, State.current_phase = 1, "setup"
        State.players.player1.deck = deck_of(23)
        State.players.player1.hand = deck_of(7)
        State.players.player2.deck = deck_of(30)
        State.players.player2.hand = {}
        local ck = AV.clock("player1")
        -- catches: "you come up short first, 4 Refresh(es) before the enemy" while the enemy had not drawn
        assert.are.equal(13, ck.opp.short_round)
        assert.are.equal(7, ck.opp.opening_draw)
        assert.are.equal(30, ck.opp.deck)
        assert.are.equal("both", ck.first_short)
        -- after the deploy phase starts, a hand of 0 is a hand of 0
        State.current_phase = "deploy"
        assert.are.equal(17, AV.clock("player1").opp.short_round)
    end)

    it("W7. a push's landing and the Hazardous terrain there; the hazard stop names both parts", function()
        local AV = board("player1")
        -- the engine's terrain read stubbed by position (no terrain fixture): x > 3 is Hazardous 3
        Bot.hazard_at = function(p)
            return (p[1] > 3.5) and 3 or 0
        end
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "A", target_id = "B", max_inches = 3 },
        }
        local opts = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        local by = {}
        for _, o in ipairs(opts) do
            by[o.label:match('^push (%d)"') or o.label] = o
        end
        assert.truthy(by["3"] and by["3"].text, AV.json(opts))
        assert.truthy(
            by["3"].text:find("lands at (5.5,0) in Hazardous 3: 3 as it enters, 3 more", 1, true),
            by["3"].text
        )
        assert.truthy(by["1"].text:find("lands at (3.5,0)", 1, true), by["1"].text)
        assert.is_nil(by["1"].text:find("Hazardous", 1, true), by["1"].text)
        -- the stop: 2 on entering after the move, 3 at the next activation start
        Bot.hazard_cost = function()
            return 2, 3
        end
        -- S320: A is a Mauler now (board()); its stops may carry a { text, kind } entry: AB.stop_texts joins them
        local st = AV.stop_texts(AV.move_stops("A", { -3, 1.1, 0 }, { kind = "move", moved = 3 }))
        assert.truthy(
            st:find("2 damage as it enters (after the move), and 3 at its next activation start", 1, true),
            st
        )
    end)

    it("T9. a move point the engine moves is checked where the engine lands it, and said", function()
        local AV = board("player1")
        local real = Phases.move_clamp_core
        local called = nil
        Phases.move_clamp_core = function(uid, dest)
            called = { uid, dest[1], dest[3] }
            return { dest[1] - 0.4, dest[2], dest[3] }, { nudged = true }
        end
        local ok, r = pcall(AV.query, { op = "check_move", unit = AV.code("A"), target = { -3, 0 } })
        Phases.move_clamp_core = real
        assert(ok, r)
        assert.are.same({ "A", -3, 0 }, called)
        assert.is_true(r.valid, AV.json(r))
        assert.truthy(
            r.nudged:find("the engine moves your point (-3,0) to (-3.4,0) (nudged off a base it overlapped", 1, true),
            r.nudged
        )
        assert.are.same({ x = -3.4, z = 0 }, r.landing)
        -- a point the clamps refuse outright (a stack) is refused before the move check
        Phases.move_clamp_core = function()
            return nil, { stacked = true }
        end
        local ok2, r2 = pcall(AV.query, { op = "check_move", unit = AV.code("A"), target = { 2.4, 0 } })
        Phases.move_clamp_core = real
        assert(ok2, r2)
        assert.is_false(r2.valid)
        assert.truthy(r2.reason:find("would stack on another unit", 1, true), r2.reason)
    end)

    it(
        "X10 / W4. 'place near' picks the side away from the enemy; Frenzied and Death Throes facts at a point",
        function()
            local AV = board("player1")
            State.round = 2
            State.current_phase = "deploy"
            State.units.C = nil
            State.units.B.position = { 5, 1, 0 }
            Engagement.update()
            State.deploy_state = { staged = { player1 = { { card_name = PAXOS } } } }
            local res = AV.place_near("A", 1)
            assert.truthy(res.x, AV.json(res))
            -- catches: the ring scanned from +x, the enemy's side
            assert.is_true(res.x < 0, AV.json(res))
            assert.truthy(
                tostring(res.note):find("FRENZIED: at its activation it must charge", 1, true),
                tostring(res.note)
            )
            assert.truthy(tostring(res.note):find("nearest enemy " .. AV.code("B"), 1, true), tostring(res.note))
            -- W4: a Boar placed beside a Boar and a wounded unit of the seat
            card_unit("O", "player1", { -8, 1, -8 }, BOAR)
            card_unit("L", "player1", { -8, 1, -6.4 }, RAIDER, 2)
            local n = AV.place_dt_note("player1", BOAR, { -6.4, 1.1, -8 }, 0.75)
            assert.truthy(n:find("its Death Throes 3 would hit YOURS", 1, true), n)
            assert.truthy(n:find(AV.code("O") .. " hp 6 (Death Throes: a chain)", 1, true), n)
            assert.truthy(n:find(AV.code("L") .. " hp 2 LETHAL", 1, true), n)
            assert.truthy(
                n:find(
                    -- S164 (amended, review12c C11): "if all of them die" read wrong for one unit
                    'within 3" of your Death Throes '
                        .. AV.code("O")
                        .. ": if "
                        .. AV.code("O")
                        .. " is defeated: 3 to it (hp 6 -> 3)",
                    1,
                    true
                ),
                n
            )
            -- a unit with no Death Throes, far from any: nothing
            assert.is_nil(AV.place_dt_note("player1", RAIDER, { 10, 1.1, 10 }, 0.75))
        end
    )

    it("U6. Ark's Vision: its own words, the cards looked at and the deck fact of a drawn spell", function()
        local AV = board("player1")
        State.players.player1.deck = deck_of(21)
        local s = AV.legacy_prompt_info("player1", "arks_vision", { cards = { "Unmake", RAIDER } })
        assert.truthy(s:find("ARK'S VISION", 1, true), s)
        assert.truthy(
            s:find("the cards you looked at, top first: Unmake (channel), " .. RAIDER .. " (unit)", 1, true),
            s
        )
        assert.truthy(s:find("DECK: drawing a spell takes 1 card off your deck (21 -> 20)", 1, true), s)
        assert.truthy(AV.PROMPT_WORDS.arks_vision:find("a spell is drawn", 1, true))
    end)

    it(
        "U7. a public slot choice is told: the Dilemma mode, an amount, a pick from the discard; a deck pick is not",
        function()
            local AV = board("player1")
            local mode = {
                type = "action_select_spell_slot_mode",
                player_key = "player2",
                context = {
                    card_name = "Dilemma of Fate",
                    options = { { value = "heal", label = "x" }, { value = "damage", label = "y" } },
                },
            }
            -- S164 (amended, review12d D1): a spell's prompts make a line only after its cast was begun in the open
            -- (the caster's menu step); the opponent answers Dilemma's mode
            AV.opp_answer_text(
                { type = "action_choose_action", player_key = "player1", context = {} },
                "me",
                { action = "spell", card_name = "Dilemma of Fate" },
                "me"
            )
            local w = AV.opp_answer_text(mode, "me", { card_name = "damage" }, "me {card_name=damage}")
            assert.truthy(w:find("chose: damage (you pick up to two of your enemies: 4 damage each)", 1, true), w)
            AV.C.log = { "[OPP] action_select_spell_slot_mode -> " .. w .. " (act=nil)" }
            AV.C.log_seat = { "player2" }
            -- catches: "(a hidden choice)"
            assert.is_nil(AV.seat_line(1):find("hidden", 1, true), AV.seat_line(1))
            local num = {
                type = "action_select_spell_slot_number",
                context = { card_name = "Somber Surrender", options = { { value = 9, label = "9" } } },
            }
            assert.are.equal("amount 9", AV.slot_public_words(num.type, num.context, { card_name = 9 }))
            local db = Spells.DEFINITIONS["Deadly Bargain"].target_slots[2]
            local ret = AV.slot_public_words(
                "action_select_spell_slot_card_name",
                { card_name = "Deadly Bargain", prompt = db.prompt },
                { card_name = RAIDER }
            )
            assert.are.equal("picks " .. RAIDER .. " from its discard  [revealed]", ret)
            -- S165 (amended, round 15b item 5): Barter's pick comes from the deck but its card text makes it public:
            -- "Search your deck for an item and reveal it" (CARD_DB.Barter.ability_text; card text above every other
            -- authority). The name is told; a deck pick the text does not reveal (Hunter's Sense) stays hidden
            local bs = Spells.DEFINITIONS.Barter.target_slots[1]
            assert.are.equal(
                "Horned Helmet",
                AV.slot_public_words(
                    "action_select_spell_slot_card_name",
                    { card_name = "Barter", prompt = bs.prompt },
                    { card_name = "Horned Helmet" }
                )
            )
            -- the answering seat's labels say who picks the units
            local opts = AV.full_options({ pk = "player2", kind = "decision", decision = mode })
            local labs = {}
            for _, o in ipairs(opts) do
                labs[#labs + 1] = o.label
            end
            local all = table.concat(labs, "|")
            assert.truthy(all:find("the caster (the enemy) picks up to two of YOUR units: 4 damage each", 1, true), all)
            assert.truthy(all:find("the caster (the enemy) picks one of its units: it recovers 8", 1, true), all)
        end
    )

    it("N5 / B2. a used Caldera's Fist is public: the item, the sign, the damage before and after", function()
        local AV = board("player2")
        local d = {
            type = "calderas_fist",
            player_key = "player1",
            context = {
                unit_id = "A",
                damage = 5,
                options = {
                    { label = "Feral Gauntlets (+2 dmg)", name = "cf1" },
                    { label = "Feral Gauntlets (-2 dmg)", name = "cf2" },
                },
            },
        }
        local w = AV.opp_answer_text(d, "me", { card_name = "cf2" }, "me {card_name=cf2}")
        assert.truthy(w:find("Caldera's Fist: destroys Feral Gauntlets on", 1, true), w)
        assert.truthy(w:find("this attack deals 2 fewer damage (5 -> 3)", 1, true), w)
        assert.truthy(w:find("[revealed]", 1, true), w)
        AV.C.log = { "[OPP] calderas_fist -> " .. w .. " {card_name=?} (act=nil)" }
        AV.C.log_seat = { "player1" }
        local s = AV.seat_line(1)
        -- catches: "(a hidden choice)" (5 times in v17)
        assert.truthy(s:find("destroys Feral Gauntlets", 1, true), s)
    end)

    it("B1 / B14. push distances and bids are words; a raw re-prompt names no serialised table", function()
        local AV = board("player2")
        assert.are.equal('push 3"', AV.public_words("knockback_decision", {}, { distance = 3 }))
        assert.are.equal("no pull", AV.public_words("pull_decision", {}, { distance = 0 }))
        assert.are.equal("bids Unmake (" .. CARD_DB.Unmake.echo_cost .. ")", AV.public_words("setup_bid", {}, "Unmake"))
        local w = AV.opp_answer_text(
            { type = "knockback_decision", context = {} },
            "me",
            { distance = 2 },
            "me {distance=2}"
        )
        assert.are.equal('push 2"', w)
        AV.C.log = {
            "[decision] action_select_spell_target: this target cannot be declined "
                .. "(table {destination=<table>}) \226\128\148 re-prompting.",
        }
        AV.C.log_seat = { nil }
        assert.are.equal(
            "[decision] action_select_spell_target: this target cannot be declined: that answer was refused; "
                .. "asked again",
            AV.seat_line(1)
        )
    end)

    it(
        "W5 / N17. a free-hit offer names no attacker; a unit under Entrap control is said to be the seat's own",
        function()
            local AV = board("player1")
            card_unit("D", "player1", { -6, 1, -6 }, RAIDER) -- the active unit, the target's enemy (as M9 in v16)
            State.current_activation = { unit_id = "D", ap_remaining = 1, granted_actions = {} }
            local st = AV.prompt_stakes({
                type = "retaliation_offer",
                player_key = "player1",
                unit_id = "A",
                context = { target_id = "B", kind = "free_hit" },
            })
            -- catches: the active unit (D) named as the attacker
            assert.is_nil(st.attacker, AV.json(st))
            assert.truthy(st.attacks_note:find(AV.code("A") .. " may hit " .. AV.code("B"), 1, true), st.attacks_note)
            State.units.B._entrapped_true_owner = "player1"
            local st2 = AV.prompt_stakes({
                type = "retaliation_offer",
                player_key = "player1",
                unit_id = "A",
                context = { target_id = "B", kind = "free_hit" },
            })
            assert.are.equal("yours", st2.controlled)
            assert.truthy(st2.attacks_note:find("is YOUR unit, controlled by the enemy (Entrap the Mind)", 1, true))
            State.units.B._entrapped_true_owner = nil
        end
    )

    it("W8. Entrap the Mind's grant is named by Entrap, not by the last grant line", function()
        local AV = board("player2")
        AV.C.log = { "[spell] Blue casts Adrenaline Rush (channel) on M2" }
        AV.C.log_seat = { nil }
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "B", ap_budget = 2, ap_balance = true, targets = {} },
        }
        local info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {}))
        assert.truthy(info:find("GRANT Entrap the Mind:", 1, true), info)
        assert.is_nil(info:find("GRANT Adrenaline Rush", 1, true), info)
    end)

    it(
        "X7. the Overwatch holder's prompt: the target, the shot's odds, and that it takes the holder's activation",
        function()
            local AV = board("player2")
            card_unit("S", "player2", { 2.5, 1, 2 }, SENTINEL)
            Engagement.update()
            local d = { type = "overwatch", player_key = "player2", unit_id = "S", context = { mover_id = "A" } }
            local info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {}))
            assert.truthy(
                info:find("OVERWATCH: " .. AV.code("S") .. " may exhaust to attack " .. AV.code("A"), 1, true),
                info
            )
            assert.truthy(info:find("with +2 POW", 1, true), info)
            assert.truthy(info:find("has not activated this round: taking the shot exhausts it", 1, true), info)
        end
    )

    it("X11. the unit pick drops the dead 'first unit' and a unit the Frenzied order refuses", function()
        local AV = board("player1")
        card_unit("P", "player1", { -10, 1, -10 }, PAXOS)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        AV.bot_answers = function()
            return {
                { label = "activate A", value = { unit_id = "A" } },
                { label = "activate P", value = { unit_id = "P" } },
                -- the dead fallback names a unit the engine accepts (P): only its label marks it
                { label = "first unit", value = { unit_id = "P", first = true } },
            }
        end
        local d = { type = "action_select_unit", player_key = "player1", context = {} }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local labs = {}
        for _, o in ipairs(opts) do
            labs[#labs + 1] = o.label
        end
        local all = table.concat(labs, "|")
        assert.is_nil(all:find("first unit", 1, true), all)
        -- catches: A offered while the Frenzied P must go first (Actions.can_activate refuses it)
        assert.is_nil(all:find("activate A", 1, true), all)
        assert.truthy(all:find("activate P", 1, true), all)
    end)

    it("W12. the option order is fixed by kind and label, whatever order the bot ranks them in", function()
        local AV = board("player1")
        local function labels(list)
            AV.bot_answers = function()
                return list
            end
            local d = { type = "action_first_activator", player_key = "player1", context = {} }
            AV.cur.full_item = nil
            local out = {}
            for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
                out[#out + 1] = o.label
            end
            return table.concat(out, "|")
        end
        local a = { label = "I go first", value = { first = "player1" } }
        local b = { label = "defer", value = { first = "player2" } }
        -- catches: the bot's rank (its pick first) deciding the numbers
        assert.are.equal(labels({ a, b }), labels({ b, a }))
        assert.are.equal("amount 00000009", AV.natural_key("amount 9"))
        assert.is_true(AV.natural_key("amount 9") < AV.natural_key("amount 10"))
    end)

    it("W9. an area spell centred on a unit that would hit nothing says so (Heartstab Blast)", function()
        local AV = board("player1")
        State.units.B.position = { 8, 1, 0 }
        Engagement.update()
        local why = AV.area_does_nothing("player1", "Heartstab Blast")
        assert.truthy(why and why:find('no unit is within 1" of any unit it may target', 1, true), tostring(why))
        -- a unit nearby the ally: it does something
        State.units.B.position = { 1.6, 1, 0 }
        Engagement.update()
        assert.is_nil(AV.area_does_nothing("player1", "Heartstab Blast"))
        -- Corpse Explosion defeats its ally: never "nothing"
        assert.is_nil(AV.area_does_nothing("player1", "Corpse Explosion"))
    end)

    it("T14. a position spell the enemy has shown is listed in threats; W3 the damage-order pick; W15", function()
        local AV = board("player1")
        AV.played.player2 = { Telekinesis = 1 }
        local mv = AV.position_spells("player2")
        assert.truthy(mv[1] and mv[1]:find("Telekinesis (3; seen played: cast this game)", 1, true), AV.json(mv))
        local th = AV.threats().text
        assert.truthy(th:find("ALSO SEEN (spells that move a unit", 1, true), th)
        AV.played.player2 = {}
        -- W3: every listed unit takes the damage; the caster picks only the order
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = {
                card_name = "Cataclysmic Blast",
                prompt = "Cataclysmic Blast — choose the next unit to damage",
                valid_targets = { "B", "C" },
                mandatory = true,
            },
        }
        local info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
        assert.truthy(info:find("DAMAGE ORDER", 1, true), info)
        assert.truthy(info:find("every listed unit takes 5 from Cataclysmic Blast", 1, true), info)
        -- W15: a pull's bearer is no absorber
        local st = AV.prompt_stakes({
            type = "pull_decision",
            player_key = "player1",
            context = { target_id = "B", bearer_id = "A" },
        })
        assert.is_nil(st.absorber)
        local sa = AV.prompt_stakes({
            type = "damage_absorb",
            player_key = "player2",
            context = { target_id = "B", bearer_id = "C", damage = 4 },
        })
        assert.are.equal(AV.code("C"), sa.absorber)
    end)

    it(
        "ruling 24. the enemy's standard deck list, a multiset by name; piles only when not known to be standard",
        function()
            local AV = board("player1")
            local r = AV.query({ op = "deck", side = "enemy" })
            -- S265: not refused: the list is unknown, the enemy's public piles are still answered
            assert.is_false(r.standard, AV.json(r))
            assert.truthy(r.text:find("its deck list is unknown", 1, true), r.text)
            AV.standard_deck = function(pk)
                assert.are.equal("player2", pk)
                return { "Unmake", RAIDER, "Unmake" }
            end
            local r2 = AV.query({ op = "deck", side = "enemy" })
            assert.is_true(r2.standard)
            assert.are.same(
                { card = "Unmake", n = 2, left = 2, type = "channel", cost = CARD_DB.Unmake.echo_cost },
                r2.cards[2]
            )
            assert.truthy(r2.text:find("2x Unmake", 1, true), r2.text)
            -- the own deck query is unchanged
            State.players.player1.deck = { RAIDER }
            assert.truthy(AV.query({ op = "deck" }).text:find("YOUR DECK (1 cards", 1, true))
            -- the console's hook: the standard box of the enemy's Seeker (scripts/bot_match/seeker_decks.lua)
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player1",
                log = {},
                offered = function(_, l)
                    return l
                end,
            })
            local AB = dofile("scripts/agent_bridge/bridge.lua")
            State.players.player2.seeker_card = Game.DECKS.sigrith.name
            local names = AB.standard_deck("player2")
            assert.are.equal(30, #names)
            State.players.player2.seeker_card = "Nobody"
            local none, why = AB.standard_deck("player2")
            assert.is_nil(none)
            assert.truthy(why:find("not one of the standard boxes", 1, true))
        end
    )

    it("cost. an empty kill plan is one line; the used husks stay in the view (core.py drops the line)", function()
        local AV = board("player1")
        AV.install_claim_log()
        State.husks = { husk_1 = { position = { -6, 1, -6 }, active = true } }
        AV.view(nil)
        AV.husk_claims.husk_1 = { seat = "player1", uid = "A" }
        State.husks = {}
        -- the data a full view needs is kept (core.py, not the view, leaves the line out)
        assert.are.equal(1, #AV.view(nil).husks)
        -- an enemy nobody can attack: one line
        local kp = AV.kill_plan("C").text
        assert.is_nil(kp:find("\n", 1, true), kp)
        assert.truthy(kp:find(": none of your units can attack it this round (nearest " .. AV.code("A"), 1, true), kp)
        -- catches: the empty plan's list of reasons and notes kept
        assert.is_nil(kp:find("NOT COUNTED", 1, true), kp)
        local k1 = AV.kill_plan("B").text
        assert.truthy(k1:find("NOT COUNTED in the cumulative kill", 1, true), k1)
        -- W11: the target itself is counted where the step attacks from
        assert.truthy(k1:find(AV.code("B") .. " (the target, if it survives)", 1, true), k1)
    end)

    it("W12. giving-up answers always sort last (done staging, skip, pass, decline, cancel)", function()
        local AV = board("player1")
        AV.bot_answers = function()
            return {
                { label = "done staging", value = "done" },
                { label = "decline", value = "decline" },
                { label = "stage " .. RAIDER, value = { card_name = RAIDER } },
                { label = "cancel", value = "cancel" },
                { label = "skip", value = "skip" },
                { label = "pass", value = "pass" },
            }
        end
        local d = { type = "s161_generic_prompt", player_key = "player1", context = {} }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        -- catches: "done staging" (kind answer) first, which made an option-1 pilot stage nothing
        assert.are.equal("stage " .. RAIDER, opts[1].label, AV.json(opts))
        for k = 2, #opts do
            assert.truthy(
                ({ ["done staging"] = 1, decline = 1, cancel = 1, skip = 1, pass = 1 })[opts[k].label],
                opts[k].label
            )
        end
    end)

    it("fields core.py reads: own_activation, after_move_attacks, net_needed, reach_point exposed", function()
        local AV = board("player1")
        State.units.B.position = { 5, 1, 0 }
        Engagement.update()
        State.current_activation = { unit_id = "A", ap_remaining = 2, granted_actions = {} }
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "A" } }
        local res = AV._l.describe({ pk = "player1", kind = "decision", decision = d })
        assert.is_true(res.own_activation)
        local am = res.after_move_attacks or {}
        assert.are.equal(AV.code("B"), (am[1] or {}).target, AV.json(AV.reach("A", true)))
        local res2 = AV._l.describe({
            pk = "player2",
            kind = "decision",
            decision = { type = "swift_reaction", player_key = "player2", context = {} },
        })
        assert.is_false(res2.own_activation)
        State.current_activation = nil
        State.players.player1.deck = deck_of(6)
        State.players.player2.deck = deck_of(6)
        State.players.player1.mastery, State.players.player2.mastery = 20, 35
        assert.are.equal(16, AV.race("player1", ids(), {}).me.net_needed)
        local rp = AV.query({ op = "reach_point", unit = AV.code("A"), target = AV.code("B") })
        assert.truthy(rp.x, AV.json(rp))
        assert.truthy(rp.exposed and table.concat(rp.exposed, ","):find(AV.code("B"), 1, true), AV.json(rp))
        -- the deck query by name, as core.py sends it (S265: an unknown list is answered with the piles, not refused)
        assert.is_false(AV.query({ op = "deck", name = "enemy" }).standard)
    end)

    it("engine S160 mirror: the deploy swap rows, a retaliation's attack window, an out-of-turn grant", function()
        local AV = board("player1")
        card_unit("W", "player1", { 0, 1, 1.6 }, MAULER)
        State.units.A.attachments = { RELIC }
        -- X6: the swap row while the engine says one is open; the pickers name who carries what
        local sel = { type = "deploy_equip_select", player_key = "player1", context = { can_swap = true } }
        local so = AV.full_options({ pk = "player1", kind = "decision", decision = sel })
        local has = false
        for _, o in ipairs(so) do
            has = has or (type(o.send) == "table" and o.send.swap == true)
        end
        -- catches: the swap never offered (auto-answered "done" eleven times in v18)
        assert.is_true(has, AV.json(so))
        local tg = {
            type = "deploy_swap_target",
            player_key = "player1",
            context = { source_id = "A", source_name = RAIDER, valid_targets = { { unit_id = "W" } } },
        }
        local to = AV.full_options({ pk = "player1", kind = "decision", decision = tg })
        assert.are.equal("W", to[1].send.target_id)
        assert.truthy(
            to[1].label:find(AV.code("A") .. "'s " .. RELIC .. " <-> " .. AV.code("W") .. "'s none", 1, true),
            to[1].label
        )
        assert.is_true(to[#to].send.cancel)
        assert.is_true(AV.HAND_GATED.deploy_swap_source and AV.HAND_GATED.deploy_swap_target)
        -- a retaliation's hit_scored window: the attacker is the retaliator (not the active unit), with its kind
        State.current_activation = { unit_id = "A", ap_remaining = 1, granted_actions = {} }
        local st = AV.prompt_stakes({
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "hit_scored",
                trigger_context = { attacker_id = "B", target_id = "A", attack_type = "melee", result = "hit" },
            },
        })
        assert.are.equal(AV.code("B"), st.attacker)
        assert.truthy(
            st.attacks_note:find("the attack: " .. AV.code("B") .. " melee (not its activation", 1, true),
            st.attacks_note
        )
        assert.truthy(st.attacks_note:find("result hit", 1, true), st.attacks_note)
        -- an out-of-turn grant (the enemy's activation runs): the rows and the facts still build
        State.current_activation = { unit_id = "B", ap_remaining = 1, granted_actions = {} }
        local gd = {
            type = "action_granted_attack_target",
            player_key = "player1",
            context = { unit_id = "W", targets = { { unit_id = "B", attack_type = "melee" } } },
        }
        local go = AV.full_options({ pk = "player1", kind = "decision", decision = gd })
        assert.are.equal("attack", go[1].kind, AV.json(go))
        local info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = gd }, gd, gd.context, go))
        assert.truthy(info:find(AV.code("W") .. " (" .. MAULER, 1, true), info)
        -- the Overwatch prompt from the engine's own context (Templates.overwatch_context)
        AV.C.me = "player2"
        card_unit("S", "player2", { 2.5, 1, 2 }, SENTINEL)
        State.current_activation = nil
        Engagement.update()
        local od = {
            type = "overwatch",
            player_key = "player2",
            unit_id = "S",
            context = Templates.overwatch_context("S", "A"),
        }
        local oi = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = od }, od, od.context, {}))
        assert.truthy(oi:find("may exhaust to attack " .. AV.code("A"), 1, true), oi)
        assert.truthy(oi:find("with +2 POW", 1, true), oi)
    end)
end)
