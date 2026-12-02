-- S96: Overwatch's trigger band is the CARD TEXT -- "Whenever an enemy resolves
-- a move nearby or within RNG" (SKILL_DB, lua/cards.lua) -- not the hard-coded
-- 6" the template used to read at all three of its sites (the on_move_resolved
-- handler, the chain step _overwatch_next, and the queued entry's revalidate).
-- Owner ruling: the card text wins (phase_3h).
--
--   * nearby = within 1" (docs/reference/game_rules.md glossary);
--   * RNG is the holder's EFFECTIVE rng (Combat.effective_stat), so a modifier
--     raises or lowers the band;
--   * both are rim-to-rim (Movement.is_within -> Bridge.within_rim). With no
--     standee bound, each base reads the 0.75" fallback, so a RIM distance of
--     R inches is a CENTRE distance of R + 1.5.
--
-- The holder is the real CARD_DB row: Arcane Sentinel (RNG 10, the only
-- Overwatch carrier in the card data). The mover is a real Boneclaw Raider.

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
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local WATCHER = "Arcane Sentinel" -- Overwatch 2, RNG 10, no SPD
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light"
local BASES = 1.5 -- two 0.75" fallback radii: centre distance = rim + BASES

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
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.players.player1.deck = { HEAL, HEAL, HEAL, HEAL }
    State.players.player2.deck = { HEAL, HEAL, HEAL, HEAL }
end

local saved_print
local saved_resume
local resume_calls

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    _G.printToAll = function() end
    resume_calls = {}
    saved_resume = Phases._resume_after_move
    Phases._resume_after_move = function(owner)
        table.insert(resume_calls, owner)
    end
end)

after_each(function()
    Phases._resume_after_move = saved_resume
    _G.printToAll = saved_print
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name)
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
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---The Sentinel at the origin, the Raider `rim` inches away (rim-to-rim) on +x.
local function setup(rim)
    local holder = card_unit("watcher", "player1", { 0, 1, 0 }, WATCHER)
    local mover = card_unit("raider", "player2", { rim + BASES, 1, 0 }, RAIDER)
    return holder, mover
end

local function fire_move(mover)
    Events.fire("on_move_resolved", { unit_id = mover, destination = State.units[mover].position })
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

---Install an on_compute_stat modifier on the holder's rng.
local function set_rng(holder, fn)
    Events.on("on_compute_stat", function(p)
        if p.unit_id == holder and p.stat_name == "rng" then
            p.value = fn(p.value)
        end
    end, { source_id = "s96_rng_mod", priority = 3 })
end

describe("S96 Overwatch trigger band: nearby or within RNG", function()
    it("fixture: the real Arcane Sentinel prints Overwatch and RNG 10", function()
        local holder = setup(8)
        assert.are.equal(10, State.units[holder].stats.rng)
        assert.are.equal(10, Combat.effective_stat(holder, "rng"))
        assert.is_truthy(EffectRegistry.has_skill(holder, "Overwatch"))
        assert.is_true(math.abs(Bridge.rim_distance_inches("watcher", "raider") - 8) < 1e-6, "fixture: 8in rim")
    end)

    it("a mover ending 8in away (within RNG 10, beyond the old 6in) triggers", function()
        local _, mover = setup(8)
        fire_move(mover)
        assert.are.equal("overwatch", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    it("a mover ending 11in away (beyond RNG 10) does not trigger", function()
        local _, mover = setup(11)
        fire_move(mover)
        assert.is_nil(pending_type())
    end)

    it("a mover ending exactly at RNG (10in rim) triggers", function()
        local _, mover = setup(10)
        fire_move(mover)
        assert.are.equal("overwatch", pending_type())
    end)

    it("nearby (1in) triggers for a holder whose effective RNG is below nearby", function()
        local holder, mover = setup(0.8)
        set_rng(holder, function()
            return 0
        end)
        assert.are.equal(0, Combat.effective_stat(holder, "rng"), "precondition: rng lowered to 0")
        fire_move(mover)
        assert.are.equal("overwatch", pending_type())
    end)

    it("with effective RNG 0, a mover just beyond nearby (1.5in) does not trigger", function()
        local holder, mover = setup(1.5)
        set_rng(holder, function()
            return 0
        end)
        fire_move(mover)
        assert.is_nil(pending_type())
    end)

    it("a RAISED RNG is honoured: RNG 13 reaches a mover 12in away", function()
        local holder, mover = setup(12)
        set_rng(holder, function(v)
            return v + 3
        end)
        fire_move(mover)
        assert.are.equal("overwatch", pending_type())
    end)

    it("a LOWERED RNG is honoured: RNG 5 does not reach a mover 8in away", function()
        local holder, mover = setup(8)
        set_rng(holder, function(v)
            return v - 5
        end)
        assert.are.equal(5, Combat.effective_stat(holder, "rng"), "precondition: rng lowered to 5")
        fire_move(mover)
        assert.is_nil(pending_type(), "the printed 10 must not be read")
    end)

    it("the chain step (a second holder queued for the same move) uses the same band", function()
        -- Both Sentinels stand 8in rim from the Raider: the first prompts, the
        -- second queues; declining the first must raise the second through
        -- _overwatch_next's own range re-check.
        card_unit("watcher", "player1", { 0, 1, 0 }, WATCHER)
        card_unit("watcher2", "player1", { 19, 1, 0 }, WATCHER)
        local mover = card_unit("raider", "player2", { 9.5, 1, 0 }, RAIDER)
        assert.is_true(math.abs(Bridge.rim_distance_inches("watcher2", "raider") - 8) < 1e-6, "fixture: 8in rim")
        fire_move(mover)
        assert.are.equal("overwatch", pending_type())
        local first = State.pending_decision.unit_id
        State.resolve_decision({ overwatch = false })
        assert.are.equal("overwatch", pending_type(), "the second holder at 8in is offered too")
        assert.are_not.equal(first, State.pending_decision.unit_id)
        State.resolve_decision({ overwatch = false })
        assert.is_nil(pending_type())
        assert.are.equal(1, #resume_calls, "the mover resumes exactly once")
    end)

    it("a queued entry's revalidate keeps an 8in mover in the band", function()
        local _, mover = setup(8)
        State.set_pending_decision({ type = "s96_slot_holder", callback = function() end })
        fire_move(mover)
        assert.are.equal(1, #State._decision_queue, "precondition: Overwatch is queued, not live")
        State.resolve_decision(nil)
        assert.are.equal("overwatch", pending_type(), "promoted through revalidate, not dropped")
        State.resolve_decision({ overwatch = false })
        assert.are.equal(1, #resume_calls)
    end)

    it("a queued entry's revalidate drops it when the effective RNG no longer reaches", function()
        local holder, mover = setup(8)
        State.set_pending_decision({ type = "s96_slot_holder", callback = function() end })
        fire_move(mover)
        assert.are.equal(1, #State._decision_queue, "precondition: Overwatch is queued, not live")
        set_rng(holder, function(v)
            return v - 5
        end)
        State.resolve_decision(nil)
        assert.is_nil(pending_type(), "out of the band by promotion time: dropped")
        assert.are.equal(1, #resume_calls, "and the mover still resumes once")
    end)
end)
