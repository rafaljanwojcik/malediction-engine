-- S76 INDEPENDENT VERIFIER (D-3 batch 2): the cover gaps found by the
-- verifier's own wrong-value mutations (scratchpad s76/ver2_mutations.txt).
-- Each example names the mutation ID it exists to catch; every one was run
-- red against its mutation on a full copy of the tree, then green on ver2.
--
-- Fixtures are REAL CARD_DB rows (the s76_f2 shape). Where an example pins a
-- defensive arm that no production path reaches today (a stubbed survive, a
-- bearer removed mid-prompt, a double callback), it says so: the pin is of the
-- function's documented contract, not of a reachable game state.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- acc 2, def 12, hp 12, pow 4/2, spd 6, melee; Dash, Nimble
local SCOURGE = "Expiatrine Scourge" -- Penance 2
local RESEARCHER = "Reckless Researcher" -- Overwhelm 1; acc 3, def 11, hp 12, pow 3/2, rng 4
local SIRO = "Siro, Hand of Law" -- Fervor 2, Soul Tithe 3
local CHAMPION = "Champion of Drav" -- Feign Opening 1
local SHRIEKERS = "Murder of Shriekers" -- Overrun 2, Flying, spd 8, hp 6
local BEHEMOTH = "Behemoth Khuyakine" -- Relocate 2

local function reset_all()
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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    _G.printToAll = function() end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Flow._record = nil
    _tts_mock.restore()
end)

---A unit built from its REAL CARD_DB row; `extra_skills` appended (a copied
---skill, the Necrophage path).
local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, card)
    local ok, why = EffectRegistry.equip_attachment(uid, card)
    assert(ok, "equip " .. card .. " failed: " .. tostring(why))
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function ap()
    return State.current_activation and State.current_activation.ap
end

---Answer every prompt: `penance` takes the next of `answers` ("decline" once
---they run out), `die_roll` -> `d` (default 15), anything else {}. `seen`
---records each type, `rolls` each die_roll's reason.
local log
local function auto(answers, d)
    log = { seen = {}, rolls = {}, offers = {} }
    local i = 0
    State._decision_auto_resolver = function(entry)
        table.insert(log.seen, entry.type)
        if entry.type == "penance" then
            table.insert(log.offers, entry)
            i = i + 1
            local a = answers and answers[i]
            if a == nil then
                return "decline"
            end
            return a
        end
        if entry.type == "die_roll" then
            table.insert(log.rolls, tostring((entry.context and entry.context.reason) or "?"))
            return d or 15
        end
        if entry.type == "concurrent_trigger_order" then
            return {}
        end
        return {}
    end
end

local function use(uid, skill, targets)
    local res
    APSkills.use_skill(uid, skill, targets, function(r)
        res = r
    end)
    assert.is_truthy(res, "the skill terminal ran")
    return res
end

---Simulate a reload into a fresh VM, in main.lua's onLoad order (the s68 /
---probe shape).
local function reload()
    local rec = Flow.capture()
    local saved = State.serialize()
    Actions._saved_activation = nil
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Legacies._last_wail_active = false
    SpellsSwift.clear_open_reaction()
    Combat._roll_waiters = {}
    Combat._penance = {}
    Flow._record = nil
    State.init()
    State.deserialize(saved)
    Flow.load_record(rec)
    Flow.settle_logical()
    Flow.rehydrate_after_load()
    return rec
end

---The Scourge bearer "pb" (player1) and its enemy "tg" (player2), melee range.
local function board(bearer_health, target_health)
    card_unit("pb", "player1", { 0, 1, 0 }, RAIDER, bearer_health)
    card_unit("tg", "player2", { 2, 1, 0 }, RAIDER, target_health)
    equip("pb", SCOURGE)
end

local function attack(a, t, kind, opts)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end, opts)
    return res
end

---Raise the bearer pb's offer against `t` directly; returns a counter table.
local function offer(t, settle)
    local c = { go = 0, dead = 0 }
    Combat.offer_penance("pb", t or "tg", "melee", function()
        c.go = c.go + 1
    end, function()
        c.dead = c.dead + 1
    end, settle)
    return c
end

---Stub Combat.process_defeat for the bearer only; `fn(done)` decides.
local function stub_defeat(fn)
    local real = Combat.process_defeat
    Combat.process_defeat = function(uid, killer, done, opts)
        if uid == "pb" then
            return fn(done)
        end
        return real(uid, killer, done, opts)
    end
    return function()
        Combat.process_defeat = real
    end
end

-- =========================================================================
describe("S76 verifier -- Combat.offer_penance contract", function()
    it("V-C08. Combat.penance_then forwards `settle` onto the offer's context", function()
        board()
        Combat.penance_then("pb", "tg", "melee", function() end, function() end, {
            perform_attack = true,
            free = false,
            reason = "attack",
            attacker_id = "pb",
            attacker_card = RAIDER,
        })
        assert.are.equal("penance", pending_type())
        local ctx = State.pending_decision.context
        assert.are.equal(true, ctx.perform_attack)
        assert.are.equal("pb", ctx.attacker_id)
        assert.are.equal("attack", ctx.reason)
    end)

    it("V-C10. a fractional { amount } answer is floored (1.9 pays 1, holds 1)", function()
        board()
        local c = offer()
        State.resolve_decision({ amount = 1.9 })
        assert.are.equal(1, c.go)
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(1, Combat.penance_pending("pb", "tg"))
    end)

    it("V-C13. a defender that is not on the table: no prompt, the attack proceeds", function()
        board()
        local c = offer("nobody")
        assert.are.equal(1, c.go)
        assert.is_nil(pending_type())
        assert.are.equal(12, State.units.pb.health)
    end)

    it("V-C29. DS guard: a bearer left at 0 health after its defeat resolved is dead (cancel)", function()
        board(2)
        local restore = stub_defeat(function(done)
            -- still listed, at 0, not mid-defeat: not "saved"
            if done then
                done()
            end
        end)
        local c = offer()
        State.resolve_decision({ card_name = "2" })
        restore()
        assert.are.equal(0, c.go)
        assert.are.equal(1, c.dead)
    end)

    it("V-C30. DS guard: a bearer still flagged _defeating is dead even above 0 health", function()
        board(2)
        local restore = stub_defeat(function(done)
            State.units.pb.health = 1
            State.units.pb._defeating = true
            if done then
                done()
            end
        end)
        local c = offer()
        State.resolve_decision({ card_name = "2" })
        restore()
        State.units.pb._defeating = nil
        assert.are.equal(0, c.go)
        assert.are.equal(1, c.dead)
    end)

    it("V-C41. a defeat that calls its completion twice still proceeds exactly once", function()
        board(2)
        local restore = stub_defeat(function(done)
            State.units.pb.health = 1
            done()
            done()
        end)
        local c = offer()
        State.resolve_decision({ card_name = "2" })
        restore()
        assert.are.equal(1, c.go)
        assert.are.equal(0, c.dead)
    end)

    it("V-C40. the decision callback fired twice pays once", function()
        board()
        local c = offer()
        local d = State.pending_decision
        State.pending_decision = nil
        d.callback({ card_name = "1" })
        d.callback({ card_name = "1" })
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(1, c.go)
    end)

    it("V-C45. a payment that leaves the bearer unlisted is the cancel, not the attack", function()
        board()
        local real = Combat.apply_damage
        Combat.apply_damage = function(tid, amount, ctx, ...)
            local r = real(tid, amount, ctx, ...)
            if
                tid == "pb"
                and type(ctx) == "table"
                and ctx.source_context
                and ctx.source_context.skill == "Penance"
            then
                State.units.pb = nil -- a hypothetical removal inside the pipeline
            end
            return r
        end
        local c = offer()
        State.resolve_decision({ card_name = "1" })
        Combat.apply_damage = real
        assert.are.equal(0, c.go)
        assert.are.equal(1, c.dead)
    end)

    it("V-C46 / A03. the bearer gone before its answer: cancelled, no die, Undo dropped", function()
        board()
        activate("pb")
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        State.undo_snapshot = { marker = true }
        State.undo_available = true
        State.units.pb = nil -- a hypothetical removal while the prompt is up
        State.resolve_decision({ card_name = "1" })
        local seen_die = pending_type() == "die_roll"
        assert.is_false(seen_die, "no die for a bearer that is gone")
        assert.is_falsy(State.undo_available, "A03: the cancel drops Undo")
    end)
end)

-- =========================================================================
describe("S76 verifier -- reload at the Penance prompt", function()
    it("V-C38. the record names the attacker; a different active unit gets no refund", function()
        board()
        card_unit("ot", "player1", { 0, 1, 8 }, RAIDER)
        activate("pb")
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        assert.are.equal("pb", State.pending_decision.context.attacker_id)
        -- hardening (flow.lua _settle_attack_roll R15): the activation on the
        -- table is not the attacker's -> nothing refunded to it.
        State.current_activation.unit_id = "ot"
        local ap_before = ap()
        reload()
        assert.are.equal(ap_before, ap())
    end)
end)

-- =========================================================================
describe("S76 verifier -- Actions.ranged_free_hits_then", function()
    local function grant(uid)
        State.current_activation = {
            unit_id = uid,
            ap = 2,
            skill_usage = {},
            granted_actions = { { unit_id = uid, action = "ap_action", ap_budget = 2 } },
        }
    end
    local function granted(uid, target)
        local res
        Actions.execute_granted_ap_action(uid, "attack", { target_id = target, attack_type = "ranged" }, function(r)
            res = r
        end)
        assert.is_truthy(res, "the granted attack terminal ran")
        return res
    end

    it("V-A10. a NIMBLE ranged attacker still provokes (the query is ranged_attack, not move)", function()
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER, nil, { { name = "Nimble", level = 1 } })
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("tg", "player2", { 0, 1, 4 }, RAIDER)
        assert.is_truthy(EffectRegistry.has_skill("rr", "Nimble"), "fixture: Nimble")
        grant("rr")
        auto()
        local res = granted("rr", "tg")
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal("free_hit", log.rolls[1], table.concat(log.rolls, ","))
        assert.are.equal(2, #log.rolls)
    end)

    it("V-A13. TWO engaged enemies: both free hits roll before the attack", function()
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { -2, 1, 0 }, RAIDER)
        card_unit("tg", "player2", { 0, 1, 4 }, RAIDER)
        grant("rr")
        auto()
        local res = granted("rr", "tg")
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "free_hit", "free_hit" }, { log.rolls[1], log.rolls[2] })
        assert.are.equal(3, #log.rolls)
        assert.are.equal(12 - 4 - 4, State.units.rr.health)
    end)

    it("V-A22. Fang: a free hit whose striker (the target) dies to its own Penance cancels the attack", function()
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, 1)
        equip("en", SCOURGE)
        table.insert(State.units.rr.attachments, "Fang of the Damned")
        activate("rr")
        auto({ { card_name = "1" } })
        local res
        Actions.use_fang("rr", "en", "ranged", function(r)
            res = r
        end)
        assert.is_truthy(res, "the Fang terminal ran")
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(0, #log.rolls, "nobody rolled")
    end)
end)

---The production seat door: Phases._action_activate, then the skill menu.
local function door(uid, skill_name)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    Phases._action_activate(u.owner, uid)
    assert.are.equal("action_choose_action", pending_type())
    State.resolve_decision({ action = "skill", skill_name = skill_name })
end

local function square(guid, cx, cz, half, kind)
    local poly =
        { { cx - half, cz - half }, { cx + half, cz - half }, { cx + half, cz + half }, { cx - half, cz + half } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "Verifier Test Terrain",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        radius = half,
        regions = { { kind = kind, polygon = poly } },
        skills = {},
    })
end

-- =========================================================================
describe("S76 verifier -- Feign Opening", function()
    it("V-S11. FO-a in isolation: the Champion (with Reach) CAN hit an enemy the enemy cannot reach back", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, nil, { { name = "Reach", level = 1 } })
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER) -- rim 1.5: inside Reach 3, outside the raider's 1
        assert.is_truthy(APSkills.skill_attack_type("ch", "Feign Opening", "en"), "fixture: the Champion can attack")
        assert.is_false(APSkills.can_retaliate_against("en", "ch"))
        assert.is_false(APSkills.is_valid_target("ch", "Feign Opening", "en"))
    end)

    it("V-K32. a composed out-of-reach target is refused by the resolver (AP refunded, no swing)", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION)
        card_unit("en", "player2", { 4, 1, 0 }, RAIDER) -- rim 2.5
        activate("ch")
        auto()
        local ap0 = ap()
        local res = use("ch", "Feign Opening", { "en" })
        assert.is_false(res.valid)
        assert.are.equal(ap0, ap(), "refunded")
        assert.are.equal(0, #log.rolls, "nobody rolled")
    end)

    it("V-K36 / K38. the result: a defeat by the retaliation is VALID-cancelled; a hit reports `suffered`", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, 3)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        activate("ch")
        auto()
        local res = use("ch", "Feign Opening", { "en" })
        assert.is_nil(State.units.ch)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))

        reset_all()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        activate("ch")
        auto()
        res = use("ch", "Feign Opening", { "en" })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(4, res.suffered)
        assert.are.equal(12 - (4 + 4), State.units.en.health)
    end)
end)

-- =========================================================================
describe("S76 verifier -- Overrun", function()
    it("V-S23. the '-' null-speed sentinel cannot Overrun (as it cannot move)", function()
        card_unit("as", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Overrun", level = 2 } })
        State.units.as.stats.spd = "-"
        assert.is_false(Movement.validate_move("as", { 2, 1, 0 }).valid, "fixture: the sentinel cannot move")
        activate("as")
        local res = use("as", "Overrun", { { 2, 1, 0 } })
        assert.is_false(res.valid)
        assert.are.equal("null speed stat", res.reason)
        assert.are.equal(0, State.units.as.position[1])
    end)

    it("V-S25. a FLYER's Overrun passes over a tall region (G28)", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        assert.is_true(Movement.is_flying("ms"), "fixture: a flyer")
        square("tr", -3, 0, 0.5, "tall")
        activate("ms")
        local res = use("ms", "Overrun", { { 0, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(0, State.units.ms.position[1])
    end)

    it("V-S34. the picker judges a WALKER's path: a short region on the chord re-arms the drop", function()
        card_unit("wk", "player1", { -6, 1, 0 }, RAIDER, nil, { { name = "Overrun", level = 2 } })
        square("sr", -3, 0, 0.5, "short")
        door("wk", "Overrun")
        assert.are.equal("action_select_skill_position", pending_type())
        State.resolve_decision({ destination = { 0, 1, 0 } })
        assert.are.equal("action_select_skill_position", pending_type(), "re-armed, not consumed")
        assert.are.equal(2, ap())
        assert.are.equal(-6, State.units.wk.position[1])
    end)

    it("V-K41. a NIMBLE mover provokes no free hit (the query is 'move')", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS, nil, { { name = "Nimble", level = 1 } })
        card_unit("adj", "player2", { -2, 1, 0 }, RAIDER) -- engaged, behind the move
        activate("ms")
        auto()
        local res = use("ms", "Overrun", { { 6, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(0, #log.rolls, "Nimble: no free hit")
        assert.are.equal(6, State.units.ms.health)
    end)

    it("V-K54. the engaged free hit rolls as a 'free_hit' die", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS)
        card_unit("adj", "player2", { -2, 1, 0 }, RAIDER)
        activate("ms")
        auto()
        local res = use("ms", "Overrun", { { 6, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "free_hit" }, log.rolls)
    end)

    it("V-K48. two units equally far along the chord are damaged in id order", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        card_unit("zz", "player2", { -3, 1, 0.5 }, RAIDER)
        card_unit("aa", "player2", { -3, 1, -0.5 }, RAIDER)
        activate("ms")
        auto()
        local order = {}
        local real = Combat.apply_damage
        Combat.apply_damage = function(tid, amount, ctx, ...)
            if type(ctx) == "table" and ctx.skill_name == "Overrun" then
                table.insert(order, tid)
            end
            return real(tid, amount, ctx, ...)
        end
        local res = use("ms", "Overrun", { { 2, 1, 0 } })
        Combat.apply_damage = real
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "aa", "zz" }, res.passed_over)
        assert.are.same({ "aa", "zz" }, order)
    end)

    it("V-K52. a mover gone after the pass-over damage: no on_move_resolved, the terminal still runs", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER)
        activate("ms")
        auto()
        local moves = 0
        Events.on("on_move_resolved", function()
            moves = moves + 1
        end, { source_id = "s76_ver_moves" })
        local real = Combat.apply_damage_seq
        Combat.apply_damage_seq = function(_ids, _amount, _ctx, _src, done)
            -- a hypothetical on-defeat blast that takes the mover with it
            State.units.ms = nil
            return done()
        end
        local res
        APSkills.use_skill("ms", "Overrun", { { 2, 1, 0 } }, function(r)
            res = r
        end)
        Combat.apply_damage_seq = real
        assert.is_truthy(res, "the terminal ran")
        assert.is_true(res.valid)
        assert.are.equal(0, moves)
    end)

    it("V-K53. a continuation that raises a resumes_flow prompt holds the Overrun terminal", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        activate("ms")
        Events.on("on_move_resolved", function(p)
            if p.skill_name ~= "Overrun" then
                return
            end
            table.insert(p.continuations, function(done)
                State.set_pending_decision({
                    type = "verifier_hold",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
                done()
            end)
        end, { source_id = "s76_ver_hold" })
        local res
        APSkills.use_skill("ms", "Overrun", { { 2, 1, 0 } }, function(r)
            res = r
        end)
        assert.are.equal(2, State.units.ms.position[1], "the move happened")
        assert.is_nil(res, "the terminal waits for the prompt the drain raised")
        assert.is_function(Phases._move_continuation, "stashed for the prompt's continue_chain")
        Phases._move_continuation = nil
    end)
end)

-- =========================================================================
describe("S76 verifier -- Relocate and Soul Tithe", function()
    it("V-K61. Relocate's victims are damaged and reported in id order", function()
        card_unit("bh", "player1", { 0, 1, 0 }, BEHEMOTH)
        card_unit("zz", "player2", { 10, 1, 2.4 }, RAIDER)
        card_unit("aa", "player2", { 10, 1, -2.4 }, RAIDER)
        activate("bh")
        auto()
        local res = use("bh", "Relocate", { { 10, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "aa", "zz" }, res.damaged)
    end)

    it("V-K68. a Soul Tithe kill credits the caster as the killer", function()
        card_unit("sr", "player1", { 0, 1, 0 }, SIRO)
        card_unit("al", "player1", { 3, 1, 0 }, RAIDER, 2)
        activate("sr")
        local killer = "unset"
        local real = Combat.process_defeat
        Combat.process_defeat = function(uid, k, done, opts)
            if uid == "al" then
                killer = k
            end
            return real(uid, k, done, opts)
        end
        local res = use("sr", "Soul Tithe", { "al", 3 })
        Combat.process_defeat = real
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_nil(State.units.al)
        assert.are.equal("sr", killer)
    end)
end)

-- =========================================================================
describe("S76 verifier -- the slot walk and Divine Retribution", function()
    it("V-P03. an EMPTY answer list from the slot walk returns to the action menu", function()
        card_unit("sr", "player1", { 0, 1, 0 }, SIRO)
        card_unit("al", "player1", { 3, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        local real = Phases._walk_target_slots
        local calls = 0
        Phases._walk_target_slots = function(_pk, _name, _def, h)
            calls = calls + 1
            if calls == 1 then
                h.on_targets({})
            end
        end
        door("sr", "Soul Tithe")
        Phases._walk_target_slots = real
        assert.are.equal(1, calls, "the walk is not re-entered")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(2, ap())
    end)

    it("V-L01. Divine Retribution: an ally that cannot melee makes a RANGED free attack", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("pb", "player2", { 0, 1, 0 }, RESEARCHER)
        card_unit("pa", "player1", { 3, 1, 0 }, RAIDER) -- rim 1.5: out of melee, inside RNG 4
        equip("pb", SCOURGE)
        assert.is_false(Combat.validate_melee_attack("pb", "pa").valid, "fixture: no melee")
        local kinds = {}
        Events.on("on_attack_outcome", function(p)
            table.insert(kinds, p.attack_type)
        end, { source_id = "s76_ver_dr" })
        auto()
        State._decision_auto_resolver = (function(inner)
            return function(entry)
                if entry.type == "divine_retribution" then
                    return { attack = true }
                end
                return inner(entry)
            end
        end)(State._decision_auto_resolver)
        Events.fire("on_damage_prevented", {
            target_id = "pb",
            original_amount = 4,
            source = "attack",
            source_unit_id = "pa",
        })
        assert.are.equal(1, #log.offers, "the Penance offer of the free attack")
        assert.are.equal("ranged", log.offers[1].context.attack_type)
        assert.are.same({ "ranged" }, kinds)
    end)
end)
