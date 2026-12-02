-- S76 fixer F2 (D-3 batch 2): the adjudicated findings of the two review
-- lenses (rules lens revR, cover lens revC -- revC_mutations.txt IDs below),
-- fixed red-first, and the cover gaps closed.
--
-- ENGINE FIXES
--   M1  A reload at the Penance prompt of the bearer's OWN attack lost the
--       attack's AP, while a reload one step later (at its die) refunded it.
--       The offer now carries the die_roll's settle fields (perform_attack /
--       free / reason / attacker_id / attacker_card) and Flow settles the two
--       identically (ruling PN-7'). Other Penance sites settle as their own
--       die_roll does: a plain "abandoned" line.
--   M2  Overrun dealt its pass-over damage after on_move_resolved; an
--       Overwatch shot that killed the mover handed off and dropped it.
--       Ruling OV-b': the passing already happened -- the damage lands BEFORE
--       on_move_resolved fires (nearest first, unchanged).
--   PN-2'  OVERTURNS PN-2. "If you do, that attack deals that much extra":
--       the extra is the amount CHOSEN, provided the bearer suffered at least
--       1 (mitigated to 0 -> "if you do" fails -> +0).
--   FV-a'  OVERTURNS FV-a. "You may spend up to 2 echo. If you do, this unit
--       performs an attack": spending 0 is no attack. The amount is
--       1..min(2, echo); with 0 echo Fervor is not offered and refused before
--       any AP (APSkills.can_use_skill, def.echo_min).
--   PN-8  (new, delegated) THE STALE LATCH. A Penance amount is held between
--       the answer and the roll. A die prompt that is refused (or displaced)
--       ends that attack, so Combat.roll_die drops the rolling seat's held
--       amount before the site's own refusal terminal; the start of every offer
--       still clears it too (belt and braces -- C01). The self-damage already
--       dealt STANDS: it was paid, and only a render failure can reach this.
--       A die site with NO on_refused (Trial of Stone, Rebounding Throw) keeps
--       its pre-existing stranded-refusal behaviour; its latch dies at the
--       bearer's next offer.
--   DS  A Penance self-kill is judged on the bearer's state AFTER its defeat
--       resolved: still there with health > 0 (something saved it) -> the
--       attack goes on, with the extra it paid for. NOTE (briefing): no
--       production survive-effect inside Combat.process_defeat was found; this
--       is a guard for one, pinned with a stubbed save.
--   SA-a  The granted-AP attack and Fang of the Damned's free attack now
--       provoke the engaged enemies' free hits when RANGED, through the ONE
--       mechanism Actions.ranged_free_hits_then (the skill attacks use it
--       too). A free hit that kills the attacker or the target cancels:
--       valid, cancelled -- the grant / Fang's cost stays spent.
--   SA-b  (new, delegated) REACTIVE free attacks -- Actions._resolve_free_attack
--       (Cleave's retaliation follow-up, Overwatch, spell-granted and mirrored
--       attacks via execute_granted_attack) -- do NOT open the engaged
--       free-hit exchange. Measured: of its callers only Overwatch and the
--       spell-granted / mirrored doors can pass "ranged"; Cleave is melee.
--       They resolve INSIDE another unit's move, attack or drain, and the
--       function is documented as "does not provoke retaliation" since S35;
--       opening a nested reaction chain there is new, unruled behaviour. It is
--       reported to the session owner as the open half of SA-a.
--   DRIFT  The three identical file-local wrappers (_penance_then,
--       _spell_penance_then, _legacy_penance_then) are now ONE public helper,
--       Combat.penance_then (nil-safe); the dead write `result.skill_bonus`
--       (nothing read it) is gone.
--
-- COVER (revC IDs). Each example names the mutation it exists to catch.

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
local AEGIS = "Guardian's Aegis" -- Resistance 1
local RESEARCHER = "Reckless Researcher" -- Overwhelm 1; acc 3, def 11, hp 12, pow 3/2, rng 4
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- Bombardment 3; hp 16, pow 5/3, rng 8
local ATHAN = "Athan, Prime Decimator" -- Focused Blast 1, acc 4, pow 5/2, rng 12, hp 12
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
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

local function index_of(list, v)
    for i, x in ipairs(list) do
        if x == v then
            return i
        end
    end
    return nil
end

local function source_live(source_id)
    local list = Events._handlers_by_source[source_id]
    return list ~= nil and next(list) ~= nil
end

local function use(uid, skill, targets)
    local res
    APSkills.use_skill(uid, skill, targets, function(r)
        res = r
    end)
    assert.is_truthy(res, "the skill terminal ran")
    return res
end

local function chat_spy()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function chat_has(lines, needle)
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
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

-- =========================================================================
describe("S76 F2 -- M1: a reload at the Penance prompt settles like its die_roll", function()
    it("M1a. the bearer's own attack: AP back, Undo dropped, one line naming the lost Penance offer", function()
        board()
        activate("pb")
        local ap0 = ap()
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        local lines = chat_spy()
        local rec = reload()
        assert.are.equal(true, rec.pending.context.perform_attack, "the record carries the settle field")
        assert.are.equal(ap0, ap(), "the attack's AP is refunded")
        assert.is_falsy(State.undo_available)
        assert.is_truthy(
            chat_has(lines, "[Engine] Attack: Penance offer lost on reload — Boneclaw Raider does not attack"),
            table.concat(lines, " | ")
        )
        assert.are.equal(12, State.units.pb.health, "nothing was dealt")
    end)

    it("M1b. control: the same attack one step later (its die) refunds the same AP", function()
        board()
        activate("pb")
        local ap0 = ap()
        attack("pb", "tg")
        State.resolve_decision("decline")
        assert.are.equal("die_roll", pending_type())
        reload()
        assert.are.equal(ap0, ap())
    end)

    it("M1c. a FREE attack (perform_attack { free = true }) lost at its Penance offer refunds nothing", function()
        board()
        activate("pb")
        local ap0 = ap()
        attack("pb", "tg", "melee", { free = true })
        assert.are.equal("penance", pending_type())
        reload()
        assert.are.equal(ap0, ap(), "free: nothing was spent, nothing comes back")
    end)

    it("M1d. a CHARGE lost at its Penance offer refunds nothing (the die_roll's charge rule)", function()
        board()
        activate("pb")
        State.current_activation.is_charging = true
        local ap0 = ap()
        local lines = chat_spy()
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        assert.are.equal("charge", State.pending_decision.context.reason)
        reload()
        assert.are.equal(ap0 - 1, ap(), "the charge stays spent")
        assert.is_truthy(chat_has(lines, "[Engine] Charge: Penance offer lost on reload"))
    end)

    it("M1e. a Penance offer at another site (a free attack) reads as an abandoned Penance offer", function()
        board()
        activate("pb")
        local ap0 = ap()
        Actions._resolve_free_attack("pb", "tg", "melee", nil, function() end)
        assert.are.equal("penance", pending_type())
        assert.is_nil(State.pending_decision.context.perform_attack)
        local lines = chat_spy()
        reload()
        assert.are.equal(ap0, ap(), "nothing refunded: nothing was spent")
        assert.is_truthy(chat_has(lines, "Reloaded: Red's Penance offer was abandoned."), table.concat(lines, " | "))
    end)
end)

-- =========================================================================
describe("S76 F2 -- M2: Overrun's pass-over damage lands before on_move_resolved", function()
    it("M2a. an Overwatch shot that kills the mover cannot take the passed units' 2 with it", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS, 1)
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER) -- on the chord
        card_unit("sn", "player2", { 2, 1, 6 }, "Arcane Sentinel")
        activate("ms")
        die(15)
        State._on_pending_decision = function(d)
            if d.type == "concurrent_trigger_order" then
                State.resolve_decision({})
            end
        end
        local res
        APSkills.use_skill("ms", "Overrun", { { 2, 1, 0 } }, function(r)
            res = r
        end)
        for _ = 1, 6 do
            if pending_type() == "overwatch" then
                State.resolve_decision({ overwatch = true })
            else
                break
            end
        end
        assert.is_nil(State.units.ms, "fixture: the Overwatch shot killed the mover")
        assert.are.equal(10, State.units.e1.health, "the pass happened; its 2 landed")
        local _ = res
    end)

    it("M2b. on_move_resolved sees the passed unit ALREADY damaged; the result names who was passed", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { 0, 1, 0 }, RAIDER)
        activate("ms")
        local at_move, order = nil, {}
        Events.on("on_move_resolved", function(p)
            if p.unit_id == "ms" then
                at_move = State.units.e1.health
            end
        end, { source_id = "s76f2_m2" })
        Events.on("on_damage_dealt", function(p)
            table.insert(order, p.target_id)
        end, { source_id = "s76f2_m2_dmg" })
        local res = use("ms", "Overrun", { { 2, 1, 0 } })
        assert.are.equal(10, at_move, "the 2 had landed when the move resolved")
        assert.are.same({ "e1", "e2" }, res.passed_over, "V28: the result names them, nearest first")
        assert.are.same({ "e1", "e2" }, order, "nearest first")
    end)

    it("M2c. V29: a passed unit killed by the 2 credits the mover", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER, 2)
        activate("ms")
        local killer = "unset"
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "e1" then
                killer = p.killer_id
            end
        end, { source_id = "s76f2_m2_kill" })
        use("ms", "Overrun", { { 2, 1, 0 } })
        assert.is_nil(State.units.e1)
        assert.are.equal("ms", killer)
    end)
end)

-- =========================================================================
describe("S76 F2 -- PN-2': the extra is the amount chosen, if any was suffered", function()
    it("PN2a. choose 2, Resistance 1 -> suffer 1 -> +2", function()
        board()
        equip("pb", AEGIS)
        activate("pb")
        auto({ { card_name = "2" } })
        attack("pb", "tg")
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(12 - (4 + 2), State.units.tg.health)
    end)

    it("PN2b. choose 1, Resistance 1 -> suffer 0 -> 'if you do' fails -> +0", function()
        board()
        equip("pb", AEGIS)
        activate("pb")
        auto({ { card_name = "1" } })
        attack("pb", "tg")
        assert.are.equal(12, State.units.pb.health, "all of it mitigated")
        assert.are.equal(12 - 4, State.units.tg.health, "no extra")
        assert.is_nil(Combat.penance_pending("pb"))
    end)
end)

-- =========================================================================
describe("S76 F2 -- FV-a': Fervor's amount slot and resolver", function()
    local function siro(echo)
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        State.players.player1.echo = echo or 5
        activate("si")
    end

    it("FV-a'1. the amount slot starts at 1", function()
        siro(5)
        local slots = APSkills.skill_slots("si", "Fervor")
        assert.are.equal(1, slots[2].min)
        assert.are.equal(2, slots[2].max())
    end)

    it("FV-a'2. V01: a composed spend of 3 is refused (echo 5 would cover it)", function()
        siro(5)
        local res = use("si", "Fervor", { "en", 3 })
        assert.is_false(res.valid)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(12, State.units.en.health)
    end)

    it("FV-a'3. V03: a non-integer spend (1.5) is refused", function()
        siro(5)
        local res = use("si", "Fervor", { "en", 1.5 })
        assert.is_false(res.valid)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("FV-a'4. V06 / R08: a refused die gives back exactly the echo spent, and the AP", function()
        siro(5)
        local res
        APSkills.use_skill("si", "Fervor", { "en", 2 }, function(r)
            res = r
        end)
        assert.are.equal("die_roll", pending_type())
        assert.are.equal(3, State.players.player1.echo, "spent before the roll")
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        assert.is_false(res.valid)
        assert.are.equal(5, State.players.player1.echo, "exactly 2 back")
        assert.are.equal(2, ap(), "the AP is refunded")
    end)

    it("FV-a'5. echo 0: can_use_skill refuses before any AP", function()
        siro(0)
        local check = APSkills.can_use_skill("si", "Fervor")
        assert.is_false(check.valid)
        assert.are.equal("not enough echo", check.reason)
        siro(1)
        assert.is_true(APSkills.can_use_skill("si", "Fervor").valid, "1 echo is enough")
    end)
end)

-- =========================================================================
describe("S76 F2 -- PN-8: a stale Penance latch", function()
    it("S1. paid, then the die prompt is refused: the held amount is dropped; the self-damage stands", function()
        board()
        activate("pb")
        local res = attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        State.resolve_decision({ card_name = "2" })
        assert.are.equal("die_roll", pending_type())
        assert.are.equal(2, Combat.penance_pending("pb", "tg"), "held between the answer and the roll")
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        assert.is_nil(Combat.penance_pending("pb"), "dropped with the attack")
        assert.are.equal(10, State.units.pb.health, "the payment stands (render failure only)")
        local _ = res
    end)

    it("S2. C01: a latch some exit left behind is cleared by the next offer (decline -> printed damage)", function()
        board()
        activate("pb")
        Combat._penance.pb = { amount = 2, target_id = "tg" }
        auto({ "decline" })
        attack("pb", "tg")
        assert.are.equal(12 - 4, State.units.tg.health, "nothing carried over")
    end)

    it("S3. the refused die drops only the ROLLING seat's latch", function()
        board()
        card_unit("ob", "player2", { 0, 1, 6 }, RAIDER)
        Combat._penance.ob = { amount = 1, target_id = "pb" }
        activate("pb")
        attack("pb", "tg")
        State.resolve_decision({ card_name = "1" })
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        assert.is_nil(Combat.penance_pending("pb"))
        assert.are.equal(1, Combat.penance_pending("ob"), "another seat's latch is untouched")
    end)

    it("S4. C21: Combat.reset clears every latch", function()
        Combat._penance.x = { amount = 1, target_id = "y" }
        Combat.reset()
        assert.is_nil(next(Combat._penance))
    end)
end)

-- =========================================================================
describe("S76 F2 -- DS: a Penance self-kill that the defeat saves", function()
    it("DS1. the bearer still standing after its defeat resolved: the attack goes on with the extra", function()
        board(2)
        activate("pb")
        local real = Combat.process_defeat
        Combat.process_defeat = function(uid, killer, done, opts)
            if uid == "pb" then
                State.units.pb.health = 1 -- a survive effect
                if done then
                    done()
                end
                return
            end
            return real(uid, killer, done, opts)
        end
        auto({ { card_name = "2" } })
        local res = attack("pb", "tg")
        Combat.process_defeat = real
        assert.is_truthy(res and res.valid, "the attack resolved")
        assert.is_falsy(res.cancelled)
        assert.are.equal(12 - (4 + 2), State.units.tg.health)
    end)

    it("DS2. C25: a throw inside the defeat still reaches the attack's cancel terminal", function()
        board(2)
        activate("pb")
        local real = Combat.process_defeat
        Combat.process_defeat = function(uid, killer, done, opts)
            if uid == "pb" then
                error("boom")
            end
            return real(uid, killer, done, opts)
        end
        auto({ { card_name = "2" } })
        local res = attack("pb", "tg")
        Combat.process_defeat = real
        assert.is_truthy(res, "the terminal ran")
        assert.is_true(res.cancelled == true)
        assert.is_nil(index_of(log.seen, "die_roll"))
    end)

    it("DS3. A02: an ordinary self-kill cancels the bearer's own attack VALID (no refund)", function()
        board(2)
        activate("pb")
        auto({ { card_name = "2" } })
        local res = attack("pb", "tg")
        assert.is_nil(State.units.pb)
        assert.is_true(res.valid == true, "valid: the attack was declared")
        assert.is_true(res.cancelled == true)
    end)
end)

-- =========================================================================
describe("S76 F2 -- SA-a: the granted-AP attack and Fang's free attack provoke when ranged", function()
    local function engaged(rr_health, en_opts)
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER, rr_health)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, en_opts and en_opts.health) -- engaged
        card_unit("tg", "player2", { 0, 1, 4 }, RAIDER) -- the ranged target
    end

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

    it("G1. a granted-AP ranged attack while engaged: the free hit (kind free_hit) rolls first", function()
        engaged()
        grant("rr")
        Engagement.update()
        assert.is_truthy(Engagement.is_engaged("rr"), "fixture: engaged")
        auto()
        local res = granted("rr", "tg")
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal("free_hit", log.rolls[1], "K09: the engagement free hit: " .. table.concat(log.rolls, ","))
        assert.are.equal(2, #log.rolls)
        assert.are.equal(12 - 4, State.units.rr.health, "the free hit landed")
        assert.are.equal(12 - 3, State.units.tg.health, "then the granted attack")
    end)

    it("G2. a free hit that kills the attacker cancels it VALID (the grant stays spent)", function()
        engaged(4)
        grant("rr")
        auto()
        local res = granted("rr", "tg")
        assert.is_nil(State.units.rr)
        assert.is_true(res.valid == true and res.cancelled == true)
        assert.are.equal(1, #log.rolls, "the granted attack never rolled")
        assert.are.equal(12, State.units.tg.health)
    end)

    it("G3. a NOT-engaged granted ranged attack: one die", function()
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("tg", "player2", { 0, 1, 4 }, RAIDER)
        grant("rr")
        auto()
        local res = granted("rr", "tg")
        assert.is_true(res.valid)
        assert.are.equal(1, #log.rolls)
    end)

    it("G4. A06: a granted-AP attack whose bearer dies to Penance is cancelled VALID", function()
        board(1)
        grant("pb")
        auto({ { card_name = "1" } })
        local res
        Actions.execute_granted_ap_action("pb", "attack", { target_id = "tg" }, function(r)
            res = r
        end)
        assert.is_nil(State.units.pb)
        assert.is_true(res.valid == true and res.self_defeated == true)
    end)

    it("G5. Fang's ranged free attack while engaged: Fang's 3, then the free hit, then the attack", function()
        engaged()
        table.insert(State.units.rr.attachments, "Fang of the Damned")
        activate("rr")
        auto()
        local res
        Actions.use_fang("rr", "tg", "ranged", function(r)
            res = r
        end)
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal("free_hit", log.rolls[1])
        assert.are.equal(2, #log.rolls)
        -- 12 - Fang 3 - free hit 4, then Fang's own +5 on the hit.
        assert.are.equal(12 - 3 - 4 + 5, State.units.rr.health)
        assert.are.equal(12 - 3, State.units.tg.health)
    end)

    it("G6. Fang: a free hit that kills the bearer cancels the attack VALID", function()
        engaged(7)
        table.insert(State.units.rr.attachments, "Fang of the Damned")
        activate("rr")
        auto()
        local res
        Actions.use_fang("rr", "tg", "ranged", function(r)
            res = r
        end)
        assert.is_nil(State.units.rr, "7 - Fang 3 - free hit 4")
        assert.is_true(res.valid == true and res.cancelled == true)
        assert.are.equal(12, State.units.tg.health)
    end)

    it("G7. a free hit whose striker dies to its OWN Penance removes the target: the attack is cancelled", function()
        -- The target IS the engaged enemy; it pays Penance 1 at 1 health in its
        -- free hit and falls -- the granted attack has no defender left.
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, 1)
        equip("en", SCOURGE)
        grant("rr")
        auto({ { card_name = "1" } })
        local res = granted("rr", "en")
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(0, #log.rolls, "nobody rolled")
    end)

    it("SA-b. a REACTIVE free attack (_resolve_free_attack, ranged, engaged) does NOT provoke", function()
        engaged()
        auto()
        local res
        Actions._resolve_free_attack("rr", "tg", "ranged", nil, function(r)
            res = r
        end)
        assert.is_true(res.valid)
        assert.are.equal(1, #log.rolls, "one die: no free hit (ruling SA-b)")
        assert.are.equal(12, State.units.rr.health)
    end)
end)

-- =========================================================================
describe("S76 F2 -- the target-gone / attacker-gone cancels are VALID (no refund)", function()
    ---The target is the engaged enemy, carrying a Scourge at 1 health: in its
    ---free hit it pays Penance 1 and falls, so the skill has no defender left.
    local function suicidal_target(carrier, pos)
        card_unit("rr", "player1", { 0, 1, 0 }, carrier)
        card_unit("en", "player2", pos or { 2, 1, 0 }, RAIDER, 1)
        equip("en", SCOURGE)
        activate("rr")
        auto({ { card_name = "1" } })
    end

    it("K10. Overwhelm: the target gone after the free hits", function()
        suicidal_target(RESEARCHER)
        local ap0 = ap()
        local res = use("rr", "Overwhelm", { "en" })
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(ap0 - APSkills.DEFINITIONS["Overwhelm"].ap_cost, ap(), "no refund")
    end)

    it("K11. Bombardment: the target gone after the free hits", function()
        suicidal_target(ARSONIST)
        local ap0 = ap()
        local res = use("rr", "Bombardment", { "en" })
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(ap0 - APSkills.DEFINITIONS["Bombardment"].ap_cost, ap(), "no refund")
    end)

    it("R10. Focused Blast (_run_skill_attack): the target gone after the free hits", function()
        suicidal_target(ATHAN)
        local ap0 = ap()
        local res = use("rr", "Focused Blast", { "en" })
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(ap0 - 2, ap(), "no refund")
    end)

    it("O05. Feign Opening: the retaliating enemy falls to its own Penance -- cancelled VALID", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, 1)
        equip("en", SCOURGE)
        activate("ch")
        auto({ { card_name = "1" } })
        local res = use("ch", "Feign Opening", { "en" })
        assert.is_nil(State.units.en)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
        assert.are.equal(1, ap(), "1 AP stays spent")
    end)

    it("O04. Feign Opening's swing is a kind 'retaliation' die", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        activate("ch")
        auto()
        use("ch", "Feign Opening", { "en" })
        assert.are.equal("retaliation", log.rolls[1], table.concat(log.rolls, ","))
    end)
end)

-- =========================================================================
describe("S76 F2 -- the skill attacks' Penance self-kill cleanup", function()
    local function bearer(carrier, health)
        card_unit("pb", "player1", { 0, 1, 0 }, carrier, health)
        card_unit("tg", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("t2", "player2", { 0, 1, 2 }, RAIDER)
        equip("pb", SCOURGE)
        activate("pb")
        auto({ { card_name = tostring(health) } })
    end

    it("K02. Smite: the +2 ACC handler is removed on a Penance self-kill", function()
        bearer("Sigrith Andravos", 2)
        local res = use("pb", "Smite", { "tg" })
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.is_false(source_live("smite_acc:pb"))
    end)

    it("K04. Sweep: the -2 ACC handler is removed on a Penance self-kill", function()
        bearer("Epher, the Setting Sun", 2)
        local res = use("pb", "Sweep", { "tg", "t2" })
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.is_false(source_live("sweep_acc:pb"))
    end)

    it("K03. Onslaught: the self-kill reports the attacks that landed (none -> an empty list)", function()
        bearer("Twinblades Skirmisher", 2)
        local res = use("pb", "Onslaught", { "tg" })
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.are.same({}, res.attacks)
    end)
end)

-- =========================================================================
describe("S76 F2 -- Penance internals", function()
    it("C08 / C09. a decline keeps a prior move's Undo point; a payment drops it", function()
        board()
        activate("pb")
        State.undo_snapshot = { marker = true }
        State.undo_available = true
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        local undo_at_offer = State.undo_available
        State.resolve_decision("decline")
        assert.are.equal("die_roll", pending_type())
        assert.are.equal(undo_at_offer, State.undo_available, "C08: a decline changes nothing")

        reset_all()
        board()
        activate("pb")
        State.undo_snapshot = { marker = true }
        State.undo_available = true
        attack("pb", "tg")
        State.resolve_decision({ card_name = "1" })
        assert.are.equal("die_roll", pending_type())
        assert.is_falsy(State.undo_available, "C09: a payment is a point of no return")
    end)

    it("C10. the self-damage is sourced to the bearer itself", function()
        board()
        activate("pb")
        local src = "unset"
        local real = Combat.apply_damage
        Combat.apply_damage = function(tid, amount, ctx, ...)
            if
                tid == "pb"
                and type(ctx) == "table"
                and ctx.source_context
                and ctx.source_context.skill == "Penance"
            then
                src = ctx.source_unit_id
            end
            return real(tid, amount, ctx, ...)
        end
        auto({ { card_name = "1" } })
        attack("pb", "tg")
        Combat.apply_damage = real
        assert.are.equal("pb", src)
    end)

    it("T06. a held latch never boosts ANOTHER unit's attack on the same defender", function()
        board()
        card_unit("ot", "player1", { 2, 1, 2 }, RAIDER)
        activate("pb")
        local other
        State._decision_auto_resolver = function(entry)
            if entry.type == "penance" then
                return { card_name = "2" }
            end
            if entry.type == "die_roll" then
                other = Combat.preview_attack("ot", "tg", "melee", 15).damage
                return 15
            end
            return {}
        end
        attack("pb", "tg")
        assert.are.equal(4, other)
    end)

    it("T01. two Penance copies pay the extra ONCE, in a preview as in the real attack", function()
        -- Two copies (G34): a printed / copied Penance beside the Scourge's
        -- (one item slot, so the second copy is a skill).
        card_unit("pb", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Penance", level = 2 } })
        card_unit("tg", "player2", { 2, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        activate("pb")
        local previewed
        State._decision_auto_resolver = function(entry)
            if entry.type == "penance" then
                return { card_name = "2" }
            end
            if entry.type == "die_roll" then
                previewed = Combat.preview_attack("pb", "tg", "melee", 15).damage
                return 15
            end
            return {}
        end
        attack("pb", "tg")
        assert.are.equal(6, previewed, "4 + 2, not 4 + 2 + 2")
        assert.are.equal(6, State.units.tg.health)
    end)

    it("DRIFT. one public wrapper: Combat.penance_then is nil-safe; the three locals are gone", function()
        local ran = false
        local real = Combat.offer_penance
        Combat.offer_penance = nil
        Combat.penance_then("a", "b", "melee", function()
            ran = true
        end, function() end)
        Combat.offer_penance = real
        assert.is_true(ran)
        for _, rel in ipairs({ "lua/effects/skills.lua", "lua/effects/spells.lua", "lua/effects/legacies.lua" }) do
            local f = assert(io.open(rel, "r"))
            local src = f:read("*a")
            f:close()
            assert.is_nil(src:find("local function _penance_then", 1, true), rel)
            assert.is_nil(src:find("_spell_penance_then", 1, true), rel)
            assert.is_nil(src:find("_legacy_penance_then", 1, true), rel)
            assert.is_nil(src:find("skill_bonus", 1, true), rel .. ": the dead write is gone")
        end
    end)
end)

-- =========================================================================
describe("S76 F2 -- Penance: the HUD prompt", function()
    local texts, saved_set

    before_each(function()
        texts = {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local function real_decision()
        board()
        activate("pb")
        die(15)
        attack("pb", "tg")
        assert.are.equal("penance", pending_type())
        return State.pending_decision
    end

    it("U1. the real raise renders: PENANCE, Decline on btn1, one 'Deal n' slot per amount", function()
        local d = real_decision()
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("PENANCE", 1, true), t)
        assert.is_nil(t:find("Red", 1, true), "the badge names the seat: " .. t)
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.are.equal("Deal 1", texts.engineSwiftReactionBtn1)
        assert.are.equal("Deal 2", texts.engineSwiftReactionBtn2)
    end)

    it("U2. btn1 resolves exactly 'decline' (nothing dealt)", function()
        local d = real_decision()
        local resolved
        local cb = d.callback
        d.callback = function(c)
            resolved = c
            return cb(c)
        end
        UI_Decision.show(d)
        onDecisionBtn1({ color = "Red" })
        assert.are.equal("decline", resolved)
        assert.are.equal(12, State.units.pb.health)
    end)

    it("U3 / U4. a slot click resolves that entry's amount and pays it", function()
        local d = real_decision()
        UI_Decision.show(d)
        onSwiftReactionBtn2Click()
        assert.are.equal(10, State.units.pb.health, "the second slot pays 2")
        assert.are.equal(12 - (4 + 2), State.units.tg.health)
    end)
end)

-- =========================================================================
describe("S76 F2 -- Q1 cover gaps", function()
    it("Q02. Focused Blast at an enemy in melee reach stays RANGED and valid", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, 60)
        State.units.en.max_health = 60
        activate("at")
        assert.is_true(Combat.validate_melee_attack("at", "en").valid, "fixture: in melee reach")
        assert.are.equal("ranged", (APSkills.skill_attack_type("at", "Focused Blast", "en")))
        local kinds = {}
        Events.on("on_attack_outcome", function(p)
            if p.attacker_id == "at" then
                table.insert(kinds, p.attack_type)
            end
        end, { source_id = "s76f2_q02" })
        auto()
        local res = use("at", "Focused Blast", { "en" })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "ranged" }, kinds)
    end)

    it("R03 / R06. a skill-attack kill: on_attack_resolved says defender_defeated; the killer is credited", function()
        card_unit("at", "player1", { -12, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 0, 1, 0 }, RAIDER, 5)
        activate("at")
        local resolved, killer = nil, "unset"
        Events.on("on_attack_resolved", function(p)
            if p.attacker_id == "at" then
                resolved = p.defender_defeated
            end
        end, { source_id = "s76f2_r03" })
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "en" then
                killer = p.killer_id
            end
        end, { source_id = "s76f2_r06" })
        auto()
        local res = use("at", "Focused Blast", { "en" })
        assert.is_true(res.valid and res.defeated == true)
        assert.is_nil(State.units.en)
        assert.is_true(resolved, "R03")
        assert.are.equal("at", killer, "R06")
    end)

    it("R05. a skill attack's hit is noted (Fervor in melee: melee_hits)", function()
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        activate("si")
        auto()
        local res = use("si", "Fervor", { "en", 1 })
        assert.is_true(res.valid)
        assert.are.equal("hit", res.result_type)
        assert.are.equal(1, Actions.melee_hits_by("si", "en"))
    end)

    it("Q05. Focused Blast's +6 RNG cannot give a printed-null RNG a shot", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 0, 1, 6 }, RAIDER)
        local real = Combat.printed_stat_is_null
        Combat.printed_stat_is_null = function(uid, stat)
            if uid == "at" and stat == "rng" then
                return true
            end
            return real(uid, stat)
        end
        local kind = APSkills.skill_attack_type("at", "Focused Blast", "en")
        Combat.printed_stat_is_null = real
        assert.is_nil(kind)
    end)

    it("Q17. the slot skills' unit slots refuse a wrong-side unit at is_valid_target", function()
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("fr", "player1", { 2, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 0, 1, 2 }, RAIDER)
        assert.is_false(APSkills.is_valid_target("si", "Fervor", "fr"))
        assert.is_true(APSkills.is_valid_target("si", "Fervor", "en"))
        assert.is_false(APSkills.is_valid_target("si", "Soul Tithe", "en"))
        assert.is_true(APSkills.is_valid_target("si", "Soul Tithe", "fr"))
    end)

    it("Q20. Relocate's 'nearby' is 1in: a unit at rim 1.5 takes nothing", function()
        card_unit("bh", "player1", { -5, 1, 0 }, BEHEMOTH)
        card_unit("e1", "player2", { 8, 1, 0 }, RAIDER) -- rim 1.5 from (5, 0)
        activate("bh")
        auto()
        local res = use("bh", "Relocate", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(12, State.units.e1.health)
    end)

    it("L01. Relocate refuses a composed destination 12.5in away (no pull on this door)", function()
        card_unit("bh", "player1", { -5, 1, 0 }, BEHEMOTH)
        activate("bh")
        local res = use("bh", "Relocate", { { -5, 1, 12.5 } })
        assert.is_false(res.valid)
        assert.are.equal(0, State.units.bh.position[3])
    end)

    it("V21. Overrun refuses a composed destination 1in past SPD (no pull on this door)", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS)
        activate("ms")
        local res = use("ms", "Overrun", { { 9, 1, 0 } })
        assert.is_false(res.valid)
        assert.are.equal(0, State.units.ms.position[1])
    end)

    it("V26. Overrun cannot END on a unit", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS)
        card_unit("e1", "player2", { 4, 1, 0 }, RAIDER)
        activate("ms")
        local res = use("ms", "Overrun", { { 4, 1, 0 } })
        assert.is_false(res.valid)
        assert.are.equal(0, State.units.ms.position[1])
    end)

    for _, axis in ipairs({ { name = "x", i = 1, id = "V11" }, { name = "z", i = 3, id = "V10" } }) do
        it(axis.id .. ". a free hit that pushes the mover along " .. axis.name .. " interrupts Overrun", function()
            card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS)
            card_unit("adj", "player2", { -2, 1, 0 }, RAIDER)
            card_unit("e1", "player2", { 3, 1, 0 }, RAIDER) -- on the chord
            activate("ms")
            local real = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(_ret, tid, cb)
                local p = State.units[tid].position
                p[axis.i] = p[axis.i] + 1
                cb(nil)
            end
            local res = use("ms", "Overrun", { { 6, 1, 0 } })
            Combat.resolve_retaliation = real
            assert.is_true(res.interrupted == true)
            assert.are.equal(12, State.units.e1.health, "no move, no damage")
        end)
    end
end)

-- =========================================================================
describe("S76 F2 -- Overrun on a WALKER (a copied skill: the walker branch)", function()
    ---A Boneclaw Raider carrying a copied Overrun 2 (the Necrophage path); it
    ---walks (no Flying), SPD 6.
    local function walker()
        card_unit("wk", "player1", { -6, 1, 0 }, RAIDER, nil, { { name = "Overrun", level = 2 } })
        assert.is_false(Movement.is_flying("wk"), "fixture: a walker")
        activate("wk")
    end

    local function square(guid, cx, cz, half, kind, skills)
        local poly =
            { { cx - half, cz - half }, { cx + half, cz - half }, { cx + half, cz + half }, { cx - half, cz + half } }
        Terrain.register_terrain({
            guid = guid,
            card_name = "F2 Test Terrain",
            position = { cx, 0, cz },
            footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
            radius = half,
            regions = kind and { { kind = kind, polygon = poly } } or {},
            skills = skills or {},
        })
    end

    it("W1. V24: it passes over a unit on its chord (2 damage), not blocked by it", function()
        walker()
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER)
        local res = use("wk", "Overrun", { { 0, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(0, State.units.wk.position[1])
        assert.are.equal(10, State.units.e1.health)
    end)

    it("W2. V25: it passes over a husk, not blocked by it", function()
        walker()
        State.add_test_husk({ husk_id = "h1", position = { -3, 1, 0 } })
        local res = use("wk", "Overrun", { { 0, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(0, State.units.wk.position[1])
    end)

    it("W3. V22: a SHORT terrain region on the chord still blocks a walker", function()
        walker()
        square("sr", -3, 0, 0.5, "short")
        local res = use("wk", "Overrun", { { 0, 1, 0 } })
        assert.is_false(res.valid)
        assert.are.equal(-6, State.units.wk.position[1])
    end)

    it("W4. a TALL terrain region on the chord blocks a walker too", function()
        walker()
        square("tr", -3, 0, 0.5, "tall")
        local res = use("wk", "Overrun", { { 0, 1, 0 } })
        assert.is_false(res.valid)
        assert.are.equal(-6, State.units.wk.position[1])
    end)

    it("W5. V17: crossing Hazardous terrain ticks (on_move_resolved carries the PRE-move origin)", function()
        walker()
        square("hz", -3, 0, 1.0, nil, { { name = "Hazardous", level = 3 } })
        local res = use("wk", "Overrun", { { 0, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(0, State.units.wk.position[1])
        assert.are.equal(12 - 3, State.units.wk.health, "the crossing ticked")
    end)
end)
