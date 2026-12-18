-- S268 fix round after the S266 review: Last Wail.
--
-- Legacy text (cards.lua SKILL_DB["Last Wail"]): "Whenever a Spirit ally you OWN
-- is defeated, before removing it from the battlefield, you may have it perform
-- an action that costs up to 2 AP."
--
--   O. the true owner: a Spirit held through Entrap the Mind is judged by its
--      owner (`_entrapped_true_owner`), never by the controller.
--   G. the three guards the S266 suite left uncovered: `_pre_defeat_asking`
--      (a standing-defeated Spirit killed during its own action), the lethal
--      door's `_last_wail_offered` (two lethal hits, one offer), `was_down`.
--   R. a save/reload with a Last Wail pending: the defeated unit never stays.
-- Every unit is its REAL CARD_DB row.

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
require("flow")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human
local GREED = "Tragedy of Greed" -- basic Spirit, hp 8
local REVENANT = "Armored Revenant" -- basic Spirit with Counterattack, hp 12
local HELM = "Helm of Wrath" -- a relic

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    Phases.reset_reprompt_bounds()
    Actions._saved_activation = nil
    Legacies._last_wail_active = false
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = 15
    Combat._die_override_persist = true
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
    State._decision_queue = {}
    Legacies._last_wail_active = false
    _tts_mock.restore()
end)

---Give `pk` the Last Wail legacy the way a game does (the seat's legacy card,
---re-armed by a reload from State).
local function last_wail_seat(pk)
    State.players[pk].legacy_card = "Last Wail"
    EffectRegistry.register_legacy(pk, "Last Wail")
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
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

---Answer every Last Wail with `answer`; the granted action runs `act(rec)`
---(its answer) or ends at once. Records the seat asked, the seat and health
---the spirit acts with.
local function auto(answer, act)
    local rec = { wails = 0, wail_seats = {}, granted = 0 }
    State._decision_auto_resolver = function(d)
        if d.type == "last_wail" then
            rec.wails = rec.wails + 1
            table.insert(rec.wail_seats, d.player_key)
            return { last_wail = answer }
        end
        if d.type == "action_granted_ap_choose" then
            rec.granted = rec.granted + 1
            local u = State.units[d.context.unit_id]
            rec.granted_seat = d.player_key
            rec.granted_owner = u and u.owner
            rec.granted_health = u and u.health
            if act and rec.granted == 1 then
                return act(rec, d)
            end
            return "end_granted"
        end
        if d.type == "retaliation_offer" then
            return { retaliate = true }
        end
        return nil
    end
    return rec
end

local function defeats_of(uid)
    local n = { count = 0 }
    Events.on("on_unit_defeated", function(p)
        if p.unit_id == uid then
            n.count = n.count + 1
            n.during_wail = Legacies._last_wail_active
            n.killer = p.killer_id
        end
    end, { source_id = "spec:s268:" .. uid })
    return n
end

local function cast(pk, card_name, targets, cb)
    table.insert(State.players[pk].hand, card_name)
    State.players[pk].echo = 20
    return Spells.play_spell(pk, card_name, targets, cb)
end

-- Red's Mashr "rc" is the active caster far away; Red's Spirit "sp" stands
-- engaged with Blue's `enemy_card` "en".
local function pact_board(sp_health, enemy_card)
    last_wail_seat("player1")
    card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
    card_unit("sp", "player1", { 0, 1, 0 }, GREED, sp_health)
    card_unit("en", "player2", { 1.6, 1, 0 }, enemy_card or MASHR)
    activate("rc")
    assert.is_true(Engagement.is_engaged_with("sp", "en"), "fixture: the pair must be engaged")
end

-- =========================================================================
-- O. Last Wail goes to the seat that OWNS the Spirit
-- =========================================================================

---Red ("rc", active) holds Blue's Spirit "sp" through Entrap the Mind; Red's
---Mashr "a2" is the ally Price of Devotion saves by sacrificing "sp" (no
---damage: Combat.process_defeat's async arm, the resolver's own call).
local function entrap_pod_board()
    card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
    card_unit("a2", "player1", { 3, 1, 0 }, MASHR)
    card_unit("sp", "player2", { 0, 1, 0 }, GREED)
    activate("rc")
    assert.is_true(Legacies.resolve_entrap_the_mind("player1", "sp"), "fixture: Entrap the Mind resolves")
    assert.are.equal("player1", State.units.sp.owner, "fixture: Red controls the spirit")
    assert.are.equal("player2", State.units.sp._entrapped_true_owner, "fixture: Blue owns it")
end

local function price_of_devotion(done)
    local r = SpellsSwift._swift_resolvers.price_of_devotion(nil, { "a2", "sp", 10 }, "player1", {}, done)
    assert.is_true(r == true, "fixture: Price of Devotion took the async defeat")
end

describe("S268 O -- Last Wail and the true owner", function()
    it("O1. an Entrapped Spirit sacrificed without damage is offered to its OWNER, who acts with it", function()
        last_wail_seat("player2")
        entrap_pod_board()
        local rec = auto(true)
        local sp_defeats = defeats_of("sp")
        local m1 = State.players.player1.mastery or 0
        local done = 0
        price_of_devotion(function()
            done = done + 1
        end)
        assert.are.equal(1, rec.wails, "Blue's Last Wail is asked once")
        assert.are.same({ "player2" }, rec.wail_seats, "asked of the owner, not the controller")
        assert.are.equal(1, rec.granted, "the spirit acted")
        assert.are.equal("player2", rec.granted_seat, "its owner drives the action")
        assert.are.equal("player2", rec.granted_owner, "control is back with its owner while it acts")
        assert.is_nil(State.units.sp, "then it is removed")
        assert.are.equal(1, sp_defeats.count)
        assert.are.equal(
            Combat.defeat_mastery(GREED),
            (State.players.player1.mastery or 0) - m1,
            "the owner's opponent scores it"
        )
        assert.are.equal(1, done, "Price of Devotion completes once")
        assert.is_false(Legacies._last_wail_active)
        assert.are.equal("rc", State.current_activation and State.current_activation.unit_id, "Red's activation")
    end)

    it("O2. the CONTROLLER's Last Wail is never offered for a Spirit it does not own", function()
        last_wail_seat("player1")
        entrap_pod_board()
        local rec = auto(true)
        local done = 0
        price_of_devotion(function()
            done = done + 1
        end)
        assert.are.equal(0, rec.wails, "Red does not own the spirit")
        assert.is_nil(State.units.sp)
        assert.are.equal(1, done)
    end)

    it("O3. the lethal door agrees: lethal damage to an Entrapped Spirit asks the owner only", function()
        last_wail_seat("player1")
        last_wail_seat("player2")
        entrap_pod_board()
        local rec = auto(false)
        Combat.apply_damage("sp", 99, {}, function()
            if State.units.sp and Combat.check_defeat("sp") then
                Combat.process_defeat("sp", nil, function() end)
            end
        end)
        assert.are.same({ "player2" }, rec.wail_seats)
        assert.is_nil(State.units.sp)
    end)
end)

-- =========================================================================
-- G. the guards
-- =========================================================================

describe("S268 G -- the Last Wail guards", function()
    it(
        "G1. a standing-defeated Spirit killed DURING its own action is defeated once (one penalty, one hand-off)",
        function()
            pact_board(2, REVENANT)
            assert.is_true(EffectRegistry.equip_attachment("sp", HELM) ~= false, "fixture: the relic equips")
            local rec = auto(true, function()
                return { target_id = "en", attack_type = "melee" }
            end)
            local sp_defeats = defeats_of("sp")
            local penalties = 0
            local real_lose = Combat.lose_relic_on_defeat
            Combat.lose_relic_on_defeat = function(uid, ...)
                if uid == "sp" then
                    penalties = penalties + 1
                end
                return real_lose(uid, ...)
            end
            local retaliated = 0
            Events.on("on_retaliation_resolved", function()
                retaliated = retaliated + 1
            end, { source_id = "spec:s268:G1" })
            local m2 = State.players.player2.mastery or 0
            local done = 0
            cast("player1", "Pact of Demise", { "sp", "en" }, function()
                done = done + 1
            end)
            Combat.lose_relic_on_defeat = real_lose
            assert.are.equal(1, rec.wails)
            assert.are.equal(1, rec.granted, "the spirit took its action")
            assert.is_true(retaliated >= 1, "PRECONDITION: the Revenant retaliated")
            assert.is_nil(State.units.sp, "the spirit is gone")
            assert.are.equal(1, sp_defeats.count, "defeated exactly once")
            assert.is_false(sp_defeats.during_wail, "the retaliation's defeat waits: removed AFTER its action ends")
            assert.is_nil(sp_defeats.killer, "the one defeat is the pact's (no killer), not the retaliation's")
            assert.are.equal(1, penalties, "the relic is lost once")
            assert.are.equal(Combat.defeat_mastery(GREED), (State.players.player2.mastery or 0) - m2, "scored once")
            assert.are.equal(1, done, "the pact completes once (one hand-off)")
            assert.is_nil(State.units.en, "the pact still takes the enemy")
            assert.are.equal("rc", State.current_activation and State.current_activation.unit_id, "Red's activation")
            assert.is_false(Legacies._last_wail_active)
        end
    )

    it("G2. two lethal hits on one Spirit in one chain give ONE offer", function()
        last_wail_seat("player1")
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
        activate("wa")
        local rec = auto(false)
        local sp_defeats = defeats_of("sp")
        local done = 0
        Combat.apply_damage("sp", 5, {}, function()
            Combat.apply_damage("sp", 5, {}, function()
                Combat.process_defeat("sp", nil, function()
                    done = done + 1
                end)
            end)
        end)
        assert.are.equal(1, rec.wails, "offered once for the one defeat")
        assert.is_nil(State.units.sp)
        assert.are.equal(1, sp_defeats.count)
        assert.are.equal(1, done)
    end)

    it("G3a. a Spirit defeated STANDING (Pact of Demise) acts at the health it has", function()
        pact_board(5)
        local rec = auto(true)
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal(1, rec.granted)
        assert.are.equal(5, rec.granted_health, "no lift to 1: it was not at 0")
        assert.is_nil(State.units.sp, "and it is removed after")
    end)

    it("G3b. a Spirit killed by damage acts at 1 health", function()
        last_wail_seat("player1")
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
        activate("wa")
        local rec = auto(true)
        Actions.perform_attack("wa", "sp", "melee", function() end)
        assert.are.equal(1, rec.granted)
        assert.are.equal(1, rec.granted_health, "lifted to 1 to act")
        assert.is_nil(State.units.sp)
    end)
end)

-- =========================================================================
-- R. a reload with a Last Wail pending (onSave -> onLoad, main.lua's wiring)
-- =========================================================================

describe("S268 R -- a reload with a Last Wail pending never leaves the defeated unit", function()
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
            local key = "S268JSON#" .. n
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

    local function fresh_vm()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Combat._pre_defeat_asking = {}
        Combat._before_defeat_done = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State._decision_auto_resolver = nil
        State.init()
    end

    ---No auto-resolver: every prompt stays pending until answered by hand.
    local function park_at()
        State._decision_auto_resolver = nil
    end

    local function reload_and_count(uid)
        local saved = onSave()
        fresh_vm()
        local fired = {}
        Events.on("on_unit_defeated", function(p)
            table.insert(fired, p.unit_id)
        end, { source_id = "spec:s268:R" })
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                asked = asked + 1
            end
            return nil
        end
        onLoad(saved)
        State._decision_auto_resolver = nil
        local armed = false
        for _, h in ipairs(Events._handlers["on_before_defeat"] or {}) do
            armed = armed or h.source_id == "legacy:last_wail:player1"
        end
        assert.is_true(armed, "PRECONDITION: the reload re-armed Last Wail")
        local n = 0
        for _, id in ipairs(fired) do
            if id == uid then
                n = n + 1
            end
        end
        return n, asked
    end

    it("R1. Pact of Demise, the offer pending: the reloaded game defeats the spirit (not re-asked)", function()
        pact_board(5)
        park_at()
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal("last_wail", State.pending_decision and State.pending_decision.type, "fixture: the offer")
        assert.are.equal(5, State.units.sp.health, "fixture: the spirit stands at 5")
        local n, asked = reload_and_count("sp")
        assert.is_nil(State.units.sp, "the defeated spirit does not stay on the board")
        assert.are.equal(1, n, "on_unit_defeated once")
        assert.are.equal(0, asked, "a lost offer is not re-asked (S68 Q5)")
    end)

    it("R2. Gift of Flesh, the offer pending: the reloaded game defeats the spirit", function()
        last_wail_seat("player1")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 0, 1, 0 }, GREED)
        activate("rc")
        park_at()
        cast("player1", "Gift of Flesh", { "sp" })
        assert.are.equal("last_wail", State.pending_decision and State.pending_decision.type, "fixture: the offer")
        local n, asked = reload_and_count("sp")
        assert.is_nil(State.units.sp)
        assert.are.equal(1, n)
        assert.are.equal(0, asked)
    end)

    it("R3. Pact of Demise, the spirit mid-action: the reloaded game defeats it", function()
        pact_board(5)
        park_at()
        cast("player1", "Pact of Demise", { "sp", "en" })
        assert.are.equal("last_wail", State.pending_decision and State.pending_decision.type, "fixture: the offer")
        State.resolve_decision({ last_wail = true })
        assert.are.equal(
            "action_granted_ap_choose",
            State.pending_decision and State.pending_decision.type,
            "fixture: the spirit is acting"
        )
        local n, asked = reload_and_count("sp")
        assert.is_nil(State.units.sp)
        assert.are.equal(1, n)
        assert.are.equal(0, asked)
    end)

    it("R4. after any of these no living unit carries the offer mark", function()
        pact_board(5)
        park_at()
        cast("player1", "Pact of Demise", { "sp", "en" })
        reload_and_count("sp")
        for uid, u in pairs(State.units) do
            assert.is_nil(u._last_wail_offered, uid .. " carries a stale Last Wail mark")
        end
    end)
end)
