-- S69 fix round, fixer B (adjudication.md ADJ-1, ADJ-6, ADJ-7, ADJ-9).
--
-- ADJ-1  "suffers N extra damage" amplifies a hit only when the hit still
--        deals damage after prevention: Frailty (Writhing Pain), Empower
--        Spell and Witchcraft all sit BELOW prevention in the
--        on_damage_about_to_be_dealt pipeline (prevention p2, empower /
--        witchcraft p3, frailty p4), so a fully prevented hit reached them at
--        0 and was raised back to 1 or 2.
-- ADJ-6  Reversion's "return it at the end of this activation" survives the
--        record being DROPPED (a reload in the no-activation gap, or the
--        activation ending without on_activation_end).
-- ADJ-7  An activation that ends through State.end_activation_if_active (a
--        defeat tail, return-to-hand, unravel) used to leave every
--        activation-scoped spell record live into the NEXT activation.
--        Spells.abandon_activation_effects is the records-only teardown a
--        reload already ran; a sub-activation ending must not run it.
-- ADJ-9  Thunderous Devastation's latch reads the LIVE record after the
--        State list was replaced (an undo / snapshot restore).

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
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    State.current_phase = "action"
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    _tts_mock.restore()
end)

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
        card_name = opts.card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function begin(id, last_player)
    State.activation_order = { last_player = last_player or "player2", player1_done = false, player2_done = false }
    Actions.begin_activation(id)
    assert.is_table(State.current_activation, "fixture: activation began")
    assert.are.equal(id, State.current_activation.unit_id)
end

local function stat(id, name)
    return Combat.effective_stat(id, name)
end

local function handlers(sid)
    local n = 0
    for _, list in pairs(Events._handlers) do
        for _, e in ipairs(list) do
            if e.source_id == sid then
                n = n + 1
            end
        end
    end
    return n
end

local function records()
    return State.activation_spell_effects
end

local function cast(player_key, card, targets)
    table.insert(State.players[player_key].hand, card)
    State.players[player_key].echo = 20
    local r = Spells.play_spell(player_key, card, targets)
    assert.is_true(r and r.valid, "fixture: cast " .. card .. " -> " .. tostring(r and r.reason))
end

local function swift(effect, card, targets, player_key)
    SpellsSwift._swift_resolvers[effect](Spells.DEFINITIONS[card], targets, player_key or "player1")
end

---A save/load into a fresh State with a fresh VM's handler set and VM list,
---then the records' rehydrate (spec/s69_activation_effects_spec.lua's model).
local function reload()
    local saved = State.serialize()
    local recorded = {}
    for _, r in ipairs(State.activation_spell_effects or {}) do
        table.insert(recorded, r.sid)
    end
    State.init()
    State.deserialize(saved)
    for _, sid in ipairs(recorded) do
        Events.off(sid)
    end
    Spells._activation_effects = {}
    Spells.rehydrate_activation_effects()
end

-- =========================================================================
describe("S69 fix B -- ADJ-1: extra damage needs damage to amplify", function()
    it("Writhing Pain: a hit a Ward fully prevents stays at 0", function()
        unit("C", "player1")
        unit("E", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Writhing Pain", { "E" })
        swift("prevent_damage", "Ward of Valcaris", { "E" }, "player2")
        Combat.apply_damage("E", 4)
        assert.are.equal(10, State.units.E.health)
    end)

    it("Writhing Pain: an unprevented hit still suffers +2 (4 -> 6)", function()
        unit("C", "player1")
        unit("E", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Writhing Pain", { "E" })
        Combat.apply_damage("E", 4)
        assert.are.equal(4, State.units.E.health)
    end)

    it("Writhing Pain: a partly prevented hit is amplified from what got through (7 - 5 + 2)", function()
        unit("C", "player1")
        unit("E", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Writhing Pain", { "E" })
        swift("prevent_damage", "Ward of Valcaris", { "E" }, "player2")
        Combat.apply_damage("E", 7)
        assert.are.equal(6, State.units.E.health)
    end)

    for _, skill in ipairs({ "Empower Spell", "Witchcraft" }) do
        it(skill .. ": a spell hit a Ward fully prevents stays at 0", function()
            unit("C", "player1", { skills = { { name = skill, level = 1 } } })
            unit("E", "player2", { position = { 3, 1, 0 } })
            begin("C")
            swift("prevent_damage", "Ward of Valcaris", { "E" }, "player2")
            Combat.apply_damage("E", 2, { source = "spell", source_unit_id = "C" })
            assert.are.equal(10, State.units.E.health)
        end)

        it(skill .. ": an unprevented spell hit still suffers +1 (2 -> 3)", function()
            unit("C", "player1", { skills = { { name = skill, level = 1 } } })
            unit("E", "player2", { position = { 3, 1, 0 } })
            begin("C")
            Combat.apply_damage("E", 2, { source = "spell", source_unit_id = "C" })
            assert.are.equal(7, State.units.E.health)
        end)
    end
end)

-- =========================================================================
describe("S69 fix B -- ADJ-6: Reversion's return survives a dropped record", function()
    local function seed()
        unit("C", "player1")
        unit("D", "player2", { position = { 6, 1, 0 } })
        begin("C")
        State.players.player1.discard = { "Forced March" }
        State.players.player1.hand = {}
        swift("reversion", "Reversion", { "Forced March", "player1" }, "player2")
        assert.are.equal("reversion", records()[1].kind)
    end

    it("a reload in the no-activation gap returns the card (the record is dropped, not lost)", function()
        seed()
        State.current_activation = nil -- the gap, without the S69 live teardown
        reload()
        assert.are.equal(0, #records())
        assert.are.same({ "Forced March" }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.discard)
    end)

    it("live: end_activation_if_active returns the card at that moment, and only once", function()
        seed()
        local sid = records()[1].sid
        State.end_activation_if_active("C", State.units.C)
        assert.are.same({ "Forced March" }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(0, handlers(sid))
        begin("D", "player1")
        Actions.end_activation()
        assert.are.same({ "Forced March" }, State.players.player1.hand, "not returned twice")
    end)

    it("the abandon hook is nil-safe: an unknown seat and a card no longer in discard", function()
        seed()
        records()[1].data.owner = "nobody"
        Spells.abandon_activation_effects()
        assert.are.same({}, State.players.player1.hand)
        seed()
        State.players.player1.discard = {}
        Spells.abandon_activation_effects()
        assert.are.same({}, State.players.player1.hand)
    end)
end)

-- =========================================================================
describe("S69 fix B -- ADJ-7: records end with the activation on every route", function()
    it("Forced March does not carry into the next activation after end_activation_if_active", function()
        unit("C", "player1")
        unit("T", "player1", { position = { 3, 1, 0 } })
        unit("D", "player2", { position = { 9, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        assert.are.equal(8, stat("T", "spd"), "fixture: buffed")
        local sid = records()[1].sid
        State.end_activation_if_active("C", State.units.C)
        assert.are.equal(0, #records())
        assert.are.equal(0, handlers(sid))
        assert.are.equal(0, #Spells._activation_effects)
        begin("D", "player1")
        assert.are.equal(5, stat("T", "spd"))
        assert.are.equal(0, #records())
    end)

    it("a non-matching unit id leaves the activation and its records alone", function()
        unit("C", "player1")
        unit("T", "player1", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        State.end_activation_if_active("T", State.units.T)
        assert.are.equal(8, stat("T", "spd"))
        assert.are.equal(1, #records())
    end)

    it("a Soul Tethering copy is ungranted at end_activation_if_active", function()
        local TEMP = "ally:soul_tether:Phasing"
        State.players.player1.legacy_card = "Soul Tethering"
        EffectRegistry.register_legacy("player1", "Soul Tethering")
        unit("act", "player1", { card_name = "Armored Revenant" })
        unit("ally", "player1", { position = { 4, 1, 0 }, card_name = "Disgraced Kinship" })
        State.players.player1.hand = { "Umberland Shade" }
        begin("act")
        assert.are.equal("soul_tethering", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "Umberland Shade" })
        State.resolve_decision({ card_name = "ally" })
        State.resolve_decision({ skill_name = "Phasing" })
        assert.are.equal(1, EffectRegistry.has_skill("ally", "Phasing"), "fixture: copied")
        State.end_activation_if_active("act", State.units.act)
        assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
        for _, s in ipairs(State.units.ally.skills or {}) do
            assert.are_not.equal(TEMP, type(s) == "table" and s.granted_by or nil)
        end
        for _, s in ipairs(Spells._activation_effects) do
            assert.are_not.equal(TEMP, s)
        end
        assert.are.equal(0, #records())
    end)

    it("a sub-activation ending does not drop the parent's records (the was_sub guard)", function()
        unit("C", "player1")
        unit("T", "player1", { position = { 3, 1, 0 } })
        unit("S", "player2", { position = { 9, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        assert.is_true(Actions.begin_sub_activation("S", 2, { controlled_by = "player2" }))
        State.end_activation_if_active("S", State.units.S)
        assert.is_nil(State.current_activation)
        -- Last Wail's finish() puts the live parent back.
        State.current_activation = Actions._saved_activation
        Actions._saved_activation = nil
        assert.are.equal(8, stat("T", "spd"))
        assert.are.equal(1, #records())
        assert.are.equal(1, handlers(records()[1].sid))
    end)

    describe("the Entrap restore hook (fixer A's Legacies.restore_entrap_on_abandon)", function()
        local saved = nil
        local calls = 0
        before_each(function()
            saved = Legacies.restore_entrap_on_abandon
            calls = 0
            Legacies.restore_entrap_on_abandon = function()
                calls = calls + 1
            end
        end)
        after_each(function()
            Legacies.restore_entrap_on_abandon = saved
        end)

        it("is called once, after the records are dropped, when an activation ends by this route", function()
            unit("C", "player1")
            unit("T", "player1", { position = { 3, 1, 0 } })
            begin("C")
            cast("player1", "Forced March", { "T" })
            local seen_records = nil
            Legacies.restore_entrap_on_abandon = function()
                calls = calls + 1
                seen_records = #State.activation_spell_effects
            end
            State.end_activation_if_active("C", State.units.C)
            assert.are.equal(1, calls)
            assert.are.equal(0, seen_records)
        end)

        it("is not called when a sub-activation ends, nor for a unit that is not the active one", function()
            unit("C", "player1")
            unit("S", "player2", { position = { 9, 1, 0 } })
            begin("C")
            State.end_activation_if_active("S", State.units.S)
            assert.are.equal(0, calls)
            assert.is_true(Actions.begin_sub_activation("S", 2, { controlled_by = "player2" }))
            State.end_activation_if_active("S", State.units.S)
            assert.are.equal(0, calls)
        end)

        it("is nil-guarded: no hook, no throw", function()
            Legacies.restore_entrap_on_abandon = nil
            unit("C", "player1")
            begin("C")
            assert.has_no.errors(function()
                State.end_activation_if_active("C", State.units.C)
            end)
            assert.is_nil(State.current_activation)
        end)
    end)

    describe("Spells.abandon_activation_effects", function()
        it("offs, forgets and abandons every record, and empties the list", function()
            unit("C", "player1")
            unit("T", "player1", { position = { 3, 1, 0 } })
            unit("E", "player2", { position = { 6, 1, 0 } })
            begin("C")
            cast("player1", "Forced March", { "T" })
            swift("prevent_damage", "Ward of Valcaris", { "E" }, "player2")
            assert.are.equal(2, #records(), "fixture: a channel record and a swift record")
            local a, b = records()[1].sid, records()[2].sid
            Spells.abandon_activation_effects()
            assert.are.equal(0, #records())
            assert.are.equal(0, handlers(a))
            assert.are.equal(0, handlers(b))
            assert.are.equal(0, #Spells._activation_effects)
        end)

        it("never throws: a non-table list, a malformed record, a throwing abandon hook", function()
            -- A number, not only a string: ipairs over a string does not throw
            -- under busted's Lua (strings index through their metatable).
            for _, junk in ipairs({ "junk", 5, true }) do
                State.activation_spell_effects = junk
                assert.has_no.errors(Spells.abandon_activation_effects)
                assert.are.same({}, State.activation_spell_effects)
            end
            Spells._effect_abandon["s69_fixb_probe"] = function()
                error("boom")
            end
            State.activation_spell_effects = { 7, { sid = 5 }, { kind = "s69_fixb_probe", sid = "x", data = {} } }
            assert.has_no.errors(Spells.abandon_activation_effects)
            Spells._effect_abandon["s69_fixb_probe"] = nil
            assert.are.same({}, State.activation_spell_effects)
        end)

        it("is the reload's no-activation branch (the rehydrate calls it)", function()
            local calls = 0
            local real = Spells.abandon_activation_effects
            Spells.abandon_activation_effects = function()
                calls = calls + 1
                return real()
            end
            State.current_activation = nil
            State.activation_spell_effects = {}
            local ok, err = pcall(Spells.rehydrate_activation_effects)
            Spells.abandon_activation_effects = real
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, calls)
        end)
    end)
end)

-- =========================================================================
describe("S69 fix B -- ADJ-9: Thunderous Devastation reads the live record", function()
    it("after the State list is replaced (snapshot restore), the spend lands on the live record", function()
        unit("A", "player1")
        unit("D", "player2", { position = { 1, 1, 0 }, max_health = 20 })
        begin("A")
        cast("player1", "Thunderous Devastation", { "A" })
        assert.are.equal("thunderous_devastation", records()[1].kind)
        State.restore_snapshot(State.snapshot())
        local p = {
            attacker_id = "A",
            target_id = "D",
            attack_type = "melee",
            result = { result_type = "graze", damage = 2 },
        }
        Events.fire("on_attack_result", p)
        assert.are.equal("hit", p.result.result_type)
        assert.is_true(records()[1].data.used)
    end)
end)
