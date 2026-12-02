-- S72 Stage B / register RP-11 + D-9: ESSENCE BURST, and the per-cast record it reads.
--
-- Printed (Ihreniv, SKILL_DB): "Whenever one or more allies you own recover
-- health from a spell you play, deal damage equal to that spell's cost to one
-- enemy engaged with one of those allies."
--
-- WHAT WAS WRONG. The handler listened to `on_health_recovered` and read
-- `data.spell_cost` -- a field NO emitter ever wrote (Combat.recover_health
-- fires {unit_id, amount, health, source}). So it never dealt damage in a real
-- game; the old legacies_spec examples fabricated the field. It also fired
-- once PER HEAL (Rites of Healing "multi" would have burst three times), and
-- the two swift heals (Somber Surrender, Price of Devotion) passed no source,
-- so they could never have counted.
--
-- THE SHARED MECHANISM (S1-S4). Each cast's ResolutionStack frame carries
-- `context.cost` (charged), `context.printed_cost` and `context.healed`;
-- Combat.recover_health records a spell-sourced heal on the TOP frame (the
-- resolving cast, a nested counter-swift included); each `on_spell_resolved`
-- emitter adds `spell_cost` (the PRINTED cost, ruling E1) and `healed_ids`.
-- Spell Recall pushes its own frame (it plays a spell).
--
-- Every example names the mutation it catches.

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    -- The burst's chain-back re-prompts the active seat when nothing else will
    -- (the Dreadful Command shape). The menu itself is not under test here.
    Phases._prompt_action = function() end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures: real CARD_DB units, real spells, the legacy by CARD name
-- =========================================================================

local UNIT = "Boneclaw Raider" -- 12 HP, Dash + Nimble: no reaction to a heal or a burst

---A unit built from its CARD_DB row (stats through the deploy mapper, the
---printed skills), registered the way deploy does.
local function card_unit(id, owner, pos, opts)
    opts = opts or {}
    local card_name = opts.card_name or UNIT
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
    Actions.begin_activation(uid)
end

local function engage()
    Engagement.update()
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

---Cast through the real door's entry point with a CPS callback.
local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

---The usual board: a1 (Red, damaged 6/12) engaged with e1 (Blue, 12/12),
---the legacy registered for Red, Red's a1 active, 20 echo each.
local function board(opts)
    opts = opts or {}
    card_unit("a1", "player1", { 0, 1, 0 }, { health = opts.a1_health or 6 })
    card_unit("e1", "player2", { 1.5, 1, 0 }, { health = opts.e1_health })
    card_unit("far", "player2", { 30, 1, 30 })
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    EffectRegistry.register_legacy("player1", "Ihreniv")
    engage()
    assert.is_true(Engagement.is_engaged_with("a1", "e1"), "fixture: a1 and e1 must be engaged")
    activate(opts.active or "a1")
end

local function seen_types()
    local seen = {}
    State._on_pending_decision = function(d)
        table.insert(seen, d)
    end
    return seen
end

local function count_type(seen, ty)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty then
            n = n + 1
        end
    end
    return n
end

-- =========================================================================
-- REVIEW LENS C probes: the examples the GREEN mutations say are missing.
-- =========================================================================
describe("S72 Stage B cover gaps (review lens C probes, lifted)", function()
    it("P1 (C14b). a lethal burst into a Persist bearer: the cast WAITS for the Persist answer", function()
        board({ e1_health = 2 })
        -- swap e1 for a real Persist bearer at 2 HP (Dead-at-Arms: Persist + Swarm)
        State.units.e1 = nil
        card_unit("e1", "player2", { 1.5, 1, 0 }, { card_name = "Dead-at-Arms", health = 2 })
        engage()
        assert.is_true(Engagement.is_engaged_with("a1", "e1"), "fixture")
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal("persist", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, #got, "the cast tail waits for the Persist answer")
        State.resolve_decision({ choice = "yes", persist = true, yes = true })
        assert.are.equal(1, #got)
    end)

    it("P2 (C03c). a DISCOUNTED Somber Surrender (proactive swift) bursts for the PRINTED 3", function()
        board()
        card_unit("src", "player1", { -20, 1, 0 }, { health = 10 })
        State.current_activation.spell_focus_active = true
        hand("player1", "Somber Surrender")
        local got = cast("player1", "Somber Surrender", { "src", "a1", 3 })
        assert.is_true(got[1].valid)
        assert.are.equal(18, State.players.player1.echo, "fixture: charged 2")
        assert.are.equal(9, State.units.e1.health)
    end)

    it("P3 (C03b). a DISCOUNTED Price of Devotion (reactive, own activation) bursts for the PRINTED 2", function()
        card_unit("act", "player1", { 30, 1, -30 }, { health = 12 })
        card_unit("v", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        EffectRegistry.register_legacy("player1", "Ihreniv")
        engage()
        assert.is_true(Engagement.is_engaged_with("v", "e1"), "fixture")
        activate("act")
        State.current_activation.spell_focus_active = true
        hand("player1", "Price of Devotion")
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.are.equal(19, State.players.player1.echo, "fixture: charged 1")
        assert.are.equal(10, State.units.e1.health)
    end)

    it("P6 (C12). a displaced essence_burst comes BACK (rescue_on_clobber) and the pick is honoured", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal("essence_burst", State.pending_decision and State.pending_decision.type)
        State.set_pending_decision({ type = "probe_displacer", player_key = "player2", callback = function() end })
        assert.are.equal(12, State.units.e1.health, "not struck by the displacement")
        State.resolve_decision({})
        assert.are.equal("essence_burst", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "e2" })
        assert.are.equal(10, State.units.e2.health)
        assert.are.equal(1, #got)
    end)

    it("P7 (C31). a QUEUED essence_burst whose candidates shrink to one is re-validated on promotion", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        -- the slot is busy when the burst is raised: it queues
        local cleared = false
        State.set_pending_decision({
            type = "probe_blocker",
            player_key = "player2",
            callback = function()
                cleared = true
            end,
        })
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal("probe_blocker", State.pending_decision.type)
        -- e1 leaves the board while the burst is queued
        State.units.e1 = nil
        Engagement.update()
        local e2_hp = State.units.e2.health
        State.resolve_decision({})
        assert.is_true(cleared)
        -- S72 (lens C drift): one candidate left at promotion is no longer a
        -- choice -- revalidate strikes it and consumes the entry, as the
        -- fire-time arm does. (Before the fix the prompt was raised with a
        -- one-entry list.)
        local d = State.pending_decision
        assert.is_not_equal("essence_burst", d and d.type, "no pick for a single candidate")
        assert.are.equal(e2_hp - 2, State.units.e2.health, "the lone candidate was struck")
        assert.are.equal(1, #got, "the cast completed")
    end)

    -- C29 (MAJOR cover, Fable): the `not e._defeating` candidate filter. A
    -- Death Throes bearer stays in State.units (engagement included) through its
    -- on_unit_defeated drain; its AoE is lethal to Red's engaged ally, Red
    -- answers Price of Devotion in the ally_lethal_damage window, the heal is
    -- recorded and the burst resolves while the dying bearer still stands --
    -- without the filter it is a candidate (the burst wasted on it when alone,
    -- or listed in the pick).
    it("P5 (C29). a Death Throes bearer dying mid-drain is never an Essence Burst candidate", function()
        board({ a1_health = 1 })
        card_unit("dt", "player2", { -1.5, 1, 0 }, {
            card_name = "Cursehost Boar",
            health = 1,
        })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 8 })
        engage()
        assert.is_true(Engagement.is_engaged_with("a1", "dt"), "fixture: a1 and the bearer engaged")
        assert.is_truthy(EffectRegistry.has_skill("dt", "Death Throes"), "fixture: the Boar's printed Death Throes")
        hand("player1", "Price of Devotion")
        local seen = seen_types()
        local e1_hp = State.units.e1.health
        Combat.apply_damage("dt", 5, { source = "attack" })
        Combat.process_defeat("dt", "a1", function() end)
        assert.are.equal(
            "swift_reaction",
            State.pending_decision and State.pending_decision.type,
            "the AoE is lethal to a1: the window"
        )
        assert.is_true(State.units.dt ~= nil and State.units.dt._defeating == true, "fixture: the bearer is mid-drain")
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "a1", "friend", 1 } })
        assert.are.equal(
            0,
            count_type(seen, "essence_burst"),
            "one live candidate (e1): no pick -- the dying bearer is not listed"
        )
        -- Death Throes hits every unit in reach, its own side included: e1 took
        -- the Boar's 3, then the burst's printed 2.
        assert.are.equal(e1_hp - 3 - 2, State.units.e1.health, "the burst struck e1 (after the AoE's 3)")
        assert.are.equal(6, State.units.a1.health, "a1: the lethal 3 prevented, 1 + 5")
        assert.is_nil(State.units.friend, "the friend was sacrificed")
        assert.is_nil(State.units.dt, "the bearer's defeat completed")
    end)

    it("P4 (C19). a junk soul_sacrifice answer pays echo; Griza is untouched", function()
        State.units = State.units or {}
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = "Griza, Lingering Wound" })
        card_unit("a1", "player1", { 10, 1, 10 }, { health = 4 })
        State.players.player1.echo = 5
        Engagement.update()
        activate("griza")
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ auto = true })
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("P8 (C17). an active Griza mid-defeat is never offered (unit pin)", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = "Griza, Lingering Wound" })
        activate("griza")
        assert.are.equal("griza", Spells.soul_sacrifice_unit("player1", 2), "fixture")
        State.units.griza._defeating = true
        assert.is_nil(Spells.soul_sacrifice_unit("player1", 2))
    end)

    it("P9 (C39). a CALLBACK-LESS cast that raised essence_burst chains back to the menu once", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        local menus = 0
        Phases._prompt_action = function()
            menus = menus + 1
        end
        hand("player1", "Healing Light")
        Spells.play_spell("player1", "Healing Light", { "a1" })
        assert.are.equal("essence_burst", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "e2" })
        assert.are.equal(10, State.units.e2.health)
        assert.are.equal(1, menus)
    end)

    -- S73 (verifier gap B34): P9's dead-activation arm. The answered burst kills
    -- a real Death Throes bearer (Cursehost Boar, range 3, 3 damage) whose AoE
    -- kills the ACTIVE caster -- the activation ends before `finish` runs, so the
    -- chain-back must hand the seat off (and must not re-prompt a dead flow).
    it("P9b (C39). the chain-back hands off once when the burst's Death Throes kills the active caster", function()
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 6 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        card_unit("dt", "player2", { -1.5, 1, 0 }, { card_name = "Cursehost Boar", health = 1 })
        card_unit("caster", "player1", { -1.5, 1, 2 }, { health = 2 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        EffectRegistry.register_legacy("player1", "Ihreniv")
        engage()
        assert.is_true(Engagement.is_engaged_with("a1", "e1"), "fixture: a1/e1 engaged")
        assert.is_true(Engagement.is_engaged_with("a1", "dt"), "fixture: a1/the Boar engaged")
        assert.is_truthy(EffectRegistry.has_skill("dt", "Death Throes"), "fixture: the Boar's printed Death Throes")
        activate("caster")
        local menus, handoffs = 0, {}
        Phases._prompt_action = function()
            menus = menus + 1
        end
        local real_after = Phases._action_after_activation
        finally(function()
            Phases._action_after_activation = real_after
        end)
        Phases._action_after_activation = function(owner)
            table.insert(handoffs, owner)
        end
        hand("player1", "Healing Light")
        Spells.play_spell("player1", "Healing Light", { "a1" })
        assert.are.equal("essence_burst", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "dt" })
        assert.is_nil(State.units.dt, "the burst killed the Boar")
        assert.is_nil(State.units.caster, "Death Throes killed the active caster")
        assert.is_nil(State.current_activation, "fixture: the activation ended inside the strike")
        -- catches: the dead-activation arm dropped (the seat freezes)
        assert.are.same({ "player1" }, handoffs)
        assert.are.equal(0, menus)
    end)

    -- S73 (verifier gap B28): `refuse_on_clobber` on soul_sacrifice. UNIT PIN --
    -- no seat path to a displacement of this prompt is known (review lens A
    -- B-m2); the raw set_pending_decision below stands in for one. Without the
    -- flag the displaced prompt is dropped silently: nothing paid, the cast's
    -- continuation never runs.
    it("P6b (unit pin). a DISPLACED soul_sacrifice pays echo and the cast completes once", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = "Griza, Lingering Wound" })
        card_unit("a1", "player1", { 10, 1, 10 }, { health = 4 })
        State.players.player1.echo = 5
        Engagement.update()
        activate("griza")
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal("soul_sacrifice", State.pending_decision and State.pending_decision.type)
        State.set_pending_decision({ type = "die_roll", player_key = "player2", callback = function() end })
        assert.are.equal(3, State.players.player1.echo, "the displaced prompt paid echo")
        assert.are.equal(14, State.units.griza.health)
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
    end)

    it("P10 (C22). the seam never raises over an occupied slot: it pays echo synchronously", function()
        card_unit("griza", "player1", { 0, 1, 0 }, { card_name = "Griza, Lingering Wound" })
        State.players.player1.echo = 5
        activate("griza")
        local held = { type = "probe_holder", player_key = "player2", callback = function() end }
        State.set_pending_decision(held)
        local paid = {}
        Spells.pay_cast_cost("player1", "Healing Light", 2, true, function(ok)
            table.insert(paid, ok)
        end)
        assert.are.same({ true }, paid)
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(held, State.pending_decision)
    end)
end)
