-- S77 independent verifier (D-3 batch 3): red-first examples for the mutation
-- gaps the verifier measured itself (log: scratchpad s77/verifier_mutations.txt).
-- Each example names the mutation it catches. Every carrier is its REAL
-- CARD_DB row unless a line says otherwise; a stubbed seam is named per use.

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
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local SENTRIES = "Gilded Sentries" -- elite, Sentinel 1, Reach 2; acc 3 def 14 hp 14 pow 5/2 spd 5
local VOICE = "Discordant Voice" -- basic, Unleash 1; spd 6
local IRYNIA = "Irynia and Aratan" -- unique, Command Beast 1
local RAIDER = "Boneclaw Raider" -- acc 2 def 12 hp 12 pow 4/2 spd 6
local TAROK = "Tarok Beast" -- basic Beast, spd 10
local ACC = "Liastrum Accumulator" -- Spell Focus 1 + Catalyst 2
local GRIZA = "Griza, Lingering Wound" -- seeker, Soul Sacrifice
local HEAL = "Healing Light" -- basic channel 2, an ally recovers 5
local UNMAKE = "Unmake" -- channel 5
local BALANCE = "Enforce Balance" -- unique swift 3, no target
local MASHR = "Mashr" -- basic, Convoke Fallen 1
local DAA = "Dead-at-Arms" -- basic Fallen
local STORMS_EYE = "Storm's Eye" -- legacy: Brutal Charge (+2 POW, Knockback 5 while charging)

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    -- A draw (Pinpoint, Mockery) from an empty deck would end the game.
    State.players.player1.deck = { HEAL, HEAL, HEAL, HEAL }
    State.players.player2.deck = { HEAL, HEAL, HEAL, HEAL }
end

local saved_print
local lines

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Phases._reactive_chargers = {}
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Flow._record = nil
    Bridge._pending_spell_drop = nil
    _tts_mock.restore()
end)

---A unit built from its REAL CARD_DB row: stats and printed skills.
---`opts.extra_skills` seeds a skill the card does not print (named per use).
local function card_unit(id, owner, pos, card_name, opts)
    opts = opts or {}
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(opts.extra_skills or {}) do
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
        health = opts.health,
        base_radius = opts.base_radius,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function z_of(uid)
    local p = State.units[uid].position
    return p[3] or p.z
end

local function count_of(list, v)
    local n = 0
    for _, x in ipairs(list) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

local function line_with(needle)
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
end

---Answer every prompt from a table keyed by decision type (a function value is
---called with the entry); `die_roll` defaults to 15, anything else to {}.
local log
local function auto(answers)
    answers = answers or {}
    log = { seen = {}, by_type = {} }
    State._decision_auto_resolver = function(entry)
        table.insert(log.seen, entry.type)
        log.by_type[entry.type] = log.by_type[entry.type] or {}
        table.insert(log.by_type[entry.type], entry)
        local a = answers[entry.type]
        if type(a) == "function" then
            return a(entry)
        end
        if a ~= nil then
            return a
        end
        if entry.type == "die_roll" then
            return 15
        end
        return {}
    end
end

local function activate_sync(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function activate_door(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    Phases._action_activate(u.owner, uid)
end

---Run an attack; the returned table counts terminal calls LIVE (`.calls`), so
---an example can read it after a later answer releases the drain.
local function attack(a, t, kind)
    local out = { calls = 0 }
    Actions.perform_attack(a, t, kind or "melee", function(r)
        out.res = r
        out.calls = out.calls + 1
    end)
    return out
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.name)
    end
    return out
end

local CORPSE = "Stitched Corpse" -- basic Fallen
local PROWLER = "Duskwood Prowler" -- elite Fallen

---Answer `entry` through the real resolve path.
local function answer(choice)
    State.resolve_decision(choice)
end

---Every resolve_attack result, in order: { attacker, target, result }.
local function attack_spy()
    local seen = {}
    local real = Combat.resolve_attack
    Combat.resolve_attack = function(a, t, kind, die, opts)
        local r = real(a, t, kind, die, opts)
        if not (opts and opts.preview) then
            table.insert(seen, { attacker = a, target = t, result = r })
        end
        return r
    end
    return seen, function()
        Combat.resolve_attack = real
    end
end

---The damage a result would deal WITHOUT any POW modifier.
local function bare_damage(uid, result)
    local pow = Combat.parse_pow(State.units[uid].stats.pow)
    if result.result_type == "hit" then
        return pow.hit
    elseif result.result_type == "graze" then
        return pow.graze
    end
    error("bare_damage: unexpected result " .. tostring(result.result_type))
end

-- =========================================================================
-- Sentinel board (the B1 board): Red "ra" (the ACTIVE unit) attacks Blue "bt"
-- in melee at (2, 0). Blue's Gilded Sentries "gs" stands 8" up the z axis: its
-- charge lands in base contact with ra at z = 1.51.
-- =========================================================================
local function sentinel_board(opts)
    opts = opts or {}
    card_unit("ra", "player1", { 0, 1, 0 }, opts.attacker or RAIDER, { health = opts.attacker_health })
    card_unit("bt", "player2", { 2, 1, 0 }, RAIDER)
    card_unit("gs", "player2", opts.gs_pos or { 0, 1, 8 }, SENTRIES)
    Engagement.update()
    activate_sync("ra")
end

-- =========================================================================
describe("S77 verifier -- Catalyst at Liastrum Transmuter's own charge", function()
    local saved_prompt_action
    local saved_play
    before_each(function()
        saved_prompt_action = Phases._prompt_action
        saved_play = Spells.play_spell
        Phases._prompt_action = function() end
    end)
    after_each(function()
        Phases._prompt_action = saved_prompt_action
        Spells.play_spell = saved_play
    end)

    ---F1's CT board: Red's active Boneclaw at the origin, Red's Accumulator 7"
    ---east (rim 5.5"), a Blue unit whose defeat fires the Transmuter.
    local function transmute(echo)
        card_unit("act", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("p2u", "player2", { -20, 1, -20 }, RAIDER)
        State.players.player1.echo = echo
        State.players.player2.echo = 10
        Engagement.update()
        activate_sync("act")
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, BALANCE)
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        State.players.player2.hand = { "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames" }
        Events.fire("on_unit_defeated", { unit_id = "p2u", owner = "player2", killer_owner = "player1" })
        assert.are.equal("liastrum_transmuter", pending_type(), "fixture: the Transmuter picker")
    end

    it("V-D03. a refused nested cast refunds exactly what was charged AFTER the Catalyst", function()
        transmute(10)
        -- Seeded refusal (stubbed seam: Spells.play_spell answers valid=false,
        -- the "channel off a retaliation kill" refusal the refund exists for).
        Spells.play_spell = function(_pk, _name, _targets, cb)
            cb({ valid = false, reason = "seeded refusal" })
        end
        answer({ card_name = BALANCE })
        assert.are.equal("catalyst", pending_type())
        answer({ exhaust = true })
        -- catches D03: the refund re-adding the pre-Catalyst `discounted` (1)
        assert.are.equal(10, State.players.player1.echo, "charged 0, refunded 0")
        assert.is_false(State.units.acc.exhausted == true, "a refused cast exhausts no Accumulator")
    end)
end)

-- =========================================================================
describe("S77 verifier -- Convoke Fallen", function()
    local saved_take, saved_deploy
    before_each(function()
        saved_take = Bridge.take_card_to_deployed_area
        saved_deploy = Spells._deploy_unit
        -- B3's deck-take stub: the take binds at once.
        Bridge.take_card_to_deployed_area = function(_pk, _name, _source, cb)
            cb(true, "g_card_v")
        end
    end)
    after_each(function()
        Bridge.take_card_to_deployed_area = saved_take
        Spells._deploy_unit = saved_deploy
    end)

    local function board(deck)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, { health = 1, base_radius = 0.75 })
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        State.players.player1.deck = deck
        State.players.player1.discard = {}
        State.players.player1.echo = 7
        Engagement.update()
    end

    local function count_in(list, card)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == card then
                n = n + 1
            end
        end
        return n
    end

    it("V-C31. the deploy itself fails after the take: the chosen card goes back to the deck", function()
        board({ CORPSE, DAA, PROWLER })
        -- Stubbed seam: Spells._deploy_unit refuses (no free standee, say).
        Spells._deploy_unit = function()
            return nil
        end
        local done = 0
        Combat.process_defeat("m", nil, function()
            done = done + 1
        end)
        assert.are.equal("convoke_fallen", pending_type())
        answer({ card_name = DAA })
        assert.are.equal(1, done)
        -- catches C31: the card removed from the deck and never put back
        assert.are.equal(1, count_in(State.players.player1.deck, DAA), "DAA is back in the deck")
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("V-C48. a queued offer re-renders its entries at promotion: a card that left the deck is not shown", function()
        board({ CORPSE, DAA, PROWLER })
        -- Something else holds the slot when the drain reaches Convoke's thunk.
        local blocker_answered = false
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player2",
            context = {},
            callback = function()
                blocker_answered = true
            end,
        })
        Combat.process_defeat("m", nil, function() end)
        assert.are.equal("die_roll", pending_type(), "fixture: the offer is queued behind the blocker")
        -- Meanwhile the Corpse leaves the deck (drawn, say).
        table.remove(State.players.player1.deck, 1)
        answer(15)
        assert.is_true(blocker_answered)
        assert.are.equal("convoke_fallen", pending_type())
        -- catches C48: the HUD entries left stale at the enqueue-time list
        assert.are.same({ DAA }, entry_names())
    end)
end)

-- =========================================================================
describe("S77 verifier -- Catalyst at Runefold Acquisition's own charge", function()
    local saved_prompt_action
    before_each(function()
        saved_prompt_action = Phases._prompt_action
        Phases._prompt_action = function() end
    end)
    after_each(function()
        Phases._prompt_action = saved_prompt_action
    end)

    ---F1's Runefold board: Red's active unit at the origin, Red's Accumulator 7"
    ---east, Healing Light (basic channel 2) in Red's discard, a hurt Red ally.
    local function board(echo, active_card)
        Legacies.register("player1", "Runefold Acquisition")
        card_unit("act", "player1", { 0, 1, 0 }, active_card or RAIDER)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, { health = 4 })
        card_unit("p2u", "player2", { -20, 1, -20 }, RAIDER)
        State.players.player1.echo = echo
        Engagement.update()
        activate_sync("act")
        table.insert(State.players.player1.discard, HEAL)
    end

    it("V-D22/D23. No at an unpayable price: on_complete runs ONCE with valid = false; nothing moves", function()
        board(1) -- payable only with the Catalyst: max(0, 2 - 2) + 1 = 1
        local got = {}
        Legacies.play_runefold_spell("player1", HEAL, { "ally" }, function(r)
            table.insert(got, r)
        end)
        assert.are.equal("catalyst", pending_type())
        assert.is_true(State.pending_decision.context.cancel_on_no == true, "fixture: No cancels")
        answer({ exhaust = false })
        -- catches D23: the cancel arm never calling on_complete (the caller's tail hangs)
        assert.are.equal(1, #got)
        -- catches D22: the cancel reported as valid
        assert.is_false(got[1].valid)
        assert.are.equal(1, State.players.player1.echo)
        assert.are.equal(1, count_of(State.players.player1.discard, HEAL), "the card never left the discard")
    end)

    it(
        "V-D24. Runefold pays in echo only: with Griza active, No at an echo-unpayable price is still Cancel cast",
        function()
            board(1, GRIZA)
            Legacies.play_runefold_spell("player1", HEAL, { "ally" }, function() end)
            assert.are.equal("catalyst", pending_type())
            -- catches D24: cancel_on_no counting Griza's Soul Sacrifice, a route this door has not got
            assert.is_true(State.pending_decision.context.cancel_on_no == true)
        end
    )
end)

-- =========================================================================
describe("S77 verifier -- Brutal Charge is the HOLDER's seat's (allies you own)", function()
    it("V-E11. the ENEMY seat's Storm's Eye gives a reactive charger nothing", function()
        sentinel_board()
        -- Red (the attacker's seat) holds Brutal Charge; Blue's Sentries charges.
        EffectRegistry.register_legacy("player1", STORMS_EYE)
        auto({ sentinel = { charge = true } })
        local seen, restore = attack_spy()
        attack("ra", "bt")
        restore()
        local charge = nil
        for _, s in ipairs(seen) do
            if s.attacker == "gs" and s.target == "ra" then
                charge = s.result
            end
        end
        assert.is_table(charge, "fixture: the Sentries charged")
        -- catches E11: Brutal Charge's owner gate dropped (+2 for the enemy's charger)
        assert.are.equal(bare_damage("gs", charge), charge.damage)
    end)
end)

-- =========================================================================
describe("S77 verifier -- Spells.offer_catalyst", function()
    local function board(echo, opts)
        opts = opts or {}
        card_unit("act", "player1", { 0, 1, 0 }, opts.active_card or RAIDER, { health = opts.health })
        card_unit("acc_a", "player1", { 7, 1, 0 }, ACC)
        card_unit("acc_b", "player1", { 0, 1, 7 }, ACC)
        State.players.player1.echo = echo
        Engagement.update()
        activate_sync("act")
    end

    local function offer(cost)
        local got = {}
        Spells.offer_catalyst("player1", UNMAKE, cost, true, 0, function(ok, reason, price, commit)
            table.insert(got, { ok = ok, reason = reason, price = price, commit = commit })
        end)
        return got
    end

    it("V-F41. Soul Sacrifice is judged at the price the REMAINING bearers could reach, not today's", function()
        -- Griza, health 4: can pay 3 as health (4 > 3) but not 5. Echo 0.
        board(0, { active_card = GRIZA, health = 4 })
        offer(5)
        assert.are.equal("acc_a", State.pending_decision.unit_id)
        -- No at acc_a: acc_b's -2 still brings 5 to 3, which Griza can pay.
        -- catches F41: soul_sacrifice_unit asked at 5 (unpayable) -> Cancel cast
        assert.is_false(State.pending_decision.context.cancel_on_no == true)
    end)

    it("V-F27. an accepted bearer's HUD 'Activated' mirror is SET when the cast pays", function()
        board(10)
        State.units.acc_a.guid = "g_acc_a"
        local calls = {}
        local real = Spells._sync_claimed_standee_hud
        Spells._sync_claimed_standee_hud = function(guid, flag)
            table.insert(calls, { guid = guid, flag = flag })
        end
        local got = offer(5)
        answer({ exhaust = true }) -- acc_a
        answer({ exhaust = false }) -- acc_b
        got[1].commit()
        Spells._sync_claimed_standee_hud = real
        assert.is_true(State.units.acc_a.exhausted == true)
        -- catches F27: the mirror cleared (false) instead of set
        assert.are.same({ { guid = "g_acc_a", flag = true } }, calls)
    end)
end)

-- =========================================================================
describe("S77 verifier -- Sentinel re-checks its offer when the queued thunk runs", function()
    ---Fire the outcome, let `change` alter the board (an earlier trigger in the
    ---same drain resolving first), then run Sentinel's queued thunk.
    local function run_thunk(change)
        sentinel_board()
        local p = { attacker_id = "ra", target_id = "bt", attack_type = "melee", continuations = {} }
        Events.fire("on_attack_outcome", p)
        assert.are.equal(1, #p.continuations, "fixture: Sentinel queued its offer")
        change()
        local done = 0
        p.continuations[1](function()
            done = done + 1
        end)
        return done
    end

    local cases = {
        -- catches H14: offer_live's `b.owner == pk` term dropped
        {
            "the bearer changed sides",
            function()
                State.units.gs.owner = "player1"
            end,
        },
        -- catches H15: offer_live's `a.owner ~= pk` term dropped
        {
            "the attacker changed sides",
            function()
                State.units.ra.owner = "player2"
            end,
        },
        -- catches H16: offer_live's reactive_charge_ready term dropped
        {
            "the bearer was exhausted",
            function()
                State.units.gs.exhausted = true
            end,
        },
        -- catches H17: offer_live's reactive_charge_able term dropped
        {
            "the attacker is out of charge reach",
            function()
                State.units.ra.position = { 0, 1, -12 }
            end,
        },
        -- (H18, dropping the thunk-time check alone, is EQUIVALENT: the same
        -- offer_live re-runs as `revalidate` when the entry is promoted.)
    }
    for _, c in ipairs(cases) do
        it("V-H14..17. " .. c[1] .. ": no prompt, the drain advances once", function()
            local done = run_thunk(c[2])
            assert.are_not.equal("sentinel", pending_type())
            assert.are.equal(1, done)
        end)
    end

    it(
        "V-H19. queued behind another prompt, then the bearer is spent: dropped at promotion, the drain advances",
        function()
            sentinel_board()
            local p = { attacker_id = "ra", target_id = "bt", attack_type = "melee", continuations = {} }
            Events.fire("on_attack_outcome", p)
            State.set_pending_decision({
                type = "die_roll",
                player_key = "player1",
                context = {},
                callback = function() end,
            })
            local done = 0
            p.continuations[1](function()
                done = done + 1
            end)
            assert.are.equal("die_roll", pending_type(), "fixture: the offer is queued")
            State.units.gs.exhausted = true
            answer(15)
            -- catches H19: revalidate not re-reading offer_live (a dead offer promoted)
            assert.are_not.equal("sentinel", pending_type())
            assert.are.equal(1, done)
        end
    )
end)

-- =========================================================================
describe("S77 verifier -- a reactive charge's exhaust sets the HUD mirror", function()
    it("V-H02. Sentinel Yes: HudCompat.set_activated(obj, true) on the bearer's standee", function()
        sentinel_board()
        State.units.gs.guid = "g_gs"
        local fake = { guid = "g_gs" }
        local real_get, real_set = _G.getObjectFromGUID, HudCompat.set_activated
        local calls = {}
        _G.getObjectFromGUID = function(g)
            if g == "g_gs" then
                return fake
            end
            return real_get and real_get(g) or nil
        end
        HudCompat.set_activated = function(obj, flag)
            if obj == fake then
                table.insert(calls, flag)
            end
        end
        auto({ sentinel = { charge = true } })
        local ok, err = pcall(attack, "ra", "bt")
        _G.getObjectFromGUID, HudCompat.set_activated = real_get, real_set
        assert(ok, err)
        assert.is_true(State.units.gs.exhausted == true)
        -- catches H02: the mirror written false
        assert.are.equal(true, calls[1])
    end)
end)

-- =========================================================================
describe("S77 verifier -- Unleash re-reads its picker when the queued thunk runs", function()
    ---F1's G-board: Red's Discordant Voice "dv" at the origin, Red ally "al"
    ---2.4" east activating (rim 0.9" -- nearby), Blue "en" 8" south and Blue
    ---"en2" 8" north, both chargeable.
    local function fire()
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("en2", "player2", { 0, 1, 8 }, RAIDER)
        Engagement.update()
        activate_sync("al")
        local p = { unit_id = "al", continuations = {} }
        Events.fire("on_activation_start", p)
        assert.are.equal(1, #p.continuations, "fixture: Unleash queued its offer")
        return p
    end

    local function run(p)
        local out = { done = 0 }
        p.continuations[1](function()
            out.done = out.done + 1
        end)
        return out
    end

    it("V-H34. the bearer changed sides before the thunk: no prompt", function()
        local p = fire()
        State.units.dv.owner = "player2"
        -- A Red unit the turned bearer COULD now charge (rim 6.5").
        card_unit("fr", "player1", { -8, 1, 0 }, RAIDER)
        Engagement.update()
        assert.are.equal(1, #Phases.reactive_charge_targets("dv"), "fixture: the turned bearer has a target")
        local out = run(p)
        -- catches H34: entries() not re-checking the bearer's owner
        assert.are_not.equal("unleash", pending_type())
        assert.are.equal(1, out.done)
    end)

    it("V-H35. the bearer was exhausted before the thunk: no prompt", function()
        local p = fire()
        State.units.dv.exhausted = true
        local out = run(p)
        -- catches H35: entries() not re-checking reactive_charge_ready
        assert.are_not.equal("unleash", pending_type())
        assert.are.equal(1, out.done)
    end)

    local function queued(p)
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player2",
            context = {},
            callback = function() end,
        })
        local out = run(p)
        assert.are.equal("die_roll", pending_type(), "fixture: the offer is queued")
        return out
    end

    it("V-H37. queued, one target leaves reach: the promoted picker lists only the other", function()
        local p = fire()
        local out = queued(p)
        State.units.en2.position = { 0, 1, 30 }
        answer(15)
        assert.are.equal("unleash", pending_type())
        -- catches H37: revalidate not refreshing context.entries
        assert.are.same({ "en" }, entry_names())
        assert.are.equal(0, out.done)
    end)

    it("V-H40. queued, every target leaves reach: dropped at promotion, the drain advances", function()
        local p = fire()
        local out = queued(p)
        State.units.en.position = { 0, 1, -30 }
        State.units.en2.position = { 0, 1, 30 }
        answer(15)
        -- catches H40: revalidate promoting an empty picker
        assert.are_not.equal("unleash", pending_type())
        assert.are.equal(1, out.done)
    end)
end)

-- =========================================================================
describe("S77 verifier -- Command Beast's 6 inches", function()
    it('V-H48. a Beast at rim 5.5" is offered (the printed 6, rim to rim)', function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        card_unit("tb", "player1", { 7, 1, 0 }, TAROK) -- rim 5.5
        card_unit("en", "player2", { -12, 1, -12 }, RAIDER)
        Engagement.update()
        activate_door("ia")
        -- catches H48: the definition's range read as 5
        assert.are.equal("command_beast", pending_type())
        assert.are.same({ "tb" }, entry_names())
    end)
end)

-- =========================================================================
describe("S77 verifier -- Movement.charge_landing_point at the 2xSPD bound", function()
    it("V-I15. base contact 11.9 inches out (inside 2 x 6) is chosen over the reach stop", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER) -- SPD 6: 12 inches
        card_unit("bt", "player2", { 0, 1, 13.41 }, RAIDER) -- contact travel 11.9
        Engagement.update()
        local dest = Movement.charge_landing_point("ra", "bt")
        assert.is_table(dest)
        local _, _, z = Movement.xyz(dest)
        -- catches I15: the bound tightened (travel >= max - 0.5 refused contact)
        assert.is_true(math.abs(z - 11.9) < 1e-6, "base contact: " .. tostring(z))
    end)
end)

-- =========================================================================
describe("S77 verifier -- the reactive 'if able' predicates", function()
    it("V-J05/J08. a target on a blocked chord (no landing) is neither listed nor able", function()
        -- Red's "by" stands 1.2" off the Sentries' charge chord: the sight
        -- line is clear (validate_charge passes) but the swept base clips it
        -- at both candidate stops (no landing). Point found with the oracles.
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("by", "player1", { 1.2, 1, 4 }, RAIDER)
        -- S246: a charge may sidestep inside its traced line; "by2", mirrored,
        -- closes that side too (sight to ra's rim still passes between them)
        card_unit("by2", "player1", { -1.2, 1, 4 }, RAIDER)
        Engagement.update()
        assert.is_true(Movement.validate_charge("gs", "ra").valid, "fixture: validate_charge passes")
        assert.is_nil((Movement.charge_landing_point("gs", "ra")), "fixture: no landing on ra")
        local ids = {}
        for _, t in ipairs(Phases.reactive_charge_targets("gs")) do
            table.insert(ids, t.target_id)
        end
        -- catches J05: reactive_charge_targets listing a target with no landing
        assert.is_false(count_of(ids, "ra") > 0)
        -- catches J08: reactive_charge_able ignoring the landing
        assert.is_false(Phases.reactive_charge_able("gs", "ra"))
    end)

    it("V-J07. a charger already engaged with the target is not able (validate_charge)", function()
        card_unit("gs", "player2", { 0, 1, 1.6 }, SENTRIES) -- rim 0.1: engaged
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_false(Movement.validate_charge("gs", "ra").valid, "fixture: validate_charge refuses")
        -- catches J07: reactive_charge_able skipping validate_charge
        assert.is_false(Phases.reactive_charge_able("gs", "ra"))
    end)
end)

-- =========================================================================
describe("S77 verifier -- Phases.reactive_charge commits the landing it checked", function()
    local real_clamp, real_get
    before_each(function()
        real_clamp = Bridge.clamp_to_no_overlap
        real_get = _G.getObjectFromGUID
    end)
    after_each(function()
        Bridge.clamp_to_no_overlap = real_clamp
        _G.getObjectFromGUID = real_get
    end)

    ---The Sentinel board with the Sentries bound to a fake standee.
    local function bound_board()
        sentinel_board()
        State.units.gs.guid = "g_gs"
        local fake = {
            setPositionSmooth = function() end,
            getPosition = function()
                return { x = 0, y = 1, z = 8 }
            end,
        }
        _G.getObjectFromGUID = function(g)
            if g == "g_gs" then
                return fake
            end
            return real_get and real_get(g) or nil
        end
        State.units.gs.exhausted = true -- the caller's exhaust
        Combat._die_override = 15
        Combat._die_override_persist = true
    end

    it("V-J15/J17. a physical overlap nudge: the charger ends on the NUDGED point and the line says so", function()
        bound_board()
        -- Stubbed seam: the physical overlap clamp nudges the contact point
        -- 0.05" further from ra (still base contact within reach).
        Bridge.clamp_to_no_overlap = function(dest)
            return { dest[1], dest[2], dest[3] + 0.05 }, true
        end
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        assert.is_table(done)
        -- catches J17: _charge_run handed the un-nudged point
        assert.is_true(math.abs(z_of("gs") - 1.56) < 1e-6, tostring(z_of("gs")))
        -- catches J15: the landing never announced
        assert.is_truthy(line_with("Charge nudged to avoid base overlap"))
    end)

    it("V-J14. the physical clamp refuses (a deep stack): refused with one line, nothing moves", function()
        bound_board()
        Bridge.clamp_to_no_overlap = function()
            return nil, false
        end
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        -- catches J14: the _charge_landing refusal ignored (a nil-dest charge ran)
        assert.is_table(done)
        assert.is_false(done.valid)
        assert.are.equal(8, z_of("gs"))
        assert.is_truthy(line_with("the exhaust stands"))
        assert.are.equal(12, State.units.ra.health, "no attack")
    end)
end)

-- =========================================================================
describe("S77 verifier -- Command Beast is an OWNED trigger (G35)", function()
    it("V-H69. its on_activation_start handler is owned by the bearer's seat, priority 3", function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        local found = nil
        for _, h in ipairs(Events._sorted_handlers("on_activation_start")) do
            if
                h.description == "Command Beast"
                or (type(h.source_id) == "string" and h.source_id:find("Command Beast", 1, true))
            then
                found = h
            end
        end
        assert.is_table(found, "fixture: the handler is registered")
        -- catches H69: owner dropped from the registration
        assert.are.equal("player1", found.owner)
        assert.are.equal(3, found.priority)
    end)
end)

-- =========================================================================
describe("S77 verifier -- the reactive charge's nested yield (B1 S18's board)", function()
    after_each(function()
        Events.off("s77v:fake_overwatch")
    end)

    ---The Sentries' charge move raises a resumes_flow prompt; `on_answer` runs
    ---in its callback before the flow resumes.
    local function nested(outer, outer_owns, on_answer)
        sentinel_board()
        Phases._move_continuation = outer
        Phases._move_continuation_owns_handoff = outer_owns
        local raised = false
        Events.on("on_move_resolved", function(p)
            if p.unit_id ~= "gs" or raised then
                return
            end
            raised = true
            State.set_pending_decision({
                type = "overwatch",
                player_key = "player1",
                resumes_flow = true,
                context = {},
                callback = function()
                    if on_answer then
                        on_answer()
                    end
                    Phases._resume_after_move("player1")
                end,
            })
        end, { source_id = "s77v:fake_overwatch", priority = 5 })
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.units.gs.exhausted = true
        local out = {}
        Phases.reactive_charge("gs", "ra", function(r)
            out.done = r
        end, { label = "Sentinel" })
        assert.is_true(raised, "fixture: the nested prompt was raised")
        return out
    end

    it("V-J27. the outer stash's owns_handoff mark is put back with it", function()
        local outer = function() end
        local out = nested(outer, true)
        answer({})
        assert.is_table(out.done)
        assert.are.equal(outer, Phases._move_continuation)
        -- catches J27: the outer stash restored WITHOUT its hand-off mark
        assert.is_true(Phases._move_continuation_owns_handoff == true)
    end)

    it(
        "V-J29. the activation ends inside the nested chain: the charge still finishes (it owns its hand-off)",
        function()
            local outer = function() end
            local out = nested(outer, nil, function()
                -- e.g. a Death Throes splash off the inner shot ends the activation
                Actions.end_activation()
            end)
            answer({})
            -- catches J29: the outer-stash wrapper yielded without owns_handoff --
            -- the hand-off dropped it and the Sentinel's drain never advanced
            assert.is_table(out.done)
            assert.is_nil(next(Phases._reactive_chargers), "the charging mark is cleared")
        end
    )
end)

-- =========================================================================
describe("S77 verifier -- the reactive charge's result and roll", function()
    it("V-J19. a free hit kills the charger: on_done gets { valid = true, cancelled = true }", function()
        sentinel_board()
        -- Red "en" engaged with gs (rim 0.5); gs on 1 health dies to its free hit.
        card_unit("en", "player1", { -2, 1, 8 }, RAIDER)
        State.units.gs.health = 1
        State.units.gs.exhausted = true
        Engagement.update()
        auto()
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        assert.is_nil(State.units.gs, "fixture: the free hit killed the charger")
        assert.is_table(done)
        -- catches J19: the killed-charger result reported as a refusal
        assert.is_true(done.valid)
        assert.is_true(done.cancelled)
    end)

    it("V-J37. a refused charge still answers the attack's drain (the attacker's terminal runs once)", function()
        sentinel_board()
        auto({
            sentinel = function()
                State.units.ra.position = { 0, 1, -12 } -- now out of reach
                return { charge = true }
            end,
        })
        local out = attack("ra", "bt")
        assert.is_truthy(line_with("the exhaust stands"), "fixture: refused")
        -- catches J37: refuse() never calling finish -- the drain hangs
        assert.are.equal(1, out.calls)
    end)

    it("V-J20. the charge's attack die is labelled 'charge'", function()
        sentinel_board()
        auto({ sentinel = { charge = true } })
        attack("ra", "bt")
        local reasons = {}
        for _, e in ipairs(log.by_type.die_roll or {}) do
            if e.context and e.context.attacker_card == SENTRIES then
                table.insert(reasons, e.context.reason)
            end
        end
        -- catches J20: the roll context left at the free attack's default
        assert.are.same({ "charge" }, reasons)
    end)
end)

-- =========================================================================
describe("S77 verifier -- interrupted / refused reactive charges", function()
    it("V-J38. a free hit pushes the charger: on_done gets { valid = true, cancelled = true }", function()
        -- F1 K3's board: Red "en" engaged with gs; its free hit pushes gs.
        sentinel_board()
        card_unit("en", "player1", { -2, 1, 8 }, RAIDER)
        Engagement.update()
        Events.on("on_attack_hit_pre_damage", function(data)
            if data.free_hit and data.target_id == "gs" and State.units.gs then
                State.units.gs.position = { 0.5, 1, 8.5 }
            end
        end, { source_id = "s77v_push" })
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.units.gs.exhausted = true
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end)
        Events.off("s77v_push")
        assert.is_table(done)
        assert.are.equal("charge interrupted", done.reason, "fixture: interrupted")
        -- catches J38: the interrupted result losing `cancelled`
        assert.is_true(done.valid)
        assert.is_true(done.cancelled)
    end)

    it("V-J13. no landing at the point of no return: refused BEFORE anything runs (no charge attack)", function()
        -- The V-J05 board: the sight line is clear but no landing exists.
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("by", "player1", { 1.2, 1, 4 }, RAIDER)
        -- S246: a charge may sidestep inside its traced line; "by2", mirrored,
        -- closes that side too (sight to ra's rim still passes between them)
        card_unit("by2", "player1", { -1.2, 1, 4 }, RAIDER)
        Engagement.update()
        activate_sync("ra")
        State.units.gs.exhausted = true
        Combat._die_override = 15
        Combat._die_override_persist = true
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        assert.is_table(done)
        assert.is_false(done.valid)
        assert.is_truthy(line_with("the exhaust stands"))
        -- catches J13b: the nil-landing check dropped (a move-less charge attack ran)
        assert.is_nil(line_with("charge attack failed"))
        assert.are.equal(8, z_of("gs"))
    end)
end)

-- =========================================================================
describe("S77 verifier -- reload notices name the S77 prompts", function()
    -- B1's reload harness: the s74 N10 JSON stand-in, then onSave -> onLoad.
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S77VJSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
    end

    it("V-K07. a reload AT the Sentinel offer says 'Sentinel charge offer'", function()
        sentinel_board()
        Combat._die_override = 15
        Combat._die_override_persist = true
        attack("ra", "bt")
        assert.are.equal("sentinel", pending_type(), "fixture: the offer is up")
        round_trip()
        -- catches K07: the LOST_WHAT label for sentinel changed
        assert.is_truthy(line_with("Reloaded: Blue's Sentinel charge offer was abandoned."))
    end)

    it("V-K06. a reload inside Command Beast's granted move says 'Command Beast move'", function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        card_unit("tb", "player1", { 5, 1, 0 }, TAROK)
        card_unit("en", "player2", { -12, 1, -12 }, RAIDER)
        Engagement.update()
        activate_door("ia")
        answer({ card_name = "tb" })
        assert.are.equal("action_granted_move", pending_type(), "fixture: the commanded move is up")
        round_trip()
        -- catches K06: the door label falling back to the raw door id
        assert.is_truthy(line_with("Command Beast move"))
    end)
end)

-- =========================================================================
describe("S77 verifier -- Convoke Fallen survives a reload's fresh bus", function()
    it("V-X01. EffectRegistry.rehydrate_after_load re-arms both per-seat listeners on an empty bus", function()
        -- A reload is a fresh VM: the bus is empty and onLoad runs
        -- rehydrate_after_load (main.lua), NOT EffectRegistry.reset.
        Events.reset()
        EffectRegistry.rehydrate_after_load()
        local seen = {}
        for _, h in ipairs(Events._sorted_handlers("on_unit_defeated")) do
            if type(h.source_id) == "string" and h.source_id:find("skill:Convoke Fallen:", 1, true) then
                seen[h.source_id] = h.owner
            end
        end
        -- catches X01 (module-load AND rehydrate registration both dropped) and
        -- E08 (rehydrate's re-arm dropped -- the documented contract)
        assert.are.same({
            ["skill:Convoke Fallen:player1"] = "player1",
            ["skill:Convoke Fallen:player2"] = "player2",
        }, seen)
    end)
end)
