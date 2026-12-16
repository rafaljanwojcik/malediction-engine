-- S258 cover: the guards the S258 attack-window work added, each driven to the line it guards. An independent
-- review mutated them and every spec stayed green; each case here names the row it covers (R6, R8, ...) and was
-- seen to go red with that mutation applied in a scratch copy of the tree.
--
--   skills.lua   _run_skill_attack / _skill_attack_series: Overwhelm's "exhaust the defender", Bombardment's splash
--                handler, the resolved-attack fields after a Rush of Salvation absorb, the Onslaught / Sweep caps,
--                Wild Strike's -2 ACC at the drain, Spirit Master's loan after a throw that follows a prompt.
--   spells.lua   Trial of Stone (the draw after a swing back that ends "gone", the Penance step's attacker check).
--   legacies.lua Divine Retribution (the ally gone in the hit window; the defeat of a redirected attack's victim),
--                Tempest Scepter (the path unit gone in the hit window).
--   actions.lua  Actions.open_attack_window: the double-close latch and the "too deep" line's reset.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_MAX = Actions.ATTACK_WINDOW_MAX_DEPTH

local RAIDER = "Boneclaw Raider" -- elite, ACC 2, POW 4/2, DEF 12, HP 12, melee
local WATCHER = "Arcane Sentinel" -- RNG 10
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- Bombardment, RNG 8
local RESEARCHER = "Reckless Researcher" -- elite, Overwhelm, RNG 4
local BERSERKER = "Bloodfrenzy Berserker" -- Wild Strike, ACC 3
local BATTLEMASTER = "Astaris Battlemaster" -- Onslaught
local EPHER = "Epher, the Setting Sun" -- Sweep
local GRIZA = "Griza, Lingering Wound" -- Spirit Master
local SPIRIT = "Thrice Murdered" -- a Spirit ally
local SCOURGE = "Expiatrine Scourge" -- Penance 2
local TRIAL = "Trial of Stone"
local RUSH = "Rush of Salvation"
local WINDS = "Shifting Winds"
local BREW = "Brewing Fate"
local FILLER = "Valorous Command"
local BIG = 40

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function chat()
    local out = {}
    for _, m in ipairs(said) do
        out[#out + 1] = tostring(m)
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

local function fresh()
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
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { FILLER, FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
    UI_Decision.hide()
    said = {}
    stub(_G, "printToAll", function(msg)
        said[#said + 1] = msg
    end)
    stub(_G, "broadcastToAll", function() end)
    stub(Phases, "_prompt_action", function() end)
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
    Actions.ATTACK_WINDOW_MAX_DEPTH = PRISTINE_MAX
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._reactive_chargers = {}
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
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
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Answer every prompt with `answer(pd)` (nil = pass) until nothing (or the active unit's menu) is up.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 60 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        if pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        State.resolve_decision(answer and answer(pd) or nil)
    end
    return table.concat(seen, ", ")
end

local function window_of(pd)
    if pd.type ~= "swift_reaction" then
        return nil, nil, nil
    end
    local tc = pd.context and pd.context.trigger_context or {}
    return pd.context.window_type, tc.attacker_id, tc.target_id
end

---Spy on every attack window (the call goes through). `on_open(window, ctx)` runs first.
local function window_spy(on_open)
    local calls = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(w, ctx, ...)
        calls[#calls + 1] = { window = w, attacker_id = ctx and ctx.attacker_id, target_id = ctx and ctx.target_id }
        if on_open then
            on_open(w, ctx)
        end
        return real(w, ctx, ...)
    end)
    return function(w, aid, tid)
        local k = 0
        for _, c in ipairs(calls) do
            if c.window == w and (aid == nil or c.attacker_id == aid) and (tid == nil or c.target_id == tid) then
                k = k + 1
            end
        end
        return k
    end
end

local function has_handler(event, source_id)
    for _, h in ipairs(Events._handlers[event] or {}) do
        if h.source_id == source_id then
            return true
        end
    end
    return false
end

---Every on_attack_resolved payload `attacker_id` fires, with `probe(ev)` run at the fire.
local function resolved_spy(attacker_id, probe)
    local evs = {}
    Events.on("on_attack_resolved", function(ev)
        if ev.attacker_id == attacker_id then
            evs[#evs + 1] = ev
            if probe then
                probe(ev)
            end
        end
    end, { source_id = "s258_cover_spy" })
    return evs
end

local function use(uid, skill, targets)
    local got = {}
    APSkills.use_skill(uid, skill, targets, function(r)
        got[#got + 1] = r
    end)
    return got
end

-- =========================================================================
-- skills.lua
-- =========================================================================

describe("S258 cover -- skill attacks", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Researcher x (Overwhelm, RNG 4) shoots Blue's Raider d 3.5" away; Blue's Raider ab can Rush.
    local function overwhelm_board(ab_health)
        card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("d", "player2", { 0, 1, 3.5 }, RAIDER, BIG)
        card_unit("ab", "player2", { 5, 1, 3.5 }, RAIDER, ab_health)
        State.players.player2.hand = { RUSH }
        activate("x")
    end

    local function rush_to(point)
        local rushed = 0
        return function(pd)
            if window_of(pd) == "attack_declared" and rushed == 0 then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", point } }
            end
            return nil
        end, function()
            return rushed
        end
    end

    it("R17. Overwhelm: a Rush absorber KILLED by the hit -- the defender, still standing, is exhausted", function()
        overwhelm_board(1)
        die(19)
        local got = use("x", "Overwhelm", { "d" })
        local answer, rushed = rush_to({ 0, 1, 5.1 })
        local s = drive(answer) .. "\n" .. chat()
        assert.are.equal(1, rushed(), s)
        assert.are.equal(1, #got, s)
        assert.are.equal("hit", got[1].result_type, "PRECONDITION: a hit, not a graze: " .. s)
        assert.is_nil(State.units.ab, "PRECONDITION: the absorber died to the attack: " .. s)
        assert.are.equal(BIG, State.units.d.health, "the defender took nothing: " .. s)
        -- "If the defender is of this unit's rank or lower, exhaust the defender": elite vs elite, the defender lives
        assert.is_true(State.units.d.exhausted == true, s)
    end)

    it("R19. a Rush absorb of a skill attack names the absorber on the resolved-attack event", function()
        overwhelm_board(BIG)
        die(19)
        local evs = resolved_spy("x")
        local got = use("x", "Overwhelm", { "d" })
        local answer, rushed = rush_to({ 0, 1, 5.1 })
        local s = drive(answer) .. "\n" .. chat()
        assert.are.equal(1, rushed(), s)
        assert.are.equal(1, #got, s)
        assert.is_true(State.units.ab.health < BIG, "PRECONDITION: the absorber took it: " .. s)
        assert.are.equal(1, #evs, s)
        assert.are.equal("ab", evs[1].damage_absorber_id, s)
    end)

    it("R20. Wild Strike kills a Rush absorber standing nearby the attacker: the event says nearby", function()
        card_unit("x", "player1", { 0, 1, 0 }, BERSERKER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
        card_unit("ab", "player2", { 3, 1, 3 }, RAIDER, 1)
        State.players.player2.hand = { RUSH }
        activate("x")
        die(19)
        local nearby_when_hit = nil
        local real_apply = Combat.apply_damage
        stub(Combat, "apply_damage", function(tid, ...)
            if tid == "ab" and nearby_when_hit == nil then
                nearby_when_hit = Movement.is_within("x", "ab", Config.ENGAGEMENT_RANGE)
            end
            return real_apply(tid, ...)
        end)
        local evs = resolved_spy("x")
        local got = use("x", "Wild Strike", { "d" })
        local answer, rushed = rush_to({ 0.8, 1, 1.4 })
        local s = drive(answer) .. "\n" .. chat()
        assert.are.equal(1, rushed(), s)
        assert.are.equal(1, #got, s)
        assert.is_true(nearby_when_hit, "PRECONDITION: the absorber stood within 1 inch of x: " .. s)
        assert.is_nil(State.units.ab, "PRECONDITION: the absorber died: " .. s)
        assert.are.equal(1, #evs, s)
        assert.is_true(evs[1].absorber_defeated, s)
        -- Cleave's "defeats a NEARBY enemy" reads this (templates.lua defeat_melee_nearby: false -> no free attack)
        assert.is_true(evs[1].defeated_nearby, s)
    end)

    it(
        "R26. Wild Strike's -2 ACC is off by the time its on_attack_resolved drains (a drained attack rolls clean)",
        function()
            card_unit("x", "player1", { 0, 1, 0 }, BERSERKER)
            card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
            activate("x")
            die(19)
            local acc0 = Combat.effective_stat("x", "acc", { attack_type = "melee" })
            local acc_at_fire = nil
            resolved_spy("x", function()
                acc_at_fire = Combat.effective_stat("x", "acc", { attack_type = "melee" })
            end)
            local got = use("x", "Wild Strike", { "d" })
            local s = drive() .. "\n" .. chat()
            assert.are.equal(1, #got, s)
            assert.is_true(State.units.d.health < BIG, "PRECONDITION: the attack landed: " .. s)
            assert.are.equal(acc0, acc_at_fire, s)
        end
    )

    it("R18. Bombardment's splash handler is gone once the skill is over", function()
        card_unit("x", "player1", { 0, 1, 0 }, ARSONIST)
        card_unit("d", "player2", { 0, 1, 6 }, RAIDER, BIG)
        card_unit("near", "player2", { 1.6, 1, 7 }, RAIDER, BIG)
        activate("x")
        die(19)
        local got = use("x", "Bombardment", { "d" })
        local s = drive() .. "\n" .. chat()
        assert.are.equal(1, #got, s)
        assert.are.equal(BIG - 3, State.units.near.health, "PRECONDITION: the splash landed: " .. s)
        assert.is_false(has_handler("on_attack_resolved", "s132_bombardment_splash_x"), s)
    end)

    it("R24a. Onslaught handed four targets makes three attacks", function()
        card_unit("x", "player1", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
        card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        activate("x")
        die(19)
        local n = window_spy()
        local got = use("x", "Onslaught", { "d", "d2", "d", "d2" })
        local s = drive() .. "\n" .. chat()
        assert.are.equal(1, #got, s)
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason) .. "\n" .. s)
        assert.are.equal(3, #got[1].attacks, s)
        assert.are.equal(3, n("attack_declared", "x"), s)
    end)

    it("R24b. Sweep handed three targets makes two attacks", function()
        card_unit("x", "player1", { 0, 1, 0 }, EPHER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
        card_unit("d2", "player2", { -1.6, 1, 0 }, RAIDER, BIG)
        activate("x")
        die(19)
        local n = window_spy()
        local got = use("x", "Sweep", { "d", "d2", "d" })
        local s = drive() .. "\n" .. chat()
        assert.are.equal(1, #got, s)
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason) .. "\n" .. s)
        assert.are.equal(2, #got[1].attacks, s)
        assert.are.equal(2, n("attack_declared", "x"), s)
    end)

    it(
        "R14. Spirit Master: a throw after an answered after-roll prompt still closes the loan and forwarders",
        function()
            card_unit("x", "player1", { 0, 1, 0 }, GRIZA)
            card_unit("p", "player1", { 3, 1, 0 }, SPIRIT)
            card_unit("d", "player2", { 4.6, 1, 0 }, RAIDER, BIG)
            State.players.player2.hand = { BREW }
            activate("x")
            die(15)
            use("x", "Spirit Master", { "p", "d" })
            local w = State.pending_decision and window_of(State.pending_decision)
            assert.are.equal("after_attack_roll", w, "PRECONDITION: the after-roll window waits on Blue: " .. chat())
            assert.is_not_nil(next(EffectRegistry._open_loans), "PRECONDITION: the loan is open")
            local real_resolve = Combat.resolve_attack
            local calls = 0
            stub(Combat, "resolve_attack", function(...)
                calls = calls + 1
                if calls == 1 then
                    error("s258 cover boom")
                end
                return real_resolve(...)
            end)
            pcall(State.resolve_decision, nil)
            assert.are.equal(1, calls, "the continuation ran (and threw) once: " .. chat())
            assert.is_nil(next(EffectRegistry._open_loans), chat())
            assert.is_false(has_handler("on_compute_stat", "spirit_master_acc:x"), chat())
        end
    )
end)

-- =========================================================================
-- spells.lua -- Trial of Stone
-- =========================================================================

describe("S258 cover -- Trial of Stone", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's `ally` (active) and Blue's Raider d nearby; Red holds Trial of Stone.
    local function board()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player1.hand = { TRIAL }
        State.players.player2.hand = {}
        activate("x")
    end

    local function cast()
        local got = {}
        Spells.play_spell("player1", TRIAL, { "x", "d" }, function(r)
            got[#got + 1] = r or true
        end)
        return got
    end

    it(
        "R16. the swing back ends 'gone' (the ally leaves in its after-roll window): Red's 4 beats 0, Red draws",
        function()
            board()
            die(19)
            window_spy(function(w, ctx)
                if w == "after_attack_roll" and ctx.attacker_id == "d" then
                    State.units.x = nil
                end
            end)
            local got = cast()
            local s = drive() .. "\n" .. chat()
            assert.are.equal(12 - 4, State.units.d.health, "PRECONDITION: the ally's swing landed: " .. s)
            assert.are.equal(1, #State.players.player1.hand, "Red's ally dealt more: Red draws: " .. s)
            assert.are.equal(0, #State.players.player2.hand, s)
            assert.are.equal(1, #got, s)
        end
    )

    it("R29. the ally gone when its Penance prompt cannot be shown: no roll, the cast ends once", function()
        board()
        local ok_eq = EffectRegistry.equip_attachment("x", SCOURGE, nil, { reason = "transfer" })
        assert.is_true(ok_eq and true or false, "PRECONDITION: the Scourge is equipped")
        die(19)
        local rolls = 0
        local real_roll = Combat.roll_die
        stub(Combat, "roll_die", function(...)
            rolls = rolls + 1
            return real_roll(...)
        end)
        local asked = 0
        State._on_pending_decision = function(d)
            if d.type == "penance" then
                asked = asked + 1
                State.units.x = nil
                error("penance prompt cannot render")
            end
        end
        local got = cast()
        State._on_pending_decision = nil
        local s = drive() .. "\n" .. chat()
        assert.are.equal(1, asked, "PRECONDITION: the Penance prompt was raised: " .. s)
        assert.are.equal(0, rolls, "no die for a gone attacker: " .. s)
        assert.are.equal(12, State.units.d.health, s)
        assert.are.equal(1, #got, "the cast ended once: " .. s)
    end)
end)

-- =========================================================================
-- legacies.lua -- Divine Retribution, Tempest Scepter
-- =========================================================================

describe("S258 cover -- Divine Retribution", function()
    before_each(fresh)
    after_each(teardown)

    ---Red holds Divine Retribution; Blue's `en` attacked Red's `al` and the damage was fully prevented.
    local function prevented(al_card, al_pos, en_pos)
        Legacies.register("player1", "Divine Retribution")
        card_unit("al", "player1", al_pos or { 0, 1, 0 }, al_card or RAIDER, 30)
        card_unit("en", "player2", en_pos or { 1.6, 1, 0 }, RAIDER, 30)
        activate("en")
        local done = { n = 0 }
        local payload = {
            target_id = "al",
            original_amount = 4,
            source = "attack",
            source_unit_id = "en",
            continuations = {},
        }
        Events.fire("on_damage_prevented", payload)
        assert.are.equal(1, #payload.continuations, "PRECONDITION: Divine Retribution queued its reaction")
        payload.continuations[1](function()
            done.n = done.n + 1
        end)
        assert.are.equal("divine_retribution", State.pending_decision and State.pending_decision.type)
        return done
    end

    local function yes_then(fn)
        return function(pd)
            if pd.type == "divine_retribution" then
                return { attack = true }
            end
            return fn and fn(pd) or nil
        end
    end

    it("R6. the ally leaves in its attack's hit window: no damage lands, one hand-back", function()
        die(19)
        local n = window_spy(function(w, ctx)
            if w == "hit_scored" and ctx.attacker_id == "al" then
                State.units.al = nil
            end
        end)
        local done = prevented()
        local s = drive(yes_then()) .. "\n" .. chat()
        assert.are.equal(1, n("hit_scored", "al", "en"), "PRECONDITION: a hit, its window opened: " .. s)
        assert.are.equal(30, State.units.en.health, s)
        assert.are.equal(1, done.n, s)
    end)

    it("R28. a ranged attack redirected by Shifting Winds kills the new target: that unit is defeated", function()
        die(19)
        local done = prevented(WATCHER, { 0, 1, 0 }, { 6, 1, 0 })
        card_unit("t2", "player2", { 6, 1, 4 }, RAIDER, 1)
        State.players.player2.hand = { WINDS }
        local winds = 0
        local s = drive(yes_then(function(pd)
            if window_of(pd) == "attack_declared" then
                winds = winds + 1
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)) .. "\n" .. chat()
        assert.are.equal(1, winds, s)
        assert.are.equal(30, State.units.en.health, "PRECONDITION: the declared target is untouched: " .. s)
        assert.is_nil(State.units.t2, "the unit hit is defeated: " .. s)
        assert.are.equal(1, done.n, s)
    end)
end)

describe("S258 cover -- Tempest Scepter", function()
    before_each(fresh)
    after_each(teardown)

    it("R8. the path unit leaves in its hit window: its Rush absorber takes nothing; one hand-back", function()
        die(19)
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, 30)
        card_unit("mid", "player2", { 4, 1, 0 }, RAIDER, 30)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER, 30)
        card_unit("ab", "player2", { 4, 1, 8 }, RAIDER, 30)
        local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
        assert(ok, tostring(why))
        activate("pb")
        State.players.player2.hand = { RUSH }
        local n = window_spy(function(w, ctx)
            if w == "hit_scored" and ctx.target_id == "mid" then
                State.units.mid = nil
            end
        end)
        local calls = 0
        Actions.perform_attack("pb", "en", "ranged", function()
            calls = calls + 1
        end)
        local rushed = 0
        local s = drive(function(pd)
            local w, _, tid = window_of(pd)
            if w == "attack_declared" and tid == "mid" then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 4, 1, 1.6 } } }
            end
            return nil
        end) .. "\n" .. chat()
        assert.are.equal(1, rushed, s)
        assert.are.equal(1, n("hit_scored", "pb", "mid"), "PRECONDITION: the path attack hit: " .. s)
        assert.are.equal(30, State.units.ab.health, "the defender is gone: nothing to absorb: " .. s)
        assert.are.equal(1, calls, s)
    end)
end)

-- =========================================================================
-- actions.lua -- the attack-window door
-- =========================================================================

describe("S258 cover -- Actions.open_attack_window", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's Raider a (active) and Blue's Raider d, engaged; Blue holds Brewing Fate, so an after-roll window
    ---opened on a's attack waits on Blue's answer.
    local function board()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        activate("a")
        State.players.player2.hand = { BREW }
    end

    local CTX = { attacker_id = "a", target_id = "d", attack_type = "melee" }

    ---An after-roll window on a's attack that waits on Blue; returns how often it delivered.
    local function open_waiting()
        local delivered = { n = 0 }
        Actions.open_attack_window(
            "after_attack_roll",
            { attacker_id = "a", target_id = "d", attack_type = "melee", die_value = 10 },
            function()
                delivered.n = delivered.n + 1
            end
        )
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type, chat())
        assert.are.equal(1, Actions._attack_window_depth, "PRECONDITION: the waiting window is counted")
        return delivered
    end

    it("R11. a nested window whose continuation throws after delivering is closed once", function()
        board()
        local outer = open_waiting()
        local ran = 0
        local ok, err = pcall(Actions.open_attack_window, "hit_scored", CTX, function()
            ran = ran + 1
            error("s258 cover inner boom")
        end)
        assert.is_false(ok)
        assert.is_truthy(tostring(err):find("s258 cover inner boom", 1, true), tostring(err))
        assert.are.equal(1, ran, "PRECONDITION: the inner window delivered inline")
        assert.are.equal(1, Actions._attack_window_depth, "the outer window is still open and counted")
        State.resolve_decision(nil)
        assert.are.equal(1, outer.n)
        assert.are.equal(0, Actions._attack_window_depth)
    end)

    it("R27. the 'too deep' line comes again for a later chain once the depth went back to 0", function()
        board()
        Actions.ATTACK_WINDOW_MAX_DEPTH = 1
        local line = "Reaction chain too deep (2)"
        for round = 1, 2 do
            local outer = open_waiting()
            local inner = 0
            Actions.open_attack_window("hit_scored", CTX, function()
                inner = inner + 1
            end)
            assert.are.equal(1, inner, "past the cap the window delivers as if nobody reacted")
            assert.are.equal(round, count_said(line), "round " .. round .. ":\n" .. chat())
            State.resolve_decision(nil)
            assert.are.equal(1, outer.n)
            assert.are.equal(0, Actions._attack_window_depth)
        end
    end)
end)
