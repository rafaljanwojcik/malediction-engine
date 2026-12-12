-- S69 S1 (register row D-23): activation-scoped spell effects survive a
-- save/load.
--
-- Until S69 every "during this activation" spell effect was a closure handed
-- to Events.on by its resolver, tracked only by source id in the VM-only list
-- Spells._activation_effects. A TTS save/load rebuilds the VM: the closures
-- are gone, and EffectRegistry.rehydrate_after_load replays unit skills,
-- legacies and relics -- never these. A live activation silently lost its
-- Forced March, its Ward, its Rites latch.
--
-- The fix: each effect is a plain JSON-safe record in
-- State.activation_spell_effects ({kind, sid, data}), armed through
-- Spells.arm_activation_effect, rebuilt by Spells._effect_builders[kind], and
-- re-armed after a load by Spells.rehydrate_activation_effects (S3 calls it
-- from Flow.settle_logical). Every mutable latch lives on the record.
--
-- RELOAD MODEL. The mock's JSON does not round-trip tables (contract G9), so
-- a reload here is State.serialize() -> a strict JSON-safety check of the
-- record list -> State.init() -> State.deserialize(saved), then the fresh VM is
-- simulated by removing every handler the records registered and emptying
-- Spells._activation_effects, then Spells.rehydrate_activation_effects().
--
-- The eight kinds (brief census, verified): damage_and_buff (Forced March,
-- Brutal Outburst), apply_frailty (Writhing Pain), rites_of_might,
-- thunderous_devastation, prevent_damage (Ward of Valcaris, Shield of
-- Andravos), floor_health (Diehard), resonant_guard, reversion.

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
        skills = {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function begin(id)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Actions.begin_activation(id)
    assert.is_table(State.current_activation, "fixture: activation began")
end

local function stat(id, name, ctx)
    return Combat.effective_stat(id, name, ctx)
end

---How many live handlers (any event) carry `sid`.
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

local function count(list, v)
    local n = 0
    for _, x in ipairs(list) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

local function records()
    return State.activation_spell_effects
end

local function sids()
    local out = {}
    for i, r in ipairs(State.activation_spell_effects) do
        out[i] = r.sid
    end
    return out
end

---First strict-JSON violation in `v` (functions, non-string/int keys,
---sparse arrays, non-finite numbers), or nil.
local function json_violation(v, path)
    local t = type(v)
    if t == "function" or t == "userdata" or t == "thread" then
        return path .. " is a " .. t
    end
    if t == "number" and (v ~= v or v == math.huge or v == -math.huge) then
        return path .. " is non-finite"
    end
    if t ~= "table" then
        return nil
    end
    local n_num, n_str, max_i = 0, 0, 0
    for k, val in pairs(v) do
        if type(k) == "number" then
            if k ~= math.floor(k) or k < 1 then
                return path .. " has key " .. tostring(k)
            end
            n_num = n_num + 1
            max_i = math.max(max_i, k)
        elseif type(k) == "string" then
            n_str = n_str + 1
        else
            return path .. " has a " .. type(k) .. " key"
        end
        local bad = json_violation(val, path .. "." .. tostring(k))
        if bad then
            return bad
        end
    end
    if n_num > 0 and n_str > 0 then
        return path .. " mixes array and object keys"
    end
    if n_num ~= max_i then
        return path .. " is sparse"
    end
    return nil
end

---Save, load into a fresh State, simulate a fresh VM (no handler under any
---recorded sid, empty VM list), then rehydrate.
---@param after_load function|nil runs after deserialize, before rehydrate
local function reload(after_load)
    local saved = State.serialize()
    assert.is_nil(json_violation(saved.activation_spell_effects, "activation_spell_effects"))
    local recorded = {}
    for _, r in ipairs(State.activation_spell_effects or {}) do
        table.insert(recorded, r.sid)
    end
    for _, sid in ipairs(Spells._activation_effects) do
        table.insert(recorded, sid)
    end
    State.init()
    State.deserialize(saved)
    for _, sid in ipairs(recorded) do
        Events.off(sid)
    end
    Spells._activation_effects = {}
    if after_load then
        after_load()
    end
    Spells.rehydrate_activation_effects()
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

---Both lists empty and no handler left for any of `gone`.
local function assert_torn_down(gone)
    assert.are.equal(0, #records(), "State list emptied")
    assert.are.equal(0, #Spells._activation_effects, "VM list emptied")
    for _, sid in ipairs(gone) do
        assert.are.equal(0, handlers(sid), "no handler left under " .. sid)
    end
end

-- =========================================================================
describe("S69 activation spell effects", function()
    -- ---------------------------------------------------------------------
    describe("K1 damage_and_buff (Forced March)", function()
        it("live: +3 spd while live, a record in both lists, torn down at activation end", function()
            unit("C", "player1")
            unit("T", "player2", { position = { 3, 1, 0 } })
            begin("C")
            cast("player1", "Forced March", { "T" })
            assert.are.equal(8, stat("T", "spd"))
            assert.are.equal(1, #records())
            local rec = records()[1]
            assert.are.equal("damage_and_buff", rec.kind)
            assert.are.equal("T", rec.data.target_id)
            assert.are.equal(1, count(Spells._activation_effects, rec.sid))
            assert.are.equal(1, handlers(rec.sid))
            Actions.end_activation()
            assert.are.equal(5, stat("T", "spd"))
            assert_torn_down({ rec.sid })
        end)

        it("reload: the buff is rebuilt", function()
            unit("C", "player1")
            unit("T", "player2", { position = { 3, 1, 0 } })
            begin("C")
            cast("player1", "Forced March", { "T" })
            reload()
            assert.are.equal(8, stat("T", "spd"))
            assert.are.equal(1, #records())
            assert.are.equal(1, handlers(records()[1].sid))
            assert.are.equal(1, count(Spells._activation_effects, records()[1].sid))
            Actions.end_activation()
            assert.are.equal(5, stat("T", "spd"))
        end)

        it("G1: two casts keep distinct sids and still apply once, live and after a reload", function()
            unit("C", "player1")
            unit("T", "player2", { position = { 3, 1, 0 }, max_health = 20, health = 20 })
            begin("C")
            cast("player1", "Forced March", { "T" })
            EffectRegistry.grant_skill("C", { source_id = "dual", skill_name = "Dual Spell", level = 1 })
            cast("player1", "Forced March", { "T" })
            assert.are.equal(2, #records())
            assert.are_not.equal(records()[1].sid, records()[2].sid)
            assert.are.equal(8, stat("T", "spd"), "the same spell's buff applies once")
            reload()
            assert.are.equal(2, #records())
            assert.are.equal(8, stat("T", "spd"), "still once after a reload")
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K2 apply_frailty (Writhing Pain)", function()
        it("live: +2 damage, torn down at activation end", function()
            unit("C", "player1")
            unit("E", "player2", { position = { 3, 1, 0 } })
            begin("C")
            cast("player1", "Writhing Pain", { "E" })
            local sid = records()[1].sid
            assert.are.equal("apply_frailty", records()[1].kind)
            Combat.apply_damage("E", 1)
            assert.are.equal(7, State.units.E.health)
            Actions.end_activation()
            assert_torn_down({ sid })
            Combat.apply_damage("E", 1)
            assert.are.equal(6, State.units.E.health)
        end)

        it("amplifies BEFORE a Diehard floor caps (priority 4 < 5), live and after a reload", function()
            unit("C", "player1")
            unit("E", "player2", { position = { 3, 1, 0 }, health = 5 })
            begin("C")
            cast("player1", "Writhing Pain", { "E" })
            swift("floor_health", "Diehard", { "E" }, "player2")
            Combat.apply_damage("E", 3)
            assert.are.equal(1, State.units.E.health, "3 + 2 = 5, capped to leave 1")
            State.units.E.health = 5
            reload()
            Combat.apply_damage("E", 3)
            assert.are.equal(1, State.units.E.health)
        end)

        it("reload: the amplification is rebuilt", function()
            unit("C", "player1")
            unit("E", "player2", { position = { 3, 1, 0 } })
            begin("C")
            cast("player1", "Writhing Pain", { "E" })
            reload()
            Combat.apply_damage("E", 1)
            assert.are.equal(7, State.units.E.health)
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K3 rites_of_might", function()
        local function seed()
            unit("C", "player1")
            unit("E", "player2", { position = { 1, 1, 0 } })
            Engagement.update()
            begin("C")
            cast("player1", "Rites of Might", { "C" })
            assert.are.equal("rites_of_might", records()[1].kind)
            assert.are.equal(1, records()[1].data.engaged_count, "fixture: one engaged ally")
        end

        it("live: a preview leaves the latch up, the first real read spends it", function()
            seed()
            assert.are.equal(1, stat("C", "bonus_damage", { preview = true }))
            assert.are.equal(1, stat("C", "bonus_damage"))
            assert.is_true(records()[1].data.used, "the latch lives on the record")
            assert.are.equal(0, stat("C", "bonus_damage"))
            local sid = records()[1].sid
            Actions.end_activation()
            assert_torn_down({ sid })
        end)

        it("reload: an unspent latch is still live", function()
            seed()
            reload()
            assert.are.equal(1, stat("C", "bonus_damage"))
            assert.are.equal(0, stat("C", "bonus_damage"))
        end)

        it("reload: a latch spent before the save stays spent", function()
            seed()
            assert.are.equal(1, stat("C", "bonus_damage"))
            reload()
            assert.are.equal(0, stat("C", "bonus_damage"))
        end)

        it(
            "the handler writes the LIVE record, even after State's list was replaced (undo / snapshot restore)",
            function()
                seed()
                State.restore_snapshot(State.snapshot())
                assert.are.equal(1, stat("C", "bonus_damage"))
                assert.is_true(records()[1].data.used, "the spend reached the record a save would write")
            end
        )
    end)

    -- ---------------------------------------------------------------------
    describe("K4 thunderous_devastation", function()
        local function seed()
            unit("A", "player1")
            unit("D", "player2", { position = { 1, 1, 0 }, max_health = 20 })
            begin("A")
            cast("player1", "Thunderous Devastation", { "A" })
            assert.are.equal("thunderous_devastation", records()[1].kind)
        end

        local function graze()
            local p = {
                attacker_id = "A",
                target_id = "D",
                attack_type = "melee",
                result = { result_type = "graze", damage = 2 },
            }
            Events.fire("on_attack_result", p)
            return p.result.result_type
        end

        it("live: two handlers under one sid, owned and described; consumed once", function()
            seed()
            local sid = records()[1].sid
            assert.are.equal(2, handlers(sid))
            for _, ev in ipairs({ "on_attack_result", "on_attack_resolved" }) do
                for _, e in ipairs(Events._handlers[ev]) do
                    if e.source_id == sid then
                        assert.are.equal("player1", e.owner)
                        assert.are.equal("Thunderous Devastation", e.description)
                        assert.are.equal(3, e.priority)
                    end
                end
            end
            assert.are.equal("hit", graze())
            assert.is_true(records()[1].data.used)
            assert.are.equal("graze", graze(), "consumed")
            Actions.end_activation()
            assert_torn_down({ sid })
        end)

        it("reload: an unconsumed buff still upgrades", function()
            seed()
            reload()
            assert.are.equal(2, handlers(records()[1].sid))
            assert.are.equal("hit", graze())
            assert.are.equal("graze", graze())
        end)

        it("reload: a buff consumed before the save stays consumed", function()
            seed()
            assert.are.equal("hit", graze())
            reload()
            assert.are.equal("graze", graze())
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K5 prevent_damage (Ward of Valcaris)", function()
        it("live: prevents once, then removes its own record and sid", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
            begin("C")
            swift("prevent_damage", "Ward of Valcaris", { "ally" })
            local sid = records()[1].sid
            assert.are.equal("prevent_damage", records()[1].kind)
            assert.are.equal(1, count(Spells._activation_effects, sid))
            Combat.apply_damage("ally", 3)
            assert.are.equal(20, State.units.ally.health)
            assert_torn_down({ sid })
            Combat.apply_damage("ally", 3)
            assert.are.equal(17, State.units.ally.health)
        end)

        it("reload: still prevents once", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
            begin("C")
            swift("prevent_damage", "Ward of Valcaris", { "ally" })
            reload()
            Combat.apply_damage("ally", 8)
            assert.are.equal(17, State.units.ally.health)
            assert.are.equal(0, #records())
        end)

        it("duplicates: two Wards of one amount get distinct sids and both survive a reload", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
            begin("C")
            swift("prevent_damage", "Ward of Valcaris", { "ally" })
            swift("prevent_damage", "Ward of Valcaris", { "ally" })
            local s = sids()
            assert.are.equal(2, #s)
            assert.are_not.equal(s[1], s[2])
            reload()
            assert.are.equal(1, handlers(s[1]))
            assert.are.equal(1, handlers(s[2]))
            -- Both fire on the next damage to the ally (one Events.fire pass) --
            -- the pre-S69 semantics, unchanged: 12 - 5 - 5 = 2 taken.
            Combat.apply_damage("ally", 12)
            assert.are.equal(18, State.units.ally.health)
            assert_torn_down(s)
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K6 floor_health (Diehard)", function()
        it("live: holds at 1 across hits, torn down at activation end", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, health = 5 })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            local sid = records()[1].sid
            Combat.apply_damage("ally", 10)
            assert.are.equal(1, State.units.ally.health)
            Combat.apply_damage("ally", 10)
            assert.are.equal(1, State.units.ally.health)
            Actions.end_activation()
            assert_torn_down({ sid })
        end)

        it("reload: the floor is rebuilt", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, health = 5 })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            reload()
            Combat.apply_damage("ally", 10)
            assert.are.equal(1, State.units.ally.health)
        end)

        it("duplicates: two Diehards on one ally get distinct sids, one handler each after a reload", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, health = 5 })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            swift("floor_health", "Diehard", { "ally" })
            local s = sids()
            assert.are_not.equal(s[1], s[2])
            reload()
            reload()
            assert.are.equal(1, handlers(s[1]))
            assert.are.equal(1, handlers(s[2]))
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K7 resonant_guard", function()
        local function seed()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
            begin("C")
            State.players.player1.discard = { "Ward of Valcaris", "Diehard" }
            State.players.player1.echo = 0
            swift("resonant_guard", "Resonant Guard", { "ally" }, "player1")
            assert.are.equal(2, State.players.player1.echo, "fixture: X = 2 echo gained")
            assert.are.equal("resonant_guard", records()[1].kind)
            assert.are.equal(2, records()[1].data.spell_count)
        end

        it("live: prevents X once, then removes its own record", function()
            seed()
            local sid = records()[1].sid
            Combat.apply_damage("ally", 3)
            assert.are.equal(19, State.units.ally.health)
            assert_torn_down({ sid })
            Combat.apply_damage("ally", 3)
            assert.are.equal(16, State.units.ally.health)
        end)

        it("reload: still prevents X once", function()
            seed()
            reload()
            assert.are.equal(2, State.players.player1.echo, "the echo gain is State, not re-applied")
            Combat.apply_damage("ally", 3)
            assert.are.equal(19, State.units.ally.health)
            assert.are.equal(0, #records())
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("K8 reversion", function()
        local function seed()
            unit("C", "player1")
            begin("C")
            State.players.player1.discard = { "Forced March" }
            State.players.player1.hand = {}
            swift("reversion", "Reversion", { "Forced March", "player1" }, "player2")
            assert.are.equal("reversion", records()[1].kind)
        end

        it("live: the card returns to hand at activation end, and both lists are empty after", function()
            seed()
            local sid = records()[1].sid
            assert.are.equal(1, count(Spells._activation_effects, sid))
            Actions.end_activation()
            assert.are.same({ "Forced March" }, State.players.player1.hand)
            assert.are.same({}, State.players.player1.discard)
            assert_torn_down({ sid })
        end)

        it("order: Reversion (priority 3) sorts before the spells cleanup (priority 4)", function()
            seed()
            local sid = records()[1].sid
            local pos_rev, pos_clean = nil, nil
            for i, e in ipairs(Events._sorted_handlers("on_activation_end")) do
                if e.source_id == sid then
                    pos_rev = i
                elseif e.source_id == "spells_cleanup" then
                    pos_clean = i
                end
            end
            assert.is_number(pos_rev)
            assert.is_number(pos_clean)
            assert.is_true(pos_rev < pos_clean)
        end)

        it("Reversion tears its own record down when it fires, before the cleanup runs", function()
            seed()
            local sid = records()[1].sid
            local seen = nil
            Events.on("on_activation_end", function()
                seen = { records = #State.activation_spell_effects, listed = count(Spells._activation_effects, sid) }
            end, { source_id = "s69_probe", priority = 3.5 })
            Actions.end_activation()
            Events.off("s69_probe")
            assert.are.same({ records = 0, listed = 0 }, seen)
            assert.are.same({ "Forced March" }, State.players.player1.hand)
        end)

        it("reload: the card still returns at activation end", function()
            seed()
            reload()
            assert.are.equal(1, #records())
            Actions.end_activation()
            assert.are.same({ "Forced March" }, State.players.player1.hand)
            assert.are.equal(0, #records())
        end)
    end)

    -- ---------------------------------------------------------------------
    describe("rehydrate edges", function()
        it("no live activation at rehydrate: the list is cleared and nothing is registered", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            local sid = records()[1].sid
            reload(function()
                State.current_activation = nil
            end)
            assert.are.equal(0, #records())
            assert.are.equal(0, handlers(sid))
            assert.are.equal(0, #Spells._activation_effects)
        end)

        it("target gone: the record is dropped", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            swift("prevent_damage", "Ward of Valcaris", { "C" })
            local s = sids()
            reload(function()
                State.units.ally = nil
            end)
            assert.are.same({ s[2] }, sids())
            assert.are.equal(0, handlers(s[1]))
            assert.are.equal(1, handlers(s[2]))
            assert.are.equal(0, count(Spells._activation_effects, s[1]))
        end)

        it("double rehydrate: one handler set per record, one VM-list entry each", function()
            unit("A", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("A")
            cast("player1", "Thunderous Devastation", { "A" })
            swift("prevent_damage", "Ward of Valcaris", { "ally" })
            local s = sids()
            reload()
            Spells.rehydrate_activation_effects()
            assert.are.equal(2, handlers(s[1]), "TD: H1 + H2 once")
            assert.are.equal(1, handlers(s[2]))
            assert.are.equal(1, count(Spells._activation_effects, s[1]))
            assert.are.equal(1, count(Spells._activation_effects, s[2]))
        end)

        it("a new arm after a reload never collides with a rehydrated record", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            reload()
            swift("floor_health", "Diehard", { "ally" })
            local s = sids()
            assert.are_not.equal(s[1], s[2])
            assert.are.equal(1, handlers(s[1]))
            assert.are.equal(1, handlers(s[2]))
        end)

        it("unknown kind: arm is a no-op that does not throw; a saved unknown record is dropped", function()
            unit("C", "player1")
            begin("C")
            local rec = nil
            assert.has_no.errors(function()
                rec = Spells.arm_activation_effect("no_such_kind", { target_id = "C" })
            end)
            assert.is_nil(rec)
            assert.are.equal(0, #records())
            State.activation_spell_effects = { { kind = "no_such_kind", sid = "x:1", data = { target_id = "C" } } }
            assert.has_no.errors(function()
                Spells.rehydrate_activation_effects()
            end)
            assert.are.equal(0, #records())
        end)

        it("a dropped record runs its kind's abandon hook (no activation, target gone); a kept one does not", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            local abandoned = {}
            Spells._effect_builders["s69_hook"] = function(rec)
                Events.on("on_compute_stat", function() end, { source_id = rec.sid })
            end
            Spells._effect_abandon["s69_hook"] = function(rec)
                table.insert(abandoned, rec.data.tag)
                error("a throwing hook is contained")
            end
            Spells.arm_activation_effect("s69_hook", { target_id = "ally", tag = "gone" })
            Spells.arm_activation_effect("s69_hook", { target_id = "C", tag = "kept" })
            assert.has_no.errors(function()
                reload(function()
                    State.units.ally = nil
                end)
            end)
            assert.are.same({ "gone" }, abandoned)
            assert.has_no.errors(function()
                reload(function()
                    State.current_activation = nil
                end)
            end)
            Spells._effect_builders["s69_hook"] = nil
            Spells._effect_abandon["s69_hook"] = nil
            assert.are.same({ "gone", "kept" }, abandoned)
            assert.are.equal(0, #records())
        end)

        it("a builder that throws while arming leaves nothing behind and does not throw", function()
            unit("C", "player1")
            begin("C")
            Spells._effect_builders["s69_throws"] = function(rec)
                Events.on("on_compute_stat", function() end, { source_id = rec.sid })
                error("boom")
            end
            local rec = "unset"
            assert.has_no.errors(function()
                rec = Spells.arm_activation_effect("s69_throws", { target_id = "C" })
            end)
            Spells._effect_builders["s69_throws"] = nil
            assert.is_nil(rec)
            assert.are.equal(0, #records())
            assert.are.equal(0, #Spells._activation_effects)
            assert.are.equal(0, handlers("spell_fx:s69_throws:C"))
        end)

        it("a throwing builder at rehydrate drops that record only", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            local good = records()[1].sid
            table.insert(State.activation_spell_effects, 1, { kind = "floor_health", sid = "bad", data = "nope" })
            assert.has_no.errors(function()
                Spells.rehydrate_activation_effects()
            end)
            assert.are.same({ good }, sids())
        end)

        it("an old save without the key loads as an empty list", function()
            local saved = State.serialize()
            saved.activation_spell_effects = nil
            State.init()
            State.activation_spell_effects = { { kind = "x", sid = "stale", data = {} } }
            State.init()
            State.deserialize(saved)
            assert.are.same({}, State.activation_spell_effects)
        end)

        it("State.init, Spells.reset and game over all empty the list", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            swift("floor_health", "Diehard", { "ally" })
            State.close_flow_for_game_over()
            assert.are.equal(0, #records())
            swift("floor_health", "Diehard", { "ally" })
            Spells.reset()
            assert.are.equal(0, #records())
            assert.are.equal(0, #Spells._activation_effects)
            swift("floor_health", "Diehard", { "ally" })
            State.init()
            assert.are.same({}, State.activation_spell_effects)
        end)

        it("undo: an arm after a move's snapshot makes the snapshot dirty (it cannot rewind the list)", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 3, 1, 0 } })
            begin("C")
            State.push_undo("C")
            assert.is_true((State.undo_is_clean()), "fixture: clean before the arm")
            Spells.arm_activation_effect("floor_health", { target_id = "ally", floor = 1 })
            local clean, why = State.undo_is_clean()
            assert.is_false(clean)
            assert.are.equal("activation_spell_effects.1", why)
        end)
    end)
end)

-- =========================================================================
-- S69 S3: the records through the REAL onSave() -> onLoad(saved) wiring.
--
-- S1's `reload()` above calls Spells.rehydrate_activation_effects itself. These
-- go through main.lua instead: onSave() (State.serialize + the Flow record) ->
-- a fresh VM (the pristine Events bus, an empty EffectRegistry, an empty
-- Spells._activation_effects, State.init) -> onLoad(saved), whose
-- Flow.settle_logical is the ONLY thing that rebuilds the records' handlers.
-- Drop that call and every "after the reload" assertion below goes red.
--
-- JSON. The mock's JSON.encode returns "{}" for every table (contract G9), so a
-- round trip through it would carry nothing. As in s68_reload_recovery_spec's
-- S3 block, encode is replaced by a STRICT stand-in that rejects anything real
-- JSON cannot carry (this file's json_violation) and stores a deep copy under a
-- key; decode hands back another deep copy. What that proves: the saved data
-- is plain, JSON-safe, and does not alias the live tables. What it does NOT
-- prove: TTS's own encoder's quirks (a sparse array truncating, integer keys
-- becoming strings) -- the records are dense arrays of string-keyed tables, so
-- none applies, but only a live save can show it.
-- =========================================================================
require("flow")

describe("S69 S3: onSave -> onLoad round trips", function()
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
            local bad = json_violation(v, "save")
            if bad then
                error("JSON.encode: " .. bad)
            end
            n = n + 1
            local key = "S69S3JSON#" .. n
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
        State.initiative = "player1"
        State.active_player = "player1"
        Flow._record = nil
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        Flow._record = nil
        State._on_pending_decision = nil
    end)

    ---What a fresh VM does not have: every Events handler that is not
    ---registered at module load, the EffectRegistry, the VM-only source-id
    ---list, the State. onLoad must bring all of it back.
    local function fresh_vm()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Spells._activation_effects = {}
        State._on_pending_decision = nil
        State.init()
    end

    ---@return string saved
    local function round_trip()
        local saved = onSave()
        fresh_vm()
        onLoad(saved)
        return saved
    end

    ---A unit with a real card name (the action menu the reload re-raises
    ---reads it).
    local function u(id, owner, opts)
        opts = opts or {}
        local stats = {}
        for k, v in pairs(STATS) do
            stats[k] = v
        end
        State.add_test_unit({
            unit_id = id,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            skills = {},
            attachments = {},
            stats = stats,
            max_health = opts.max_health or 10,
            health = opts.health,
            card_name = opts.card_name,
        })
        EffectRegistry.register_unit_skills(id)
        return id
    end

    ---End the live activation the way the menu's End Activation does, with
    ---the re-raised menu cleared out of the slot first.
    local function end_activation()
        State.pending_decision = nil
        State._decision_queue = {}
        Actions.end_activation()
    end

    -- ---------------------------------------------------------------------
    -- One per kind, through the real cast path
    -- ---------------------------------------------------------------------
    it("Forced March: +3 SPD survives the reload; End Activation puts it back to base", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        assert.are.equal(8, stat("T", "spd"))
        round_trip()
        assert.are.equal(1, #records(), "the record came back with the save")
        assert.are.equal(1, handlers(records()[1].sid), "and onLoad rebuilt its handler, once")
        assert.are.equal(8, stat("T", "spd"))
        end_activation()
        assert.are.equal(5, stat("T", "spd"), "expiry: the buff ends with the activation")
        assert.are.equal(0, #records())
    end)

    it("Writhing Pain: +2 damage survives the reload, and expires", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("E", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Writhing Pain", { "E" })
        round_trip()
        Combat.apply_damage("E", 1)
        assert.are.equal(7, State.units.E.health, "1 + 2")
        end_activation()
        Combat.apply_damage("E", 1)
        assert.are.equal(6, State.units.E.health, "expired: 1 only")
    end)

    it("Rites of Might: an unspent latch survives; a spent one stays spent", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("E", "player2", { position = { 1, 1, 0 } })
        Engagement.update()
        begin("C")
        cast("player1", "Rites of Might", { "C" })
        assert.are.equal(1, records()[1].data.engaged_count, "fixture: one engaged enemy")
        round_trip()
        assert.are.equal(1, stat("C", "bonus_damage"), "unspent: still +1 after the reload")
        round_trip()
        assert.are.equal(0, stat("C", "bonus_damage"), "spent before the second save: stays spent")
        end_activation()
        assert.are.equal(0, #records())
    end)

    it("Thunderous Devastation: unconsumed survives; consumed stays consumed", function()
        u("A", "player1", { card_name = "Thundersteps" })
        u("D", "player2", { position = { 1, 1, 0 }, max_health = 20 })
        begin("A")
        cast("player1", "Thunderous Devastation", { "A" })
        local function graze()
            local p = {
                attacker_id = "A",
                target_id = "D",
                attack_type = "melee",
                result = { result_type = "graze", damage = 2 },
            }
            Events.fire("on_attack_result", p)
            return p.result.result_type
        end
        round_trip()
        assert.are.equal(2, handlers(records()[1].sid), "H1 + H2 rebuilt once")
        assert.are.equal("hit", graze(), "unconsumed after the reload: the graze upgrades")
        round_trip()
        assert.is_true(records()[1].data.used, "the consumed latch rode the second save")
        assert.are.equal("graze", graze(), "consumed before the save: stays consumed")
    end)

    it("Ward of Valcaris: prevents once after the reload, then is gone", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
        begin("C")
        swift("prevent_damage", "Ward of Valcaris", { "ally" })
        round_trip()
        Combat.apply_damage("ally", 8)
        assert.are.equal(17, State.units.ally.health, "8 - 5 prevented")
        assert.are.equal(0, #records())
        Combat.apply_damage("ally", 3)
        assert.are.equal(14, State.units.ally.health, "once only")
    end)

    it("Diehard: the floor holds after the reload, and lifts at activation end", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("ally", "player1", { position = { 3, 1, 0 }, health = 5 })
        begin("C")
        swift("floor_health", "Diehard", { "ally" })
        round_trip()
        Combat.apply_damage("ally", 10)
        assert.are.equal(1, State.units.ally.health)
        end_activation()
        assert.are.equal(0, #records())
        assert.are.equal(0, #Spells._activation_effects)
    end)

    it("Resonant Guard: prevents X once after the reload", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
        begin("C")
        State.players.player1.discard = { "Ward of Valcaris", "Diehard" }
        State.players.player1.echo = 0
        swift("resonant_guard", "Resonant Guard", { "ally" }, "player1")
        assert.are.equal(2, records()[1].data.spell_count, "fixture: X = 2")
        round_trip()
        Combat.apply_damage("ally", 3)
        assert.are.equal(19, State.units.ally.health)
        Combat.apply_damage("ally", 3)
        assert.are.equal(16, State.units.ally.health, "once only")
    end)

    it("Reversion: the card returns to hand at activation end after the reload", function()
        u("C", "player1", { card_name = "Thundersteps" })
        begin("C")
        State.players.player1.discard = { "Forced March" }
        State.players.player1.hand = {}
        swift("reversion", "Reversion", { "Forced March", "player1" }, "player2")
        round_trip()
        assert.are.equal("reversion", records()[1].kind)
        end_activation()
        assert.are.same({ "Forced March" }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.discard)
    end)

    -- ---------------------------------------------------------------------
    -- Old saves, idempotence, the empty list
    -- ---------------------------------------------------------------------
    it("an old save (no activation_spell_effects key) loads with an empty list and the live menu", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        local data = JSON.decode(onSave())
        data.activation_spell_effects = nil
        local saved = JSON.encode(data)
        fresh_vm()
        assert.has_no.errors(function()
            onLoad(saved)
        end)
        assert.are.same({}, State.activation_spell_effects)
        assert.are.equal("C", State.current_activation.unit_id)
        assert.are.equal(5, stat("T", "spd"), "nothing recorded, nothing rebuilt (the pre-S69 loss)")
    end)

    it("onLoad twice in one VM -> one handler and one VM-list entry per record", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        u("ally", "player1", { position = { 6, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        swift("prevent_damage", "Ward of Valcaris", { "ally" })
        local s = sids()
        local saved = onSave()
        fresh_vm()
        onLoad(saved)
        onLoad(saved)
        assert.are.same(s, sids())
        for _, sid in ipairs(s) do
            assert.are.equal(1, handlers(sid), sid)
            assert.are.equal(1, count(Spells._activation_effects, sid), sid)
        end
        assert.are.equal(8, stat("T", "spd"), "applied once")
    end)

    it("after the activation ends the list is empty, and the next onSave() carries {}", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        round_trip()
        end_activation()
        assert.are.same({}, State.activation_spell_effects)
        assert.are.same({}, JSON.decode(onSave()).activation_spell_effects)
    end)

    it("a save with no live activation drops every record at load (nothing rebuilt)", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        local sid = records()[1].sid
        local data = JSON.decode(onSave())
        data.current_activation = nil
        data.flow = nil
        local saved = JSON.encode(data)
        fresh_vm()
        onLoad(saved)
        assert.are.same({}, State.activation_spell_effects)
        assert.are.equal(0, handlers(sid))
        assert.are.equal(5, stat("T", "spd"))
    end)

    -- ---------------------------------------------------------------------
    -- Soul Tethering: the copied skill is "until end of activation"
    -- ---------------------------------------------------------------------
    describe("Soul Tethering", function()
        local TEMP = "ally:soul_tether:Phasing"

        ---The real legacy, real CARD_DB cards (Umberland Shade: basic Fallen,
        ---Flying + Phasing; Disgraced Kinship: a basic Fallen ally; Armored
        ---Revenant: NOT Fallen, so it is no tether target), driven through the
        ---three chained picks.
        local function seed()
            State.players.player1.legacy_card = "Soul Tethering"
            EffectRegistry.register_legacy("player1", "Soul Tethering")
            u("act", "player1", { card_name = "Armored Revenant" })
            u("ally", "player1", { position = { 4, 1, 0 }, card_name = "Disgraced Kinship" })
            State.players.player1.hand = { "Umberland Shade" }
            begin("act")
            assert.are.equal("soul_tethering", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Umberland Shade" })
            assert.are.equal("soul_tethering_ally", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "ally" })
            assert.are.equal("soul_tethering_skill", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ skill_name = "Phasing" })
            assert.are.equal(1, EffectRegistry.has_skill("ally", "Phasing"), "fixture: copied")
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        end

        ---The granted entries on the ally (granted_by == TEMP).
        local function grants()
            local n = 0
            for _, s in ipairs(State.units.ally.skills or {}) do
                if type(s) == "table" and s.granted_by == TEMP then
                    n = n + 1
                end
            end
            return n
        end

        it("live: armed as a soul_tethering record keeping the pre-S69 ids; ungranted at activation end", function()
            seed()
            assert.are.equal(1, #records())
            local rec = records()[1]
            assert.are.equal("soul_tethering", rec.kind)
            assert.are.equal(TEMP .. ":cleanup", rec.sid, "the pre-S69 cleanup id, kept")
            assert.are.same({ target_id = "ally", temp_source = TEMP, owner = "player1" }, rec.data)
            assert.are.equal(1, count(Spells._activation_effects, TEMP), "the grant's own id stays listed")
            assert.are.equal(1, count(Spells._activation_effects, rec.sid))
            local h = nil
            for _, e in ipairs(Events._handlers.on_activation_end or {}) do
                if e.source_id == rec.sid then
                    h = e
                end
            end
            assert.are.equal(3, h.priority)
            assert.are.equal("player1", h.owner)
            end_activation()
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
            assert.are.equal(0, grants())
            assert_torn_down({ rec.sid, TEMP })
        end)

        it("reload: the copy is present after the reload and GONE when the activation ends", function()
            seed()
            round_trip()
            assert.are.equal(1, EffectRegistry.has_skill("ally", "Phasing"), "still copied mid-activation")
            assert.are.equal(1, grants())
            assert.are.equal(1, handlers(TEMP .. ":cleanup"), "the activation-end ungrant was rebuilt")
            assert.are.equal(1, count(Spells._activation_effects, TEMP), "and the grant's id relisted, once")
            assert.are.equal(1, #records(), "one record: the old-save settle leaves a recorded grant alone")
            end_activation()
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"), "not permanent")
            assert.are.equal(0, grants())
            -- Permanence is what a save would carry: a further reload must
            -- not bring it back.
            round_trip()
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
        end)

        it("reload twice: still one ungrant handler, one listing each", function()
            seed()
            local saved = onSave()
            fresh_vm()
            onLoad(saved)
            onLoad(saved)
            assert.are.equal(1, handlers(TEMP .. ":cleanup"))
            assert.are.equal(1, count(Spells._activation_effects, TEMP))
            assert.are.equal(1, count(Spells._activation_effects, TEMP .. ":cleanup"))
        end)

        it("a save carrying the record with no live activation -> ungranted at load (abandon)", function()
            seed()
            local data = JSON.decode(onSave())
            data.current_activation = nil
            data.flow = nil
            local saved = JSON.encode(data)
            fresh_vm()
            onLoad(saved)
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
            assert.are.equal(0, grants())
            assert.are.same({}, State.activation_spell_effects)
        end)

        -- The abandon hook on its own, without Flow: Flow.settle_logical also
        -- runs Legacies.rehydrate_soul_tethering, which would ungrant an
        -- unrecorded copy anyway and so shadow a missing hook in the round
        -- trips above.
        it("abandon hook: a rehydrate with no live activation ungrants the copy and unlists its id", function()
            seed()
            State.current_activation = nil
            Spells.rehydrate_activation_effects()
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
            assert.are.equal(0, grants())
            assert.are.equal(0, count(Spells._activation_effects, TEMP), "the grant's id is not left listed")
            assert.are.same({}, State.activation_spell_effects)
        end)

        it("the ally gone at load -> the record is dropped, nothing throws", function()
            seed()
            local data = JSON.decode(onSave())
            data.units.ally = nil
            local saved = JSON.encode(data)
            fresh_vm()
            assert.has_no.errors(function()
                onLoad(saved)
            end)
            assert.are.same({}, State.activation_spell_effects)
            assert.are.equal(0, handlers(TEMP .. ":cleanup"))
        end)

        -- A save written before S69 carries the grant (unit.skills, granted_by)
        -- but no record: the ungrant was a closure, so the copy came back
        -- PERMANENT. Nothing but the granted_by id identifies it.
        it("an OLD save (grant, no record) mid-activation -> re-armed, ungranted at activation end", function()
            seed()
            local data = JSON.decode(onSave())
            data.activation_spell_effects = nil
            local saved = JSON.encode(data)
            fresh_vm()
            onLoad(saved)
            assert.are.equal(1, EffectRegistry.has_skill("ally", "Phasing"), "kept for the rest of the activation")
            assert.are.equal(1, #records())
            assert.are.equal("soul_tethering", records()[1].kind)
            end_activation()
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
            assert.are.equal(0, grants())
        end)

        it("an OLD save (grant, no record) with no live activation -> ungranted at load", function()
            seed()
            local data = JSON.decode(onSave())
            data.activation_spell_effects = nil
            data.current_activation = nil
            data.flow = nil
            local saved = JSON.encode(data)
            fresh_vm()
            onLoad(saved)
            assert.is_false(EffectRegistry.has_skill("ally", "Phasing"))
            assert.are.equal(0, grants())
            assert.are.same({}, State.activation_spell_effects)
        end)
    end)

    -- ---------------------------------------------------------------------
    -- Entrap the Mind rides its own S68 path beside the records
    -- ---------------------------------------------------------------------
    it("Entrap the Mind beside a record: neither rehydrate offs the other; both end with the activation", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("E", "player2", { position = { 3, 1, 0 }, card_name = "Arcane Sentinel" })
        u("T", "player2", { position = { 6, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
        round_trip()
        assert.are.equal("player1", State.units.E.owner, "control kept")
        assert.are.equal(2, handlers("legacy:entrap_the_mind:E"), "both restore listeners re-armed")
        assert.are.equal(8, stat("T", "spd"))
        Spells.drop_activation_effect(records()[1].sid)
        assert.are.equal(2, handlers("legacy:entrap_the_mind:E"), "dropping a record leaves Entrap alone")
        end_activation()
        assert.are.equal("player2", State.units.E.owner, "control returns at activation end")
    end)

    -- ---------------------------------------------------------------------
    -- Flow.settle_logical: placement and inertness
    -- ---------------------------------------------------------------------
    it("settle_logical rehydrates the records (and is inert once the game is decided)", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        local sid = records()[1].sid
        Events.off(sid)
        Spells._activation_effects = {}
        Flow.settle_logical()
        assert.are.equal(1, handlers(sid), "settle_logical rebuilt it")
        Events.off(sid)
        State.game_result = { winner = "player1", reason = "test" }
        Flow.settle_logical()
        assert.are.equal(0, handlers(sid), "inert after the game is decided")
        State.game_result = nil
    end)

    it("game over empties the list, so a save after it carries no records", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        Endgame.declare_winner("player1", "test")
        assert.are.same({}, JSON.decode(onSave()).activation_spell_effects)
    end)

    it("a Last Wail sub-activation ends at load BEFORE the records are rehydrated against the parent", function()
        -- settle_logical's first block hands State.current_activation back
        -- to the parent (or nil). Rehydrate reads it, so it must run after.
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        local sid = records()[1].sid
        local parent = State.current_activation
        Events.off(sid)
        Spells._activation_effects = {}
        -- A sub-activation in the slot whose recorded parent's unit is GONE:
        -- the block leaves no activation, so the records must be dropped.
        u("spirit", "player1", { position = { 9, 1, 0 } })
        State.current_activation = { unit_id = "spirit", is_sub_activation = true, ap = 1 }
        Flow._record = { module = { saved_activation = { unit_id = "nobody", ap = parent.ap } } }
        Flow.settle_logical()
        assert.is_nil(State.current_activation)
        assert.are.same({}, State.activation_spell_effects, "no activation after the unwind -> dropped")
        assert.are.equal(0, handlers(sid))
        Flow._record = nil
    end)

    it("the records are rebuilt BEFORE the zero-HP sweep: a swept target's record is kept, as live", function()
        -- Live, a target defeated mid-activation keeps its effect's handler
        -- until the activation-end cleanup offs it (nothing tears a spell
        -- effect down at a defeat). Rehydrating before the sweep reproduces
        -- that; after it, the swept target reads "gone" and the record is
        -- dropped -- a different game from the one that was saved.
        u("C", "player1", { card_name = "Thundersteps" })
        u("T", "player2", { position = { 3, 1, 0 } })
        begin("C")
        cast("player1", "Forced March", { "T" })
        local sid = records()[1].sid
        State.units.T.health = 0
        State.units.T._defeating = true
        round_trip()
        assert.is_nil(State.units.T, "fixture: the sweep defeated T")
        assert.are.same({ sid }, sids(), "rebuilt before the sweep, so kept")
        assert.are.equal(1, handlers(sid))
        end_activation()
        assert_torn_down({ sid })
    end)

    -- ---------------------------------------------------------------------
    -- Entrap the Mind: the controlled unit's effects are ordered under the
    -- CONTROLLER's seat while controlled (S66 G3 seat buckets), and back
    -- under the true owner after. register_unit_skills stamps `owner` from
    -- unit.owner at registration, so before this the flip left them under
    -- the true owner live -- while a reload mid-control re-registered them
    -- under the caster, and a restore after that reload left them there.
    -- ---------------------------------------------------------------------
    describe("Entrap the Mind re-seats the controlled unit's effects", function()
        ---Every owner the unit's effects carry: the registry entries and the
        ---Events handlers registered under their source ids.
        local function seats(uid)
            local out = {}
            for _, sid in ipairs(EffectRegistry._by_unit[uid] or {}) do
                out[EffectRegistry._effects[sid].owner] = true
                for _, list in pairs(Events._handlers) do
                    for _, e in ipairs(list) do
                        if e.source_id == sid then
                            out[e.owner] = true
                        end
                    end
                end
            end
            local keys = {}
            for k, _ in pairs(out) do
                keys[#keys + 1] = k
            end
            table.sort(keys)
            return keys
        end

        local function seed()
            u("C", "player1", { card_name = "Thundersteps" })
            State.add_test_unit({
                unit_id = "E",
                owner = "player2",
                position = { 3, 1, 0 },
                skills = { { name = "Counterattack", level = 1 }, { name = "Max Health", level = 5 } },
                attachments = {},
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 },
                max_health = 15,
                health = 8,
                card_name = "Arcane Sentinel",
            })
            EffectRegistry.register_unit_skills("E")
            assert.are.same({ "player2" }, seats("E"), "fixture: E's effects under its owner")
            assert.is_true(#EffectRegistry._by_unit.E >= 2, "fixture: two effects")
            begin("C")
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
        end

        it("the flip moves them to the controller, the restore moves them back; HP untouched", function()
            seed()
            assert.are.same({ "player1" }, seats("E"), "controlled: the caster's seat")
            assert.are.equal(8, State.units.E.health, "no Max Health churn")
            assert.are.equal(15, State.units.E.max_health)
            end_activation()
            assert.are.equal("player2", State.units.E.owner)
            assert.are.same({ "player2" }, seats("E"), "returned: the true owner's seat")
            assert.are.equal(8, State.units.E.health)
            assert.are.equal(15, State.units.E.max_health)
        end)

        it("a restore after a reload mid-control re-seats them too", function()
            seed()
            round_trip()
            assert.are.same({ "player1" }, seats("E"), "the reload registered them under the controller")
            end_activation()
            assert.are.same({ "player2" }, seats("E"), "and the restore hands them back")
            assert.are.equal(8, State.units.E.health)
        end)
    end)
end)

-- =========================================================================
-- S69 verifier: duplicate records of the kinds whose duplicate cover was
-- missing. Mutation "give that kind's duplicates a shared sid"
-- (arm_activation_effect: `sid = base` for that kind) left the whole suite
-- green for five kinds. Live a shared sid is invisible (Events.fire iterates a
-- sorted copy, so both handlers still run on the same pass); it bites at
-- rehydrate, where rebuilding the second record Events.off's the first one's
-- handler. Each example therefore asserts the effect is the same after a
-- reload as it was before it.
describe("S69 verifier: duplicate records survive a reload as distinct handlers", function()
    it("apply_frailty: two Writhing Pain casts on one enemy amplify twice, live and after a reload", function()
        unit("C", "player1")
        unit("E", "player2", { position = { 3, 1, 0 }, max_health = 20, health = 20 })
        begin("C")
        cast("player1", "Writhing Pain", { "E" })
        EffectRegistry.grant_skill("C", { source_id = "dual", skill_name = "Dual Spell", level = 1 })
        cast("player1", "Writhing Pain", { "E" })
        local s = sids()
        assert.are.equal(2, #s)
        assert.are_not.equal(s[1], s[2])
        Combat.apply_damage("E", 1)
        assert.are.equal(15, State.units.E.health, "live: 1 + 2 + 2")
        reload()
        assert.are.equal(1, handlers(s[1]))
        assert.are.equal(1, handlers(s[2]))
        Combat.apply_damage("E", 1)
        assert.are.equal(10, State.units.E.health, "after a reload: still 1 + 2 + 2")
    end)

    it("rites_of_might: two latches, the higher X applies once, live and after a reload", function()
        unit("C", "player1")
        begin("C")
        Spells.arm_activation_effect("rites_of_might", { target_id = "C", engaged_count = 2, used = false })
        Spells.arm_activation_effect("rites_of_might", { target_id = "C", engaged_count = 1, used = false })
        local s = sids()
        assert.are_not.equal(s[1], s[2])
        assert.are.equal(2, stat("C", "bonus_damage", { preview = true }), "live: by name, the higher X")
        reload()
        -- S235: two handlers per record -- the bonus_damage latch and the defender's Spell Immunity question
        assert.are.equal(2, handlers(s[1]))
        assert.are.equal(2, handlers(s[2]))
        assert.are.equal(2, stat("C", "bonus_damage"), "after a reload: still the higher X")
    end)

    it("thunderous_devastation: a double cast compounds (SQ-3), live and after a reload", function()
        unit("A", "player1")
        unit("D", "player2", { position = { 1, 1, 0 }, max_health = 20 })
        begin("A")
        cast("player1", "Thunderous Devastation", { "A" })
        EffectRegistry.grant_skill("A", { source_id = "dual", skill_name = "Dual Spell", level = 1 })
        cast("player1", "Thunderous Devastation", { "A" })
        local s = sids()
        assert.are_not.equal(s[1], s[2])
        local function graze()
            local p = {
                attacker_id = "A",
                target_id = "D",
                attack_type = "melee",
                result = { result_type = "graze", damage = 2 },
            }
            Events.fire("on_attack_result", p)
            return p.result.result_type
        end
        local saved = State.serialize()
        local live = graze()
        assert.are_not.equal("hit", live, "fixture: live, the second cast upgrades the hit again")
        -- back to the unspent pair, then a reload
        State.deserialize(saved)
        reload()
        assert.are.equal(2, handlers(s[1]))
        assert.are.equal(2, handlers(s[2]))
        assert.are.equal(live, graze(), "after a reload: the same compounded result")
    end)

    it("resonant_guard: two guards of one X on one ally both prevent, live and after a reload", function()
        unit("C", "player1")
        unit("ally", "player1", { position = { 3, 1, 0 }, max_health = 20 })
        begin("C")
        State.players.player1.discard = { "Ward of Valcaris", "Diehard" }
        swift("resonant_guard", "Resonant Guard", { "ally" }, "player1")
        swift("resonant_guard", "Resonant Guard", { "ally" }, "player1")
        local s = sids()
        assert.are.equal(2, #s)
        assert.are_not.equal(s[1], s[2])
        reload()
        assert.are.equal(1, handlers(s[1]))
        assert.are.equal(1, handlers(s[2]))
        -- Both fire on the next damage (one Events.fire pass), as live: 5 - 2 - 2.
        Combat.apply_damage("ally", 5)
        assert.are.equal(19, State.units.ally.health)
        assert_torn_down(s)
    end)

    it("reversion: two cancelled copies of one card both return, after a reload", function()
        unit("C", "player1")
        begin("C")
        State.players.player1.discard = { "Forced March", "Forced March" }
        State.players.player1.hand = {}
        swift("reversion", "Reversion", { "Forced March", "player1" }, "player2")
        swift("reversion", "Reversion", { "Forced March", "player1" }, "player2")
        local s = sids()
        assert.are.equal(2, #s)
        assert.are_not.equal(s[1], s[2])
        reload()
        assert.are.equal(1, handlers(s[1]))
        assert.are.equal(1, handlers(s[2]))
        Actions.end_activation()
        assert.are.same({ "Forced March", "Forced March" }, State.players.player1.hand)
        assert.are.same({}, State.players.player1.discard)
    end)
end)
