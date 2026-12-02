-- S77 fix round F1 (D-3 batch 3): the two review lenses' findings on Sentinel,
-- Unleash, Command Beast, Catalyst and Convoke Fallen, and the cover gaps the
-- cover lens measured. Every ruling below was made by the session owner:
--
--   OW   a reactive charge started inside an Overwatch chain runs its OWN chain
--        nested: the outer chain's queued holders are stashed and restored, so
--        a second holder still fires at the original mover.
--   BC-a Brutal Charge's +2 POW and its Knockback apply ONLY to the charge's own
--        non-retaliation attack -- a charger's Counterattack / free hit made
--        during its own charge gets neither (the S52 decision).
--   RM   the reactive-charge mark never outlives the charge: the reactive arm
--        yields owning its hand-off, and the activation hand-off clears it.
--   LB   a same-named candidate in the Unleash / Command Beast pickers is told
--        apart by its rim distance; the answer still maps to the unit id.
--   CT   Catalyst reaches Liastrum Transmuter's and Runefold Acquisition's
--        own charges; the discounts stack; Runefold's +1 lands after the -2;
--        neither door offers Soul Sacrifice.
--   RC-e the reactive charge's attack is a FREE attack (Counterattack /
--        Overwatch shape): no attack_declared / hit_scored / action_resolved
--        swift window opens for it.
--
-- Every carrier is its REAL CARD_DB row unless a line says otherwise.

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
local REVENANT = "Armored Revenant" -- Cleave, Counterattack; acc 2 def 12 hp 12 pow 4/2
local TAROK = "Tarok Beast" -- basic Beast, spd 10
local WATCHER = "Arcane Sentinel" -- Overwatch
local DEATHSINGER = "Masarin Deathsinger" -- Mockery 2
local CUSTODIAN = "Brighthold Custodian" -- Distract
local ACC = "Liastrum Accumulator" -- Spell Focus 1 + Catalyst 2
local GRIZA = "Griza, Lingering Wound" -- seeker, Soul Sacrifice
local HEAL = "Healing Light" -- basic channel 2, an ally recovers 5
local UNMAKE = "Unmake" -- channel 5
local BALANCE = "Enforce Balance" -- unique swift 3, no target
local STRIDE = "Liastrum Stride" -- basic channel 1, an ally performs a move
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
describe("S77 F1 -- OW: an Overwatch chain nested inside another", function()
    ---Red "m" moves 2" south; Blue's two Arcane Sentinels o1 and o2 both hold
    ---Overwatch on it. o1 fires first; its shot is an enemy attack, so Red's
    ---Gilded Sentries "gs" charges o1 -- and o2 also holds Overwatch on gs's
    ---charge move, starting a SECOND chain inside the first.
    local function nested_board()
        -- 30 health: two Overwatch shots must not end m's activation.
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, { health = 30 })
        card_unit("o1", "player2", { 6, 1, -2 }, WATCHER)
        card_unit("o2", "player2", { 3, 1, -6 }, WATCHER)
        card_unit("gs", "player1", { 6, 1, 6 }, SENTRIES)
        Engagement.update()
        activate_sync("m")
        Combat._die_override = 15
        Combat._die_override_persist = true
    end

    ---Answer prompts until the mover's menu returns; record each as
    ---"<type>(<holder>-><mover>)".
    local function drive(answer)
        local out = {}
        for _ = 1, 30 do
            local pd = State.pending_decision
            if not pd then
                table.insert(out, "<none>")
                break
            end
            local ctx = pd.context or {}
            table.insert(
                out,
                pd.type .. "(" .. tostring(pd.unit_id) .. "->" .. tostring(ctx.mover_id or ctx.target_id) .. ")"
            )
            if pd.type == "action_choose_action" then
                break
            end
            State.resolve_decision(answer(pd))
        end
        return out
    end

    it("O1. the second holder still fires at the ORIGINAL mover after the nested chain ends", function()
        nested_board()
        Phases._action_move("m", { 0, 1, -2 })
        local hp_before = State.units.m.health
        local seq = drive(function(pd)
            if pd.type == "overwatch" then
                -- every shot at m is taken; the nested shot at gs is declined
                return { overwatch = pd.context.mover_id == "m" }
            end
            if pd.type == "sentinel" then
                return { charge = true }
            end
            return {}
        end)
        local s = table.concat(seq, ", ")
        -- catches: the nested chain resetting the queue (o2's shot at m dropped)
        assert.are.equal(1, count_of(seq, "overwatch(o2->m)"), s)
        assert.are.equal(1, count_of(seq, "overwatch(o2->gs)"), s)
        assert.is_truthy(seq[#seq]:find("action_choose_action", 1, true), s)
        assert.is_true(State.units.o2.exhausted == true, "o2 took its shot at m")
        assert.is_true(
            State.units.m.health < hp_before - 4,
            "two shots landed on m: " .. tostring(State.units.m.health)
        )
        assert.are.equal("m", State.current_activation.unit_id)
        assert.are.same({}, Templates.get_overwatch_queue(), "nothing is left queued")
    end)

    it("O2. the read accessor reports the stashed outer holders while the nested chain is live", function()
        nested_board()
        Phases._action_move("m", { 0, 1, -2 })
        State.resolve_decision({ overwatch = true }) -- o1 shoots m
        assert.are.equal("sentinel", pending_type())
        State.resolve_decision({ charge = true })
        assert.are.equal("overwatch", pending_type())
        assert.are.equal("gs", State.pending_decision.context.mover_id)
        local q = Templates.get_overwatch_queue()
        -- catches: the outer chain's queued holder silently gone from the record
        assert.are.equal(1, #q)
        assert.are.equal("o2", q[1].holder_id)
        assert.are.equal("m", q[1].mover_id)
    end)

    it("O3. an ordinary two-holder chain is unchanged (no nesting: both fire in order)", function()
        -- 30 health: two Overwatch shots must not end m's activation.
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, { health = 30 })
        card_unit("o1", "player2", { 6, 1, -2 }, WATCHER)
        card_unit("o2", "player2", { 3, 1, -6 }, WATCHER)
        Engagement.update()
        activate_sync("m")
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._action_move("m", { 0, 1, -2 })
        local seq = drive(function()
            return { overwatch = true }
        end)
        assert.are.same({ "overwatch(o1->m)", "overwatch(o2->m)" }, { seq[1], seq[2] })
        assert.are.equal(2, #seq - 1, "no third prompt from the chain: " .. table.concat(seq, ", "))
        assert.is_true(State.units.o2.exhausted == true)
        assert.are.same({}, Templates.get_overwatch_queue())
    end)
end)

-- =========================================================================
describe("S77 F1 -- BC-a: Brutal Charge applies to the charge's own attack only", function()
    it("B1. drag charge: the charger's Counterattack during its own charge gets no +2 and no Knockback", function()
        -- Red's Armored Revenant drag-charges Blue's Boneclaw; Blue's Gilded
        -- Sentries answers the charge attack with a reactive charge; the
        -- Revenant's Counterattack answers THAT -- while its own charge is open.
        card_unit("ra", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("bt", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("gs", "player2", { 6, 1, -6 }, SENTRIES)
        EffectRegistry.register_legacy("player1", STORMS_EYE)
        Engagement.update()
        activate_sync("ra")
        auto({ sentinel = { charge = true } })
        local seen, restore = attack_spy()
        Phases._action_charge_execute("ra", "bt", { 0, 1, -6.4 })
        restore()
        local own, counter = nil, nil
        for _, s in ipairs(seen) do
            if s.attacker == "ra" and s.target == "bt" then
                own = s.result
            elseif s.attacker == "ra" and s.target == "gs" then
                counter = s.result
            end
        end
        assert.is_table(own, "fixture: the charge attack resolved")
        assert.is_table(counter, "fixture: the Counterattack resolved")
        assert.are.equal(bare_damage("ra", own) + 2, own.damage, "the charge's own attack: +2")
        -- catches: Brutal Charge reading is_charging alone (the Counterattack +2)
        assert.are.equal(bare_damage("ra", counter), counter.damage, "the Counterattack: no +2")
        local kb = {}
        for _, e in ipairs(log.by_type.knockback_decision or {}) do
            table.insert(kb, e.context.attacker_id .. "->" .. e.context.target_id .. ":" .. e.context.max_inches)
        end
        -- catches: effective_knockback granting Knockback 5 to the Counterattack
        assert.are.same({ "ra->bt:5" }, kb)
    end)

    ---Blue's Armored Revenant "rv" reactively charges Red's active Boneclaw
    ---"ra"; Red's Gilded Sentries "gs1" answers rv's charge attack with its own
    ---reactive charge, and rv's Counterattack answers gs1 -- inside rv's charge.
    local function reactive_board()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rv", "player2", { 0, 1, 8 }, REVENANT)
        card_unit("gs1", "player1", { -6, 1, 6 }, SENTRIES)
        EffectRegistry.register_legacy("player2", STORMS_EYE)
        Engagement.update()
        activate_sync("ra")
        State.units.rv.exhausted = true -- the reactive charge's cost, paid by the caller
    end

    it("B2. reactive charge: its own attack gets +2 and Knockback 5; its Counterattack neither", function()
        reactive_board()
        auto({ sentinel = { charge = true } })
        local seen, restore = attack_spy()
        local done = nil
        Phases.reactive_charge("rv", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        restore()
        assert.is_table(done)
        local own, counter = nil, nil
        for _, s in ipairs(seen) do
            if s.attacker == "rv" and s.target == "ra" then
                own = own or s.result
            elseif s.attacker == "rv" and s.target == "gs1" then
                counter = s.result
            end
        end
        assert.is_table(own, "fixture: the reactive charge attack resolved")
        assert.is_table(counter, "fixture: rv's Counterattack on gs1 resolved")
        assert.are.equal(bare_damage("rv", own) + 2, own.damage, "the charge's own attack: +2")
        assert.are.equal(bare_damage("rv", counter), counter.damage, "the Counterattack: no +2")
        local kb = {}
        for _, e in ipairs(log.by_type.knockback_decision or {}) do
            table.insert(kb, e.context.attacker_id .. "->" .. e.context.target_id .. ":" .. e.context.max_inches)
        end
        -- catches (revC R3): effective_knockback never reading a REACTIVE charge
        -- catches: the Counterattack inheriting Knockback 5
        assert.are.same({ "rv->ra:5" }, kb)
    end)
end)

-- =========================================================================
describe("S77 F1 -- RM: the reactive-charge mark never outlives the charge", function()
    it("K1. the activation ends inside the reactive charge's reaction chain: the charge still finishes", function()
        -- Red's Arcane Sentinel "o" holds Overwatch on gs's charge move; while
        -- that prompt is up the active unit falls (a Death Throes splash in the
        -- chain is the production shape; the fixture defeats it directly).
        sentinel_board()
        card_unit("o", "player1", { 5, 1, 3 }, WATCHER)
        Engagement.update()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local run = attack("ra", "bt")
        assert.are.equal("sentinel", pending_type())
        State.resolve_decision({ charge = true })
        assert.are.equal("overwatch", pending_type(), "fixture: o reacts to gs's charge move")
        assert.are.equal("gs", State.pending_decision.context.mover_id)
        Combat.process_defeat("ra", "o", function() end)
        assert.is_nil(State.current_activation, "fixture: the activation ended")
        State.resolve_decision({ overwatch = false })
        -- catches: the reactive arm yielding without owns_handoff (the stash
        -- dropped by the hand-off, finish never run)
        assert.is_nil(Phases._reactive_chargers.gs, "the mark is cleared")
        assert.are.equal(1, run.calls, "the outer attack drain reached its terminal")
    end)

    it("K2. the activation hand-off clears any reactive-charge mark left behind", function()
        sentinel_board()
        Phases._reactive_chargers.gs = true
        Actions.end_activation()
        Phases._action_after_activation("player1")
        -- catches: _action_after_activation not clearing the mark
        assert.is_nil(Phases._reactive_chargers.gs)
    end)

    it("K3. an INTERRUPTED reactive charge clears its mark (no stale Brutal Charge)", function()
        sentinel_board()
        -- Red "en" engaged with gs: its free hit pushes gs (a Knockback-shaped push).
        card_unit("en", "player1", { -2, 1, 8 }, RAIDER)
        EffectRegistry.register_legacy("player2", STORMS_EYE)
        Engagement.update()
        Events.on("on_attack_hit_pre_damage", function(data)
            if data.free_hit and data.target_id == "gs" and State.units.gs then
                State.units.gs.position = { 0.5, 1, 8.5 }
            end
        end, { source_id = "s77f1_push" })
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.units.gs.exhausted = true
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end)
        assert.is_table(done)
        assert.are.equal("charge interrupted", done.reason)
        -- catches (revC P40): finish() not clearing the mark on the interrupted exit
        assert.is_false(Phases.is_charging("gs"))
        assert.are.equal(0, Combat.effective_stat("gs", "pow_mod"), "no Brutal Charge after the charge")
    end)

    it("K4. an ABORTED reactive charge (the target gone after the move) clears its mark", function()
        sentinel_board()
        EffectRegistry.register_legacy("player2", STORMS_EYE)
        Events.on("on_move_resolved", function(p)
            if p.unit_id == "gs" and State.units.ra then
                Combat.process_defeat("ra", "gs")
            end
        end, { source_id = "s77f1_kill_target" })
        State.units.gs.exhausted = true
        local done = nil
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end)
        assert.is_table(done)
        assert.are.equal("charger or target no longer exists", done.reason)
        -- catches (revC P40): finish() not clearing the mark on the aborted exit
        assert.is_false(Phases.is_charging("gs"))
        assert.are.equal(0, Combat.effective_stat("gs", "pow_mod"))
    end)

    it("K5. a DRAG charge aborted after the move resets is_charging (no stale Brutal Charge)", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("bt", "player2", { 0, 1, -8 }, RAIDER)
        EffectRegistry.register_legacy("player1", STORMS_EYE)
        Engagement.update()
        activate_sync("ra")
        Events.on("on_move_resolved", function(p)
            if p.unit_id == "ra" and State.units.bt then
                Combat.process_defeat("bt", "ra")
            end
        end, { source_id = "s77f1_kill_target" })
        auto()
        Phases._action_charge_execute("ra", "bt", { 0, 1, -6.4 })
        assert.is_nil(State.units.bt, "fixture: the target fell during the move")
        -- catches (revC P16): the drag `aborted` hook not resetting is_charging
        assert.is_false(State.current_activation.is_charging == true)
        assert.are.equal(0, Combat.effective_stat("ra", "pow_mod"))
    end)

    it("K6. a reactive kill by a Cleave bearer: the mark is already clear during the Cleave prompt", function()
        -- Blue's Armored Revenant charges Red's 3-health Boneclaw and kills it;
        -- Red's second Boneclaw "x" stands in its reach for the Cleave.
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER, { health = 3 })
        card_unit("rv", "player2", { 0, 1, 8 }, REVENANT)
        card_unit("x", "player1", { 2, 1, 2.2 }, RAIDER)
        EffectRegistry.register_legacy("player2", STORMS_EYE)
        Engagement.update()
        activate_sync("ra")
        State.units.rv.exhausted = true
        Combat._die_override = 15
        Combat._die_override_persist = true
        local done = nil
        Phases.reactive_charge("rv", "ra", function(r)
            done = r
        end)
        -- Storm's Eye's Knockback 5 asks for the push first: none.
        assert.are.equal("knockback_decision", pending_type())
        State.resolve_decision(0)
        assert.is_nil(State.units.ra, "fixture: the charge killed ra")
        -- catches (revC P54): the reactive kill never draining Cleave
        assert.are.equal("cleave_attack", pending_type())
        -- catches (revC P52): the mark still set while the Cleave prompt is up
        assert.is_false(Phases.is_charging("rv"))
        assert.are.equal(0, Combat.effective_stat("rv", "pow_mod"))
        assert.is_nil(done, "the charge's terminal waits for the Cleave answer")
        State.resolve_decision("decline")
        assert.is_table(done)
    end)

    it("K7. a reactive NON-kill by a Cleave bearer drains no Cleave", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rv", "player2", { 0, 1, 8 }, REVENANT)
        card_unit("x", "player1", { 2, 1, 2.2 }, RAIDER)
        Engagement.update()
        activate_sync("ra")
        State.units.rv.exhausted = true
        auto()
        local done = nil
        Phases.reactive_charge("rv", "ra", function(r)
            done = r
        end)
        assert.is_table(done)
        assert.is_not_nil(State.units.ra, "fixture: ra survives")
        -- catches (revC P53): the Cleave drain run without a kill
        assert.are.equal(0, count_of(log.seen, "cleave_attack"))
        assert.is_nil(line_with("Cleave (retaliation)"))
    end)

    it("K8. a DRAG charge kill by a Cleave bearer drains its Cleave", function()
        card_unit("rv", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("bt", "player2", { 0, 1, -8 }, RAIDER, { health = 3 })
        card_unit("y", "player2", { 2, 1, -6.4 }, RAIDER)
        Engagement.update()
        activate_sync("rv")
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._action_charge_execute("rv", "bt", { 0, 1, -6.4 })
        assert.is_nil(State.units.bt, "fixture: the charge killed bt")
        -- catches (revC P20): the drag after_attack skipping the Cleave drain
        assert.are.equal("cleave_attack", pending_type())
    end)

    it("K9. the reactive arm leaves the ACTIVE unit's action mode alone", function()
        sentinel_board()
        Phases._action_mode = "attack"
        auto({ sentinel = { charge = true } })
        attack("ra", "bt")
        assert.is_true(State.units.gs.exhausted == true, "fixture: the Sentinel charged")
        -- catches (revC P29): the reactive tail resetting Phases._action_mode
        assert.are.equal("attack", Phases._action_mode)
    end)
end)

-- =========================================================================
describe("S77 F1 -- LB: same-named candidates are told apart", function()
    it("N1. Unleash: two enemy Boneclaws carry their rim distance; the answer maps to the id", function()
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        card_unit("e0", "player2", { -6, 1, -6 }, RAIDER)
        card_unit("en", "player2", { 0, 1, -8 }, RAIDER)
        Engagement.update()
        activate_door("al")
        assert.are.equal("unleash", pending_type())
        local labels = {}
        for _, e in ipairs(State.pending_decision.context.entries) do
            labels[e.name] = e.label
        end
        -- catches: two buttons both reading "Boneclaw Raider"
        assert.are_not.equal(labels.e0, labels.en)
        assert.are.equal(RAIDER .. ' (7.0")', labels.e0)
        assert.are.equal(RAIDER .. ' (6.5")', labels.en)
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ card_name = "en" })
        assert.is_true(math.abs(z_of("dv") - (-8 + 1.51)) < 1e-6, "dv charged en, not e0")
    end)

    it("N2. a unique name keeps its plain label", function()
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, -8 }, RAIDER)
        Engagement.update()
        activate_door("al")
        assert.are.equal(RAIDER, State.pending_decision.context.entries[1].label)
    end)

    it("N3. Command Beast: two Tarok Beasts carry their rim distance; the answer maps to the id", function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        card_unit("tb", "player1", { 5, 1, 0 }, TAROK)
        card_unit("tc", "player1", { 0, 1, 4 }, TAROK)
        card_unit("en", "player2", { -12, 1, -12 }, RAIDER)
        Engagement.update()
        local list = Templates.command_beast_entries("ia", 6)
        local labels = {}
        for _, e in ipairs(list) do
            labels[e.name] = e.label
        end
        assert.are.equal(TAROK .. ' (3.5")', labels.tb)
        assert.are.equal(TAROK .. ' (2.5")', labels.tc)
        activate_door("ia")
        assert.are.equal("command_beast", pending_type())
        State.resolve_decision({ card_name = "tc" })
        assert.are.equal("action_granted_move", pending_type())
        assert.are.equal("tc", State.pending_decision.context.unit_id)
    end)
end)

-- =========================================================================
describe("S77 F1 -- RC-e: the reactive charge's attack is a free attack", function()
    it("E1. the drag charge's attack and a Sentinel charge's attack both open attack_declared (S160)", function()
        local windows = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, cb)
            table.insert(windows, { w = w, attacker = ctx and (ctx.attacker_id or ctx.attacker) })
            if cb then
                cb()
            end
        end
        local ok, err = pcall(function()
            card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("bt", "player2", { 0, 1, -8 }, RAIDER)
            Engagement.update()
            activate_sync("ra")
            auto()
            Phases._action_charge_execute("ra", "bt", { 0, 1, -6.4 })
        end)
        local drag = {}
        for _, e in ipairs(windows) do
            drag[e.w] = (drag[e.w] or 0) + 1
        end
        reset_all()
        windows = {}
        local ok2, err2 = pcall(function()
            sentinel_board()
            auto({ sentinel = { charge = true } })
            attack("ra", "bt")
        end)
        SpellsSwift.check_timing_window = real
        assert(ok, err)
        assert(ok2, err2)
        assert.are.equal(1, drag.attack_declared, "the drag charge's attack is an action attack")
        local by_gs = 0
        local declared = 0
        for _, e in ipairs(windows) do
            if e.attacker == "gs" then
                by_gs = by_gs + 1
            end
            if e.w == "attack_declared" then
                declared = declared + 1
            end
        end
        -- S160 (round 13, review10a T2): amended. RC-e (a delegated ruling: "the reactive charge's attack ...
        -- opens no attack_declared / hit_scored window") is overridden by the card texts -- Rush of Salvation "As an
        -- opponent declares an attack against an ally", Disembody "As a hit is scored against an ally" -- which name
        -- no attack kind. The reactive charger's attack now opens the attack windows too
        -- (Actions._resolve_free_attack).
        assert.are.equal(2, declared, "ra's attack and the Sentinel charger's attack each open attack_declared")
        assert.is_true(by_gs >= 1, "a swift window names the reactive charger's attack")
        assert.is_true(State.units.ra.health < 12, "the Sentinel charge did hit")
    end)
end)

-- =========================================================================
describe("S77 F1 -- the reactive charge's attack outcome (revC A3 / A7)", function()
    it("A3. the defender's Counterattack is ordered against its seat's other trigger (section 14.4)", function()
        -- gs charges Red's Revenant "ra"; on gs's attack Red holds TWO triggers:
        -- ra's Counterattack and Red's Gilded Sentries "gs1"'s Sentinel.
        sentinel_board({ attacker = REVENANT })
        card_unit("gs1", "player1", { -6, 1, 6 }, SENTRIES)
        Engagement.update()
        local orders = {}
        auto({
            sentinel = function(e)
                return { charge = e.unit_id == "gs" }
            end,
            concurrent_trigger_order = function(e)
                for _, o in ipairs(e.context.options or {}) do
                    table.insert(orders, tostring(o.label))
                end
                return {}
            end,
        })
        attack("ra", "bt")
        assert.is_true(State.units.gs.exhausted == true, "fixture: gs charged")
        -- catches (revC A3): the provokes arm not seeding `retaliators`, so the
        -- Counterattack is never captured into the ordered block
        local joined = table.concat(orders, " | ")
        assert.is_truthy(joined:find("Counterattack", 1, true), joined)
        assert.is_truthy(joined:find("Sentinel", 1, true), joined)
    end)

    it("A7. a Distracted reactive-charge hit reads as a critical graze to Mockery (the stamped outcome)", function()
        sentinel_board()
        -- S103: Distract covers a NEARBY ally (1", rim to rim; was 6"). Same
        -- bearing from ra as the old (-2.5, -2.5), now 0.9" rim to rim.
        card_unit("bc", "player1", { -1.7, 1, -1.7 }, CUSTODIAN)
        card_unit("md", "player1", { -4, 1, 0 }, DEATHSINGER)
        State.players.player1.deck = { HEAL, HEAL, HEAL }
        State.players.player2.echo = 5
        Engagement.update()
        auto({
            sentinel = { charge = true },
            distract = { distract = true },
        })
        attack("ra", "bt")
        assert.are.equal(1, count_of(log.seen, "distract"), "fixture: Distract offered on gs's hit")
        -- catches (revC A7): the provokes arm not stamping the outcome payload
        assert.are.equal(3, State.players.player2.echo, "Mockery 2: gs's owner loses 2")
    end)
end)

-- =========================================================================
describe("S77 F1 -- Sentinel / Unleash / Command Beast fire-time gates", function()
    it("G1. Sentinel: a bearer that cannot charge (out of 2xSPD) queues nothing", function()
        -- S128 amendment (RB p22 charge: 2xSPD + melee reach)
        sentinel_board({ gs_pos = { 0, 1, 15 } })
        local q = { attacker_id = "ra", target_id = "bt", attack_type = "melee", continuations = {} }
        Events.fire("on_attack_outcome", q)
        -- catches (revC T5): the handler's `able` gate dropped -> a no-op trigger
        assert.are.equal(0, #q.continuations)
    end)

    it("G2. Sentinel: a refused prompt still releases the attack drain", function()
        sentinel_board()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local run = attack("ra", "bt")
        assert.are.equal("sentinel", pending_type())
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        -- catches (revC T22): on_refused not calling fin
        assert.are.equal(1, run.calls)
        assert.is_falsy(State.units.gs.exhausted)
    end)

    ---An on_activation_start payload for `aid`, with the drain's queue.
    local function unleash_payload(aid)
        return { unit_id = aid, continuations = {} }
    end

    it("G3. Unleash: an exhausted bearer queues nothing", function()
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, -8 }, RAIDER)
        Engagement.update()
        activate_sync("al")
        State.units.dv.exhausted = true
        local p = unleash_payload("al")
        Events.fire("on_activation_start", p)
        -- catches (revC T34): the handler's `ready` gate dropped
        assert.are.equal(0, #p.continuations)
    end)

    it("G4. Unleash: a bearer with no chargeable enemy queues nothing", function()
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        -- S128 amendment (RB p22 charge: 2xSPD + melee reach)
        card_unit("en", "player2", { 0, 1, -15.5 }, RAIDER) -- rim 14.2 > 12 + 1
        Engagement.update()
        activate_sync("al")
        local p = unleash_payload("al")
        Events.fire("on_activation_start", p)
        -- catches (revC T36 / X3): the targets gate dropped -> a no-op trigger
        assert.are.equal(0, #p.continuations)
    end)

    it("G5. Unleash gates on the landing the charge will USE (a flyer whose reach stop is blocked)", function()
        -- Seeded: Flying on the Discordant Voice (no printed Unleash bearer
        -- flies today). A flyer passes over models, so its CONTACT landing on
        -- en is legal while the melee-reach stop Movement.can_charge_any tests
        -- ends on Red's "bk" -- the two predicates disagree, and the charge
        -- itself lands where Phases.reactive_charge_targets says.
        card_unit("dv", "player1", { 0, 1, 0 }, VOICE, { extra_skills = { { name = "Flying", level = 1 } } })
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("bk", "player1", { 1.3, 1, -5.2 }, RAIDER)
        Engagement.update()
        assert.is_true(Movement.is_flying("dv"), "fixture: dv flies")
        -- S93: can_charge_any now asks Movement.charge_door_landing, which
        -- tries the CONTACT landing first (Movement.charge_landing_point), so
        -- it agrees with the reactive targets here instead of reading only the
        -- blocked reach stop. The claim below (Unleash gates on the landing the
        -- charge will use) is unchanged; the fixture pins the agreement now.
        assert.is_true(Movement.can_charge_any("dv"), "fixture: the contact landing makes the charge able")
        local reach = 8 - Movement.base_radius_of("dv") - Movement.base_radius_of("en") - Config.MELEE_RANGE
        assert.is_false(
            Movement.validate_charge_destination("dv", "en", { 0, 1, -reach }).valid,
            "fixture: the reach stop is blocked"
        )
        assert.are.equal(1, #Phases.reactive_charge_targets("dv"), "fixture: the contact landing is legal")
        activate_door("al")
        -- catches: Unleash suppressed by can_charge_any while a charge is possible
        assert.are.equal("unleash", pending_type())
        assert.are.same({ "en" }, entry_names())
    end)

    it("G6. Command Beast: an answer naming a unit NOT on offer moves nobody", function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        card_unit("tb", "player1", { 5, 1, 0 }, TAROK)
        card_unit("en", "player2", { -12, 1, -12 }, RAIDER)
        Engagement.update()
        activate_door("ia")
        assert.are.equal("command_beast", pending_type())
        State.resolve_decision({ card_name = "en" })
        -- catches (revC T60): the callback accepting any id (`if not want`)
        assert.are.equal("action_choose_action", pending_type())
        assert.are.same({}, State.current_activation.granted_actions or {})
    end)
end)

-- =========================================================================
describe("S77 F1 -- Movement.charge_landing_point reads EFFECTIVE SPD", function()
    it("M1. a +1 SPD charger reaches base contact 12.99 inches out (2 x 7), beyond its printed 2 x 6", function()
        card_unit("ra", "player1", { 0, 1, -7 }, RAIDER)
        card_unit("bt", "player2", { 0, 1, 7.5 }, RAIDER)
        Events.on("on_compute_stat", function(p)
            if p.unit_id == "ra" and p.stat_name == "spd" then
                p.value = p.value + 1
            end
        end, { source_id = "s77f1_spd" })
        Engagement.update()
        assert.is_true(Movement.validate_charge("ra", "bt").valid, "fixture: in 2x effective SPD")
        -- catches (revC M8): the 2xSPD bound read off the printed stat (12:
        -- contact refused, the melee-reach stop at z = 5.0 chosen instead)
        local dest = Movement.charge_landing_point("ra", "bt")
        assert.is_table(dest)
        local _, _, z = Movement.xyz(dest)
        assert.is_true(math.abs(z - (7.5 - 1.51)) < 1e-6, "base contact: " .. tostring(z))
    end)
end)

-- =========================================================================
-- Catalyst at the two doors that charge outside Spells.pay_cast_cost
-- =========================================================================
describe("S77 F1 -- CT: Catalyst at Liastrum Transmuter and Runefold Acquisition", function()
    local saved_prompt_action
    before_each(function()
        saved_prompt_action = Phases._prompt_action
        Phases._prompt_action = function() end
    end)
    after_each(function()
        Phases._prompt_action = saved_prompt_action
    end)

    local YES = { exhaust = true }
    local NO = { exhaust = false }

    local function in_hand(name)
        for _, c in ipairs(State.players.player1.hand) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---Red's active unit at the origin (a Boneclaw, or Griza), Red's
    ---Accumulator 7" east (rim 5.5"), a Blue unit far off.
    local function board(echo, active_card)
        card_unit("act", "player1", { 0, 1, 0 }, active_card or RAIDER)
        card_unit("acc", "player1", { 7, 1, 0 }, ACC)
        card_unit("p2u", "player2", { -20, 1, -20 }, RAIDER)
        State.players.player1.echo = echo
        State.players.player2.echo = 10
        Engagement.update()
        activate_sync("act")
    end

    local function transmute(echo, active_card)
        board(echo, active_card)
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, BALANCE)
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        State.players.player2.hand = { "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames" }
        Events.fire("on_unit_defeated", { unit_id = "p2u", owner = "player2", killer_owner = "player1" })
    end

    it(
        "T1. the Transmuter's price (3 - 2 = 1) is offered the Catalyst; Yes: 0 charged, the bearer exhausted",
        function()
            transmute(10)
            assert.are.equal("liastrum_transmuter", pending_type())
            State.resolve_decision({ card_name = BALANCE })
            -- catches: the Transmuter door never reaching Spells.offer_catalyst
            assert.are.equal("catalyst", pending_type())
            assert.are.equal(1, State.pending_decision.context.cost)
            State.resolve_decision(YES)
            assert.is_false(in_hand(BALANCE), "fixture: the cast went through")
            assert.are.equal(10, State.players.player1.echo, "the two discounts stack: 0 charged")
            assert.is_true(State.units.acc.exhausted == true)
        end
    )

    it("T2. No: the Transmuter's 1 is charged and the Accumulator stays ready", function()
        transmute(10)
        State.resolve_decision({ card_name = BALANCE })
        State.resolve_decision(NO)
        assert.is_false(in_hand(BALANCE))
        assert.are.equal(9, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("T3. echo 0: a spell payable only WITH the Catalyst is offered; Yes casts it", function()
        transmute(0)
        -- catches: find_playable not counting the Catalyst
        assert.are.equal("liastrum_transmuter", pending_type())
        assert.are.same({ BALANCE }, State.pending_decision.context.playable)
        State.resolve_decision({ card_name = BALANCE })
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
        State.resolve_decision(YES)
        assert.is_false(in_hand(BALANCE))
        assert.are.equal(0, State.players.player1.echo)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("T4. no Soul Sacrifice at this door: Griza active, echo 0, No cancels the cast", function()
        transmute(0, GRIZA)
        State.resolve_decision({ card_name = BALANCE })
        assert.are.equal("catalyst", pending_type())
        -- catches: cancel_on_no counting Griza's health as a route this door has not got
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
        State.resolve_decision(NO)
        assert.is_true(in_hand(BALANCE), "the cast is cancelled; the card stays")
        assert.are.equal(0, State.players.player1.echo, "never negative")
        assert.are.equal(14, State.units.act.health, "no health paid")
        assert.is_false(State.units.acc.exhausted == true)
    end)

    ---Red's Runefold board: Healing Light (basic, 2) in the discard, a hurt ally.
    local function runefold(echo)
        Legacies.register("player1", "Runefold Acquisition")
        board(echo)
        card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, { health = 4 })
        Engagement.update()
        table.insert(State.players.player1.discard, HEAL)
        Phases._prompt_runefold_pick("act")
        assert.are.equal("runefold_pick", pending_type(), "fixture: the Runefold picker")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "ally" })
    end

    it("R1. Runefold: the Catalyst comes off the spell's 2, then +1; Yes charges 1, the bearer exhausted", function()
        runefold(10)
        -- catches: the Runefold door never reaching Spells.offer_catalyst
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(2, State.pending_decision.context.cost, "offered on the spell's own cost")
        State.resolve_decision(YES)
        assert.are.equal(9, State.players.player1.echo, "max(0, 2 - 2) + 1")
        assert.is_true(State.units.acc.exhausted == true)
        assert.are.equal(9, State.units.ally.health, "the spell resolved")
    end)

    it("R2. Runefold, No: the full 2 + 1 is charged and the Accumulator stays ready", function()
        runefold(10)
        State.resolve_decision(NO)
        assert.are.equal(7, State.players.player1.echo)
        assert.is_false(State.units.acc.exhausted == true)
    end)

    it("R4. Runefold on a 1-cost spell: the -2 floors at 0 BEFORE the +1 -- Yes charges 1, not 0", function()
        Legacies.register("player1", "Runefold Acquisition")
        board(10)
        table.insert(State.players.player1.discard, STRIDE)
        Phases._prompt_runefold_pick("act")
        State.resolve_decision({ card_name = STRIDE })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "act" })
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(1, State.pending_decision.context.cost)
        State.resolve_decision(YES)
        -- catches: the Catalyst taken off the surcharged 2 (max(0, 2 - 2) = 0)
        assert.are.equal(9, State.players.player1.echo)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("R5. ... and so at echo 0 the 1-cost spell is NOT castable through Runefold", function()
        Legacies.register("player1", "Runefold Acquisition")
        board(0)
        table.insert(State.players.player1.discard, STRIDE)
        -- catches: the affordability gate taking the -2 off the surcharged price
        assert.are.same({}, Legacies.get_runefold_spells("player1"))
        assert.is_false((Legacies.can_play_runefold("player1", STRIDE)))
    end)

    it("R3. Runefold, echo 1: payable only with the Catalyst, so it is listed and castable", function()
        Legacies.register("player1", "Runefold Acquisition")
        board(1)
        table.insert(State.players.player1.discard, HEAL)
        -- catches: get_runefold_spells / can_play_runefold pricing without the Catalyst
        assert.are.same({ HEAL }, Legacies.get_runefold_spells("player1"))
        assert.is_true((Legacies.can_play_runefold("player1", HEAL)))
    end)
end)

-- =========================================================================
describe("S77 F1 -- Catalyst: the affordability test, term by term (revC S15 / S17)", function()
    local YES = { exhaust = true }

    local function offer(cost, reserve)
        local got = {}
        Spells.offer_catalyst("player1", UNMAKE, cost, true, reserve, function(ok, reason, price)
            table.insert(got, { ok = ok, reason = reason, price = price })
        end)
        return got
    end

    local function board(echo, opts)
        opts = opts or {}
        card_unit("act", "player1", { 0, 1, 0 }, opts.active_card or RAIDER, { health = opts.health })
        card_unit("acc_a", "player1", { 7, 1, 0 }, ACC)
        if opts.two then
            card_unit("acc_b", "player1", { 0, 1, 7 }, ACC)
        end
        State.players.player1.echo = echo
        Engagement.update()
        activate_sync("act")
    end

    it("S15a. echo exactly covers price + reserve: the No reads Decline", function()
        board(5)
        offer(4, 1)
        assert.are.equal("catalyst", pending_type())
        -- catches: `e - low > res` (the boundary read as unpayable)
        assert.is_false(State.pending_decision.context.cancel_on_no == true)
    end)

    it("S15a'. one echo short of it: the No reads Cancel cast", function()
        board(4)
        offer(4, 1)
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
    end)

    it("S15b. echo 0 but the active Soul Sacrifice bearer can pay: the No reads Decline", function()
        board(0, { active_card = GRIZA, health = 10 })
        offer(3, 0)
        assert.are.equal("catalyst", pending_type())
        -- catches: the Soul Sacrifice term dropped from payable()
        assert.is_false(State.pending_decision.context.cancel_on_no == true)
    end)

    it("S15c. two bearers: the first No still has the second -2 to fall back on", function()
        board(3, { two = true })
        offer(5, 0)
        assert.are.equal("acc_a", State.pending_decision.unit_id)
        -- 5 - 2 = 3 <= echo 3 through acc_b: declining acc_a is not a cancel
        assert.is_false(State.pending_decision.context.cancel_on_no == true)
    end)

    it("S15c'. two bearers, echo 2: even the second -2 leaves 3 -- the first No cancels", function()
        board(2, { two = true })
        offer(5, 0)
        -- catches: the remaining bearers' reduction counted twice (5 - 4 = 1 <= 2)
        assert.is_true(State.pending_decision.context.cancel_on_no == true)
    end)

    it("S17. a bearer that became ineligible between offers is skipped", function()
        board(10, { two = true })
        local got = offer(5, 0)
        assert.are.equal("acc_a", State.pending_decision.unit_id)
        State.units.acc_b.exhausted = true
        State.resolve_decision(YES)
        -- catches: offer() not re-checking eligibility before the next bearer
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, #got)
        assert.are.equal(3, got[1].price)
    end)
end)

-- =========================================================================
describe("S77 F1 -- Convoke Fallen cover", function()
    local real = {}
    before_each(function()
        real.take = Bridge.take_card_to_deployed_area
        Bridge.take_card_to_deployed_area = function(_pk, _name, _source, cb)
            cb(true, "g_card")
        end
    end)
    after_each(function()
        Bridge.take_card_to_deployed_area = real.take
        if real.place_ok then
            Movement.place_point_ok = real.place_ok
            real.place_ok = nil
        end
    end)

    local function board(card_name)
        card_unit("m", "player1", { 0, 1, 0 }, card_name or MASHR, { health = 1, base_radius = 0.75 })
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        State.players.player1.deck = { DAA, DAA }
        State.players.player1.echo = 7
        Engagement.update()
    end

    it("V35. a defeated unit WITHOUT Convoke Fallen is not offered, whatever its owner's deck holds", function()
        board(RAIDER)
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player1",
            { unit_id = "m", owner = "player1", continuations = conts, in_place = {} }
        )
        -- catches (revC V35): the has_skill gate dropped
        assert.are.same({}, conts)
    end)

    it("V47. a refused Convoke prompt still completes the defeat", function()
        board()
        local done = 0
        Combat.process_defeat("m", "e", function()
            done = done + 1
        end)
        assert.are.equal("convoke_fallen", pending_type())
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        -- catches (revC V47): on_refused not calling finish
        assert.are.equal(1, done)
        assert.is_nil(State.units.m)
    end)

    ---find_point over a stubbed legality predicate: only points matching
    ---`accept(d_inches, angle_deg)` are legal (the centre never is). The
    ---search is a pure scan of Movement.place_point_ok, so the stub pins its
    ---geometry exactly: ring radius, ring step, the full circle, the 1" cap.
    local function search(accept)
        real.place_ok = Movement.place_point_ok
        Movement.place_point_ok = function(_probe, p)
            local x, _, z = Movement.xyz(p)
            local d = Movement.to_inches(math.sqrt(x * x + z * z))
            if d < 1e-6 then
                return false
            end
            local a = math.deg(math.atan2(z, x)) % 360
            return accept(d, a)
        end
        local p = ConvokeFallen.find_point({ 0, 1, 0 }, 0.75, {})
        Movement.place_point_ok = real.place_ok
        real.place_ok = nil
        if not p then
            return nil
        end
        local x, _, z = Movement.xyz(p)
        return Movement.to_inches(math.sqrt(x * x + z * z)), math.deg(math.atan2(z, x)) % 360
    end

    it("CF1. the NEAREST ring wins: legal at 0.25 inch and beyond, 0.25 is chosen", function()
        local d = search(function(dd)
            return dd >= 0.25 - 1e-6
        end)
        -- catches (revC V2 / V10): a coarser step or a scaled ring distance
        assert.is_true(math.abs(d - 0.25) < 1e-6, tostring(d))
    end)

    it("CF2. the full circle at 15-degree spacing: only 225 degrees is legal, and it is found", function()
        local d, a = search(function(dd, aa)
            return math.abs(dd - 0.25) < 1e-6 and math.abs(aa - 225) < 1e-3
        end)
        -- catches (revC V3 / V11): 4 points, or a half circle
        assert.is_number(d)
        assert.is_true(math.abs(a - 225) < 1e-3, tostring(a))
    end)

    it("CF3. exactly 1 inch is within reach", function()
        local d = search(function(dd)
            return math.abs(dd - 1) < 1e-6
        end)
        -- catches (revC V9 / V1b): the last ring dropped, or a 0.5 inch cap
        assert.is_true(d ~= nil and math.abs(d - 1) < 1e-6, tostring(d))
    end)

    it("CF4. nothing legal within 1 inch: no point, however much room lies beyond", function()
        local d = search(function(dd)
            return dd > 1 + 1e-6
        end)
        -- catches (revC V1 / V10): a 2 inch cap, or rings reaching past 1 inch
        assert.is_nil(d)
    end)

    it("C6. a successor that throws does not break the defeat; one failure line", function()
        board(RAIDER)
        Events.on("on_unit_defeated", function(data)
            if data.unit_id == "m" and type(data.in_place) == "table" then
                table.insert(data.in_place, {
                    source = "s77f1 test successor",
                    run = function()
                        error("boom")
                    end,
                })
            end
        end, { source_id = "s77f1_succ" })
        local done = 0
        Combat.process_defeat("m", "e", function()
            done = done + 1
        end)
        -- catches (revC C6): an unprotected successor truncating the defeat
        assert.are.equal(1, done)
        assert.is_nil(State.units.m)
        assert.are.equal(CARD_DB[RAIDER].echo_cost, State.players.player2.mastery, "the award stands")
        -- catches (revC C7): the failure swallowed silently
        assert.is_truthy(line_with("s77f1 test successor failed"))
    end)
end)
