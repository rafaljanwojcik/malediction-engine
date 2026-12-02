-- S73 Stage A1: THE REPLAY SEAM (Mystic Reverberation's plumbing, mr-contract.md "The seam").
--
-- Kar-Mamok: "While this unit is exhausted, whenever you resolve a basic or
-- elite spell that affects this unit, you may repeat its effects on another
-- unit within 6 inches." This file pins the seam the listener (Stage B) will
-- stand on, NOT the listener:
--
--   1. every `on_spell_resolved` payload (the channel door, the reactive and
--      the proactive swift, Spell Recall) carries `effect`,
--      `dispatched_targets`, `trigger_context` and `affected`; the reactive
--      one gains `cancelled` (countered OR voided by Spell Immunity);
--   2. the G38 frame records `affected = { [uid] = { damage, healed } }`,
--      written by Combat.recover_health and at apply_damage's health write;
--   3. `Spells.slot_accepts` -- the picker's own filters, one copy;
--   4. `Spells.replay_effect` -- the resolver without the cast: no echo, no
--      on_spell_played, no counter window, no on_spell_resolved; its own
--      `spell_replay` frame; Spell Immunity on the substitute; `done` once;
--   5. `Phases._walk_target_slots` `opts.fixed`.
--
-- Real CARD_DB units and real Spells.DEFINITIONS entries throughout.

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
-- Fixtures
-- =========================================================================

local UNIT = "Boneclaw Raider" -- 12 HP, no reaction to a heal or a spell hit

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

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

---Every on_spell_resolved payload, in fire order.
local function capture_resolved()
    local payloads = {}
    Events.on("on_spell_resolved", function(d)
        table.insert(payloads, d)
    end, { source_id = "s73_probe_resolved" })
    return payloads
end

local function payload_for(payloads, card_name)
    for _, p in ipairs(payloads) do
        if p.card_name == card_name then
            return p
        end
    end
    return nil
end

local function count_event(name)
    local n = { value = 0 }
    Events.on(name, function()
        n.value = n.value + 1
    end, { source_id = "s73_probe_" .. name })
    return n
end

-- Kar-Mamok (Red, damaged) beside a Red ally, an engaged enemy, 20 echo each.
local function board()
    card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
    card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
    card_unit("e1", "player2", { 1.5, 1, 0 })
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    Engagement.update()
    activate("k")
end

-- =========================================================================
-- 1. The four on_spell_resolved emitters carry the seam fields
-- =========================================================================
describe("S73 seam: the on_spell_resolved payloads", function()
    it("P1. the CHANNEL door (Healing Light): effect, dispatched_targets, trigger_context nil, affected", function()
        board()
        hand("player1", "Healing Light")
        local payloads = capture_resolved()
        local got = cast("player1", "Healing Light", { "k" })
        assert.is_true(got[1] and got[1].valid)
        local p = payload_for(payloads, "Healing Light")
        assert.is_not_nil(p)
        assert.are.equal("heal", p.effect)
        assert.are.same({ "k" }, p.dispatched_targets)
        assert.is_nil(p.trigger_context)
        assert.is_table(p.affected)
        assert.are.equal(5, p.affected.k and p.affected.k.healed)
        assert.are.equal(0, p.affected.k and p.affected.k.damage)
        -- existing fields untouched
        assert.are.same({ "k" }, p.targets)
        assert.are.equal(2, p.spell_cost)
        assert.are.same({ "k" }, p.healed_ids)
        assert.is_false(p.cancelled)
    end)

    it("P2. the CHANNEL door records spell DAMAGE in `affected` (Forced March, the async arm)", function()
        board()
        hand("player1", "Forced March")
        local payloads = capture_resolved()
        cast("player1", "Forced March", { "e1" })
        local p = payload_for(payloads, "Forced March")
        assert.are.equal("damage_and_buff", p.effect)
        assert.are.same({ "e1" }, p.dispatched_targets)
        assert.are.equal(2, p.affected.e1 and p.affected.e1.damage)
        assert.are.equal(0, p.affected.e1 and p.affected.e1.healed)
        assert.is_nil(p.affected.k, "Kar-Mamok was not touched")
    end)

    it("P3. dispatched_targets is POST-immunity: an ally that ignores Healing Light is not in it", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        hand("player1", "Healing Light")
        local payloads = capture_resolved()
        cast("player1", "Healing Light", { "g" })
        assert.are.equal("spell_immunity", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ ignore = true })
        local p = payload_for(payloads, "Healing Light")
        assert.are.same({ "g" }, p.targets, "the ORIGINAL array still rides in `targets`")
        assert.are.same({}, p.dispatched_targets)
        assert.is_nil(p.affected.g)
    end)

    it("P4. the PROACTIVE swift (Somber Surrender): effect, dispatched_targets, trigger_context nil", function()
        board()
        card_unit("src", "player1", { -20, 1, 0 }, { health = 10 })
        hand("player1", "Somber Surrender")
        local payloads = capture_resolved()
        local got = cast("player1", "Somber Surrender", { "src", "a1", 3 })
        assert.is_true(got[1] and got[1].valid)
        local p = payload_for(payloads, "Somber Surrender")
        assert.are.equal("sacrifice_heal", p.effect)
        assert.are.same({ "src", "a1", 3 }, p.dispatched_targets)
        assert.is_nil(p.trigger_context)
        assert.are.equal(3, p.affected.a1 and p.affected.a1.healed)
        assert.is_false(p.cancelled)
    end)

    it("P4b. a PROACTIVE swift voided by Spell Immunity dispatched nothing (Somber Surrender)", function()
        board()
        card_unit("src", "player1", { -20, 1, 0 }, { health = 10 })
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        hand("player1", "Somber Surrender")
        local payloads = capture_resolved()
        cast("player1", "Somber Surrender", { "src", "g", 3 })
        assert.are.equal("spell_immunity", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ ignore = true })
        local p = payload_for(payloads, "Somber Surrender")
        assert.is_not_nil(p)
        assert.are.same({ "src", "g", 3 }, p.targets)
        assert.are.same({}, p.dispatched_targets)
        assert.are.same({}, p.affected)
    end)

    it("P5. the REACTIVE swift (Price of Devotion): trigger_context, effect, dispatched, cancelled=false", function()
        card_unit("act", "player1", { 30, 1, -30 }, { health = 12 })
        card_unit("v", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        Engagement.update()
        activate("act")
        hand("player1", "Price of Devotion")
        local payloads = capture_resolved()
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        local p = payload_for(payloads, "Price of Devotion")
        assert.is_not_nil(p)
        assert.is_true(p.reactive)
        assert.are.equal("price_of_devotion", p.effect)
        assert.are.same({ "v", "friend", 4 }, p.dispatched_targets)
        assert.is_table(p.trigger_context)
        assert.are.equal("v", p.trigger_context.target_id)
        assert.is_false(p.cancelled)
        assert.is_table(p.affected)
    end)

    it("P6. a COUNTERED reactive swift reports cancelled = true (Runefold Ward on Price of Devotion)", function()
        card_unit("act", "player1", { 30, 1, -30 }, { health = 12 })
        card_unit("v", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        Engagement.update()
        activate("act")
        hand("player1", "Price of Devotion")
        hand("player2", "Runefold Ward")
        local payloads = capture_resolved()
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        local d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type, "the counter window at Blue")
        assert.are.equal("player2", d.player_key)
        State.resolve_decision({ card_name = "Runefold Ward" })
        local p = payload_for(payloads, "Price of Devotion")
        assert.is_not_nil(p)
        assert.is_true(p.cancelled)
        assert.are.same({}, p.dispatched_targets, "a countered swift dispatched nothing")
    end)

    it("P7. a reactive swift VOIDED by Spell Immunity reports cancelled = true", function()
        card_unit("act", "player1", { 30, 1, -30 }, { health = 12 })
        card_unit("v", "player1", { 0, 1, 0 }, { card_name = "Gateway Guardian", health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 }, { health = 5 })
        card_unit("e1", "player2", { 1.5, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        Engagement.update()
        activate("act")
        hand("player1", "Price of Devotion")
        local payloads = capture_resolved()
        Combat.apply_damage("v", 20, { source = "spell" }, function() end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        assert.are.equal("spell_immunity", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ ignore = true })
        local p = payload_for(payloads, "Price of Devotion")
        assert.is_not_nil(p)
        assert.is_true(p.cancelled)
        assert.are.same({}, p.dispatched_targets)
    end)

    it("P8. Spell Recall (Healing Light out of the discard): effect, dispatched_targets, affected", function()
        card_unit("r", "player1", { 0, 1, 0 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
        State.players.player1.echo = 20
        State.players.player1.discard = { "Healing Light" }
        activate("r")
        local payloads = capture_resolved()
        APSkills.use_skill("r", "Spell Recall", { "Healing Light", "player1", { "a1" } }, function() end)
        local p = payload_for(payloads, "Healing Light")
        assert.is_not_nil(p)
        assert.are.equal("heal", p.effect)
        assert.are.same({ "a1" }, p.dispatched_targets)
        assert.is_nil(p.trigger_context)
        assert.are.equal(5, p.affected.a1 and p.affected.a1.healed)
    end)

    it("P8b. a recall VOIDED by Spell Immunity dispatched nothing", function()
        card_unit("r", "player1", { 0, 1, 0 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        State.players.player1.echo = 20
        State.players.player1.discard = { "Healing Light" }
        activate("r")
        local payloads = capture_resolved()
        APSkills.use_skill("r", "Spell Recall", { "Healing Light", "player1", { "g" } }, function() end)
        assert.are.equal("spell_immunity", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ ignore = true })
        local p = payload_for(payloads, "Healing Light")
        assert.is_not_nil(p)
        assert.are.same({ "g" }, p.targets)
        assert.are.same({}, p.dispatched_targets)
    end)
end)

-- =========================================================================
-- 2. The G38 frame record: `affected`
-- =========================================================================
describe("S73 seam: the frame's `affected` record", function()
    it("F1. recover_health and apply_damage write a spell-sourced heal / damage on the TOP cast frame", function()
        -- 10/12: a heal of 3 recovers only 2 -- the record is what was RECOVERED.
        card_unit("u", "player1", { 0, 1, 0 }, { health = 10 })
        local frame = {
            type = "spell",
            source_id = "Healing Light",
            context = Spells.cast_frame_context("player1", "Healing Light", 2),
        }
        ResolutionStack.push(frame)
        Combat.recover_health("u", 3, { source = "spell" })
        Combat.apply_damage("u", 2, { source = "spell" })
        Combat.apply_damage("u", 1, { source = "spell" })
        ResolutionStack.pop()
        -- S73 fix round (owner ruling, printed amounts): the record also carries
        -- what the spell ASKED for -- the 3-heal although 2 was recovered.
        assert.are.same({ damage = 3, healed = 2, requested_damage = 3, requested_heal = 3 }, frame.context.affected.u)
    end)

    it("F2. a NON-spell heal or damage is not recorded", function()
        card_unit("u", "player1", { 0, 1, 0 }, { health = 4 })
        local frame = {
            type = "spell",
            source_id = "Healing Light",
            context = Spells.cast_frame_context("player1", "Healing Light", 2),
        }
        ResolutionStack.push(frame)
        Combat.recover_health("u", 3, { source = "skill" })
        Combat.apply_damage("u", 2, { source = "attack" })
        ResolutionStack.pop()
        assert.is_nil(frame.context.affected.u)
    end)

    it("F3. fully PREVENTED damage records no DAMAGE -- only the request (the unit was struck)", function()
        card_unit("u", "player1", { 0, 1, 0 }, { health = 4 })
        local frame = {
            type = "spell",
            source_id = "Forced March",
            context = Spells.cast_frame_context("player1", "Forced March", 2),
        }
        ResolutionStack.push(frame)
        Events.on("on_damage_about_to_be_dealt", function(p)
            p.amount = 0
        end, { source_id = "s73_full_prevent", priority = 1 })
        Combat.apply_damage("u", 2, { source = "spell" })
        ResolutionStack.pop()
        -- S73 fix round: struck at the spell's 2, nothing landed.
        assert.are.equal(0, frame.context.affected.u.damage)
        assert.are.equal(2, frame.context.affected.u.requested_damage)
    end)
end)

-- =========================================================================
-- 3. Spells.slot_accepts -- the picker's filters, one copy
-- =========================================================================
describe("S73 seam: Spells.slot_accepts", function()
    it("S1. Healing Light: an ally yes, an enemy no", function()
        board()
        assert.is_true(Spells.slot_accepts("Healing Light", "player1", 1, "a1", {}))
        assert.is_false(Spells.slot_accepts("Healing Light", "player1", 1, "e1", {}))
    end)

    it("S2. Forced March (any unit): an enemy yes", function()
        board()
        assert.is_true(Spells.slot_accepts("Forced March", "player1", 1, "e1", {}))
        assert.is_true(Spells.slot_accepts("Forced March", "player1", 1, "a1", {}))
    end)

    it("S3. Trial of Stone slot 2 reads the PRIOR attacker: out of its melee no, in its melee yes", function()
        card_unit("k", "player1", { -10, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("ek", "player2", { -8.5, 1, 0 })
        card_unit("s", "player1", { 10, 1, 0 })
        card_unit("es", "player2", { 11.5, 1, 0 })
        Engagement.update()
        assert.is_true(Spells.slot_accepts("Trial of Stone", "player1", 2, "ek", { "k" }), "fixture: ek in k's melee")
        assert.is_false(Spells.slot_accepts("Trial of Stone", "player1", 2, "ek", { "s" }))
        assert.is_true(Spells.slot_accepts("Trial of Stone", "player1", 2, "es", { "s" }))
        assert.is_false(Spells.slot_accepts("Trial of Stone", "player1", 1, "ek", {}), "slot 1 is allies")
    end)

    it("S4. an unknown spell or a missing unit answers false, never throws", function()
        board()
        assert.is_false(Spells.slot_accepts("No Such Spell", "player1", 1, "a1", {}))
        assert.is_false(Spells.slot_accepts("Healing Light", "player1", 1, "ghost", {}))
    end)
end)

-- =========================================================================
-- 4. Spells.replay_effect -- the resolver without the cast
-- =========================================================================
describe("S73 seam: Spells.replay_effect", function()
    it("R1. Healing Light on a substitute: healed, no echo, no cast events, done once", function()
        board()
        local played = count_event("on_spell_played")
        local resolved = count_event("on_spell_resolved")
        local echo1, echo2 = State.players.player1.echo, State.players.player2.echo
        local calls = {}
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(9, State.units.a1.health)
        assert.are.equal(echo1, State.players.player1.echo)
        assert.are.equal(echo2, State.players.player2.echo)
        assert.are.equal(0, played.value)
        assert.are.equal(0, resolved.value)
        assert.are.equal(1, #calls)
        assert.is_true(calls[1].replayed)
        assert.are.equal(5, calls[1].affected.a1.healed)
        assert.are.equal(0, ResolutionStack.depth(), "the replay popped its own frame")
    end)

    it("R2. the replay's record does NOT leak into the parent cast's frame", function()
        board()
        local parent = {
            type = "spell",
            source_id = "Healing Light",
            context = Spells.cast_frame_context("player1", "Healing Light", 2),
        }
        ResolutionStack.push(parent)
        local seen_top = nil
        Events.on("on_health_recovered", function()
            seen_top = ResolutionStack.peek()
        end, { source_id = "s73_top_probe" })
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function() end,
        })
        assert.are.equal("spell_replay", seen_top and seen_top.type)
        assert.is_nil(parent.context.affected.a1)
        assert.are.same({}, parent.context.healed)
        assert.are.equal(parent, ResolutionStack.peek(), "the parent frame is untouched on the stack")
        ResolutionStack.pop()
    end)

    it("R3. a Spell-Immune substitute is ASKED, and ignoring voids the replay (done once, not healed)", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        local calls = {}
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "g" },
            substitute_id = "g",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        local d = State.pending_decision
        assert.are.equal("spell_immunity", d and d.type)
        assert.are.equal("g", d.context.target_id)
        assert.are.equal(0, #calls)
        State.resolve_decision({ ignore = true })
        assert.are.equal(5, State.units.g.health)
        assert.are.equal(1, #calls)
        assert.is_false(calls[1].replayed)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("R3b. with substitute_id the gate asks the SUBSTITUTE only: an immune defender is not re-asked", function()
        card_unit("s", "player1", { 10, 1, 0 })
        card_unit("gd", "player2", { 11.5, 1, 0 }, { card_name = "Gateway Guardian" })
        Engagement.update()
        Spells.replay_effect({
            card_name = "Trial of Stone",
            player_key = "player1",
            targets = { "s", "gd" },
            substitute_id = "s",
            done = function() end,
        })
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type)
    end)

    it("R4. Trial of Stone: async, the die prompts mid-resolve, done once only after the chain", function()
        card_unit("s", "player1", { 10, 1, 0 })
        card_unit("es", "player2", { 11.5, 1, 0 })
        Engagement.update()
        local calls = {}
        Spells.replay_effect({
            card_name = "Trial of Stone",
            player_key = "player1",
            targets = { "s", "es" },
            substitute_id = "s",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, #calls, "not done while the die is up")
        assert.are.equal("spell_replay", ResolutionStack.peek() and ResolutionStack.peek().type)
        State.resolve_decision(20)
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type, "the defender's die")
        assert.are.equal(0, #calls)
        State.resolve_decision(1)
        assert.are.equal(1, #calls)
        assert.is_true(calls[1].replayed)
        assert.is_true((calls[1].affected.es and calls[1].affected.es.damage or 0) > 0)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("R5. a damage arm suspended on Persist: done waits for the answer (Forced March)", function()
        card_unit("p", "player2", { 0, 1, 0 }, { card_name = "Dead-at-Arms", health = 2 })
        local calls = {}
        Spells.replay_effect({
            card_name = "Forced March",
            player_key = "player1",
            targets = { "p" },
            substitute_id = "p",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal("persist", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, #calls)
        State.resolve_decision({ choice = "yes", persist = true, yes = true })
        assert.are.equal(1, #calls)
    end)

    it("R6. an unknown or unimplemented spell completes done once, replayed = false", function()
        -- S78: Salvage, the unimplemented card this named, is built
        -- (effects/pack_spells_b.lua); a synthetic unimplemented def stands in.
        local fixture = "S78 Unimplemented Fixture"
        CARD_DB[fixture] = { name = fixture, card_type = "channel", echo_cost = 2, rank = "basic" }
        Spells.DEFINITIONS[fixture] = { spell_type = "channel", echo_cost = 2, effect = "unimplemented" }
        finally(function()
            CARD_DB[fixture] = nil
            Spells.DEFINITIONS[fixture] = nil
        end)
        local calls = {}
        Spells.replay_effect({
            card_name = fixture,
            player_key = "player1",
            targets = {},
            done = function(r)
                table.insert(calls, r)
            end,
        })
        Spells.replay_effect({
            card_name = "No Such Spell",
            player_key = "player1",
            targets = {},
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(2, #calls)
        assert.is_false(calls[1].replayed)
        assert.is_false(calls[2].replayed)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("R8. a resolver that completes AND returns nil still reaches done exactly once (the latch)", function()
        local original = Spells._resolvers["heal"]
        Spells._resolvers["heal"] = function(def, targets, pk, done)
            original(def, targets, pk, done)
            done()
        end
        finally(function()
            Spells._resolvers["heal"] = original
        end)
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        local calls = {}
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(1, #calls)
        assert.are.equal(9, State.units.a1.health)
    end)

    it("R7. a resolver that THROWS still completes done once and pops its frame", function()
        local original = Spells._resolvers["heal"]
        Spells._resolvers["heal"] = function()
            error("boom")
        end
        finally(function()
            Spells._resolvers["heal"] = original
        end)
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        local calls = {}
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(1, #calls)
        assert.is_false(calls[1].replayed)
        assert.are.equal(0, ResolutionStack.depth())
    end)
end)

-- =========================================================================
-- 5. Phases._walk_target_slots opts.fixed
-- =========================================================================
describe("S73 seam: _walk_target_slots opts.fixed", function()
    local function trample_board()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("s", "player1", { 0, 1, 4 }, { card_name = "Stitched Corpse" }) -- SPD 3
        card_unit("e1", "player2", { 10, 1, 10 })
        Engagement.update()
    end

    it("W1. Trample Through, slot 1 fixed: the position is ASKED for the fixed mover", function()
        trample_board()
        local out = {}
        Phases._walk_target_slots("player1", "Trample Through", Spells.DEFINITIONS["Trample Through"], {
            fixed = { [1] = "s" },
            on_targets = function(t)
                table.insert(out, t)
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
        })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_slot_position", d and d.type)
        assert.are.equal("s", d.context.unit_id, "the anchor is the FIXED mover")
        assert.are.equal(0, #out)
    end)

    it("W2. a destination legal for Kar-Mamok (SPD 6) but not the substitute (SPD 3) is REJECTED", function()
        trample_board()
        local out = {}
        Phases._walk_target_slots("player1", "Trample Through", Spells.DEFINITIONS["Trample Through"], {
            fixed = { [1] = "s" },
            on_targets = function(t)
                table.insert(out, t)
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
        })
        -- {4,1,0}: 4" from Kar-Mamok, 5.66" from the Corpse.
        State.resolve_decision({ destination = { 4, 1, 0 } })
        assert.are.equal(0, #out, "refused, not cast")
        assert.are.equal("action_select_spell_slot_position", State.pending_decision and State.pending_decision.type)
        -- {0,1,6}: 2" from the Corpse.
        State.resolve_decision({ destination = { 0, 1, 6 } })
        assert.are.equal(1, #out)
        assert.are.equal("s", out[1][1])
        assert.are.same({ 0, 1, 6 }, out[1][2])
    end)

    it("W3. an ILLEGAL fixed answer refuses the walk (an enemy in Trample Through's ally slot)", function()
        trample_board()
        local out = {}
        Phases._walk_target_slots("player1", "Trample Through", Spells.DEFINITIONS["Trample Through"], {
            fixed = { [1] = "e1" },
            on_targets = function(t)
                table.insert(out, t)
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
        })
        assert.are.same({ "cancel" }, out)
        assert.is_nil(State.pending_decision)
    end)

    it("W4. Trial of Stone, slot 1 fixed: slot 2 offers only enemies in the FIXED attacker's melee", function()
        card_unit("k", "player1", { -10, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("ek", "player2", { -8.5, 1, 0 })
        card_unit("s", "player1", { 10, 1, 0 })
        card_unit("es", "player2", { 11.5, 1, 0 })
        Engagement.update()
        local out = {}
        Phases._walk_target_slots("player1", "Trial of Stone", Spells.DEFINITIONS["Trial of Stone"], {
            fixed = { [1] = "s" },
            on_targets = function(t)
                table.insert(out, t)
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
        })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d and d.type)
        local ids = {}
        for _, t in ipairs(d.context.valid_targets) do
            table.insert(ids, t.unit_id)
        end
        assert.are.same({ "es" }, ids)
        State.resolve_decision({ target_id = "es" })
        assert.are.same({ { "s", "es" } }, out)
    end)

    it(
        "W6. a LATER slot fixed is validated by ITS filter against the earlier answers (Trial of Stone slot 2)",
        function()
            card_unit("k", "player1", { -10, 1, 0 }, { card_name = "Kar-Mamok" })
            card_unit("ek", "player2", { -8.5, 1, 0 })
            card_unit("s", "player1", { 10, 1, 0 })
            card_unit("es", "player2", { 11.5, 1, 0 })
            Engagement.update()
            local function walk(defender)
                local out = {}
                Phases._walk_target_slots("player1", "Trial of Stone", Spells.DEFINITIONS["Trial of Stone"], {
                    fixed = { [2] = defender },
                    on_targets = function(t)
                        table.insert(out, t)
                    end,
                    on_cancel = function()
                        table.insert(out, "cancel")
                    end,
                })
                assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ target_id = "s" })
                return out
            end
            assert.are.same({ { "s", "es" } }, walk("es"), "es is in s's melee: accepted, not asked")
            assert.is_nil(State.pending_decision)
            assert.are.same({ "cancel" }, walk("ek"), "ek is out of s's melee: the walk is refused")
        end
    )

    it("W7. a fixed POSITION runs the slot's position_filter against the fixed mover", function()
        trample_board()
        local function walk(dest)
            local out = {}
            Phases._walk_target_slots("player1", "Trample Through", Spells.DEFINITIONS["Trample Through"], {
                fixed = { [1] = "s", [2] = dest },
                on_targets = function(t)
                    table.insert(out, t)
                end,
                on_cancel = function()
                    table.insert(out, "cancel")
                end,
            })
            return out
        end
        assert.are.same({ "cancel" }, walk({ 4, 1, 0 }), "5.66 inches: past the Corpse's SPD 3")
        assert.are.same({ { "s", { 0, 1, 6 } } }, walk({ 0, 1, 6 }))
        assert.is_nil(State.pending_decision, "nothing was asked")
    end)

    it("W5. no `fixed`: the walk is unchanged (slot 1 is asked)", function()
        trample_board()
        Phases._walk_target_slots("player1", "Trample Through", Spells.DEFINITIONS["Trample Through"], {
            on_targets = function() end,
            on_cancel = function() end,
        })
        assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
    end)
end)
