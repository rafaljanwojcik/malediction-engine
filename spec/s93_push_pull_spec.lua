-- S93 (Stage 3 milestone 6, stage 3): push / pull distances.
--
-- Rulings:
--   M6-ctl-3  the knockback_decision / pull_decision callbacks clamp their
--             answer to 0..max_inches (a non-number, NaN or a negative -> 0)
--             for EVERY seat; the HUD is unchanged.
--   M6-own-2  Normal and Hard choose a distance; Easy keeps the old "0".
--   M6-ctl-1  the bot answers through the panel's own handlers
--             (onKnockbackBtnNClick), so it never offers more than the panel
--             paints (0..5), even when Thunderous Devastation's X is larger.
--
-- Every fixture is a REAL CARD_DB row. Each example names what it catches.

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
require("effects.convoke")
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

local MAULER = "Cabra Mauler" -- Knockback 4, SPD 6, POW 3/2, 12 HP
local WEAVER = "Momentum Weaver" -- Knockback 5, Pull 5, RNG 10, SPD 6
local RAIDER = "Boneclaw Raider" -- SPD 6, POW 4/2, 12 HP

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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function kb(max_inches, pk)
    return {
        type = "knockback_decision",
        player_key = pk or "player1",
        context = { attacker_id = "att", target_id = "t", max_inches = max_inches },
    }
end

local function first(d)
    local a = Bot.decision_answers(d)[1]
    return a and a.value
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
    Legacies.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    State.set_bot_driving(true)
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- A. The engine clamp (every seat)
-- =========================================================================

describe("S93 A -- the knockback / pull answer is clamped to 0..max_inches", function()
    local function raise(kind, max_inches)
        local got = "unset"
        local opts = {
            target_id = "t",
            max_inches = max_inches,
            on_resolve = function(dist)
                got = dist
            end,
        }
        if kind == "push" then
            opts.attacker_id = "att"
            UI_Decision.show_knockback_prompt(opts)
        else
            opts.bearer_id = "att"
            opts.standoff = 1.75
            UI_Decision.show_pull_prompt(opts)
        end
        return function()
            return got
        end
    end

    before_each(function()
        State.bot_players = {}
        card_unit("att", "player1", { 0, 1, 0 }, MAULER)
        card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER)
    end)

    for _, kind in ipairs({ "push", "pull" }) do
        it("A1 " .. kind .. ": an answer above max_inches moves max_inches (human seat)", function()
            -- catches: the callback passing 7 through to force_push / force_pull
            local got = raise(kind, 3)
            State.resolve_decision(7)
            assert.are.equal(3, got())
        end)

        it("A2 " .. kind .. ": a {distance=} table above the cap is clamped too", function()
            -- catches: the clamp applied to the number shape only
            local got = raise(kind, 2)
            State.resolve_decision({ distance = 9 })
            assert.are.equal(2, got())
        end)

        it("A3 " .. kind .. ": a negative, NaN, infinite or non-number answer", function()
            -- catches: a negative / NaN distance reaching the engine
            local got = raise(kind, 4)
            State.resolve_decision(-3)
            assert.are.equal(0, got())
            got = raise(kind, 4)
            State.resolve_decision(0 / 0)
            assert.are.equal(0, got())
            got = raise(kind, 4)
            State.resolve_decision(math.huge)
            assert.are.equal(4, got())
            got = raise(kind, 4)
            State.resolve_decision("5")
            assert.are.equal(0, got())
        end)

        it("A4 " .. kind .. ": an answer inside 0..max is passed on unchanged", function()
            -- catches: a clamp that rounds or caps one short
            local got = raise(kind, 4)
            State.resolve_decision(4)
            assert.are.equal(4, got())
            got = raise(kind, 4)
            State.resolve_decision({ distance = 2.5 })
            assert.are.equal(2.5, got())
        end)

        it("A5 " .. kind .. ": the panel button 5 under a cap of 2 moves 2 (the HUD door)", function()
            -- catches: the clamp living only in State.resolve_decision's caller
            local got = raise(kind, 2)
            onKnockbackBtn5Click(nil)
            assert.are.equal(2, got())
        end)

        it("A6 " .. kind .. ": a BOT seat's answer is clamped the same way", function()
            -- catches: a clamp gated on the seat
            State.bot_players = { player1 = true }
            local got = raise(kind, 1)
            State.resolve_decision(5)
            assert.are.equal(1, got())
        end)
    end
end)

-- =========================================================================
-- B. The bot's push distance
-- =========================================================================

---The attacker (bot, player1) at the origin; the enemy t in base contact on
---+x, so a push slides t along +x. Everything the bot owns is EXHAUSTED unless
---the example says otherwise, so the reach term is silent.
local function push_board(opts)
    opts = opts or {}
    card_unit("att", "player1", { 0, 1, 0 }, MAULER)
    card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER, opts.t_health)
    State.units.att.exhausted = opts.att_fresh ~= true
end

describe("S93 B -- the bot's knockback distance (Normal / Hard)", function()
    it("B1. pushes an enemy off a husk: the smallest distance out of claim range", function()
        push_board()
        -- husk beside t: rim 0.45" now; out of claim range from a 2" push on
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        -- catches: the bot still declining every push (BOT-h)
        assert.are.equal(2, first(kb(4)))
    end)

    it("B2. Hard pushes the same; Easy keeps the old decline", function()
        push_board()
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        Bot.set_level("player1", "hard")
        assert.are.equal(2, first(kb(4)))
        Bot.set_level("player1", "easy")
        -- catches: M6-own-2 -- Easy changed
        local list = Bot.decision_answers(kb(4))
        assert.are.equal(0, list[1].value)
        assert.are.equal("no push", list[1].label)
    end)

    it("B3. no stake: declines (ties go to 0)", function()
        push_board()
        -- catches: a policy that always pushes the maximum
        assert.are.equal(0, first(kb(4)))
    end)

    it("B4. breaks an enemy's engagement with a damaged ally", function()
        push_board()
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER, 5)
        State.units.ally.exhausted = true
        -- catches: the engagement term missing (2" is the first clear distance)
        assert.are.equal(2, first(kb(4)))
    end)

    it("B5. a HEALTHY engaged ally gives no reason to push", function()
        push_board()
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER)
        State.units.ally.exhausted = true
        -- catches: the engagement term ignoring the 'damaged' condition
        assert.are.equal(0, first(kb(4)))
    end)

    it("B6. never pushes an enemy ONTO a husk, even to free a damaged ally", function()
        push_board()
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER, 5)
        State.units.ally.exhausted = true
        -- every push of 2" or more ends within claim range of this husk
        State.add_test_husk({ husk_id = "h2", position = { 5, 1, 1.6 } })
        -- catches: the husk term missing or signed the wrong way
        assert.are.equal(0, first(kb(4)))
    end)

    it("B7. keeps a killable enemy in reach of a fresh unit rather than freeing the ally", function()
        push_board({ t_health = 3 })
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER, 5)
        State.units.ally.exhausted = true
        -- a fresh Raider (SPD 6 -> reach 7") whose rim is 6" from t now:
        -- in reach after a 1" push, out of it after 2"
        card_unit("k", "player1", { 1.6 - 7.5, 1, 0 }, RAIDER)
        -- catches: the kill weight missing (2 would free the ally and lose the kill)
        assert.are.equal(0, first(kb(4)))
        -- ...and a healthy enemy is not worth keeping in reach over the ally
        State.units.t.health = 12
        assert.are.equal(2, first(kb(4)))
        -- fix round #1: an EXHAUSTED k cannot attack next, so the kill is no
        -- reason to stay: freeing the ally wins
        State.units.t.health = 3
        State.units.k.exhausted = true
        -- catches: S3.reach ignoring `exhausted`
        assert.are.equal(2, first(kb(4)))
    end)

    it("B8. never offers more than the panel paints: Thunderous Devastation's X = 9 -> 0..5", function()
        push_board()
        -- three husks off the push line (1.6" each side): every push of 0..5"
        -- leaves t in claim range of at least one; only 6" clears all three
        State.add_test_husk({ husk_id = "hA", position = { 1.6, 1, 1.6 } })
        State.add_test_husk({ husk_id = "hB", position = { 3.6, 1, -1.6 } })
        State.add_test_husk({ husk_id = "hC", position = { 6.0, 1, 1.6 } })
        local list = Bot.decision_answers(kb(9))
        for _, a in ipairs(list) do
            -- catches: an answer the panel has no button for
            assert.is_true(a.value >= 0 and a.value <= 5)
        end
        -- catches: the bot cap lifted to max_inches (it would answer 6)
        assert.are.equal(0, list[1].value)
    end)

    it("B9. the answer is delivered through the panel's own button and counted", function()
        push_board()
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        local pushed = nil
        UI_Decision.show_knockback_prompt({
            attacker_id = "att",
            target_id = "t",
            max_inches = 4,
            on_resolve = function(dist)
                pushed = dist
            end,
        })
        local clicked = nil
        local real = onKnockbackBtn2Click
        stub(_G, "onKnockbackBtn2Click", function(p)
            clicked = 2
            return real(p)
        end)
        local a = Bot.decision_answers(State.pending_decision)[1]
        a.deliver()
        -- catches: Bot._resolve used instead of the HUD door (M6-ctl-1)
        assert.are.equal(2, clicked)
        assert.are.equal(2, pushed)
        assert.are.equal(1, Bot._answer_counts.m6_push)
        assert.are.equal(2, Bot._answer_counts.m6_push_inches)
    end)

    it("B9b. a button that does not resolve the prompt is not counted", function()
        push_board()
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        UI_Decision.show_knockback_prompt({
            attacker_id = "att",
            target_id = "t",
            max_inches = 4,
            on_resolve = function() end,
        })
        stub(_G, "onKnockbackBtn2Click", function() end)
        local a = Bot.decision_answers(State.pending_decision)[1]
        assert.are.equal(2, a.value)
        a.deliver()
        -- catches: the counter bumped before / regardless of the resolution
        assert.is_nil(Bot._answer_counts.m6_push)
        assert.is_nil(Bot._answer_counts.m6_push_inches)
    end)

    it("B10. the bot's OWN unit under a real Entrap the Mind is never pushed", function()
        push_board()
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        -- t is the BOT's unit; the human (player2) entraps it from its own
        -- activation -- the real resolver flips owner and records the true one
        State.units.t.owner = "player1"
        card_unit("caster", "player2", { 12, 1, 12 }, RAIDER)
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        local r = Actions.begin_activation("caster")
        assert(r and r.valid, "fixture: activation")
        assert.is_true(Legacies.resolve_entrap_the_mind("player2", "t") ~= false, "fixture: entrapped")
        assert.are.equal("player2", State.units.t.owner)
        assert.are.equal("player1", State.units.t._entrapped_true_owner)
        State.current_activation = nil
        -- catches: _own(t, pk) (false while owner reads player2) -- it pushed its own unit
        assert.are.equal(0, first(kb(4)))
    end)

    it("B13. the pending hit counts toward the kill (context.pending_damage)", function()
        push_board({ t_health = 6 })
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER, 5)
        State.units.ally.exhausted = true
        State.current_activation = { unit_id = "att", ap = 1 }
        local d = kb(4)
        -- no pending damage known: 6 HP is beyond POW 3, so free the ally
        assert.are.equal(2, first(d))
        -- this hit lands 3 first: 3 HP left is a second-swing kill -> stay
        d.context.pending_damage = 3
        d.context.pending_result = "hit"
        -- catches: the kill judged against health before the pending hit
        assert.are.equal(0, first(d))
        -- the pending hit kills outright: no push matters, even off a husk
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        d.context.pending_damage = 6
        -- catches: a push spent on a unit the hit is about to defeat
        assert.are.equal(0, first(d))
        State.current_activation = nil
    end)

    it("B14. the Knockback raiser carries the hit's damage in the decision context", function()
        push_board()
        local payload = {
            attacker_id = "att",
            target_id = "t",
            attack_type = "melee",
            result = { result_type = "hit", damage = 3 },
            continuations = {},
        }
        Events.fire("on_attack_hit_pre_damage", payload)
        Events.drain_continuations(payload.continuations, function() end, "on_attack_hit_pre_damage")
        local pd = State.pending_decision
        assert.are.equal("knockback_decision", pd and pd.type)
        -- catches: the raiser not passing the pending hit on
        assert.are.equal(3, pd.context.pending_damage)
        assert.are.equal("hit", pd.context.pending_result)
        assert.are.equal(4, pd.context.max_inches)
    end)

    it("B12. the ACTIVE attacker with AP left keeps a killable enemy in its melee reach", function()
        push_board({ t_health = 3 })
        card_unit("ally", "player1", { 1.6, 1, -1.6 }, RAIDER, 5)
        State.units.ally.exhausted = true
        -- the attacker (POW 3) is mid-activation with 1 AP: a second swing kills
        State.current_activation = { unit_id = "att", ap = 1 }
        -- catches: the active unit's reach ignored (2 would free the ally and lose the kill)
        assert.are.equal(0, first(kb(4)))
        -- no AP left: no second swing, so freeing the ally wins
        State.current_activation.ap = 0
        assert.are.equal(2, first(kb(4)))
        State.current_activation = nil
    end)

    it("B11. the evaluation leaves the target where it stood", function()
        push_board()
        State.add_test_husk({ husk_id = "h1", position = { 1.6, 1, 1.6 } })
        local before = State.units.t.position
        first(kb(4))
        -- catches: a what-if position not restored
        assert.are.equal(before, State.units.t.position)
        assert.are.equal(1.6, State.units.t.position[1])
    end)
end)

-- =========================================================================
-- C. The bot's pull distance
-- =========================================================================

local function pl(max_inches)
    return {
        type = "pull_decision",
        player_key = "player1",
        context = { bearer_id = "w", target_id = "t", max_inches = max_inches, standoff = 1.75 },
    }
end

describe("S93 C -- the bot's pull distance (Normal / Hard)", function()
    it("C1. pulls an enemy into reach of a fresh unit: the smallest distance that does", function()
        card_unit("w", "player1", { -10, 1, 0 }, WEAVER)
        State.units.w.exhausted = true
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        -- a fresh Raider (reach 7") off the pull line: its rim to t is
        -- sqrt((10 - d)^2 + 9) - 1.5 after a pull of d -- 8.94, 7.99, 7.04,
        -- then 6.12 at d = 3, the first distance in reach
        card_unit("k", "player1", { -4, 1, 3 }, RAIDER)
        -- catches: the bot still declining every pull
        assert.are.equal(3, first(pl(5)))
    end)

    it("C2. pulls an enemy off a husk", function()
        card_unit("w", "player1", { -10, 1, 0 }, WEAVER)
        State.units.w.exhausted = true
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        State.add_test_husk({ husk_id = "h1", position = { 6, 1, 1.6 } })
        -- catches: the pull direction read as a push (away from the bearer)
        assert.are.equal(2, first(pl(5)))
    end)

    it("C3. Easy declines; no stake declines", function()
        card_unit("w", "player1", { -10, 1, 0 }, WEAVER)
        State.units.w.exhausted = true
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        assert.are.equal(0, first(pl(5)))
        State.add_test_husk({ husk_id = "h1", position = { 6, 1, 1.6 } })
        Bot.set_level("player1", "easy")
        local list = Bot.decision_answers(pl(5))
        assert.are.equal(0, list[1].value)
        assert.are.equal("no pull", list[1].label)
    end)

    it("C5. the standoff decides the stop: the pull ends 1.75 in from the bearer, not at its base", function()
        -- Spellbound Devourer (Pull 4, RNG 4), exhausted, at the origin
        card_unit("w", "player1", { 0, 1, 0 }, "Spellbound Devourer")
        State.units.w.exhausted = true
        card_unit("t", "player2", { 4, 1, 0 }, RAIDER)
        -- t stands on a husk; any pull of 2 in or more takes it off
        State.add_test_husk({ husk_id = "h1", position = { 4, 1, 1.6 } })
        -- a fresh Raider whose reach (7 in) covers t at x = 1.501 (base contact)
        -- but not at x = 1.75 (the standoff) or 2: sqrt(x^2 + 69.6) - 1.5
        card_unit("k", "player1", { 0, 1, -math.sqrt(69.6) }, RAIDER)
        -- d = 2 (x = 2) and d >= 3 (stopped at the standoff, x = 1.75) score
        -- the same, so the smaller wins
        -- catches: the pull cap read without the standoff (x = 1.501 puts t in
        -- k's reach and it would answer 3)
        assert.are.equal(2, first(pl(5)))
    end)

    it("C6. a pull is not worth ending engaged with the RANGED bearer", function()
        card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
        State.units.w.exhausted = true
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        -- k reaches t only from x <= 2 (a 4 in pull on), where t is engaged
        -- with the Weaver (rim 0.5 / 0.25)
        card_unit("k", "player1", { 0, 1, -math.sqrt(66) }, RAIDER)
        -- catches: the RANGED_ENGAGED penalty missing (it would answer 4)
        assert.are.equal(0, first(pl(5)))
        -- a melee bearer has no such cost: the same pull is taken
        State.units.w.stats.rng = 0
        assert.are.equal(4, first(pl(5)))
    end)

    it("C4. never pulls an enemy onto a husk", function()
        card_unit("w", "player1", { -10, 1, 0 }, WEAVER)
        State.units.w.exhausted = true
        card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
        card_unit("k", "player1", { -4, 1, 3 }, RAIDER)
        -- k reaches t from a 3" pull on; every pull of 3..5" also lands t in
        -- claim range of this husk (centre 4.05" down the line, 1.6" off it)
        State.add_test_husk({ husk_id = "h1", position = { 1.95, 1, -1.6 } })
        -- catches: the husk term absent from the pull evaluation
        assert.are.equal(0, first(pl(5)))
    end)
end)
