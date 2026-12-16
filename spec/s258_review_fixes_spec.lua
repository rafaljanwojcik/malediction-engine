-- S258 review fixes.
--
--   DR  Divine Retribution ping-pong. "Whenever you fully prevent the damage that would be dealt by an enemy attack
--       against an ally you own, that ally may perform an attack against that enemy." With both seats holding it and
--       both units Phasing ("Whenever a graze is scored against this unit, it prevents the damage."), a graze answered
--       by a graze never ended. A safety net, not a rule: past Legacies.DIVINE_RETRIBUTION_MAX_CHAIN answers chained
--       from one attack, no further Divine Retribution attack is offered and one line is printed.
--
-- Every unit is a REAL CARD_DB row: Umberland Shade (ACC 1, POW 3/1, DEF 11, HP 10, Flying, Phasing).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local SHADE = "Umberland Shade"
local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_DR_MAX = Legacies.DIVINE_RETRIBUTION_MAX_CHAIN

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local said = {}

---The last 20 lines said (a runaway chain says thousands).
local function chat()
    local out = {}
    for i = math.max(1, #said - 19), #said do
        out[#out + 1] = tostring(said[i])
    end
    return table.concat(out, "\n")
end

local function count_said(needle)
    local n = 0
    for _, m in ipairs(said) do
        if tostring(m):find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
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
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    State.current_phase = "action"
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    said = {}
    stub(_G, "printToAll", function(msg)
        said[#said + 1] = msg
    end)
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
    Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = PRISTINE_DR_MAX
    State.bot_players = {}
    State.remote_players = {}
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._reactive_chargers = {}
    rawset(_G, "AgentView", nil)
    _tts_mock.restore()
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local DR_LINE = "Divine Retribution: the chain of answers is too long"

-- =========================================================================
-- DR. The Divine Retribution chain stop
-- =========================================================================

describe("S258 review DR -- the Divine Retribution chain stop", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Shade a (active) and Blue's Shade b, engaged; both seats hold Divine Retribution; every roll a graze
    ---(5 + 1 = 6 vs DEF 11), which Phasing prevents in full.
    local function mirror()
        Legacies.register("player1", "Divine Retribution")
        Legacies.register("player2", "Divine Retribution")
        card_unit("a", "player1", { 0, 1, 0 }, SHADE)
        card_unit("b", "player2", { 1.6, 1, 0 }, SHADE)
        activate("a")
        assert.is_true(Combat.validate_melee_attack("a", "b").valid, "fixture: a can melee b")
        assert.is_truthy(EffectRegistry.has_skill("a", "Phasing") and EffectRegistry.has_skill("b", "Phasing"))
        die(5)
    end

    ---Answer every prompt until the active unit's menu (or nothing) is up; stop after `limit` Divine Retribution
    ---offers (a bounded step counter: an endless chain fails the spec instead of hanging it).
    local function drive(answer_dr, limit)
        local offers = {}
        for _ = 1, 2000 do
            local pd = State.pending_decision
            if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
                break
            end
            if pd.type == "divine_retribution" then
                offers[#offers + 1] = pd.player_key
                if #offers > limit then
                    break
                end
                State.resolve_decision(answer_dr(#offers, pd))
            else
                State.resolve_decision(nil)
            end
        end
        return offers
    end

    it("DR1. the mirror ends: the outer callback fires once, the line prints once, the state is sane", function()
        mirror()
        local done = 0
        Actions.perform_attack("a", "b", "melee", function()
            done = done + 1
        end)
        local offers = drive(function()
            return { attack = true }
        end, 200)
        local s = #offers .. " offers || " .. chat()
        assert.is_true(#offers <= 200, "the chain ended under the step counter: " .. s)
        assert.are.equal(Legacies.DIVINE_RETRIBUTION_MAX_CHAIN, #offers, s)
        assert.are.equal(1, done, "the outer attack's callback fired once: " .. s)
        local n = Legacies.DIVINE_RETRIBUTION_MAX_CHAIN + 1
        assert.are.equal(
            1,
            count_said(DR_LINE .. " (" .. n .. "), so no further attack is offered."),
            "the line printed once: " .. s
        )
        assert.are.equal(1, count_said(DR_LINE), s)
        assert.are.equal(10, State.units.a.health, s)
        assert.are.equal(10, State.units.b.health, s)
        assert.are.equal(0, Legacies._divine_retribution_chain, "the chain unwound to 0")
        assert.are.equal(0, Actions._attack_window_depth)
        assert.is_nil(State.pending_decision and State.pending_decision.type == "divine_retribution" or nil, s)
        assert.are.equal("a", State.current_activation and State.current_activation.unit_id, s)
    end)

    it("DR2. a chain of 3 is untouched: all 3 offered, no line, the outer callback fires once", function()
        mirror()
        local done = 0
        Actions.perform_attack("a", "b", "melee", function()
            done = done + 1
        end)
        local offers = drive(function(n)
            return { attack = n < 3 }
        end, 200)
        local s = #offers .. " offers || " .. chat()
        assert.are.same({ "player2", "player1", "player2" }, offers, s)
        assert.are.equal(1, done, s)
        assert.are.equal(0, count_said(DR_LINE), s)
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    it("DR3. an open offer is counted while it waits, each answer inside the one before", function()
        mirror()
        Actions.perform_attack("a", "b", "melee", function() end)
        local seen = {}
        drive(function()
            seen[#seen + 1] = Legacies._divine_retribution_chain
            return { attack = true }
        end, 200)
        assert.are.same({ 1, 2, 3, 4, 5, 6 }, seen, chat())
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    it("DR4. a cap of 2: two offers, the line names 3, once", function()
        mirror()
        Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 2
        local done = 0
        Actions.perform_attack("a", "b", "melee", function()
            done = done + 1
        end)
        local offers = drive(function()
            return { attack = true }
        end, 200)
        assert.are.equal(2, #offers, chat())
        assert.are.equal(1, count_said(DR_LINE .. " (3), so no further attack is offered."), chat())
        assert.are.equal(1, done)
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    -- Warden's Lancer (ACC 2, POW 3/2, DEF 13, Riposte: a graze against it is answered by a melee attack) attacks
    -- Red's Shade; only Red holds Divine Retribution. The Shade's answer grazes the Lancer, the Lancer's Riposte
    -- grazes the Shade, Phasing prevents it in full, and Red's Divine Retribution answers the retaliation.
    it("DR5. Riposte inside the chain: the retaliation's prevented damage chains, and the stop ends it", function()
        Legacies.register("player1", "Divine Retribution")
        card_unit("l", "player2", { 0, 1, 0 }, "Warden's Lancer", 30)
        card_unit("p", "player1", { 1.6, 1, 0 }, SHADE)
        assert.is_truthy(EffectRegistry.has_skill("l", "Riposte"))
        activate("l")
        die(5)
        local done = 0
        Actions.perform_attack("l", "p", "melee", function()
            done = done + 1
        end)
        local seen = {}
        local offers = drive(function()
            seen[#seen + 1] = Legacies._divine_retribution_chain
            return { attack = true }
        end, 200)
        local s = #offers .. " offers || " .. chat()
        assert.are.equal(6, #offers, s)
        assert.are.same({ 1, 2, 3, 4, 5, 6 }, seen, s)
        assert.are.equal(30 - 6, State.units.l.health, "six Shade grazes of 1 landed: " .. s)
        assert.are.equal(10, State.units.p.health, s)
        assert.are.equal(1, count_said(DR_LINE .. " (7)"), s)
        assert.are.equal(1, done, s)
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    -- Armored Revenant (ACC 2, DEF 12, Counterattack: a hit against it is answered by a melee attack) attacks Red's
    -- Thrice Murdered (ACC 4, DEF 12, POW 5/3, Phasing); only Red holds Divine Retribution. Die 9: the Revenant's
    -- rolls graze (11 vs 12), the Thrice Murdered's hit (13 vs 12). Each answer hits, the Counterattack grazes,
    -- Phasing prevents it in full, and Red's Divine Retribution answers the retaliation.
    it("DR5b. Counterattack inside the chain: the stop ends it too", function()
        Legacies.register("player1", "Divine Retribution")
        card_unit("r", "player2", { 0, 1, 0 }, "Armored Revenant", 80)
        card_unit("p", "player1", { 1.6, 1, 0 }, "Thrice Murdered")
        assert.is_truthy(EffectRegistry.has_skill("r", "Counterattack"))
        activate("r")
        die(9)
        local done = 0
        Actions.perform_attack("r", "p", "melee", function()
            done = done + 1
        end)
        local offers = drive(function()
            return { attack = true }
        end, 200)
        local s = #offers .. " offers || " .. chat()
        assert.are.equal(6, #offers, s)
        assert.are.equal(1, count_said(DR_LINE .. " (7)"), s)
        assert.is_true(State.units.r.health < 80, "the answers hit: " .. s)
        assert.are.equal(1, done, s)
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    it("DR6. a throw in an answer releases its link (the throw is logged as before)", function()
        mirror()
        Actions.perform_attack("a", "b", "melee", function() end)
        drive(function(n)
            if n == 2 then
                stub(Combat, "penance_then", function()
                    error("s258 dr boom")
                end)
            end
            return { attack = true }
        end, 2)
        assert.are.equal(1, count_said("s258 dr boom"), chat())
        assert.are.equal(1, Legacies._divine_retribution_chain, "the second link released, the first still open")
    end)

    it("DR7. State.init, Actions.reset, Legacies.reset and an activation start zero it", function()
        Legacies._divine_retribution_chain = 4
        State.init()
        assert.are.equal(0, Legacies._divine_retribution_chain)
        Legacies._divine_retribution_chain = 4
        Actions.reset()
        assert.are.equal(0, Legacies._divine_retribution_chain)
        Legacies._divine_retribution_chain = 4
        Legacies.reset()
        assert.are.equal(0, Legacies._divine_retribution_chain)
        State.current_phase = "action"
        card_unit("a", "player1", { 0, 1, 0 }, SHADE)
        Legacies._divine_retribution_chain = 4
        activate("a")
        assert.are.equal(0, Legacies._divine_retribution_chain)
    end)

    it("DR9. the line is said once per chain, and again for the next chain", function()
        mirror()
        Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 1
        Actions.perform_attack("a", "b", "melee", function() end)
        assert.are.equal("divine_retribution", State.pending_decision and State.pending_decision.type)
        -- two more prevented attacks while the first answer is open: both stopped, one line
        for _ = 1, 2 do
            Events.fire("on_damage_prevented", { target_id = "a", source = "attack", source_unit_id = "b" })
        end
        assert.are.equal(1, count_said(DR_LINE .. " (2)"), chat())
        State.resolve_decision({ attack = false })
        assert.are.equal(0, Legacies._divine_retribution_chain)
        -- a new chain: the line again
        Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 0
        for _ = 1, 2 do
            Events.fire("on_damage_prevented", { target_id = "a", source = "attack", source_unit_id = "b" })
        end
        assert.are.equal(2, count_said(DR_LINE .. " (1)"), "a stop with no open link is its own chain: " .. chat())
        Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 1
        Events.fire("on_damage_prevented", { target_id = "a", source = "attack", source_unit_id = "b" })
        assert.are.equal(1, Legacies._divine_retribution_chain, "offered again under the cap: " .. chat())
    end)

    it("DR8. an offer still open across a reset does not decrement the new count", function()
        mirror()
        Actions.perform_attack("a", "b", "melee", function() end)
        assert.are.equal("divine_retribution", State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, Legacies._divine_retribution_chain)
        Legacies.reset_divine_retribution_chain()
        Legacies._divine_retribution_chain = 2
        State.resolve_decision({ attack = false })
        assert.are.equal(2, Legacies._divine_retribution_chain)
    end)
end)

-- =========================================================================
-- SO. A same-owner attack: no declared window
-- =========================================================================

---Spy on every attack window (the call goes through).
local function window_spy()
    local calls = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(window_type, ctx, ...)
        calls[#calls + 1] =
            { window = window_type, attacker_id = ctx and ctx.attacker_id, target_id = ctx and ctx.target_id }
        return real(window_type, ctx, ...)
    end)
    return function(window_type, attacker_id, target_id)
        local n = 0
        for _, c in ipairs(calls) do
            if c.window == window_type and c.attacker_id == attacker_id and c.target_id == target_id then
                n = n + 1
            end
        end
        return n
    end
end

-- Rush of Salvation: "As an opponent declares an attack against an ally, ..."; Shifting Winds: "As an opponent
-- declares the target of a ranged attack, ...". Tempest Scepter: "... it resolves a free ranged attack against each
-- unit through which line of sight was traced." -- allies included (FAQ), so the bearer's own seat declares it.
describe("S258 review SO -- an attack on the attacker's own side opens no declared window", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's pb (Tempest Scepter, Sek'Takar, RNG 8) shoots Blue's en at 8"; Red's own mid stands on the line at 4".
    ---Red holds Rush of Salvation, Shifting Winds and Brewing Fate (ab can run); Blue holds Rush of Salvation (eb).
    local function board()
        card_unit("pb", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist", 30)
        card_unit("mid", "player1", { 4, 1, 0 }, "Boneclaw Raider", 30)
        card_unit("ab", "player1", { 4, 1, 6 }, "Boneclaw Raider", 30)
        card_unit("en", "player2", { 8, 1, 0 }, "Boneclaw Raider", 30)
        card_unit("eb", "player2", { 8, 1, 6 }, "Boneclaw Raider", 30)
        local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
        assert(ok, tostring(why))
        activate("pb")
        assert.is_true(Combat.validate_ranged_attack("pb", "en").valid, "PRECONDITION: pb can shoot en")
        State.players.player1.hand = { "Rush of Salvation", "Shifting Winds", "Brewing Fate" }
        State.players.player2.hand = { "Rush of Salvation" }
        die(19)
    end

    ---Pass every prompt; record each swift prompt as "window:seat:defender".
    local function drive_pass()
        local seen = {}
        for _ = 1, 80 do
            local pd = State.pending_decision
            if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
                break
            end
            if pd.type == "swift_reaction" then
                local tc = pd.context and pd.context.trigger_context or {}
                seen[#seen + 1] = tostring(pd.context.window_type)
                    .. ":"
                    .. tostring(pd.player_key)
                    .. ":"
                    .. tostring(tc.target_id)
            end
            State.resolve_decision(nil)
        end
        return seen
    end

    local function has(list, v)
        for _, x in ipairs(list) do
            if x == v then
                return true
            end
        end
        return false
    end

    it("SO1. a path attack on the bearer's own ally: no declared prompt, the roll and hit windows open", function()
        board()
        local n = window_spy()
        local done = 0
        Actions.perform_attack("pb", "en", "ranged", function()
            done = done + 1
        end)
        local seen = drive_pass()
        local s = table.concat(seen, ", ") .. " || " .. chat()
        assert.are.equal(0, n("attack_declared", "pb", "mid"), s)
        assert.is_false(has(seen, "attack_declared:player1:mid"), s)
        assert.is_false(has(seen, "attack_declared:player2:mid"), s)
        assert.are.equal(1, n("after_attack_roll", "pb", "mid"), s)
        assert.are.equal(1, n("hit_scored", "pb", "mid"), s)
        assert.is_true(has(seen, "after_attack_roll:player1:mid"), "Brewing Fate is offered on the roll: " .. s)
        assert.is_true(State.units.mid.health < 30, "the path attack hit mid: " .. s)
        assert.are.equal(1, done, s)
    end)

    it("SO2. the enemy attack in the same shot is unchanged: Blue is offered Rush of Salvation", function()
        board()
        local n = window_spy()
        Actions.perform_attack("pb", "en", "ranged", function() end)
        local seen = drive_pass()
        local s = table.concat(seen, ", ") .. " || " .. chat()
        assert.are.equal(1, n("attack_declared", "pb", "en"), s)
        assert.is_true(has(seen, "attack_declared:player2:en"), s)
    end)

    it("SO3. Actions.attack_declared_then on a same-owner pair delivers the target and no absorber at once", function()
        board()
        local n = window_spy()
        local got = {}
        Actions.attack_declared_then("pb", "mid", "ranged", function(tid, abs)
            got[#got + 1] = { tid, abs }
        end)
        assert.are.same({ { "mid", nil } }, got)
        assert.are.equal(0, n("attack_declared", "pb", "mid"))
        assert.is_nil(State.pending_decision and State.pending_decision.type == "swift_reaction" or nil)
        assert.are.equal(0, Actions._attack_window_depth)
    end)
end)

-- =========================================================================
-- V. The agent view at the hit window names a skill attack's real damage
-- =========================================================================

-- Smite: "deals 5 extra damage" (every result); Focused Blast: 5 extra damage on every result; Wild Strike: "On a hit,
-- this attack deals 2 extra damage." (a hit only). Disembody: "As a hit is scored against an ally, treat that hit as a
-- graze." -- Blue holds it, so the hit window is a prompt the agent reads.
describe("S258 review V -- the agent view at a skill attack's hit window", function()
    before_each(fresh)
    after_each(teardown)

    local CASES = {
        { name = "Smite", card = "Sigrith Andravos", d = { 1.6, 1, 0 }, always = 5, hit_only = 0 },
        { name = "Focused Blast", card = "Athan, Prime Decimator", d = { 0, 1, 6 }, always = 5, hit_only = 0 },
        { name = "Wild Strike", card = "Bloodfrenzy Berserker", d = { 1.6, 1, 0 }, always = 0, hit_only = 2 },
    }

    ---Blue's agent reads the hit window's stakes; Disembody is passed. Returns the stakes and the damage d took.
    local function read_hit_window(c, health)
        card_unit("x", "player1", { 0, 1, 0 }, c.card)
        card_unit("d", "player2", c.d, "Boneclaw Raider", health)
        State.players.player2.hand = { "Disembody" }
        activate("x")
        die(19)
        local got = {}
        APSkills.use_skill("x", c.name, { "d" }, function(r)
            got[#got + 1] = r
        end)
        local st = nil
        local hp0 = State.units.d.health
        for _ = 1, 40 do
            local pd = State.pending_decision
            if not pd or pd.type == "action_choose_action" then
                break
            end
            if pd.type == "swift_reaction" and pd.context.window_type == "hit_scored" and not st then
                dofile("lua/agent_view.lua")
                local AV = AgentView
                AV.C.me = "player2"
                AV._rc = {}
                st = AV.prompt_stakes(pd)
            end
            State.resolve_decision(nil)
        end
        assert.are.equal(1, #got, chat())
        local du = State.units.d
        return st, du and (hp0 - du.health) or hp0
    end

    for _, c in ipairs(CASES) do
        it(
            "V-"
                .. c.name
                .. ". the hit figure is the damage dealt; the graze figure carries only the every-result extra",
            function()
                local st, took = read_hit_window(c, 40)
                assert.is_table(st, "the hit window was read: " .. chat())
                local note = tostring(st.attacks_note)
                assert.are.equal(took, st.pending, note)
                assert.is_truthy(note:find("hit for " .. took, 1, true), note)
                local sctx =
                    { attack_type = (c.d[3] > 0) and "ranged" or "melee", attacker_id = "x", defender_id = "d" }
                local graze = Combat.effective_stat("x", "pow_graze", sctx)
                    + Combat.effective_stat("x", "pow_mod", sctx)
                    + c.always
                assert.are.equal(graze, st.graze_damage, note)
                assert.is_truthy(note:find("as a graze it would deal " .. graze, 1, true), note)
                assert.is_true(took > 0)
            end
        )
    end

    it("V-lethal. Smite against 8 health: the hit and the graze are both lethal in the view", function()
        local st, took = read_hit_window(CASES[1], 8)
        assert.is_table(st, chat())
        assert.is_true(took >= 8, "the hit was lethal in fact: " .. chat())
        assert.is_true(st.lethal, tostring(st.attacks_note))
        assert.is_true(st.graze_lethal, tostring(st.attacks_note))
    end)
end)
