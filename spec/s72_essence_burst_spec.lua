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
describe("S72 shared -- the per-cast record on the ResolutionStack frame", function()
    it("S2a. a spell heal under a spell frame records the unit once, in first-heal order", function()
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 2 })
        card_unit("a2", "player1", { 5, 1, 0 }, { health = 2 })
        local frame = { type = "spell", source_id = "X", context = { player_key = "player1", healed = {} } }
        ResolutionStack.push(frame)
        Combat.recover_health("a2", 1, { source = "spell" })
        Combat.recover_health("a1", 1, { source = "spell" })
        Combat.recover_health("a2", 1, { source = "spell" })
        ResolutionStack.pop()
        -- catches: no record at all; a duplicate per heal; a sorted list
        assert.are.same({ "a2", "a1" }, frame.context.healed)
    end)

    it("S2b. a skill-sourced heal under a spell frame is not recorded (source gate)", function()
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 2 })
        local frame = { type = "spell", source_id = "X", context = { player_key = "player1", healed = {} } }
        ResolutionStack.push(frame)
        Combat.recover_health("a1", 1, { source = "skill", skill_name = "Regeneration" })
        Combat.recover_health("a1", 1)
        ResolutionStack.pop()
        assert.are.same({}, frame.context.healed)
    end)

    it("S2c. a spell heal with no frame open records nothing and does not throw", function()
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 2 })
        assert.has_no.errors(function()
            Combat.recover_health("a1", 1, { source = "spell" })
        end)
        assert.are.equal(3, State.units.a1.health)
    end)

    it("S3. the channel emitter's on_spell_resolved carries the PRINTED cost and the healed ids", function()
        board()
        local payload = nil
        Events.on("on_spell_resolved", function(data)
            payload = data
        end, { source_id = "spec:s72_payload", priority = 4 })
        -- Spell Focus makes the CHARGE 1; the printed cost stays 2 (E1)
        State.current_activation.spell_focus_active = true
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.are.equal(19, State.players.player1.echo, "fixture: the discount charged 1")
        assert.is_not_nil(payload)
        -- catches: spell_cost unwritten; the charged cost passed instead of the printed one
        assert.are.equal(2, payload.spell_cost)
        assert.are.same({ "a1" }, payload.healed_ids)
    end)

    it("S3b. the frame is popped and no residue is left on the stack", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal(0, ResolutionStack.depth())
    end)
end)

-- =========================================================================
describe("S72 B1 -- Essence Burst", function()
    it("E-a. Healing Light on a damaged ally engaged with one enemy deals the printed cost (2)", function()
        board()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.are.equal(11, State.units.a1.health, "fixture: the heal landed")
        -- catches: the spell_cost field never written (the old handler read 0)
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E-a2. a discounted cast still bursts for the PRINTED cost (E1)", function()
        board()
        State.current_activation.spell_focus_active = true
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal(19, State.players.player1.echo, "fixture: charged 1")
        -- catches: the burst reading the charged cost (1)
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E-b. Rites of Healing 'multi' on three allies engaged with one enemy deals the cost ONCE", function()
        board()
        card_unit("a2", "player1", { 1.5, 1, 1.5 }, { health = 3 })
        card_unit("a3", "player1", { 1.5, 1, -1.5 }, { health = 3 })
        engage()
        assert.is_true(Engagement.is_engaged_with("a2", "e1"), "fixture")
        assert.is_true(Engagement.is_engaged_with("a3", "e1"), "fixture")
        hand("player1", "Rites of Healing")
        local got = cast("player1", "Rites of Healing", { "multi", "a1", "a2", "a3" })
        assert.is_true(got[1].valid)
        assert.are.equal(8, State.units.a3.health, "fixture: all three healed")
        -- catches: a per-heal listener (3 x 4 = 12 damage, e1 defeated)
        assert.is_not_nil(State.units.e1)
        assert.are.equal(8, State.units.e1.health)
    end)

    it("E-c. a Somber Surrender heal (a proactive swift) triggers for its printed cost (3)", function()
        board()
        card_unit("src", "player1", { -20, 1, 0 }, { health = 10 })
        hand("player1", "Somber Surrender")
        local got = cast("player1", "Somber Surrender", { "src", "a1", 3 })
        assert.is_true(got[1].valid)
        assert.are.equal(9, State.units.a1.health, "fixture: a1 recovered 3")
        assert.are.equal(7, State.units.src.health, "fixture: the sacrifice paid 3")
        -- catches: the untagged swift heal (no source = "spell", nothing recorded)
        assert.are.equal(9, State.units.e1.health)
    end)

    it("E-d. a Price of Devotion heal on a REACTIVE swift is attributed to the swift's own frame", function()
        -- Blue's Unmake (frame at the bottom) would kill v; Red answers Price of
        -- Devotion (frame on top). The heal belongs to Red's swift.
        card_unit("v", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        EffectRegistry.register_legacy("player1", "Ihreniv")
        engage()
        assert.is_true(Engagement.is_engaged_with("v", "e1"), "fixture")
        activate("e1")
        hand("player1", "Price of Devotion")
        hand("player2", "Unmake")
        local got = cast("player2", "Unmake", { "v" })
        assert.is_not_nil(State.pending_decision, "fixture: the lethal window is up")
        assert.are.equal("swift_reaction", State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.is_nil(State.units.friend, "fixture: the sacrifice was defeated")
        assert.are.equal(9, State.units.v.health, "fixture: v saved and healed 5")
        assert.are.equal(1, #got, "the Unmake cast completed")
        -- catches: recording on the BOTTOM frame (Blue's Unmake -- the caster
        -- gate then refuses it) and the untagged Price of Devotion heal
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E-e. the opponent's spell healing my unit does not trigger my Essence Burst", function()
        board({ active = "e1" })
        hand("player2", "Healing Light")
        local got = cast("player2", "Healing Light", { "a1" })
        assert.is_true(got[1].valid)
        assert.are.equal(11, State.units.a1.health, "fixture: Blue healed Red's a1")
        -- catches: the caster gate (data.player_key ~= player_key) dropped
        assert.are.equal(12, State.units.e1.health)
    end)

    it("E-f. a heal on a full-HP ally recovers nothing, so it does not trigger", function()
        board({ a1_health = 12 })
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.is_true(got[1].valid)
        -- catches: the record written above the `actual > 0` test
        assert.are.equal(12, State.units.e1.health)
    end)

    it("E-g. two candidates raise essence_burst at the owner's seat, and the answer picks", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        assert.is_true(Engagement.is_engaged_with("a1", "e2"), "fixture")
        local seen = seen_types()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal(0, #got, "the cast waits for the burst")
        local d = State.pending_decision
        assert.is_not_nil(d)
        assert.are.equal("essence_burst", d.type)
        assert.are.equal("player1", d.player_key)
        assert.are.same({ "e1", "e2" }, d.context.eligible)
        assert.are.equal(2, d.context.cost)
        assert.are.equal("Healing Light", d.context.card_name)
        assert.are.equal("e2", d.context.entries[2].name)
        State.resolve_decision({ card_name = "e2" })
        -- catches: auto-picking the first sorted whatever the answer
        assert.are.equal(10, State.units.e2.health)
        assert.are.equal(12, State.units.e1.health)
        assert.are.equal(1, #got, "the cast completed once")
        assert.are.equal(1, count_type(seen, "essence_burst"))
    end)

    it("E-h. a junk answer takes the first sorted, and the cast completes exactly once", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        assert.are.equal("essence_burst", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "a1" }) -- an ally, not a candidate
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(12, State.units.e2.health)
        assert.are.equal(1, #got)
    end)

    it("E-h2. an unrenderable prompt (on_refused) strikes the first sorted and completes once", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        State._on_pending_decision = function(d)
            if d.type == "essence_burst" then
                error("unrenderable in this spec")
            end
        end
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: on_refused missing (the drain hangs: got stays empty)
        assert.are.equal(1, #got)
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(12, State.units.e2.health)
    end)

    it("E-i. a lethal burst runs process_defeat BEFORE the cast's callback and credits no killer", function()
        board({ e1_health = 2 })
        local order = {}
        local killers = {}
        local real_defeat = Combat.process_defeat
        Combat.process_defeat = function(uid, killer_id, on_complete, opts)
            table.insert(order, "defeat:" .. tostring(uid))
            killers[uid] = killer_id == nil and "none" or killer_id
            return real_defeat(uid, killer_id, on_complete, opts)
        end
        hand("player1", "Healing Light")
        Spells.play_spell("player1", "Healing Light", { "a1" }, function()
            table.insert(order, "callback")
        end)
        Combat.process_defeat = real_defeat
        assert.is_nil(State.units.e1, "the burst killed e1")
        -- catches: the burst running after the tail; the healed ally credited (E7)
        assert.are.same({ "defeat:e1", "callback" }, order)
        assert.are.equal("none", killers.e1)
    end)

    it("E-j. a countered spell does nothing", function()
        board()
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window, ctx, on_done)
            if window == "spell_play" then
                local r = { responded = true, cancelled = true }
                if on_done then
                    on_done(r)
                    return nil
                end
                return r
            end
            return real(window, ctx, on_done)
        end
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        SpellsSwift.check_timing_window = real
        assert.is_true(got[1].cancelled, "fixture: countered")
        assert.are.equal(6, State.units.a1.health)
        assert.are.equal(12, State.units.e1.health)
    end)

    it("E-k. Spell Recall of Healing Light triggers (the recall pushes its own frame)", function()
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 6, extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        EffectRegistry.register_legacy("player1", "Ihreniv")
        engage()
        activate("a1")
        State.players.player1.discard = { "Healing Light" }
        local res = nil
        APSkills.use_skill("a1", "Spell Recall", { "Healing Light", "player1", { "a1" } }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "fixture: the recall resolved")
        assert.are.equal(11, State.units.a1.health, "fixture: the recalled heal landed")
        assert.are.equal(0, ResolutionStack.depth(), "the recall popped its frame")
        -- catches: no frame in the recall (the heal recorded nowhere)
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E-l. an ally pushed out of engagement before resolution is not a source (E6)", function()
        board()
        -- Something between the heal and the resolution separates a1 from e1.
        Events.on("on_health_recovered", function(data)
            if data.unit_id == "a1" then
                State.units.a1.position = { -30, 1, -30 }
                Engagement.update()
            end
        end, { source_id = "spec:s72_push_away", priority = 4 })
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.is_false(Engagement.is_engaged_with("a1", "e1"), "fixture: separated")
        -- catches: candidates evaluated per heal instead of at resolution
        assert.are.equal(12, State.units.e1.health)
    end)

    it("E-m. a bot owner is not asked: the first sorted enemy takes it", function()
        board()
        card_unit("e2", "player2", { -1.5, 1, 0 })
        engage()
        State.bot_players = { player1 = true }
        local seen = seen_types()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "a1" })
        -- catches: a prompt raised at a bot seat
        assert.are.equal(0, count_type(seen, "essence_burst"))
        assert.are.equal(1, #got)
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(12, State.units.e2.health)
    end)

    it("E-n. registered through the legacy card: Ihreniv grants Essence Burst on on_spell_resolved", function()
        EffectRegistry.register_legacy("player1", "Ihreniv")
        assert.is_truthy(Events._handlers_by_source["legacy:essence_burst:player1"])
    end)
end)

-- =========================================================================
describe("S72 U -- the essence_burst HUD prompt", function()
    local texts

    local function spy()
        texts = {}
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end

    it("U-e1. renders the cost and the spell, names no seat in the sentence, Auto resolves {auto=true}", function()
        spy()
        local ok = UI_Decision.show({
            type = "essence_burst",
            player_key = "player1",
            context = {
                card_name = "Healing Light",
                cost = 2,
                eligible = { "e1", "e2" },
                entries = { { label = UNIT, name = "e1" }, { label = UNIT, name = "e2" } },
            },
        })
        assert.is_true(ok)
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("ESSENCE BURST", 1, true), t)
        assert.is_truthy(t:find("2 damage", 1, true), t)
        assert.is_truthy(t:find("Healing Light", 1, true), t)
        assert.is_nil(t:find("Red:", 1, true))
        assert.is_nil(t:find("Player 1", 1, true))
        assert.are.equal("Auto", texts.enginePromptBtn1)
        local resolved
        State.pending_decision = {
            type = "essence_burst",
            player_key = "player1",
            callback = function(c)
                resolved = c
            end,
        }
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ auto = true }, resolved)
    end)

    it("U-e2. renders from an empty context (the in-TTS render sweep's payload)", function()
        spy()
        assert.is_true(UI_Decision.show({ type = "essence_burst", player_key = "player1", context = {} }))
    end)
end)
