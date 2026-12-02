-- S127 -- LEGALITY AT EVERY LEVEL. The engine was brought up to the July 2026
-- rulebook and FAQ (S121, S123, S125, S126; docs/reference/
-- faq_july2026_engine_check.md). What the engine now REFUSES, and what a prompt
-- now MEANS, must hold for Easy, Normal and Hard alike -- so each example below
-- runs at all three levels and drives the REAL engine door: the bot's answer
-- goes in through Bot.tick (the watchdog's own path) or the engine's own gate,
-- and the assertion is on the engine's result, not on the bot's label.
--
-- The legality keys (Bot.RULE_KEYS) are read at every level; Bot.TUNE_OFF
-- still switches one off, which each block uses to show the board tells the
-- old answer from the new one.
--
-- Also here: the S127 Hard play keys (ow_free_hits, dr_text) and boards for
-- three S124 keys that had none (deny_tether, bid_behind, entrap_return,
-- frenzied_cast; arms_unengaged has none -- see its block).
--
-- Every unit is a REAL CARD_DB row; the boards are PLACED (said at each).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H
local M7 = Bot._M7

local R = 0.75
local LEVELS = { "easy", "normal", "hard" }

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, card_name, x, z, opts)
    opts = opts or {}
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
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
        exhausted = opts.exhausted or false,
        base_radius = opts.radius or R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid, ap)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    if ap then
        State.current_activation.ap = ap
    end
end

local function off(pk, ...)
    local t = {}
    for _, k in ipairs({ ... }) do
        t[k] = true
    end
    Bot.TUNE_OFF[pk] = t
end

local function chat()
    return table.concat(said, "\n")
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Tick the bot (the watchdog's own path) until it has nothing to do. Counts
---the answers the engine REFUSED: the watchdog moved past an answer of the
---same question (the S127 soak's measure).
---@return table { refused, words, types }
local function drive(max)
    local out = { refused = 0, words = {}, types = {} }
    local idle = 0
    for _ = 1, max or 40 do
        local w0 = Bot._watch
        local i0 = w0 and w0.idx
        local d = State.pending_decision
        local w = Bot.tick()
        table.insert(out.words, w)
        if w == "acted" and d then
            table.insert(out.types, d.type)
        end
        local nw = Bot._watch
        if w0 and nw and nw ~= w0 and nw.key == w0.key and nw.idx > i0 then
            out.refused = out.refused + 1
        end
        if w == "stuck" then
            out.stuck = true
            break
        end
        if w == "idle" then
            idle = idle + 1
            if idle >= 2 then
                break
            end
        else
            idle = 0
        end
    end
    return out
end

local function menu_values(uid)
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    local out = {}
    H.reset()
    for _, a in ipairs(Bot.decision_answers(d)) do
        table.insert(out, a.value)
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    Phases._move_continuation = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.husks = {}
    State._legacy_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 10
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._route_hint = {}
    Bot._route_read = {}
    Bot._watch = nil
    Bot.PACE_TICKS = 0
    PP.reset_game_state()
    Combat._die_override = 15
    Combat._die_override_persist = true
    H.reset()
    said = {}
    stub(_G, "printToAll", function(m)
        table.insert(said, tostring(m))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    UI_Decision.hide()
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    Bot.stop()
    H.reset()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    Bot._sample_memo = nil
    Bot._watch = nil
    PP.reset_game_state()
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State._legacy_effects = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- ===========================================================================
describe("S127 rule keys", function()
    it("read at every level, off only under TUNE_OFF; the play keys are Hard only", function()
        card_unit("a", "player2", "Cabra Mauler", 0, 0)
        assert.are.same({ "ow_free_hits", "dr_text" }, Bot.S127_KEYS)
        for _, k in ipairs({ "sm_no_charge", "arms_unengaged", "claim_must", "retribution", "deploy_fit" }) do
            assert.is_true(Bot.RULE_KEYS[k], k)
            for _, lv in ipairs(LEVELS) do
                Bot.set_level("player2", lv)
                assert.is_true(Bot.tuned("player2", k), k .. " at " .. lv)
                off("player2", k)
                assert.is_false(Bot.tuned("player2", k), k .. " off at " .. lv)
                Bot.TUNE_OFF = {}
            end
        end
        for _, k in ipairs(Bot.S127_KEYS) do
            Bot.set_level("player2", "hard")
            assert.is_true(Bot.tuned("player2", k), k)
            Bot.set_level("player2", "normal")
            assert.is_false(Bot.tuned("player2", k), k .. " at Normal")
            Bot.set_level("player2", "easy")
            assert.is_false(Bot.tuned("player2", k), k .. " at Easy")
        end
    end)
end)

-- ===========================================================================
describe("S127 SM: no charge for a Single Minded unit, at every level", function()
    -- FAQ July 2026 SINGLE MINDED p30: "Can a unit with this ability perform
    -- actions that are not attack or move (such as a charge or a shift)? A:
    -- No." The engine: Phases.action_gate_refusal "sm_forbidden". The S127
    -- soak measured it: 2 Normal charges refused in 12 games ("Single Minded:
    -- may only move or attack"). PLACED: the bot's Uncaged Experiment (Single
    -- Minded) at (0, 0), an enemy Cabra Mauler 5" (rim) away -- charge reach,
    -- out of melee.
    local function board()
        card_unit("u", "player2", "Uncaged Experiment", 0, 0)
        card_unit("e", "player1", "Cabra Mauler", 0, 5 + 2 * R)
        activate("u")
        assert.is_true(State.current_activation.single_minded == true, "fixture: Single Minded")
        assert.is_not_nil(Phases.action_gate_refusal("u", "charge"), "fixture: the engine refuses a charge")
    end
    local function charges(vals)
        local n = 0
        for _, v in ipairs(vals) do
            if type(v) == "table" and v.action == "charge" then
                n = n + 1
            end
        end
        return n
    end

    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the menu offers no charge, and what it does send the engine takes", function()
            Bot.set_level("player2", lv)
            board()
            assert.are.equal(0, charges(menu_values("u")))
            Phases._prompt_action()
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
            local r = drive(30)
            assert.are.equal(0, r.refused, "no answer refused: " .. chat())
            assert.is_falsy(chat():find("Single Minded: may only", 1, true), chat())
        end)
    end

    it("old (the key off, Normal): a charge is on the menu and the engine refuses it", function()
        Bot.set_level("player2", "normal")
        board()
        off("player2", "sm_no_charge")
        assert.is_true(charges(menu_values("u")) > 0)
    end)
end)

-- ===========================================================================
describe("S127 RC: a relic claim is never passed while one is offered", function()
    -- RB July 2026 p16: "A unit must claim a relic if all four of these
    -- conditions are true"; FAQ p14 RELICS: "Can a unit intentionally not
    -- claim a relic even though it is able to? A: No." The engine re-prompts
    -- a Pass (Endgame._claiming_round, S121). PLACED: the bot's Cabra Mauler
    -- 1.5" (centre) off an active husk, a relic on display.
    local function board()
        card_unit("c", "player2", "Cabra Mauler", 1.5, 0)
        State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
        State.relic_display = { "Veilpiercer" }
        State.relic_deck = {}
        Engagement.update()
        Endgame._claiming_round("player2", "player1", false, false, function() end)
        assert.are.equal("relic_claim", State.pending_decision and State.pending_decision.type, chat())
    end
    local function passes()
        local n = 0
        for _, a in ipairs(Bot.decision_answers(State.pending_decision)) do
            if type(a.value) == "table" and a.value.pass then
                n = n + 1
            end
        end
        return n
    end

    for _, lv in ipairs(LEVELS) do
        it(lv .. ": no Pass among the answers; the first is a claim the engine makes (+10)", function()
            Bot.set_level("player2", lv)
            board()
            assert.are.equal(0, passes())
            local r = drive(10)
            assert.are.equal(0, r.refused, chat())
            assert.are.equal(1, count(State.units.c.attachments, "Veilpiercer"), "claimed: " .. chat())
            assert.are.equal(20, State.players.player2.mastery)
        end)
    end

    it("old (the key off): the Pass is an answer", function()
        Bot.set_level("player2", "normal")
        board()
        off("player2", "claim_must")
        assert.is_true(passes() > 0)
    end)

    it("nothing to claim: the Pass stays (the generic answer)", function()
        Bot.set_level("player2", "normal")
        local d = { type = "relic_claim", player_key = "player2", context = { claimable = {} } }
        local n = 0
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.pass then
                n = n + 1
            end
        end
        assert.is_true(n > 0)
    end)
end)

-- ===========================================================================
describe("S127 RT: Retribution answers the damage_suffered window, silently", function()
    -- FAQ July 2026 RETRIBUTION p22: "Can I play Retribution before suffering
    -- damage? A: No." / "does this spell deal to the attacker the full damage
    -- inflicted or only their remaining health? A: The full damage
    -- inflicted." Card: "As a unit suffers damage from an attack, deal that
    -- same amount of damage back to the attacker." Engine S126: offered only in
    -- the `damage_suffered` window; a bot responder is asked silently
    -- (SpellsSwift.bot_reaction_chooser -> Bot.reaction_choice). PLACED: an
    -- enemy Boneclaw Raider (POW 4) at (0, 0) attacks the bot's Cabra Mauler
    -- in contact at (1.6, 0); the bot holds Retribution and 20 echo.
    local function board(raider_hp)
        card_unit("a", "player1", "Boneclaw Raider", 0, 0, { health = raider_hp })
        card_unit("v", "player2", "Cabra Mauler", 1.6, 0)
        State.players.player2.hand = { "Retribution" }
        State.players.player2.echo = 20
        activate("a")
        Bot.start()
        State.set_bot_driving(true)
        local asked = 0
        State._on_pending_decision = function(d)
            if d and d.type == "swift_reaction" then
                asked = asked + 1
            end
        end
        local res = nil
        Actions.perform_attack("a", "v", "melee", function(r)
            res = r
        end)
        return function()
            return asked, res
        end
    end

    for _, lv in ipairs(LEVELS) do
        it(
            lv .. ": the hit that a Retribution of it kills the attacker with -- played, the attacker defeated",
            function()
                Bot.set_level("player2", lv)
                local seen = board(3)
                local asked, res = seen()
                assert.are.equal(0, asked, "never a prompt (silent)")
                assert.is_table(res, chat())
                assert.is_true((res.damage or 0) >= 3, "fixture: the hit deals 3+: " .. chat())
                assert.is_nil(State.units.a, "Retribution defeated the attacker: " .. chat())
                assert.are.equal(0, count(State.players.player2.hand, "Retribution"))
                assert.are.equal(17, State.players.player2.echo, "3 echo paid")
            end
        )

        it(lv .. ": a hit it would not kill with -- declined, the card and the echo kept", function()
            Bot.set_level("player2", lv)
            local seen = board(nil)
            local asked = seen()
            assert.are.equal(0, asked)
            assert.is_not_nil(State.units.a)
            assert.are.equal(1, count(State.players.player2.hand, "Retribution"))
            assert.are.equal(20, State.players.player2.echo)
        end)
    end

    it("old (the key off): declined even for the kill", function()
        Bot.set_level("player2", "normal")
        off("player2", "retribution")
        board(3)
        assert.is_not_nil(State.units.a)
        assert.are.equal(1, count(State.players.player2.hand, "Retribution"))
    end)
end)

-- ===========================================================================
describe("S127 DA: a reinforcement no zone point takes is placed by an anchor", function()
    -- RB July 2026 p9: "To deploy a reinforcement, place your unit on the
    -- battlefield nearby (within 1" and in LoE) any unengaged unit you own."
    -- The S127 soak: 28 Easy reinforcements in 12 games found no point in the
    -- zone fan (Bot.deploy_points) and went back to the hand. PLACED: round 3,
    -- the bot's zone corner fan blocked (stubbed: no zone point), its own
    -- unengaged Cabra Mauler placed in an earlier round at (0, 0).
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the answer is an anchor point the engine's placement check takes", function()
            Bot.set_level("player2", lv)
            card_unit("anc", "player2", "Cabra Mauler", 0, 0)
            State.units.anc.deployed_this_round = false
            -- a unit placed THIS round (no anchor) on the ring's first cell
            local ring = Movement.to_tts(2 * R + Bot.HARD.ANCHOR_RIM_GAP)
            card_unit("blk", "player2", "Cabra Mauler", ring, 0)
            State.units.blk.deployed_this_round = true
            stub(Bot, "deploy_points", function()
                return {}
            end)
            local pts = Bot._anchor_points("player2", "Cabra Mauler", R, nil, nil, 2)
            assert.are.equal(2, #pts)
            for _, p in ipairs(pts) do
                local ok, why = Bridge.validate_placement("player2", p, nil, "Cabra Mauler")
                assert.is_true(ok, tostring(why))
            end
            off("player2", "deploy_fit")
            assert.are.equal(0, #Bot._anchor_points("player2", "Cabra Mauler", R, nil, nil, 2))
            Bot.TUNE_OFF = {}
            State.round = 1
            assert.are.equal(0, #Bot._anchor_points("player2", "Cabra Mauler", R, nil, nil, 2), "round 1: zone only")
        end)
    end

    it("the finer zone scan: round 1, a crowded corner, a big base fits between", function()
        -- game_rules.md:129 "6\" quarter-circle from your corner". PLACED: the
        -- bot's zone corner holds two own Cabra Maulers on the fan's own
        -- rays; a 1.3" base is placed.
        Bot.set_level("player2", "easy")
        State.round = 1
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local zone = Bridge._zone_id_for("player2")
        local c = Config.DEPLOYMENT_CORNERS[zone]
        local sx, sz = (c[1] > 0) and -1 or 1, (c[3] > 0) and -1 or 1
        local function at(rad, deg)
            local a = math.rad(deg)
            return c[1] + sx * rad * math.cos(a), c[3] + sz * rad * math.sin(a)
        end
        local x1, z1 = at(2.5, 45)
        local x2, z2 = at(4.0, 25)
        card_unit("o1", "player2", "Cabra Mauler", x1, z1)
        card_unit("o2", "player2", "Cabra Mauler", x2, z2)
        local pts = Bot._zone_fine_points("player2", "Cabra Mauler", 1.3, nil, nil, 3)
        assert.are.equal(3, #pts)
        for _, p in ipairs(pts) do
            assert.is_true(H.deploy_point_ok("player2", p, 1.3, "Cabra Mauler", nil, nil))
            assert.is_true(Bridge.validate_placement("player2", p, nil, "Cabra Mauler"))
        end
        off("player2", "deploy_fit")
        assert.are.equal(0, #Bot._zone_fine_points("player2", "Cabra Mauler", 1.3, nil, nil, 3))
    end)

    it("easy: the placement prompt's answers carry the anchor point when the zone has none", function()
        Bot.set_level("player2", "easy")
        card_unit("anc", "player2", "Cabra Mauler", 0, 0)
        State.units.anc.deployed_this_round = false
        stub(Bot, "deploy_points", function()
            return {}
        end)
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player2",
            sub_phase = "placing",
            staged = { player1 = {}, player2 = { { card_name = "Cabra Mauler" } } },
            done = { player1 = true, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        local d = { type = "deploy_place", player_key = "player2", context = { sub_phase = "placing" } }
        local function placed()
            local out = {}
            for _, a in ipairs(Bot.decision_answers(d)) do
                if type(a.value) == "table" and a.value.position then
                    table.insert(out, a.value.position)
                end
            end
            return out
        end
        local pts = placed()
        assert.are.equal(1, #pts)
        assert.is_true(Bridge.validate_placement("player2", pts[1], nil, "Cabra Mauler"))
        off("player2", "deploy_fit")
        assert.are.equal(0, #placed(), "old: nothing to place it at (the generic Done)")
    end)
end)

-- ===========================================================================
describe("S127 HL: Heal targets are the engine's (1-inch reach for RNG 0)", function()
    -- Owner ruling S123 / SKILL_DB Heal: "An ally nearby or within RNG";
    -- Sigrith (RNG 0) heals at 1". PLACED: the bot's Sigrith at (0, 0), a
    -- wounded Cabra Mauler in contact (rim 0.1") and a MORE wounded one 2"
    -- (rim) away.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the bot's Heal target pool is APSkills.is_valid_target's, and its heal lands there", function()
            Bot.set_level("player2", lv)
            card_unit("s", "player2", "Sigrith Andravos", 0, 0)
            card_unit("near", "player2", "Cabra Mauler", 2 * R + 0.1, 0, { health = 5 })
            card_unit("far", "player2", "Cabra Mauler", 0, 2 * R + 2, { health = 2 })
            card_unit("foe", "player1", "Cabra Mauler", -20, -20)
            activate("s")
            for _, tid in ipairs(Bot.skill_targets("s", "Heal")) do
                assert.is_true(APSkills.is_valid_target("s", "Heal", tid), tid)
            end
            assert.is_false(APSkills.is_valid_target("s", "Heal", "far"), "fixture: 2 inches is out of reach")
            local before_far = State.units.far.health
            Phases._prompt_action()
            local r = drive(30)
            assert.are.equal(0, r.refused, chat())
            assert.are.equal(before_far, State.units.far.health, "the out-of-reach ally is never healed")
        end)
    end
end)

-- ===========================================================================
describe("S127 CA: Call to Arms never names an engaged bearer", function()
    -- FAQ July 2026 CALL TO ARMS p17: "Can this spell equip an item to a unit
    -- that is engaged? A: No." PLACED: the bot's Cabra Mauler engaged with an
    -- enemy at (0, 0), a second Cabra Mauler free at (10, 0); an item in the
    -- deck.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the plan's bearer is the free unit, and the engine's slot takes it", function()
            Bot.set_level("player2", lv)
            card_unit("eng", "player2", "Cabra Mauler", 0, 0)
            card_unit("foe", "player1", "Cabra Mauler", 2 * R + 0.2, 0)
            card_unit("free", "player2", "Cabra Mauler", 10, 10)
            State.players.player2.deck = { "Amulet of Vigor" }
            Engagement.update()
            assert.is_true(Engagement.is_engaged("eng"), "fixture: engaged")
            local plan = M7.CAST_PLANS["Call to Arms"]("player2")
            assert.is_table(plan)
            assert.are.equal("free", plan.picks[2])
            local slot = Spells.DEFINITIONS["Call to Arms"].target_slots[2]
            assert.is_true(slot.candidate_filter("free", { "play" }, {}, "player2"))
            assert.is_false(slot.candidate_filter("eng", { "play" }, {}, "player2"))
        end)
    end
end)

-- ===========================================================================
describe("S127 CI: Chaotic Impulse -- the bot's answer is always one the engine takes", function()
    -- FAQ July 2026 EFFIGY OF CHAOS p20: "If a spell is revealed through
    -- Chaotic Impulse, do I still need to spend echo to play it? A: Yes." The
    -- engine raises the offer only when the cast is legal AND paid
    -- (_can_impulse_cast -> Spells.can_play_spell's echo check), and a
    -- declined card stays on top (owner ruling 2026-11-15). PLACED: the
    -- bot's Cabra Mauler `v` (6" off) defeated in the enemy Raider's
    -- activation; Twin Flames on top of the bot's deck.
    local function defeat_v(echo)
        card_unit("atk", "player1", "Boneclaw Raider", 0, 0)
        card_unit("v", "player2", "Cabra Mauler", 0, 6)
        card_unit("p2", "player2", "Cabra Mauler", 4, 4)
        Legacies.register("player2", "Chaotic Impulse")
        State.players.player2.deck = { "Twin Flames", "Cabra Mauler" }
        State.players.player2.echo = echo
        activate("atk")
        State.units.v.health = 0
        Combat.process_defeat("v", "atk", function() end)
    end

    for _, lv in ipairs(LEVELS) do
        it(lv .. ": with the echo, the offer is answered and the engine takes the answer", function()
            Bot.set_level("player2", lv)
            defeat_v(20)
            assert.are.equal("chaotic_impulse", State.pending_decision and State.pending_decision.type, chat())
            local r = drive(20)
            assert.are.equal(0, r.refused, chat())
            assert.is_falsy(r.stuck, chat())
            local played = count(State.players.player2.discard, "Twin Flames") == 1
            if played then
                assert.are.equal(18, State.players.player2.echo, "played and PAID: " .. chat())
            else
                assert.are.equal("Twin Flames", State.players.player2.deck[1], "declined: it stays on top")
                assert.are.equal(20, State.players.player2.echo)
            end
        end)

        it(lv .. ": without the echo there is no offer to answer", function()
            Bot.set_level("player2", lv)
            defeat_v(1)
            assert.is_falsy(State.pending_decision and State.pending_decision.type == "chaotic_impulse")
            assert.are.equal("Twin Flames", State.players.player2.deck[1])
        end)
    end
end)

-- ===========================================================================
describe("S127 DW: Death's Whisper before Chaotic Impulse -- no order prompt for the bot", function()
    -- FAQ July 2026 EFFIGY OF CHAOS p20: "If a unit is defeated within 6" of a
    -- unit with Death's Whisper (such as In'Gor), do I resolve this ability
    -- before or after resolving Chaotic Impulse? A: Before." (engine S126:
    -- concurrent_trigger_order is no longer raised for the pair). PLACED: the
    -- bot's In'Gor at (0, 0), its Raider `v` 3" off defeated in an enemy
    -- Raider's activation; Twin Flames on top of the bot's deck.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": Death's Whisper answered first, then the reveal; none refused", function()
            Bot.set_level("player2", lv)
            Legacies.register("player2", "Chaotic Impulse")
            Legacies.register("player2", "Death's Whisper")
            card_unit("ig", "player2", "In'Gor, the Spiritbound", 0, 0)
            card_unit("v", "player2", "Boneclaw Raider", 3, 0)
            card_unit("atk", "player1", "Boneclaw Raider", 3, 8)
            State.players.player2.deck = { "Twin Flames", "Cabra Mauler" }
            State.players.player2.echo = 20
            activate("atk")
            State.units.v.health = 0
            Combat.process_defeat("v", "atk", function() end)
            local r = drive(20)
            assert.are.equal(0, r.refused, chat())
            assert.are.equal(0, count(r.types, "concurrent_trigger_order"), table.concat(r.types, ","))
            assert.are.equal("deaths_whisper", r.types[1], table.concat(r.types, ","))
        end)
    end
end)

-- ===========================================================================
describe("S127 EN: Entrap the Mind -- control returns after the 2 AP", function()
    -- FAQ July 2026 p5 erratum ENTRAP THE MIND: "Clarified that the spell
    -- does not create a separate activation." Card: "... it is an ally while
    -- using its actions and abilities. Then, return that unit to its owner's
    -- control." PLACED: the bot's Boneclaw Raider at (0, 0) with Entrap the
    -- Mind and 20 echo; an enemy Cabra Mauler `w` in contact, which stands in
    -- contact with an enemy Murder of Shriekers `x` (no attack).
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": the bot's whole activation is taken by the engine, and `w` ends its owner's", function()
            Bot.set_level("player2", lv)
            card_unit("r", "player2", "Boneclaw Raider", 0, 0)
            card_unit("w", "player1", "Cabra Mauler", 2 * R + 0.1, 0)
            card_unit("x", "player1", "Murder of Shriekers", 4 * R + 0.2, 0)
            State.players.player2.hand = { "Entrap the Mind" }
            State.players.player2.echo = 20
            activate("r")
            Phases._prompt_action()
            local r = drive(60)
            assert.are.equal(0, r.refused, chat())
            assert.is_falsy(r.stuck, chat())
            assert.are.equal("player1", State.units.w and State.units.w.owner or "player1")
            assert.is_nil(State.units.w and State.units.w._entrapped_true_owner)
        end)
    end
end)

-- ===========================================================================
describe("S127 PR: Protection offers one absorber; the bot's answer stands", function()
    -- FAQ July 2026 PROTECTION p30: "all damage must be absorbed by one single
    -- unit" (engine S126: a second Protection is not offered once any unit
    -- absorbed). PLACED: the bot's Cabra Mauler `t` at (0, 0) between two
    -- Knights of Astaris (Protection) in contact; an enemy Raider attacks it.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": no answer refused, and at most one absorber takes the hit", function()
            Bot.set_level("player2", lv)
            card_unit("a", "player1", "Boneclaw Raider", 0, -(2 * R + 0.1))
            card_unit("t", "player2", "Cabra Mauler", 0, 0, { health = 3 })
            card_unit("k1", "player2", "Knight of Astaris", 2 * R + 0.1, 0)
            card_unit("k2", "player2", "Knight of Astaris", -(2 * R + 0.1), 0)
            activate("a")
            Combat._die_override = 20
            -- each damage_absorb answer the bot sends, in order
            local sent = {}
            local real_act = Bot._act
            stub(Bot, "_act", function(item, ans)
                if item.decision and item.decision.type == "damage_absorb" then
                    local v = ans.value
                    table.insert(sent, type(v) == "table" and v.absorb == true)
                end
                return real_act(item, ans)
            end)
            Actions.perform_attack("a", "t", "melee", function() end)
            local r = drive(20)
            assert.are.equal(0, r.refused, chat())
            local took = 0
            for i, yes in ipairs(sent) do
                if yes then
                    took = took + 1
                    assert.are.equal(#sent, i, "no offer follows an absorb (one single unit)")
                end
            end
            assert.is_true(took <= 1)
            local hurt = 0
            for _, id in ipairs({ "k1", "k2" }) do
                if (State.units[id] == nil) or State.units[id].health < State.units[id].max_health then
                    hurt = hurt + 1
                end
            end
            assert.is_true(hurt <= 1, "one absorber at most: " .. chat())
        end)
    end
end)

-- ===========================================================================
describe("S127 HH: Hammerhaft's draws come at the seat's finish, one per item", function()
    -- FAQ July 2026 WILL OF THE FORGE p24: "During the deploy phase, if I play
    -- multiple items, when do I draw the cards granted by the Hamerhaft's
    -- Heritage ability? A: After all cards have been played (meaning, after
    -- staging)." PLACED: the bot seat equips two items in its deploy, then
    -- finishes.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": both offers answered, both draws taken by the engine", function()
            Bot.set_level("player2", lv)
            Legacies.register("player2", "Hammerhaft's Heritage")
            card_unit("a", "player2", "Boneclaw Raider", 0, 0)
            card_unit("b", "player2", "Boneclaw Raider", 3, 0)
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player2",
                sub_phase = "staging",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = true, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            State.players.player2.deck = { "Cabra Mauler", "Cabra Mauler", "Cabra Mauler" }
            EffectRegistry.equip_attachment("a", "Oskarite Blade", nil, { reason = "play" })
            EffectRegistry.equip_attachment("b", "Amulet of Vigor", nil, { reason = "play" })
            local hand0 = #State.players.player2.hand
            pcall(Phases._deploy_player_done, "player2")
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision and State.pending_decision.type)
            local r = drive(6)
            assert.are.equal(0, r.refused, chat())
            assert.are.equal(2, count(r.types, "hammerhafts_heritage_draw"))
            if lv ~= "easy" then
                -- (Easy's "may" coin can decline a draw; Normal and Hard take both)
                assert.are.equal(hand0 + 2, #State.players.player2.hand, "both draws taken")
            end
        end)
    end

    it("two offers for ONE unit, the first declined: the second is a new question (S127 soak, Easy)", function()
        -- PLACED: the bot's Astaris Battlemaster (Man-at-Arms: two items)
        -- equips two items; the policy declines the first draw (stubbed, the
        -- shape of Easy's "may" coin), so no public state moves between the
        -- two offers. The watchdog must not read the second as a refusal of
        -- the first (it did: answer #2 of the second list, the decline).
        Bot.set_level("player2", "normal")
        Legacies.register("player2", "Hammerhaft's Heritage")
        card_unit("m", "player2", "Astaris Battlemaster", 0, 0)
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player2",
            sub_phase = "staging",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = true, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State.players.player2.deck = { "Cabra Mauler", "Cabra Mauler", "Cabra Mauler" }
        EffectRegistry.equip_attachment("m", "Oskarite Blade", nil, { reason = "play" })
        EffectRegistry.equip_attachment("m", "Amulet of Vigor", nil, { reason = "play" })
        -- the first offer: no draw answer (the generic decline is #1); the
        -- second: the draw first (the coin came up the other way)
        local calls = 0
        local real = Bot.SPECIFIC.hammerhafts_heritage_draw
        stub(Bot.SPECIFIC, "hammerhafts_heritage_draw", function(d)
            calls = calls + 1
            if calls == 1 then
                return {}
            end
            return real(d)
        end)
        local hand0 = #State.players.player2.hand
        pcall(Phases._deploy_player_done, "player2")
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision and State.pending_decision.type)
        local r = drive(6)
        assert.are.equal(2, count(r.types, "hammerhafts_heritage_draw"))
        assert.are.equal(0, r.refused, "the second offer is answered from the top of ITS list")
        assert.are.equal(hand0 + 1, #State.players.player2.hand, "first declined, second drawn")
        assert.is_falsy(r.stuck)
    end)
end)

-- ===========================================================================
describe("S127 NV: cards the bot never plays stay unplayed at every level", function()
    -- Enforce Balance (FAQ July 2026 p5 erratum: "it may only be used on an
    -- opponent who has more cards in hand than you"), an X card (owner ruling
    -- 2026-11-15: a paid X is at least 1), Back for More and Shifting Winds
    -- (FAQ p16 / p22: the engine's pickers changed). The bot offers none of
    -- them, so no answer of its can meet the new refusals.
    for _, lv in ipairs(LEVELS) do
        it(lv .. ": excluded from casting, declined in their windows", function()
            Bot.set_level("player2", lv)
            assert.is_not_nil(Bot.spell_exclusion("Enforce Balance"))
            assert.are.equal("X cost", Bot.spell_exclusion("Liastrum Decimation"))
            card_unit("m", "player2", "Cabra Mauler", 0, 0)
            card_unit("e", "player1", "Cabra Mauler", 10, 0)
            State.players.player2.hand = { "Enforce Balance", "Liastrum Decimation" }
            State.players.player2.echo = 20
            State.players.player1.hand = {}
            activate("m")
            assert.is_false(Spells.can_play_spell("player2", "Enforce Balance").valid, "fixture: the engine refuses")
            assert.are.same({}, Bot.castable_spells("player2", "m"))
            Bot.start()
            for _, w in ipairs({
                { "attack_declared", "Shifting Winds", { attack_type = "ranged", target_id = "m" } },
                { "enemy_defeated", "Back for More", { unit_id = "e" } },
            }) do
                assert.is_nil(Bot.reaction_choice("player2", {
                    window_type = w[1],
                    trigger_context = w[3],
                    available_swifts = { w[2] },
                }))
            end
        end)
    end
end)

-- ===========================================================================
-- Item 3: the S124 keys without a board.
-- ===========================================================================

describe("S124 frenzied_cast: a Frenzied unit casts before the forced charge", function()
    -- FAQ July 2026 FRENZIED p27: "If a unit with Frenzied is able to charge
    -- during its activation, can I play Channels before charging? A: Yes."
    -- PLACED: the bot's Paxos Gorehorn (Frenzied) with an enemy in charge
    -- reach (5" rim), Twin Flames in hand, 20 echo.
    it("Hard: the spell is castable; old (key off): none under the compulsion", function()
        Bot.set_level("player2", "hard")
        card_unit("g", "player2", "Paxos Gorehorn", 0, 0)
        card_unit("e", "player1", "Cabra Mauler", 0, 5 + 2 * R)
        State.players.player2.hand = { "Twin Flames" }
        State.players.player2.echo = 20
        activate("g")
        assert.is_true(Bot.frenzied("g"), "fixture: compelled to charge")
        assert.is_true(Spells.can_play_spell("player2", "Twin Flames").valid, "fixture: the engine allows it")
        H.reset()
        assert.are.equal(1, #Bot.castable_spells("player2", "g"))
        off("player2", "frenzied_cast")
        H.reset()
        assert.are.equal(0, #Bot.castable_spells("player2", "g"))
    end)
end)

describe("S124 entrap_return: an Entrap target the active unit can kill", function()
    -- FAQ July 2026 p5 erratum ENTRAP THE MIND: "Clarified that the spell
    -- does not create a separate activation." Card: "Then, return that unit
    -- to its owner's control." PLACED: the bot's Boneclaw Raider (POW 4) in
    -- contact with a 2-health enemy Cabra Mauler `w` (a likely kill), which
    -- stands in contact with a second enemy `x` it could hit once flipped --
    -- a Murder of Shriekers (no attack), so `w` is the only Entrap target.
    it("Hard: Entrap is castable on it; old (key off): refused for the lost kill", function()
        Bot.set_level("player2", "hard")
        card_unit("r", "player2", "Boneclaw Raider", 0, 0)
        card_unit("w", "player1", "Cabra Mauler", 2 * R + 0.1, 0, { health = 2 })
        card_unit("x", "player1", "Murder of Shriekers", 4 * R + 0.2, 0)
        State.players.player2.hand = { "Entrap the Mind" }
        State.players.player2.echo = 20
        activate("r")
        local function names()
            H.reset()
            local out = {}
            for _, s in ipairs(Bot.castable_spells("player2", "r")) do
                out[#out + 1] = s.card_name
            end
            return table.concat(out, ",")
        end
        assert.are.equal("Entrap the Mind", names())
        off("player2", "entrap_return")
        assert.are.equal("", names())
    end)
end)

describe("S124 bid_behind: behind in the race, a spare card is bid", function()
    -- Rulebook 4.3: the initiative player "chooses who activates first (or
    -- defers)". PLACED (logical): the bot holds one spare card (a
    -- reaction-only swift its chooser never plays, M7.spare) whose later use
    -- the hand plan prices; the race reads behind. The stake and the plan's
    -- worth are stubbed (the play-test R reading), the rest is real.
    it("Hard: the card is bid; old (key off): its later use stops the bid", function()
        Bot.set_level("player2", "hard")
        card_unit("m", "player2", "Cabra Mauler", 0, 0)
        card_unit("e", "player1", "Cabra Mauler", 10, 0)
        State.players.player2.hand = { "Curse of Lethargy" }
        State.players.player1.hand = {}
        stub(PP, "race", function()
            return { behind = true }
        end)
        stub(PP, "first_swing", function()
            return 3
        end)
        stub(PP, "card_plan_worth", function()
            return 5
        end)
        assert.is_true(Bot._M6S1.spare("Curse of Lethargy", "player2"), "fixture: a spare card")
        H.reset()
        assert.are.equal("Curse of Lethargy", PP.bid_card("player2", "challenger"))
        off("player2", "bid_behind")
        H.reset()
        assert.is_nil(PP.bid_card("player2", "challenger"))
    end)
end)

describe("S124 deny_tether: a king's deny walk that pays is not cut by the tether", function()
    -- Rulebook 12: a claim gives its "Owner gains 10 mastery" -- the deny's
    -- worth. PLACED: the bot's Seeker Sigrith (a king) at (0, 0), its ally a
    -- Cabra Mauler at (-3, 0); one candidate walk to (8, 0) that DENIES the
    -- husk at (12, 0) -- 11" from the ally, past the tether. The verdict
    -- (PP.commit) is stubbed to a paying one (gain 5 > risk 1); the tether,
    -- the cut and the ranking are real.
    it("Hard: the walk is kept; old (key off): the tether cuts it", function()
        Bot.set_level("player2", "hard")
        card_unit("k", "player2", "Sigrith Andravos", 0, 0)
        card_unit("a", "player2", "Cabra Mauler", -3, 0)
        card_unit("e", "player1", "Cabra Mauler", 20, 20, { exhausted = true })
        State.husks.h = { position = { 12, 1, 0 }, active = true }
        activate("k")
        assert.is_true(PP.is_king("k"), "fixture: a king")
        stub(PP, "commit", function(_, _, kind)
            if kind == "stay" then
                return { ok = true, gain = 0, risk = 0, survive = 1, danger_now = 0, danger_next = 0 }
            end
            return { ok = true, gain = 5, risk = 1, survive = 0.9, danger_now = 0, danger_next = 0 }
        end)
        local function ranked()
            H.reset()
            PP.joint_mem = {}
            local moves = {
                {
                    destination = { 8, 1, 0 },
                    deny = true,
                    progress = 4,
                    goal = { kind = "husk", id = "h", position = { 12, 1, 0 } },
                },
            }
            return #PP.rank_moves("k", moves, 2)
        end
        assert.are.equal(1, ranked())
        off("player2", "deny_tether")
        assert.are.equal(0, ranked())
    end)
end)

describe("S124 arms_unengaged: no board tells it on from off", function()
    -- Its one read (M7.CAST_PLANS["Call to Arms"]) asks the card's own slot-2
    -- candidate_filter FIRST, and since S125 that filter refuses an engaged
    -- ally with the same Engagement.is_engaged the key reads (_engaged). So
    -- the key can never change the plan: shown on the S127 CA board.
    it("the engaged ally is refused with the key off too", function()
        Bot.set_level("player2", "hard")
        card_unit("eng", "player2", "Cabra Mauler", 0, 0)
        card_unit("foe", "player1", "Cabra Mauler", 2 * R + 0.2, 0)
        card_unit("free", "player2", "Cabra Mauler", 10, 10)
        State.players.player2.deck = { "Amulet of Vigor" }
        Engagement.update()
        off("player2", "arms_unengaged")
        assert.are.equal("free", M7.CAST_PLANS["Call to Arms"]("player2").picks[2])
    end)
end)

-- ===========================================================================
-- Item 4: the S127 Hard play keys.
-- ===========================================================================

describe("S127 OW: an engaged holder's ranged Overwatch shot draws free hits first", function()
    -- FAQ July 2026 OVERWATCH p29: "If a unit with this ability is engaged
    -- with an enemy and another enemy triggers Overwatch by resolving a move
    -- within [RNG] of this unit, but not engaging with it, would performing
    -- its Overwatch attack provoke retaliation from the engaged enemy? A:
    -- Yes." PLACED: an enemy Arcane Sentinel (Overwatch, RNG 10, refreshed) at
    -- (0, 0) with 1 health, ENGAGED by the bot's Boneclaw Raider at (1.6, 0);
    -- the bot's Cabra Mauler moves from (0, 16) to (0, 8), rim 6.5" off -- a
    -- ranged shot.
    local function board(engaged)
        Bot.set_level("player2", "hard")
        card_unit("s", "player1", "Arcane Sentinel", 0, 0, { health = 1 })
        if engaged then
            card_unit("r", "player2", "Boneclaw Raider", 2 * R + 0.1, 0)
        end
        card_unit("m", "player2", "Cabra Mauler", 0, 16, { health = 4 })
        activate("m")
    end
    local function shot()
        H.reset()
        local l = H.scope(function()
            return PP.ow_lines("m", { 0, 1, 8 })
        end)
        assert.are.equal(1, #l)
        return l[1]
    end

    it("Hard: the shot is priced after the Raider's free hit; old (key off): in full", function()
        board(true)
        assert.is_true(Engagement.is_engaged("s"), "fixture: the holder is engaged")
        local on = shot()
        off("player2", "ow_free_hits")
        local old = shot()
        assert.is_true(on.expected < old.expected - 0.1, on.expected .. " vs " .. old.expected)
        assert.is_true(on.p_kill <= old.p_kill)
        local sum = 0
        for _, p in pairs(on.alive) do
            sum = sum + p
        end
        assert.is_true(math.abs(sum + on.p_kill - 1) < 1e-6, "the distribution still sums to 1")
    end)

    it("an unengaged holder's shot is unchanged", function()
        board(false)
        local on = shot()
        off("player2", "ow_free_hits")
        assert.are.equal(shot().expected, on.expected)
    end)
end)

describe("S127 DR: Divine Retribution behind a reduction, against Counterattack / Riposte", function()
    -- FAQ July 2026 ANDRAVON p15: "Does Divine Retribution trigger if the
    -- damage is fully reduced (such as by Resistance)? A: No." / "If a unit
    -- with the Resistance ability would suffer more than 3 damage. Would
    -- using Andravon's Protection trigger Divine Retribution? A: No." / "the
    -- attack granted by Divine Retribution against a unit with the
    -- Counterattack and/or Riposte abilities would trigger that unit's
    -- respective ability? A: Yes."
    it("PP.s127_dr_spent: a Resistance target, a Counterattack / Riposte attacker; not a plain pair", function()
        card_unit("plain", "player2", "Cabra Mauler", 0, 0)
        card_unit("ca", "player2", "Armored Revenant", 0, 5)
        card_unit("rp", "player2", "Warden's Lancer", 0, 10)
        card_unit("t", "player1", "Cabra Mauler", 5, 0)
        card_unit("res", "player1", "Stitched Corpse", 5, 5)
        assert.is_false(PP.s127_dr_spent("plain", "t"))
        assert.is_true(PP.s127_dr_spent("plain", "res"))
        assert.is_true(PP.s127_dr_spent("ca", "t"))
        assert.is_true(PP.s127_dr_spent("rp", "t"))
    end)

    it("Hard, as the defender: no card spent for a strike back behind Resistance; old: spent", function()
        -- PLACED: the bot's Stitched Corpse (Resistance 1) attacked by an
        -- enemy Raider in contact; the seat holds Divine Retribution and a
        -- full hand.
        Bot.set_level("player2", "hard")
        card_unit("a", "player1", "Boneclaw Raider", 0, 0)
        card_unit("c", "player2", "Stitched Corpse", 2 * R + 0.1, 0)
        card_unit("p", "player2", "Cabra Mauler", 10, 10)
        State._legacy_effects.player2 = { "Divine Retribution" }
        State.players.player2.hand = { "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8" }
        activate("a")
        H.reset()
        assert.is_false(PP.andravon_extra("player2", State.units.c, "c", 3, 3))
        off("player2", "dr_text")
        H.reset()
        assert.is_true(PP.andravon_extra("player2", State.units.c, "c", 3, 3))
        Bot.TUNE_OFF = {}
        H.reset()
        assert.is_true(PP.andravon_extra("player2", State.units.p, "p", 3, 3), "no reduction: spent as before")
    end)
end)
