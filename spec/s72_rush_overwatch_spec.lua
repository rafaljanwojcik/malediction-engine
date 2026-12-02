-- S72 A2 / register S-20 (the deferred half): Overwatch answers a Rush of
-- Salvation run.
--
-- WHAT WAS WRONG. Rush of Salvation's run is a real move ("perform a move with
-- twice its SPD"), but its on_move_resolved payload carried `reactions = false`
-- (S63), the one flag Overwatch's handler reads to stay quiet. The register row
-- said an inline Overwatch prompt "would take the single decision slot from the
-- swift window that is resolving" -- but the swift_reaction decision is already
-- CLEARED (State.resolve_decision nils the slot before the callback) when the
-- resolver runs. The real collision was the sync resolver: the attack chain ran
-- on to Combat.roll_die, whose plain die_roll raise displaced the Overwatch
-- entry, whose on_refused then resumed a SECOND flow through
-- Phases._resume_after_move -> _prompt_action in the middle of the attack.
--
-- THE BUILD. rush_absorb takes `resolver_done` and returns true: the run fires
-- on_move_resolved with a `continuations` table (the Hazardous tick queues),
-- yields to an Overwatch prompt the Trample Through way
-- (Phases._yield_after_move(drain_then_tail)) while an activation exists, and
-- the one-shot tail arms the absorb only when the absorber survived the run.
--
-- The swift answer and every die roll are driven through State.resolve_decision
-- here, not the auto-resolver: the auto-resolver answers an enqueued Overwatch
-- prompt INLINE during the fire, before the resolver can yield, which is a
-- shape no seat can produce.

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
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_RUSH = SpellsSwift._swift_resolvers["rush_absorb"]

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
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    -- Every roll is answered by hand through its die_roll decision, so each
    -- roll is chosen separately and no override suppresses a free-hit offer
    -- (G16).
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    SpellsSwift._swift_resolvers["rush_absorb"] = REAL_RUSH
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local RUNNER = { acc = 0, pow = "2/1", rng = 0, spd = 8, def = 3, hp = 20 }
local SHOOTER = { acc = 0, pow = "4/2", rng = 8, spd = 4, def = 3, hp = 10 }
local TOL = 0.0015
local PIECE = "Noxious Test" -- not in CARD_DB: no regions, never an obstacle
local LANDING = { -1.2, 1, 0 }

local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = opts.guid or ("standee_" .. id),
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function hazard(opts)
    opts = opts or {}
    local cx, cz = (opts.center or { 0, 0 })[1], (opts.center or { 0, 0 })[2]
    Terrain.register_terrain({
        guid = opts.guid or "haz",
        card_name = PIECE,
        position = { cx, 0, cz },
        radius = (not opts.strip) and (opts.half or 1.0) or nil,
        -- S185 (amended on purpose): `strip` = the same width in x, but running the
        -- board's whole depth in z, so no route round it fits the move: since S185 a
        -- legal chord across a hazard that a dry route can avoid is walked round it
        footprint = opts.strip and Geometry.make_footprint({
            {
                { cx - (opts.half or 1.0), -12 },
                { cx + (opts.half or 1.0), -12 },
                { cx + (opts.half or 1.0), 12 },
                { cx - (opts.half or 1.0), 12 },
            },
        }, { cx, 0 }, 0) or nil,
        regions = {},
        skills = { { name = "Hazardous", level = opts.level or 3 } },
    })
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function px(id)
    local p = State.units[id].position
    return p.x or p[1]
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function holder(id, pos)
    return unit(id, "player1", pos, { skills = { { name = "Overwatch", level = 2 } }, stats = SHOOTER })
end

---The common board: u1 (player1, active) attacks t1 (player2); player2's
---absorber a1 runs from x = -6 to LANDING with Rush of Salvation in hand.
---@param opts table|nil { absorber_hp, holders = { {id, pos}, ... }, attacker_skills, attacker_stats, hazard }
local function board(opts)
    opts = opts or {}
    if opts.hazard then
        hazard({ center = { -3.5, 0 }, strip = true })
    end
    local atk = unit("u1", "player1", { 0.5, 1, 2.0 }, { skills = opts.attacker_skills, stats = opts.attacker_stats })
    unit("t1", "player2", { 0.5, 1, 0 }, { health = 10, max_health = 10 })
    unit("a1", "player2", { -6, 1, 0 }, { stats = RUNNER, health = opts.absorber_hp or 15, max_health = 15 })
    for _, h in ipairs(opts.holders or {}) do
        holder(h[1], h[2])
    end
    open_activation(atk)
    local p = State.players.player2
    p.hand = p.hand or {}
    table.insert(p.hand, "Rush of Salvation")
    p.echo = 10
    return atk
end

---Declare the melee attack and answer the attack_declared window with Rush.
local function attack_and_rush()
    local result = nil
    Actions.perform_attack("u1", "t1", "melee", function(r)
        result = r
    end)
    assert.are.equal("swift_reaction", pending_type(), "fixture: the attack_declared window must prompt")
    assert.are.equal("player2", State.pending_decision.player_key)
    State.resolve_decision({
        card_name = "Rush of Salvation",
        targets = { "a1", { LANDING[1], LANDING[2], LANDING[3] } },
    })
    return function()
        return result
    end
end

local function spy_spell_resolved()
    local n = { count = 0 }
    Events.on("on_spell_resolved", function()
        n.count = n.count + 1
    end, { source_id = "s72_spell_spy", priority = 4 })
    return n
end

---Wrap the real resolver so the `resolver_done` it is handed is counted.
local function spy_resolver_done()
    local n = { count = 0, ret = "unset" }
    SpellsSwift._swift_resolvers["rush_absorb"] = function(def, targets, pk, ctx, done)
        local function counted()
            n.count = n.count + 1
            if done then
                done()
            end
        end
        n.ctx = ctx
        n.ret = REAL_RUSH(def, targets, pk, ctx, counted)
        return n.ret
    end
    return n
end

describe("S72 A2: Overwatch answers a Rush of Salvation run", function()
    it("R1. a second enemy holding Overwatch within 6 inches of the landing is OFFERED before any die roll", function()
        board({ holders = { { "ow", { -1, 1, 4 } } } })
        attack_and_rush()
        assert.is_near(LANDING[1], px("a1"), TOL, "the absorber ran")
        assert.are.equal("overwatch", pending_type(), "the holder is offered the shot")
        assert.are.equal("player1", State.pending_decision.player_key, "at the holder's seat")
        assert.are.equal("ow", State.pending_decision.unit_id)
        assert.is_not_nil(Phases._move_continuation, "the run's drain + tail is stashed behind the prompt")
        for _, e in ipairs(State._decision_queue or {}) do
            assert.are_not.equal("die_roll", e.type)
            assert.are_not.equal("action_choose_action", e.type)
        end
        assert.are.equal(15, State.units.a1.health)
        assert.are.equal(10, State.units.t1.health)
    end)

    it("R2. declined -> the attack's die roll follows and the absorber takes the hit", function()
        local spells = spy_spell_resolved()
        board({ holders = { { "ow", { -1, 1, 4 } } } })
        local result = attack_and_rush()
        assert.are.equal("overwatch", pending_type())
        assert.are.equal(0, spells.count, "the spell tail waits behind the prompt")
        State.resolve_decision({ overwatch = false })
        assert.is_nil(Phases._move_continuation, "the stash was popped")
        assert.are.equal(1, spells.count, "the spell tail ran once the chain ended")
        assert.are.equal("die_roll", pending_type(), "the attack's roll follows")
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision(1) -- a critical graze: exactly 1 damage
        assert.are.equal(10, State.units.t1.health, "the defender took nothing")
        assert.are.equal(14, State.units.a1.health, "the absorber took the hit")
        assert.is_false(State.units.ow.exhausted == true, "a declined holder is not spent")
        assert.is_true(result() and result().valid or false)
    end)

    it("R3. accepted and hit -> damage on the absorber, THEN the attack's roll, the absorb still armed", function()
        board({ holders = { { "ow", { -1, 1, 4 } } } })
        attack_and_rush()
        assert.are.equal("overwatch", pending_type())
        State.resolve_decision({ overwatch = true })
        assert.is_true(State.units.ow.exhausted, "the holder paid its activation")
        assert.are.equal("die_roll", pending_type(), "the Overwatch shot's roll")
        local shot_roll = State.pending_decision
        State.resolve_decision(1) -- a critical graze from the shot
        local after_shot = State.units.a1.health
        assert.is_true(after_shot < 15, "the shot hit the absorber (" .. tostring(after_shot) .. ")")
        assert.are.equal("die_roll", pending_type(), "then the attack's own roll")
        assert.are_not.equal(shot_roll, State.pending_decision)
        State.resolve_decision(1)
        assert.are.equal(10, State.units.t1.health, "the defender took nothing")
        assert.are.equal(after_shot - 1, State.units.a1.health, "the absorb was still armed")
    end)

    it(
        "R4. the holder's shot KILLS the absorber -> no absorb, the hit lands on the defender, one spell tail",
        function()
            local spells = spy_spell_resolved()
            local done = spy_resolver_done()
            board({ absorber_hp = 1, holders = { { "ow", { -1, 1, 4 } } } })
            attack_and_rush()
            assert.is_true(done.ret, "the resolver owns its resolver_done")
            assert.are.equal(0, done.count)
            State.resolve_decision({ overwatch = true })
            assert.are.equal("die_roll", pending_type())
            State.resolve_decision(1)
            assert.is_nil(State.units.a1, "the shot killed the absorber")
            -- the tail's own alive check (actions.lua's liveness read would
            -- otherwise shadow it): a dead absorber is never armed
            assert.is_nil(done.ctx.damage_absorber_id, "no absorb armed for a dead absorber")
            assert.are.equal(1, done.count, "resolver_done ran once")
            assert.are.equal(1, spells.count, "on_spell_resolved fired once")
            assert.are.equal("die_roll", pending_type(), "the attack goes on")
            State.resolve_decision(1)
            assert.are.equal(9, State.units.t1.health, "the critical graze landed on the defender")
            assert.are.equal(1, done.count)
            assert.are.equal(1, spells.count)
        end
    )

    it("R5. the ATTACKER holding Overwatch is not offered -- it is exhausted from activation start", function()
        -- S96: Overwatch's band is now "nearby or within RNG" (card text), not
        -- a hard-coded 6". With SOLDIER's RNG 0 the absorber's landing (1.12"
        -- rim from u1) is outside nearby, so the RANGE gate refused and shadowed
        -- the exhausted gate this test names. RNG 8 (SOLDIER otherwise) puts
        -- the landing back in the band, so only the exhausted gate can refuse.
        board({
            attacker_skills = { { name = "Overwatch", level = 2 } },
            attacker_stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 20 },
        })
        assert.is_true(State.units.u1.exhausted, "fixture: the active unit is exhausted")
        attack_and_rush()
        assert.is_true(Movement.is_within("u1", "a1", 8), "fixture: the run ends inside the attacker's RNG band")
        assert.are.equal("die_roll", pending_type(), "no Overwatch prompt: the attack rolls")
        assert.is_nil(Phases._move_continuation)
        State.resolve_decision(1)
        assert.are.equal(14, State.units.a1.health)
        assert.are.equal(10, State.units.t1.health)
    end)

    it("R6. two holders -> the first prompts, the second FIFO-queues, both resolve, then the roll", function()
        board({ holders = { { "ow", { -1, 1, 4 } }, { "ow2", { -1, 1, -4 } } } })
        attack_and_rush()
        assert.are.equal("overwatch", pending_type())
        local first = State.pending_decision.unit_id
        local queued = Templates.get_overwatch_queue()
        assert.are.equal(1, #queued, "the second holder queued behind the first")
        assert.are_not.equal(first, queued[1].holder_id)
        State.resolve_decision({ overwatch = false })
        assert.are.equal("overwatch", pending_type(), "the second holder is offered next")
        assert.are.equal(queued[1].holder_id, State.pending_decision.unit_id)
        assert.is_not_nil(Phases._move_continuation, "still stashed")
        State.resolve_decision({ overwatch = false })
        assert.are.equal("die_roll", pending_type(), "then the attack's roll")
        State.resolve_decision(1)
        assert.are.equal(14, State.units.a1.health)
    end)

    it("R7. no activation (a direct resolver call) -> no yield, the drain runs inline, resolver_done once", function()
        unit("u1", "player1", { 0.5, 1, 2.0 })
        unit("t1", "player2", { 0.5, 1, 0 }, { health = 10, max_health = 10 })
        unit("a1", "player2", { -6, 1, 0 }, { stats = RUNNER, health = 15, max_health = 15 })
        holder("ow", { -1, 1, 4 })
        State.current_activation = nil
        local ctx = { attacker_id = "u1", target_id = "t1", attack_type = "melee" }
        local n = 0
        local ret = REAL_RUSH(Spells.DEFINITIONS["Rush of Salvation"], { "a1", LANDING }, "player2", ctx, function()
            n = n + 1
        end)
        assert.is_true(ret, "the resolver owns its resolver_done")
        assert.are.equal(1, n, "resolver_done ran inline, once")
        assert.is_nil(Phases._move_continuation, "nothing stashed: with no activation the resume would strand it")
        assert.are.equal("a1", ctx.damage_absorber_id)
        assert.are.equal("t1", ctx.absorb_for_id)
        assert.are.equal("overwatch", pending_type(), "the holder is still offered")
    end)

    it("R7b. an early refusal returns nothing and never calls resolver_done (the dispatcher does)", function()
        unit("t1", "player2", { 0.5, 1, 0 })
        unit("a1", "player2", { -6, 1, 0 }, { stats = RUNNER })
        local ctx = { attacker_id = "u1", target_id = "t1" }
        local n = 0
        local function done()
            n = n + 1
        end
        local def = Spells.DEFINITIONS["Rush of Salvation"]
        assert.is_nil(REAL_RUSH(def, {}, "player2", ctx, done))
        assert.is_nil(REAL_RUSH(def, { "a1", LANDING }, "player1", ctx, done), "not the caster's ally")
        assert.is_nil(REAL_RUSH(def, { "a1" }, "player2", ctx, done), "no destination")
        assert.is_nil(REAL_RUSH(def, { "a1", { 20, 1, 0 } }, "player2", ctx, done), "too far")
        -- Review lens C (Stage A) m11b/c/e/f: the other four refusals, each
        -- input chosen to reach ONLY its own gate. Unreachable from the slot
        -- walk (its filters refuse first) but reachable by a driver, the bot or
        -- door 9's full-targets shape -- and a `return true` here hangs the
        -- window (no resolver_done, the card in limbo, the attack never rolled).
        assert.is_nil(REAL_RUSH(def, { "ghost", LANDING }, "player2", ctx, done), "absorber missing")
        assert.is_nil(
            REAL_RUSH(def, { "t1", { 0.5, 1, 1.6 } }, "player2", ctx, done),
            "the defender absorbing for itself"
        )
        assert.is_nil(REAL_RUSH(def, { "a1", { -6, 1, 6 } }, "player2", ctx, done), "not nearby the defender")
        local real_validate = Movement.validate_move
        Movement.validate_move = function()
            return { valid = false, reason = "stubbed" }
        end
        local r = REAL_RUSH(def, { "a1", LANDING }, "player2", ctx, done)
        Movement.validate_move = real_validate
        assert.is_nil(r, "the run is not move-legal")
        assert.are.equal(0, n)
        assert.is_nil(ctx.damage_absorber_id)
    end)

    -- Review lens C (Stage A) m05b: the INLINE arm (no Overwatch holder) must
    -- still return true -- a drain can SUSPEND on a Persist prompt from a lethal
    -- crossing tick, and a nil return lets the dispatcher run resolver_done while
    -- the drain waits, so Combat.roll_die's plain die_roll displaces `persist`.
    it("R7c. the inline arm waits for a drain suspended on Persist (lethal crossing, no holder)", function()
        local done = spy_resolver_done()
        board({ hazard = true, absorber_hp = 3 })
        EffectRegistry.grant_skill("a1", { skill_name = "Persist", level = 1, source_id = "s72_r7c" })
        attack_and_rush()
        assert.is_nil(Phases._move_continuation, "no holder: nothing yielded")
        assert.are.equal("persist", pending_type(), "the drain is suspended on Persist")
        assert.are.equal(0, done.count, "resolver_done has not run while the drain waits")
        State.resolve_decision({ persist = true })
        assert.are.equal(1, done.count)
        assert.are.equal("die_roll", pending_type(), "the attack's roll follows the drain")
    end)

    it("R8. a Hazardous crossing ticks through the continuations -- AFTER the Overwatch chain", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local seen = {}
        Events.on("on_move_resolved", function(d)
            table.insert(seen, d)
        end, { source_id = "s72_move_spy", priority = 4 })
        board({ hazard = true, holders = { { "ow", { -1, 1, 4 } } } })
        attack_and_rush()
        local p = seen[#seen]
        assert.are.equal("a1", p.unit_id)
        assert.are.equal("base", p.traversal)
        assert.is_near(-6, p.origin[1] or p.origin.x, TOL)
        assert.is_table(p.continuations, "the run is a draining emitter")
        assert.is_nil(p.reactions, "no reactions flag")
        assert.are.equal("overwatch", pending_type())
        assert.are.equal(15, State.units.a1.health, "the tick waits for the Overwatch chain")
        State.resolve_decision({ overwatch = false })
        assert.are.equal(12, State.units.a1.health, "3 for the crossing")
        local crosses = 0
        for _, l in ipairs(lines) do
            if string.find(l, "crosses " .. PIECE, 1, true) then
                crosses = crosses + 1
            end
        end
        assert.are.equal(1, crosses)
        assert.are.equal("die_roll", pending_type())
        State.resolve_decision(1)
        assert.are.equal(11, State.units.a1.health, "1 absorbed")
        assert.are.equal(10, State.units.t1.health)
    end)

    it("R8b. a LETHAL crossing behind a declined Overwatch -> no absorb, the hit lands on the defender", function()
        local spells = spy_spell_resolved()
        local done = spy_resolver_done()
        board({ hazard = true, absorber_hp = 3, holders = { { "ow", { -1, 1, 4 } } } })
        attack_and_rush()
        assert.are.equal("overwatch", pending_type(), "the absorber was alive at the landing")
        State.resolve_decision({ overwatch = false })
        assert.is_nil(State.units.a1, "the crossing killed it")
        assert.is_nil(done.ctx.damage_absorber_id, "no absorb armed for a dead absorber")
        assert.are.equal(1, done.count)
        assert.are.equal(1, spells.count)
        assert.are.equal("die_roll", pending_type())
        State.resolve_decision(1)
        assert.are.equal(9, State.units.t1.health, "the critical graze landed on the defender")
    end)

    it("R8c. the stashed drain is one-shot: re-running it ticks nothing and finishes nothing again", function()
        local done = spy_resolver_done()
        board({ hazard = true, holders = { { "ow", { -1, 1, 4 } } } })
        attack_and_rush()
        local stashed = Phases._move_continuation
        assert.is_function(stashed)
        State.resolve_decision({ overwatch = false })
        assert.are.equal(12, State.units.a1.health)
        assert.are.equal(1, done.count)
        stashed()
        assert.are.equal(12, State.units.a1.health, "no second tick")
        assert.are.equal(1, done.count, "no second resolver_done")
    end)

    -- Review lens A (Stage A), BLOCKER B-1: the Overwatch shot kills a Death
    -- Throes absorber whose AoE kills the ACTIVE attacker. The activation ends
    -- inside the Overwatch chain, so Phases._resume_after_move hands the seat
    -- off -- and used to DROP the stashed drain_then_tail: resolver_done never
    -- ran, Rush stayed in the hand with its echo spent, the resolution stack
    -- leaked a frame and the attack_declared window stayed open into the next
    -- activation. The stash now declares it owns the hand-off: the tail runs,
    -- the attack cancels ("attacker no longer exists") and ITS tail hands off.
    it(
        "R10. the Overwatch chain kills the attacker (Death Throes absorber) -> Rush still finishes, one hand-off",
        function()
            local spells = spy_spell_resolved()
            local done = spy_resolver_done()
            local atk = unit("u1", "player1", { 0.5, 1, 2.0 }, { health = 3, max_health = 20 })
            unit("t1", "player2", { 0.5, 1, 0 }, { health = 10, max_health = 10 })
            unit("a1", "player2", { -6, 1, 0 }, {
                card_name = "Cursehost Boar",
                stats = RUNNER,
                health = 1,
                max_health = 15,
                skills = { { name = "Death Throes", level = 3 } },
            })
            holder("ow", { -1, 1, 4 })
            open_activation(atk)
            local p = State.players.player2
            table.insert(p.hand, "Rush of Salvation")
            p.echo = 10
            local handoffs = 0
            local real_after = Phases._action_after_activation
            Phases._action_after_activation = function(...)
                handoffs = handoffs + 1
                return real_after(...)
            end
            -- Through the menu's attack door (Phases._action_attack), whose tail is
            -- the hand-off under test -- a bare perform_attack has no such tail.
            Phases._action_attack("u1", "t1", "melee")
            assert.are.equal("swift_reaction", pending_type(), "fixture: the attack_declared window must prompt")
            State.resolve_decision({
                card_name = "Rush of Salvation",
                targets = { "a1", { LANDING[1], LANDING[2], LANDING[3] } },
            })
            assert.are.equal("overwatch", pending_type())
            State.resolve_decision({ overwatch = true })
            local guard = 0
            while State.pending_decision and pending_type() == "die_roll" and guard < 6 do
                guard = guard + 1
                State.resolve_decision(15)
            end
            Phases._action_after_activation = real_after
            assert.is_nil(State.units.a1, "the shot killed the absorber")
            assert.is_nil(State.units.u1, "Death Throes killed the attacker")
            assert.are.equal(1, done.count, "resolver_done ran exactly once")
            assert.are.equal(1, spells.count, "on_spell_resolved fired once")
            assert.is_nil(Phases._move_continuation, "no stash left behind")
            assert.are.equal(0, ResolutionStack.depth(), "no leaked frame")
            assert.is_falsy(SpellsSwift.open_reaction_window(), "the attack_declared window closed")
            local inhand, indisc = 0, 0
            for _, c in ipairs(p.hand) do
                if c == "Rush of Salvation" then
                    inhand = inhand + 1
                end
            end
            for _, c in ipairs(p.discard or {}) do
                if c == "Rush of Salvation" then
                    indisc = indisc + 1
                end
            end
            assert.are.equal(0, inhand, "Rush left the hand")
            assert.are.equal(1, indisc, "Rush reached the discard")
            assert.are.equal(1, handoffs, "exactly one hand-off")
            assert.is_nil(State.current_activation)
            assert.are.equal("action_select_unit", pending_type(), "the next seat's pick is up")
            assert.are.equal("player2", State.pending_decision.player_key)
        end
    )

    -- S73 (verifier gaps A03 / A04): the owns_handoff mark on the RE-YIELD path
    -- (Phases._resume_after_move re-stashes the work while another resumes_flow
    -- entry is still outstanding). UNIT PIN -- no seat path to a re-yield of an
    -- owns_handoff stash is known: it needs a second outstanding Overwatch chain
    -- when the first one ends. R10 covers only the first-yield path.
    it("R11 (unit pin). the owns_handoff mark survives a re-yield; the stash then owns the hand-off", function()
        local ran = 0
        local function cont()
            ran = ran + 1
        end
        local handoffs = 0
        local real_after = Phases._action_after_activation
        local real_prompt = Phases._prompt_action
        finally(function()
            Phases._action_after_activation = real_after
            Phases._prompt_action = real_prompt
            Phases._move_continuation = nil
            Phases._move_continuation_owns_handoff = nil
        end)
        Phases._action_after_activation = function()
            handoffs = handoffs + 1
        end
        Phases._prompt_action = function() end
        State.current_activation = { unit_id = "u1" }
        -- 1. the first yield: an Overwatch prompt owns the slot
        State.pending_decision = { type = "overwatch", resumes_flow = true }
        assert.is_true(Phases._yield_after_move(cont, { owns_handoff = true }))
        -- 2. the first chain ends with a SECOND Overwatch entry still queued and
        --    the activation alive -> re-yield, the stash is not run
        State.pending_decision = nil
        State._decision_queue = { { type = "overwatch", resumes_flow = true } }
        Phases._resume_after_move("player1")
        -- catches A04 (the owns gate ignoring a live activation)
        assert.are.equal(0, ran, "re-yielded, not run")
        assert.are.equal(cont, Phases._move_continuation)
        -- 3. the second chain ends AND the activation died inside it
        State._decision_queue = {}
        State.current_activation = nil
        Phases._resume_after_move("player1")
        -- catches A03 (the mark dropped on the re-yield -> a hand-off here instead)
        assert.are.equal(1, ran, "the stash ran once")
        assert.are.equal(0, handoffs, "the stash owns the hand-off")
    end)

    it("R9. fence: rush_absorb fires no reactions = false and yields the Trample Through way once", function()
        local f = assert(io.open("lua/effects/spells_swift.lua", "r"))
        local src = f:read("*a")
        f:close()
        local s = string.find(src, '_swift_resolvers["rush_absorb"]', 1, true)
        assert.is_not_nil(s)
        local e = string.find(src, "_swift_resolvers[", s + 10, true)
        local body = string.sub(src, s, e - 1)
        local code = {}
        for line in (body .. "\n"):gmatch("(.-)\r?\n") do
            table.insert(code, (line:gsub("%-%-.*$", "")))
        end
        code = table.concat(code, "\n")
        assert.is_nil(string.find(code, "reactions%s*=%s*false"), "the run must not mute Overwatch")
        -- AMENDED in the S160 fix round: the run yields through Phases._yield_nested (one call; with the slot empty
        -- it IS _yield_after_move(..., { owns_handoff = true })). The S160 `elseif Phases._yield_after_move` arm
        -- that kept the old count at 1 was dead (no loader has _yield_after_move without _yield_nested) and is
        -- gone; the nesting itself is fenced by behaviour in spec/s160_round13_engine_spec.lua F1e.
        local yields, plain = 0, 0
        for _ in code:gmatch("_yield_nested%(") do
            yields = yields + 1
        end
        for _ in code:gmatch("_yield_after_move%(") do
            plain = plain + 1
        end
        assert.are.equal(1, yields)
        assert.are.equal(0, plain)
        assert.is_not_nil(string.find(code, "State.current_activation", 1, true), "the activation guard")
        assert.is_not_nil(string.find(code, "drain_continuations", 1, true))
    end)
end)
