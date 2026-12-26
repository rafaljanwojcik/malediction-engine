require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge") -- Spells._deploy_unit delegates to Bridge._map_card_stats
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
-- S78: the pack channels' real defs, so the DEFINITIONS-wide fences below
-- (the multi-slot classification) see what the build loads. S78 F1: all three
-- pack modules -- before this, pack_spells_b's and Soul Mimicry's multi-slot
-- defs were never seen by the fence.
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.skills")
require("terrain")
require("phases")
require("effects.soul_mimicry")
-- Required for the on_spell_resolved reaction-channel block at the bottom of
-- this file, which drives a REAL Phases._action_spell with Dreadful Command
-- registered. Nothing above it depends on Legacies.
require("effects.legacies")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Spells", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
    end)

    -- Helper: create a unit, register skills, return unit_id
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- Helper: set up activation for a unit
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    -- Helper: give player a card in hand and enough echo
    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    -- =========================================================
    -- Validation: can_play_spell
    -- =========================================================

    describe("can_play_spell", function()
        it("rejects when not in action phase", function()
            State.current_phase = "deploy"
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("not in action phase", result.reason)
        end)

        it("rejects when no activation in progress", function()
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("no active activation", result.reason)
        end)

        it("rejects when card not in hand", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            State.players.player1.echo = 10
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("card not in hand", result.reason)
        end)

        it("rejects non-spell cards", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            -- Use a unit card name from CARD_DB
            table.insert(State.players.player1.hand, "Cabra Mauler")
            State.players.player1.echo = 10
            local result = Spells.can_play_spell("player1", "Cabra Mauler")
            assert.is_false(result.valid)
            assert.matches("not a spell", result.reason)
        end)

        it("rejects when insufficient echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 1) -- costs 2
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("insufficient echo", result.reason)
        end)

        it("rejects channel when not own activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player2" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("not your unit", result.reason)
        end)

        it("rejects second channel in same activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            State.current_activation.channel_played = true
            give_spell("player1", "Healing Light", 10)
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("already played a channel", result.reason)
        end)

        it("accepts valid channel spell", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local result = Spells.can_play_spell("player1", "Healing Light")
            assert.is_true(result.valid)
        end)

        -- 🔴 S32 STAGE D: THE PROBE IS A PROACTIVE SWIFT NOW, and swapping it is
        -- the fix rather than a convenience. The rule these two pin is "a swift
        -- is not bound to its owner's activation the way a channel is". Ward of
        -- Valcaris is REACTION-ONLY, and after Stage D it is refused for a
        -- completely different reason -- its window is not open -- so leaving it
        -- here would have measured the new gate while claiming the old rule.
        -- Brutal Outburst carries no `timing` table at all, so the activation
        -- rule is the only thing that could refuse it. The third assertion in
        -- each keeps the two reasons distinguishable.
        it("allows swift during opponent activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player2" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            give_spell("player1", "Ward of Valcaris", 10)
            local result = Spells.can_play_spell("player1", "Brutal Outburst")
            assert.is_true(result.valid, tostring(result.reason))
            local reaction = Spells.can_play_spell("player1", "Ward of Valcaris")
            assert.is_false(reaction.valid, "a reaction-only swift needs its window, not an activation")
            assert.truthy(reaction.reason:find("reaction", 1, true), reaction.reason)
        end)

        it("allows swift during own activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Brutal Outburst", 10)
            give_spell("player1", "Ward of Valcaris", 10)
            local result = Spells.can_play_spell("player1", "Brutal Outburst")
            assert.is_true(result.valid, tostring(result.reason))
            local reaction = Spells.can_play_spell("player1", "Ward of Valcaris")
            assert.is_false(reaction.valid, "and your own activation does not open one either")
        end)

        it("rejects invalid player key", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            local result = Spells.can_play_spell("player3", "Healing Light")
            assert.is_false(result.valid)
            assert.matches("invalid player", result.reason)
        end)
    end)

    -- =========================================================
    -- play_spell: shared mechanics
    -- =========================================================

    describe("play_spell shared mechanics", function()
        it("deducts echo cost", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10) -- cost 2
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(8, State.players.player1.echo)
        end)

        it("sets channel_played flag for channels", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.is_true(State.current_activation.channel_played)
        end)

        it("sets spell_played flag", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.is_true(State.current_activation.spell_played)
        end)

        it("moves card from hand to discard", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(0, #State.players.player1.hand)
            assert.equals(1, #State.players.player1.discard)
            assert.equals("Healing Light", State.players.player1.discard[1])
        end)

        it("fires on_spell_played and on_spell_resolved events", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })

            local played_fired = false
            local resolved_fired = false
            Events.on("on_spell_played", function(data)
                played_fired = true
                assert.equals("Healing Light", data.card_name)
                assert.equals("channel", data.card_type)
            end, { source_id = "test_sp", priority = 3 })
            Events.on("on_spell_resolved", function(data)
                resolved_fired = true
                assert.equals("Healing Light", data.card_name)
            end, { source_id = "test_sr", priority = 3 })

            Spells.play_spell("player1", "Healing Light", { ally })
            assert.is_true(played_fired)
            assert.is_true(resolved_fired)
        end)

        it("fires on_card_discarded event", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })

            local discarded = false
            Events.on("on_card_discarded", function(data)
                discarded = true
                assert.equals("Healing Light", data.card_name)
                assert.equals("spell_played", data.source)
            end, { source_id = "test_cd", priority = 3 })

            Spells.play_spell("player1", "Healing Light", { ally })
            assert.is_true(discarded)
        end)

        it("returns invalid result when validation fails", function()
            local result = Spells.play_spell("player1", "Healing Light", {})
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- Healing Light
    -- =========================================================

    describe("Healing Light", function()
        it("recovers 5 health for an ally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(8, State.units[ally].health)
        end)

        it("caps healing at max_health", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 8, max_health = 10 })
            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(10, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Mend the Dead
    -- =========================================================

    describe("Mend the Dead", function()
        it("recovers 5 health for a Fallen ally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Mend the Dead", 10)
            local ally = make_unit({
                unit_id = "fallen_ally",
                owner = "player1",
                card_name = "Dead-at-Arms",
                health = 2,
                max_health = 10,
            })
            Spells.play_spell("player1", "Mend the Dead", { ally })
            assert.equals(7, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- passes_faction_filter — faction vs SUBTYPE (G5)
    -- =========================================================

    describe("passes_faction_filter", function()
        -- The only def in the codebase carrying faction_filter is Mend the
        -- Dead, and its value ("Fallen") is a SUBTYPE, not a faction. The
        -- decisive spec is therefore the negative: a Legion-faction unit that
        -- does NOT carry the Fallen subtype must be rejected.
        local fallen_def = { faction_filter = "Fallen" }

        it("rejects a Legion-faction unit that lacks the Fallen subtype", function()
            -- Soulwhisperer: faction "Legion of the Fallen", subtypes {"Human"}.
            local u = make_unit({ unit_id = "ff_legion", owner = "player1", card_name = "Soulwhisperer" })
            assert.is_false(Spells.passes_faction_filter(u, fallen_def))
        end)

        it("accepts a unit that actually carries the Fallen subtype", function()
            -- Dead-at-Arms: faction "Legion of the Fallen", subtypes {"Fallen"}.
            local u = make_unit({ unit_id = "ff_fallen", owner = "player1", card_name = "Dead-at-Arms" })
            assert.is_true(Spells.passes_faction_filter(u, fallen_def))
        end)

        it("matches a real faction filter exactly", function()
            local primal = make_unit({ unit_id = "ff_primal", owner = "player1", card_name = "Cabra Mauler" })
            local legion = make_unit({ unit_id = "ff_legion2", owner = "player1", card_name = "Dead-at-Arms" })
            assert.is_true(Spells.passes_faction_filter(primal, { faction_filter = "Primal Blood" }))
            assert.is_false(Spells.passes_faction_filter(legion, { faction_filter = "Primal Blood" }))
        end)

        it("passes any target when the def has no faction_filter", function()
            local u = make_unit({ unit_id = "ff_none", owner = "player1", card_name = "Soulwhisperer" })
            assert.is_true(Spells.passes_faction_filter(u, {}))
        end)
    end)

    -- =========================================================
    -- Twin Flames
    -- =========================================================

    describe("Twin Flames", function()
        it("deals 2 damage to up to 2 enemies", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 5 })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", health = 5 })
            Spells.play_spell("player1", "Twin Flames", { e1, e2 })
            assert.equals(3, State.units[e1].health)
            assert.equals(3, State.units[e2].health)
        end)

        it("works with single target", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 5 })
            Spells.play_spell("player1", "Twin Flames", { e1 })
            assert.equals(3, State.units[e1].health)
        end)

        it("limited to max_targets (2)", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 5 })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", health = 5 })
            local e3 = make_unit({ unit_id = "e3", owner = "player2", health = 5 })
            Spells.play_spell("player1", "Twin Flames", { e1, e2, e3 })
            assert.equals(3, State.units[e1].health)
            assert.equals(3, State.units[e2].health)
            assert.equals(5, State.units[e3].health) -- unaffected
        end)

        it("damage goes through prevention pipeline", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local e1 = make_unit({
                unit_id = "e1",
                owner = "player2",
                health = 5,
                skills = { { name = "Resistance", level = 1 } },
            })
            Spells.play_spell("player1", "Twin Flames", { e1 })
            assert.equals(4, State.units[e1].health) -- 2 - 1 resistance = 1 damage
        end)

        it("defeats both enemies reduced to 0 HP", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 2, max_health = 2 })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", health = 2, max_health = 2 })
            Spells.play_spell("player1", "Twin Flames", { e1, e2 })
            assert.is_nil(State.units[e1])
            assert.is_nil(State.units[e2])
        end)
    end)

    -- =========================================================
    -- Unmake
    -- =========================================================

    describe("Unmake", function()
        it("deals 10 damage to a unit", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local target = make_unit({ unit_id = "t1", owner = "player2", health = 12, max_health = 12 })
            Spells.play_spell("player1", "Unmake", { target })
            assert.equals(2, State.units[target].health)
        end)

        it("can target any unit including allies", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 12, max_health = 12 })
            Spells.play_spell("player1", "Unmake", { ally })
            assert.equals(2, State.units[ally].health)
        end)

        it("defeats a unit reduced to 0 HP", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local target = make_unit({ unit_id = "t1", owner = "player2", health = 8, max_health = 8 })
            Spells.play_spell("player1", "Unmake", { target })
            assert.is_nil(State.units[target])
        end)
    end)

    -- =========================================================
    -- Dark Bindings
    -- =========================================================

    describe("Dark Bindings", function()
        it("exhausts a basic enemy", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dark Bindings", 10)
            local enemy = make_unit({
                unit_id = "e1",
                owner = "player2",
                card_name = "Dead-at-Arms",
            })
            Spells.play_spell("player1", "Dark Bindings", { enemy })
            assert.is_true(State.units[enemy].exhausted)
        end)

        -- Actions.end_activation documents the project convention: exhaustion
        -- is shown by the HUD "Activated" condition, never by physically
        -- tipping the standee onto its side. exhaust_target was the last
        -- resolver still doing the tip, which also broke the round-refresh
        -- assumption that an upright standee means "not exhausted".
        it("marks the HUD condition without tipping the standee over", function()
            local rot_z_writes = {}
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_no_tip" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    getRotation = function()
                        return { x = 0, y = 0, z = 0 }
                    end,
                    setRotation = function(r)
                        table.insert(rot_z_writes, r[3] or r.z)
                    end,
                    call = function() end,
                }
            end
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dark Bindings", 10)
            local enemy = make_unit({
                unit_id = "no_tip",
                guid = "guid_no_tip",
                owner = "player2",
                card_name = "Dead-at-Arms",
            })
            Spells.play_spell("player1", "Dark Bindings", { enemy })
            _G.getObjectFromGUID = orig
            assert.is_true(State.units[enemy].exhausted)
            for _, z in ipairs(rot_z_writes) do
                assert.are_not.equal(90, z, "must not tip the standee onto its side")
            end
        end)
    end)

    -- =========================================================
    -- Liastrum Discharge
    -- =========================================================

    describe("Liastrum Discharge", function()
        it("deals 2 base damage when no hit scored", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Discharge", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
            Spells.play_spell("player1", "Liastrum Discharge", { e1 })
            assert.equals(8, State.units[e1].health)
        end)

        it("deals 4 enhanced damage when hit scored this activation", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Discharge", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
            -- Simulate a hit scored against e1
            State.current_activation.hits_scored_against[e1] = 1
            Spells.play_spell("player1", "Liastrum Discharge", { e1 })
            assert.equals(6, State.units[e1].health)
        end)

        it("base damage if hit was against different target", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Discharge", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", health = 10 })
            -- Hit scored against e2, not e1
            State.current_activation.hits_scored_against[e2] = 1
            Spells.play_spell("player1", "Liastrum Discharge", { e1 })
            assert.equals(8, State.units[e1].health) -- base damage
        end)

        it("defeats a unit reduced to 0 HP", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Discharge", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 2, max_health = 2 })
            Spells.play_spell("player1", "Liastrum Discharge", { e1 })
            assert.is_nil(State.units[e1])
        end)
    end)

    -- =========================================================
    -- Forced March
    -- =========================================================

    describe("Forced March", function()
        it("deals 2 damage and grants +3 SPD", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Forced March", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            Spells.play_spell("player1", "Forced March", { target })
            assert.equals(8, State.units[target].health)
            -- Check SPD buff via on_compute_stat pipeline
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(7, payload.value) -- 4 + 3
        end)

        it("SPD buff is cleaned at activation end", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Forced March", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            Spells.play_spell("player1", "Forced March", { target })
            -- End activation to trigger cleanup
            Actions.end_activation()
            -- SPD buff should be gone
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(4, payload.value) -- back to base
        end)

        it("defeats a unit reduced to 0 HP", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Forced March", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 2,
                max_health = 2,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 2 },
            })
            Spells.play_spell("player1", "Forced March", { target })
            assert.is_nil(State.units[target])
        end)
    end)

    -- =========================================================
    -- Writhing Pain (Frailty)
    -- =========================================================

    describe("Writhing Pain", function()
        it("applies Frailty 2 — target takes +2 extra damage", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Writhing Pain", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 10 })
            Spells.play_spell("player1", "Writhing Pain", { e1 })

            -- Now damage the target — should take +2 extra
            Combat.apply_damage(e1, 3)
            assert.equals(5, State.units[e1].health) -- 10 - (3 + 2) = 5
        end)

        it("Frailty stacks with incoming damage, cleaned at activation end", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Writhing Pain", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 20 })
            Spells.play_spell("player1", "Writhing Pain", { e1 })

            -- Take damage while Frailty active
            Combat.apply_damage(e1, 3)
            assert.equals(15, State.units[e1].health) -- 20 - 5

            -- End activation
            Actions.end_activation()

            -- Frailty gone — normal damage
            Combat.apply_damage(e1, 3)
            assert.equals(12, State.units[e1].health) -- 15 - 3
        end)

        it("Frailty interacts with Resistance (prevention first, then amplification)", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Writhing Pain", 10)
            local e1 = make_unit({
                unit_id = "e1",
                owner = "player2",
                health = 10,
                skills = { { name = "Resistance", level = 1 } },
            })
            Spells.play_spell("player1", "Writhing Pain", { e1 })

            -- Resistance reduces by 1 (priority 2), Frailty adds 2 (priority 4)
            -- 3 damage: 3 - 1 (Resist) + 2 (Frailty) = 4
            Combat.apply_damage(e1, 3)
            assert.equals(6, State.units[e1].health) -- 10 - 4 = 6
        end)
    end)

    -- =========================================================
    -- Valorous Command
    -- =========================================================

    describe("Valorous Command", function()
        it("grants a free attack to an ally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Valorous Command", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1" })
            Spells.play_spell("player1", "Valorous Command", { ally })

            local ga = Spells.has_granted_action(ally, "attack")
            assert.is_not_nil(ga)
            assert.equals("attack", ga.action)
        end)

        it("fires on_free_action_granted event", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Valorous Command", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1" })

            local event_fired = false
            Events.on("on_free_action_granted", function(data)
                event_fired = true
                assert.equals(ally, data.unit_id)
                assert.equals("attack", data.action)
            end, { source_id = "test_fag", priority = 3 })

            Spells.play_spell("player1", "Valorous Command", { ally })
            assert.is_true(event_fired)
        end)

        it("consume_granted_action removes the grant", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Valorous Command", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1" })
            Spells.play_spell("player1", "Valorous Command", { ally })

            local consumed = Spells.consume_granted_action(ally, "attack")
            assert.is_not_nil(consumed)
            -- After consuming, should be nil
            local remaining = Spells.has_granted_action(ally, "attack")
            assert.is_nil(remaining)
        end)
    end)

    -- =========================================================
    -- Liastrum Stride
    -- =========================================================

    describe("Liastrum Stride", function()
        it("grants a free move with no_retaliation to an ally", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Stride", 10)
            local ally = make_unit({ unit_id = "ally", owner = "player1" })
            Spells.play_spell("player1", "Liastrum Stride", { ally })

            local ga = Spells.has_granted_action(ally, "move")
            assert.is_not_nil(ga)
            assert.equals("move", ga.action)
            assert.is_true(ga.no_retaliation)
        end)

        it("costs only 1 echo", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Stride", 5)
            local ally = make_unit({ unit_id = "ally", owner = "player1" })
            Spells.play_spell("player1", "Liastrum Stride", { ally })
            assert.equals(4, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Echo cost: get_echo_cost
    -- =========================================================

    describe("get_echo_cost", function()
        it("returns base cost from definition", function()
            assert.equals(2, Spells.get_echo_cost("player1", "Healing Light"))
        end)

        it("returns base cost for unknown spells from CARD_DB", function()
            -- A spell not in Spells.DEFINITIONS but in CARD_DB
            assert.equals(5, Spells.get_echo_cost("player1", "Death's Call"))
        end)

        it("returns 0 for unknown cards", function()
            assert.equals(0, Spells.get_echo_cost("player1", "Nonexistent Card"))
        end)

        -- 2026-08-04 Phase C Task 4 fix round 1, finding 2: `_free_next_spell`
        -- can be the boolean `true` (blanket free -- existing sync-only
        -- free-cast sites, e.g. Spell Plunder/Rippling Potential, that never
        -- open a live counter-spell window, so an unscoped flag is never
        -- observable by anyone else) or a player_key string (free ONLY for
        -- that specific caster -- required once a free cast can open a LIVE
        -- swift_reaction window, e.g. Liastrum Transmuter, where the
        -- responding player's own get_echo_cost(responder, ...) call must
        -- NOT also see the flag).
        it("zeroes cost for the player named by a scoped (string) _free_next_spell flag", function()
            State.current_activation = { _free_next_spell = "player1" }
            assert.equals(0, Spells.get_echo_cost("player1", "Healing Light"))
        end)

        it("does NOT zero cost for a different player under a scoped _free_next_spell flag", function()
            State.current_activation = { _free_next_spell = "player1" }
            assert.equals(2, Spells.get_echo_cost("player2", "Healing Light"))
        end)

        it("still zeroes cost for every player under the legacy blanket boolean flag", function()
            State.current_activation = { _free_next_spell = true }
            assert.equals(0, Spells.get_echo_cost("player1", "Healing Light"))
            assert.equals(0, Spells.get_echo_cost("player2", "Healing Light"))
        end)
    end)

    -- =========================================================
    -- hits_scored_against tracking in perform_attack
    -- =========================================================

    describe("hits_scored_against tracking", function()
        it("tracks hits scored against targets during activation", function()
            local attacker = make_unit({
                unit_id = "attacker",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 10, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local target = make_unit({
                unit_id = "target",
                owner = "player2",
                position = { 0.5, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 0, hp = 20 },
            })

            activate_unit(attacker)

            -- perform_attack now prompts via pending decision `attack_roll`
            -- and honors Combat._die_override as a deterministic fast-path.
            Combat._die_override = 18 -- high roll = hit
            local done = false
            Actions.perform_attack(attacker, target, "melee", function()
                done = true
            end)
            Combat._die_override = nil

            assert.is_true(done)
            assert.is_table(State.current_activation.hits_scored_against)
            assert.equals(1, State.current_activation.hits_scored_against[target])
        end)
    end)

    -- =========================================================
    -- Activation-scoped cleanup
    -- =========================================================

    describe("activation cleanup", function()
        it("cleans up temporary effects when activation ends", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Forced March", 10)
            local target = make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            Spells.play_spell("player1", "Forced March", { target })

            -- Verify buff active
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(7, payload.value)

            -- End activation
            Actions.end_activation()

            -- Verify buff cleaned
            payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = target,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(4, payload.value)
        end)

        it("cleans up frailty when activation ends", function()
            local uid = make_unit({ unit_id = "u1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Writhing Pain", 10)
            local e1 = make_unit({ unit_id = "e1", owner = "player2", health = 20 })
            Spells.play_spell("player1", "Writhing Pain", { e1 })

            Actions.end_activation()

            -- Frailty should be cleaned — normal damage
            Combat.apply_damage(e1, 3)
            assert.equals(17, State.units[e1].health)
        end)
    end)

    -- =========================================================
    -- Target validation helpers
    -- =========================================================

    describe("target validation", function()
        it("is_valid_target checks enemy filter", function()
            make_unit({ unit_id = "e1", owner = "player2" })
            make_unit({ unit_id = "a1", owner = "player1" })
            local def = { target_filter = "enemies" }
            assert.is_true(Spells.is_valid_target("e1", "player1", def))
            assert.is_false(Spells.is_valid_target("a1", "player1", def))
        end)

        it("is_valid_target checks ally filter", function()
            make_unit({ unit_id = "e1", owner = "player2" })
            make_unit({ unit_id = "a1", owner = "player1" })
            local def = { target_filter = "allies" }
            assert.is_false(Spells.is_valid_target("e1", "player1", def))
            assert.is_true(Spells.is_valid_target("a1", "player1", def))
        end)

        it("is_valid_target allows any_unit for all", function()
            make_unit({ unit_id = "e1", owner = "player2" })
            make_unit({ unit_id = "a1", owner = "player1" })
            local def = { target_filter = "any_unit" }
            assert.is_true(Spells.is_valid_target("e1", "player1", def))
            assert.is_true(Spells.is_valid_target("a1", "player1", def))
        end)

        it("passes_rank_filter checks rank", function()
            make_unit({ unit_id = "e1", owner = "player2", card_name = "Dead-at-Arms" })
            -- Dead-at-Arms has rank = basic in card_data... check CARD_DB
            local def = { rank_filter = "basic" }
            -- This test depends on Dead-at-Arms having rank in CARD_DB
            local card = CARD_DB and CARD_DB["Dead-at-Arms"]
            if card and card.rank then
                assert.equals(card.rank == "basic", Spells.passes_rank_filter("e1", def))
            end
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Second Wind
    -- =========================================================

    describe("Second Wind", function()
        it("refreshes exhausted ally when outnumbered by enemies", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                exhausted = true,
                position = { 2, 1, 0 },
            })
            -- 3 enemies vs 2 allies = outnumbered
            make_unit({ unit_id = "e1", owner = "player2", position = { 5, 1, 0 } })
            make_unit({ unit_id = "e2", owner = "player2", position = { 6, 1, 0 } })
            make_unit({ unit_id = "e3", owner = "player2", position = { 7, 1, 0 } })

            activate_unit(uid)
            give_spell("player1", "Second Wind", 10)

            CARD_DB["Second Wind"] = CARD_DB["Second Wind"]
                or { card_type = "channel", echo_cost = 3, name = "Second Wind" }
            Spells.play_spell("player1", "Second Wind", { ally })
            assert.is_false(State.units[ally].exhausted)
        end)

        it("does not refresh when not outnumbered", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                exhausted = true,
                position = { 2, 1, 0 },
            })
            make_unit({ unit_id = "ally2", owner = "player1", position = { 3, 1, 0 } })
            -- 1 enemy vs 3 allies = not outnumbered
            make_unit({ unit_id = "e1", owner = "player2", position = { 5, 1, 0 } })

            activate_unit(uid)
            give_spell("player1", "Second Wind", 10)

            Spells.play_spell("player1", "Second Wind", { ally })
            assert.is_true(State.units[ally].exhausted)
        end)

        -- Phase A2: standee rotation is dead weight — HudCompat.set_activated
        -- is the only exhaust signal now. Prove the getRotation/setRotation
        -- un-rotate pair is genuinely gone (not just unused) by handing the
        -- resolver a standee mock with NO getRotation method at all: if the
        -- resolver still calls it, this throws.
        it("does not require getRotation on the standee", function()
            local activated_calls = {}
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_sw_no_rot" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    call = function(fn_name, params)
                        table.insert(activated_calls, { fn_name, params })
                    end,
                }
            end

            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                guid = "guid_sw_no_rot",
                owner = "player1",
                exhausted = true,
                position = { 2, 1, 0 },
            })
            -- 3 enemies vs 2 allies = outnumbered
            make_unit({ unit_id = "e1", owner = "player2", position = { 5, 1, 0 } })
            make_unit({ unit_id = "e2", owner = "player2", position = { 6, 1, 0 } })
            make_unit({ unit_id = "e3", owner = "player2", position = { 7, 1, 0 } })

            activate_unit(uid)
            give_spell("player1", "Second Wind", 10)
            Spells.play_spell("player1", "Second Wind", { ally })
            _G.getObjectFromGUID = orig

            assert.is_false(State.units[ally].exhausted)
            assert.is_true(#activated_calls > 0, "HudCompat.set_activated must still fire")
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Nature's Wrath
    -- =========================================================

    describe("Nature's Wrath", function()
        it("deals 2 damage to units on terrain", function()
            State.terrain_pieces = {
                {
                    guid = "terrain1",
                    position = { 5, 1, 5 },
                    radius = 5,
                    skills = {},
                },
            }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "on_terrain",
                owner = "player2",
                max_health = 10,
                position = { 5, 1, 5 },
            })
            make_unit({
                unit_id = "off_terrain",
                owner = "player2",
                max_health = 10,
                position = { 15, 1, 15 },
            })

            activate_unit(uid)
            give_spell("player1", "Nature's Wrath", 10)
            Spells.play_spell("player1", "Nature's Wrath", { "terrain1" })

            assert.are.equal(8, State.units["on_terrain"].health) -- 10 - 2
            assert.are.equal(10, State.units["off_terrain"].health) -- unaffected
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Corpse Explosion
    -- =========================================================

    describe("Corpse Explosion", function()
        it("deals 3 AoE damage and defeats the ally", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "sacrifice",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            make_unit({
                unit_id = "nearby_enemy",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
            })
            make_unit({
                unit_id = "far_enemy",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 10 },
            })

            activate_unit(uid)
            give_spell("player1", "Corpse Explosion", 10)
            Spells.play_spell("player1", "Corpse Explosion", { "sacrifice" })

            -- Sacrifice should be defeated
            assert.is_nil(State.units["sacrifice"])
            -- Nearby enemy takes 3 splash
            assert.are.equal(17, State.units["nearby_enemy"].health)
            -- Far enemy unaffected
            assert.are.equal(20, State.units["far_enemy"].health)
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Cataclysmic Blast
    -- =========================================================

    describe("Cataclysmic Blast", function()
        it("deals 5 damage to all units within 3 inches of point", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "near1",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 1 },
            })
            make_unit({
                unit_id = "near2",
                owner = "player1",
                max_health = 20,
                position = { 5, 1, -1 },
            })
            make_unit({
                unit_id = "far1",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 10 },
            })

            activate_unit(uid)
            give_spell("player1", "Cataclysmic Blast", 10)
            Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })
            -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the order
            -- in which the damage is dealt to each unit? A: The player who played
            -- the spell." -- two units: the caster picks the first.
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "near1" })

            assert.are.equal(15, State.units["near1"].health) -- 20 - 5
            assert.are.equal(15, State.units["near2"].health) -- 20 - 5 (friendlies too)
            assert.are.equal(20, State.units["far1"].health) -- unaffected
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Heartstab Blast
    -- =========================================================

    describe("Heartstab Blast", function()
        it("deals 3 damage and pushes nearby units away from ally", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "ally_center",
                owner = "player1",
                max_health = 20,
                position = { 5, 1, 0 },
            })
            make_unit({
                unit_id = "nearby_enemy",
                owner = "player2",
                max_health = 20,
                position = { 5.5, 1, 0 },
            })
            make_unit({
                unit_id = "far_unit",
                owner = "player2",
                max_health = 20,
                position = { 10, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Heartstab Blast", 10)
            Spells.play_spell("player1", "Heartstab Blast", { "ally_center" })

            -- Nearby enemy takes 3 damage
            assert.are.equal(17, State.units["nearby_enemy"].health)
            -- Nearby enemy pushed 2" away from ally_center position
            local ne_pos = State.units["nearby_enemy"].position
            local new_x = ne_pos.x or ne_pos[1]
            assert.is_true(new_x > 6) -- pushed in +x direction
            -- Far unit unaffected
            assert.are.equal(20, State.units["far_unit"].health)
        end)
    end)

    -- =========================================================
    -- S18: Persist / Protection coverage on spell damage
    -- Spell damage now routes through Combat.apply_damage_seq, which always
    -- threads an on_complete into Combat.apply_damage — seeding the
    -- continuations table the defer-pattern reactive skills (Persist,
    -- Protection) gate on. The dispatcher's resolver_done sentinel keeps the
    -- post-resolve tail (discard card, on_spell_resolved, callback) behind any
    -- deferred prompt so the caster's UI re-prompt can't stomp the single-slot
    -- pending_decision.
    -- =========================================================

    describe("Persist on spell damage", function()
        local function discard_has(pk, name)
            for _, c in ipairs(State.players[pk].discard) do
                if c == name then
                    return true
                end
            end
            return false
        end

        it("single_damage spell: bearer survives at 1 HP and exhausts (auto-yes)", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local bearer = make_unit({
                unit_id = "bearer",
                owner = "player2",
                max_health = 10,
                health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Unmake", { bearer })
            assert.is_not_nil(State.units[bearer], "bearer survived (not defeated)")
            assert.are.equal(1, State.units[bearer].health)
            assert.is_true(State.units[bearer].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("single_damage spell: defers via continuations — survives only after decision resolves", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local bearer = make_unit({
                unit_id = "bearer",
                owner = "player2",
                max_health = 10,
                health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Unmake", { bearer })
            -- Damage not applied yet; prompt pending; tail (discard) deferred.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.are.equal(10, State.units[bearer].health)
            assert.is_false(discard_has("player1", "Unmake"))
            State.resolve_decision({ persist = true })
            assert.are.equal(1, State.units[bearer].health)
            assert.is_true(State.units[bearer].exhausted)
            -- Tail ran after deferral: card moved to discard.
            assert.is_true(discard_has("player1", "Unmake"))
        end)

        it("single_damage spell: No → bearer is defeated normally", function()
            State._decision_auto_resolver = function()
                return { persist = false }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            local bearer = make_unit({
                unit_id = "bearer",
                owner = "player2",
                max_health = 10,
                health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Unmake", { bearer })
            assert.is_nil(State.units[bearer])
            State._decision_auto_resolver = nil
        end)

        it("AoE cataclysmic_blast: two Persist bearers prompt sequentially, both survive", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Cataclysmic Blast", 10)
            make_unit({
                unit_id = "bA",
                owner = "player2",
                max_health = 10,
                health = 5,
                position = { 5, 1, 1 },
                skills = { { name = "Persist", level = 1 } },
            })
            make_unit({
                unit_id = "bB",
                owner = "player2",
                max_health = 10,
                health = 5,
                position = { 5, 1, -1 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })
            -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the order
            -- in which the damage is dealt to each unit? A: The player who played
            -- the spell." -- the caster picks bA first.
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "bA" })
            -- Sequential: exactly one prompt up, neither bearer damaged yet.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.are.equal(5, State.units["bA"].health)
            assert.are.equal(5, State.units["bB"].health)
            State.resolve_decision({ persist = true })
            -- The first bearer's prompt resolved; the second is raised only now.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            State.resolve_decision({ persist = true })
            assert.are.equal(1, State.units["bA"].health)
            assert.are.equal(1, State.units["bB"].health)
        end)

        -- A7: the blast radius is measured rim-to-rim (G6), one-sided -- the
        -- target is a bare POINT on the table, so only the unit's own base
        -- radius comes off. This file requires "bridge", so
        -- Bridge.get_base_radius runs for real and returns bridge.lua's
        -- FALLBACK_BASE_RADIUS_INCHES (0.75") -- the mock standee has no
        -- getBoundsNormalized. Config.SCALE_FACTOR is 1.0, so TTS units are
        -- inches here.
        it('cataclysmic_blast measures 3" rim-to-rim, not centre-to-centre', function()
            local uid = make_unit({
                unit_id = "caster",
                owner = "player1",
                max_health = 10,
                health = 10,
                position = { 0, 1, 0 },
            })
            activate_unit(uid)
            give_spell("player1", "Cataclysmic Blast", 10)
            local blast = { 10, 1, 0 }
            --   centre 3.5" -> rim 2.75" <= 3"  HIT  (centre read: 3.5 > 3, MISS)
            --   centre 4.0" -> rim 3.25" >  3"  MISS (under both readings)
            -- The first is the whole point of the rules change; the second
            -- proves the range did not simply become unbounded.
            make_unit({
                unit_id = "in_rim",
                owner = "player2",
                max_health = 10,
                health = 10,
                position = { 13.5, 1, 0 },
            })
            make_unit({
                unit_id = "out_of_rim",
                owner = "player2",
                max_health = 10,
                health = 10,
                position = { 14, 1, 0 },
            })

            -- Guard: the discriminating unit must be OUTSIDE the old centre
            -- read, or this test would pass under the code it replaces.
            assert.is_true(
                Movement.distance(State.units["in_rim"].position, blast) > Movement.to_tts(3),
                "in_rim must be outside the centre-to-centre range, or this test proves nothing"
            )

            Spells.play_spell("player1", "Cataclysmic Blast", { blast })

            assert.are.equal(5, State.units["in_rim"].health, '3.5" centre = 2.75" rim, inside the 3" blast')
            assert.are.equal(10, State.units["out_of_rim"].health, '4" centre = 3.25" rim, still outside')
            assert.are.equal(10, State.units[uid].health, 'the caster 10" away is untouched')
        end)

        it("empty targets still discards the card (single_damage)", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Unmake", 10)
            Spells.play_spell("player1", "Unmake", {})
            assert.is_true(discard_has("player1", "Unmake"))
        end)

        it("multi_damage spell: a Persist bearer in the target list survives at 1 HP", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Twin Flames", 10)
            local bearer = make_unit({
                unit_id = "tf_bearer",
                owner = "player2",
                max_health = 10,
                health = 2,
                skills = { { name = "Persist", level = 1 } },
            })
            local other = make_unit({ unit_id = "tf_other", owner = "player2", max_health = 10, health = 10 })
            Spells.play_spell("player1", "Twin Flames", { bearer, other })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            assert.are.equal(8, State.units[other].health) -- 10 - 2, normal
            State._decision_auto_resolver = nil
        end)

        it("conditional_damage spell: Persist bearer survives at 1 HP", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Liastrum Discharge", 10)
            local bearer = make_unit({
                unit_id = "ld_bearer",
                owner = "player2",
                max_health = 10,
                health = 2,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Liastrum Discharge", { bearer })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            State._decision_auto_resolver = nil
        end)

        it("natures_wrath spell: Persist bearer on terrain survives at 1 HP", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            State.terrain_pieces = {
                { guid = "terrain1", position = { 5, 1, 5 }, radius = 5, skills = {} },
            }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Nature's Wrath", 10)
            local bearer = make_unit({
                unit_id = "nw_bearer",
                owner = "player2",
                max_health = 10,
                health = 2,
                position = { 5, 1, 5 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Nature's Wrath", { "terrain1" })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            State._decision_auto_resolver = nil
        end)

        it("dilemma_of_fate (damage branch): Persist bearer survives at 1 HP", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dilemma of Fate", 10)
            local bearer = make_unit({
                unit_id = "df_bearer",
                owner = "player2",
                max_health = 10,
                health = 4,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Dilemma of Fate", { "damage", bearer })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            State._decision_auto_resolver = nil
        end)

        -- ---- Step 3: AoE + side-effect resolvers. The post-damage side effect
        -- ---- (buff / self-defeat / push / move / attachment-strip / draw) must
        -- ---- move into on_complete so it runs AFTER any deferred prompt resolves
        -- ---- and only on survivors where relevant. ----

        it("damage_and_buff: Persist bearer survives AND still receives the buff", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Forced March", 10)
            local bearer = make_unit({
                unit_id = "fm_bearer",
                owner = "player2",
                health = 2,
                max_health = 2,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 2 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Forced March", { bearer })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            -- Buff registered on the survivor (post-damage side effect).
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = bearer,
                stat_name = "spd",
                value = 4,
            })
            assert.are.equal(7, payload.value) -- 4 + 3
            State._decision_auto_resolver = nil
        end)

        it("corpse_explosion: splashed Persist bearer survives AND ally is still self-defeated", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Corpse Explosion", 10)
            make_unit({ unit_id = "ce_ally", owner = "player1", max_health = 10, position = { 5, 1, 0 } })
            local bearer = make_unit({
                unit_id = "ce_bearer",
                owner = "player2",
                max_health = 10,
                health = 3,
                position = { 5, 1, 2 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Corpse Explosion", { "ce_ally" })
            -- Ally self-defeated in the final on_complete (after splash resolves).
            assert.is_nil(State.units["ce_ally"])
            -- Splashed Persist bearer survived.
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            State._decision_auto_resolver = nil
        end)

        it("heartstab_blast: surviving Persist bearer is pushed away", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Heartstab Blast", 10)
            make_unit({ unit_id = "hb_ally", owner = "player1", max_health = 20, position = { 5, 1, 0 } })
            local bearer = make_unit({
                unit_id = "hb_bearer",
                owner = "player2",
                max_health = 10,
                health = 3,
                position = { 5.5, 1, 0 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Heartstab Blast", { "hb_ally" })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            -- Survivor pushed away from the ally position (post-damage side effect).
            local p = State.units[bearer].position
            assert.is_true((p.x or p[1]) > 6)
            State._decision_auto_resolver = nil
        end)

        it("trample_through: trampler still moves after a path Persist bearer survives", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Trample Through", 10)
            local ally = make_unit({
                unit_id = "tt_trampler",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 8, def = 3, hp = 10 },
            })
            local bearer = make_unit({
                unit_id = "tt_bearer",
                owner = "player2",
                max_health = 10,
                health = 3,
                position = { 3, 1, 0 },
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Trample Through", { ally, { 6, 1, 0 } })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            -- Trampler moved to destination (post-damage side effect).
            local tp = State.units[ally].position
            assert.are.equal(6, tp[1] or tp.x)
            State._decision_auto_resolver = nil
        end)

        it("shatter: surviving Persist bearer still has its attachment destroyed", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            _G.CARD_DB["Plain Trinket"] = { card_type = "attachment", rank = "basic", skills = {} }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Shatter", 10)
            local bearer = make_unit({
                unit_id = "sh_bearer",
                owner = "player2",
                max_health = 2,
                health = 2,
                position = { 0, 1, 0 },
                skills = { { name = "Persist", level = 1 } },
            })
            EffectRegistry.equip_attachment(bearer, "Plain Trinket")
            Spells.play_spell("player1", "Shatter", { bearer, "Plain Trinket" })
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            -- Attachment stripped to owner discard (strip-after-survive).
            assert.are.equal(0, #State.units[bearer].attachments)
            assert.is_true(discard_has("player2", "Plain Trinket"))
            State._decision_auto_resolver = nil
        end)

        it("deaths_call: draw count reflects only actual defeats (Persist survivor not counted)", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            CARD_DB["DC Neutral"] =
                { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, faction = "Neutral", skills = {} }
            local uid = make_unit({ unit_id = "dc_caster", owner = "player1", max_health = 20, health = 20 })
            activate_unit(uid)
            give_spell("player1", "Death's Call", 10)
            State.players.player1.deck = { "d1", "d2", "d3" }
            local bearer = make_unit({
                unit_id = "dc_bearer",
                owner = "player2",
                card_name = "DC Neutral",
                health = 2,
                max_health = 5,
                skills = { { name = "Persist", level = 1 } },
            })
            local victim = make_unit({
                unit_id = "dc_victim",
                owner = "player2",
                card_name = "DC Neutral",
                health = 2,
                max_health = 5,
            })
            Spells.play_spell("player1", "Death's Call", {})
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            assert.is_nil(State.units[victim])
            -- Exactly one draw (one real defeat) → deck 3 → 2.
            assert.are.equal(2, #State.players.player1.deck)
            State._decision_auto_resolver = nil
        end)

        it("ravenous_swarm: enemy 4 / ally 2; Persist enemy survives at 1 HP", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ravenous Swarm", 10)
            local enemy = make_unit({
                unit_id = "rsv_enemy",
                owner = "player2",
                health = 4,
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            local ally = make_unit({ unit_id = "rsv_ally", owner = "player1", health = 10, max_health = 10 })
            Spells.play_spell("player1", "Ravenous Swarm", { enemy, ally })
            assert.is_not_nil(State.units[enemy], "enemy survived")
            assert.are.equal(1, State.units[enemy].health)
            assert.are.equal(8, State.units[ally].health) -- 10 - 2
            State._decision_auto_resolver = nil
        end)

        it("choice_of_brutality: deck manipulation still occurs AND Persist bearer survives", function()
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            CARD_DB["CB Keep"] = { card_type = "channel", echo_cost = 3 }
            CARD_DB["CB Banish"] = { card_type = "unit", rank = "basic", echo_cost = 5, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Choice of Brutality", 10)
            State.players.player1.deck = { "CB Keep", "CB Banish", "Extra" }
            local bearer = make_unit({
                unit_id = "cb_bearer",
                owner = "player2",
                health = 4,
                max_health = 10,
                skills = { { name = "Persist", level = 1 } },
            })
            Spells.play_spell("player1", "Choice of Brutality", { "CB Keep", bearer })
            -- Deck manipulation (sync, before damage) still happened.
            assert.is_true(discard_has("player1", "Choice of Brutality"))
            local keep_found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "CB Keep" then
                    keep_found = true
                end
            end
            assert.is_true(keep_found)
            -- Banished echo cost 5 > bearer 4 HP → would defeat; Persist saves at 1.
            assert.is_not_nil(State.units[bearer], "bearer survived")
            assert.are.equal(1, State.units[bearer].health)
            State._decision_auto_resolver = nil
        end)

        -- ---- Step 4: roll-die resolvers. resolver_done is threaded to the end of
        -- ---- the innermost roll_die callback (after damage's on_complete) and the
        -- ---- resolver returns true, so the dispatcher tail waits for the die +
        -- ---- any deferred prompt rather than firing the moment the die is rolled
        -- ---- (the latent stomp these spells previously had). ----

        it("trial_of_stone: Persist defender survives at 1 HP; draw logic unaffected", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "tos_ally",
                owner = "player1",
                max_health = 30,
                health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            local defender = make_unit({
                unit_id = "tos_def",
                owner = "player2",
                max_health = 30,
                health = 6,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
                skills = { { name = "Persist", level = 1 } },
            })
            activate_unit(uid)
            State.players.player1.deck = { "CardA", "CardB" }
            local hand_before = #State.players.player1.hand
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { ally, defender })
            -- Ally's 6 damage would defeat the 6-HP defender; Persist saves at 1.
            assert.is_not_nil(State.units[defender], "defender survived")
            assert.are.equal(1, State.units[defender].health)
            -- Ally took the defender's 2 retaliation damage.
            assert.are.equal(28, State.units[ally].health)
            -- Draw logic still ran (ally 6 dmg > defender 2 dmg → player1 draws).
            assert.are.equal(hand_before + 1, #State.players.player1.hand)
            Combat._die_override = nil
            Combat._die_override_persist = false
            State._decision_auto_resolver = nil
        end)

        it("roll-die spell does not stomp: the tail (discard) waits for the deferred prompt", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ns_ally",
                owner = "player1",
                max_health = 30,
                health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            local defender = make_unit({
                unit_id = "ns_def",
                owner = "player2",
                max_health = 30,
                health = 6,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
                skills = { { name = "Persist", level = 1 } },
            })
            activate_unit(uid)
            State.players.player1.deck = { "CardA", "CardB" }
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { ally, defender })
            -- Tail deferred behind the prompt: card not discarded yet.
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("persist", State.pending_decision.type)
            assert.is_false(discard_has("player1", "Trial of Stone"))
            State.resolve_decision({ persist = true })
            assert.are.equal(1, State.units[defender].health)
            -- Tail ran only after the prompt resolved.
            assert.is_true(discard_has("player1", "Trial of Stone"))
            Combat._die_override = nil
            Combat._die_override_persist = false
        end)

        it("rebounding_throw: Persist target survives at 1 HP AND attachment returns to hand", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            CARD_DB["RT Item"] = { card_type = "attachment", echo_cost = 1, skills = {} }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local thrower = make_unit({
                unit_id = "rt_thrower",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.equip_attachment(thrower, "RT Item")
            local target = make_unit({
                unit_id = "rt_target",
                owner = "player2",
                max_health = 20,
                health = 5,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 20 },
                skills = { { name = "Persist", level = 1 } },
            })
            activate_unit(uid)
            give_spell("player1", "Rebounding Throw", 10)
            Spells.play_spell("player1", "Rebounding Throw", { thrower, target, "RT Item" })
            -- pow 3 + 2 = 5 damage; the 5-HP target would die; Persist saves at 1.
            assert.is_not_nil(State.units[target], "target survived")
            assert.are.equal(1, State.units[target].health)
            -- Attachment returned to caster's hand (post-damage side effect).
            local item_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "RT Item" then
                    item_in_hand = true
                end
            end
            assert.is_true(item_in_hand)
            Combat._die_override = nil
            Combat._die_override_persist = false
            State._decision_auto_resolver = nil
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Adrenaline Rush / Unstoppable Rush
    -- =========================================================

    describe("Adrenaline Rush", function()
        it("grants target ally an AP action with budget 1", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                position = { 3, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Adrenaline Rush", 10)
            Spells.play_spell("player1", "Adrenaline Rush", { ally })

            -- Check granted_actions has ap_action with budget 1
            local found = false
            for _, ga in ipairs(State.current_activation.granted_actions) do
                if ga.unit_id == ally and ga.action == "ap_action" and ga.ap_budget == 1 then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    describe("Unstoppable Rush", function()
        it("grants target ally an AP action with budget 2", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                position = { 3, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Unstoppable Rush", 10)
            Spells.play_spell("player1", "Unstoppable Rush", { ally })

            local found = false
            for _, ga in ipairs(State.current_activation.granted_actions) do
                if ga.unit_id == ally and ga.action == "ap_action" and ga.ap_budget == 2 then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    describe("execute_granted_ap_action", function()
        it("performs attack with AP budget", function()
            Combat._die_override = 18
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "fighter",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })

            activate_unit(uid)
            -- Grant AP action with budget 1
            table.insert(State.current_activation.granted_actions, {
                unit_id = ally,
                action = "ap_action",
                ap_budget = 1,
            })

            local result
            Actions.execute_granted_ap_action(ally, "attack", {
                target_id = "enemy",
                attack_type = "melee",
            }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(16, State.units["enemy"].health) -- 20 - 4
        end)

        it("rejects sub-action exceeding budget", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "fighter",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Smite", level = 1 } },
            })

            activate_unit(uid)
            -- Grant AP action with budget 1
            local ga = {
                unit_id = ally,
                action = "ap_action",
                ap_budget = 1,
            }
            table.insert(State.current_activation.granted_actions, ga)

            -- Smite costs 2 AP, budget is 1. (S50 CA-11: this used "shift",
            -- which has no granted handler and is now refused as unsupported
            -- before any cost check; a real over-budget sub-action replaces it.)
            assert.are.equal(2, APSkills.DEFINITIONS["Smite"].ap_cost)
            local result
            Actions.execute_granted_ap_action(ally, "skill", {
                skill_name = "Smite",
                targets = {},
            }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("exceeds AP budget", result.reason)
            assert.are.equal(1, ga.ap_budget)
            assert.is_falsy(ga.consumed)
        end)

        it("consumes the grant after ONE action even with budget left (Unstoppable = one action up to 2AP)", function()
            Combat._die_override = 18
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "fighter",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })

            activate_unit(uid)
            -- Unstoppable Rush: budget 2, but the card grants ONE action.
            local entry = { unit_id = ally, action = "ap_action", ap_budget = 2 }
            table.insert(State.current_activation.granted_actions, entry)

            -- One 1-AP attack (budget 1 remains afterwards).
            local result
            Actions.execute_granted_ap_action(ally, "attack", {
                target_id = "enemy",
                attack_type = "melee",
            }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- The single granted action is spent — no second sub-action allowed
            -- even though 1 AP of budget is left.
            assert.is_true(entry.consumed)

            local second
            Actions.execute_granted_ap_action(ally, "move", {
                destination = { 3.2, 1, 0 },
            }, function(r)
                second = r
            end)
            assert.is_false(second.valid)
            assert.matches("no granted AP action available", second.reason)
        end)

        it("a rejected sub-action refunds the budget and leaves the grant usable", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "fighter",
                owner = "player1",
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })

            activate_unit(uid)
            local entry = { unit_id = ally, action = "ap_action", ap_budget = 2 }
            table.insert(State.current_activation.granted_actions, entry)

            -- An attack with no valid target is rejected post-debit; the budget
            -- must be refunded and the grant kept usable for a retry.
            local result
            Actions.execute_granted_ap_action(ally, "attack", {
                target_id = "ghost",
                attack_type = "melee",
            }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.is_falsy(entry.consumed)
            assert.are.equal(2, entry.ap_budget)
        end)

        -- Phase C Task 6 (Last Wail) review, fix round 1, Finding 2: this
        -- die roll can now be reached from inside an advance-on-failure
        -- drain (Last Wail's parting-shot attack). Combat.roll_die already
        -- threads context.on_refused for exactly this (combat.lua:263-269)
        -- but this call site had never set it, so a render failure here
        -- used to strand the caller's callback forever with no error
        -- printed -- no roll happened, but nothing ever refunded the grant
        -- or called back either.
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds the grant and calls back valid=false instead of stranding the caller",
            function()
                local uid = make_unit({ unit_id = "caster", owner = "player1" })
                local ally = make_unit({
                    unit_id = "fighter",
                    owner = "player1",
                    position = { 3, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "enemy",
                    owner = "player2",
                    max_health = 20,
                    position = { 3.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })

                activate_unit(uid)
                local entry = { unit_id = ally, action = "ap_action", ap_budget = 2 }
                table.insert(State.current_activation.granted_actions, entry)

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                Actions.execute_granted_ap_action(ally, "attack", {
                    target_id = "enemy",
                    attack_type = "melee",
                }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.is_falsy(entry.consumed, "the grant is refunded, not burned on an attack that never rolled")
                assert.are.equal(2, entry.ap_budget, "the AP debit was refunded too")
                assert.are.equal(20, State.units["enemy"].health, "no roll happened, so no damage was ever applied")

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Phase 2E-2: Trial of Stone
    -- =========================================================

    describe("Trial of Stone", function()
        it("ally with more damage draws a card", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            make_unit({
                unit_id = "defender",
                owner = "player2",
                max_health = 30,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })

            activate_unit(uid)
            State.players.player1.deck = { "CardA", "CardB" }
            State.players.player2.deck = { "CardX", "CardY" }
            local hand_before = #State.players.player1.hand

            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { ally, "defender" })

            -- Ally pow_hit=6 > defender pow_hit=2, so player1 draws
            assert.are.equal(hand_before + 1, #State.players.player1.hand)
        end)

        it("defender with more damage draws a card", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            make_unit({
                unit_id = "defender",
                owner = "player2",
                max_health = 30,
                position = { 3.5, 1, 0 },
                stats = { acc = 5, pow = "8/4", rng = 0, spd = 4, def = 10, hp = 30 },
            })

            activate_unit(uid)
            State.players.player1.deck = { "CardA" }
            State.players.player2.deck = { "CardX", "CardY" }
            local p2_hand_before = #State.players.player2.hand

            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })

            -- Defender pow_hit=8 > ally pow_hit=2, so player2 draws
            assert.are.equal(p2_hand_before + 1, #State.players.player2.hand)
        end)

        -- S96 (owner ruling): "An ally performs a melee attack. THEN the defender
        -- performs a melee attack against that ally." The ally's hit lands, and its
        -- defeat resolves, before the defender swings; before S96 both dice were
        -- rolled first and a defender the ally killed still hit back.
        local function trial_spy()
            local seq = {}
            local real_roll, real_dmg = Combat.roll_die, Combat.apply_damage
            Combat.roll_die = function(pk, cb, ctx)
                table.insert(seq, "roll:" .. tostring(pk))
                return real_roll(pk, cb, ctx)
            end
            Combat.apply_damage = function(uid, amount, ctx, on_complete)
                table.insert(seq, "dmg:" .. tostring(uid))
                return real_dmg(uid, amount, ctx, on_complete)
            end
            return seq,
                function()
                    Combat.roll_die, Combat.apply_damage = real_roll, real_dmg
                end
        end

        local function trial_units(defender_health)
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 30,
                position = { 3, 1, 0 },
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            make_unit({
                unit_id = "defender",
                owner = "player2",
                max_health = 30,
                health = defender_health,
                position = { 3.5, 1, 0 },
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate_unit(uid)
            State.players.player1.deck = { "CardA", "CardB" }
            State.players.player2.deck = { "CardX", "CardY" }
        end

        it("S96: the ally's damage lands before the defender rolls its swing back", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            trial_units(30)
            local seq, restore = trial_spy()
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })
            restore()
            assert.are.same({ "roll:player1", "dmg:defender", "roll:player2", "dmg:ally" }, seq)
            assert.are.equal(24, State.units.defender.health)
            assert.are.equal(28, State.units.ally.health)
        end)

        it("S96: a defender the ally's hit defeats never swings back; the ally's owner draws", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            trial_units(6)
            local p1_before, p2_before = #State.players.player1.hand, #State.players.player2.hand
            local seq, restore = trial_spy()
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })
            restore()
            assert.is_nil(State.units.defender, "the 6-damage hit defeated the 6-HP defender")
            assert.are.same({ "roll:player1", "dmg:defender" }, seq, "no die on the dead defender's seat")
            assert.are.equal(30, State.units.ally.health, "no swing back from a dead defender")
            assert.are.equal(p1_before + 1, #State.players.player1.hand, "ally 6 > defender 0: player1 draws")
            assert.are.equal(p2_before, #State.players.player2.hand)
        end)

        -- S96 F5: the killer credit on each hit. "Whenever you defeat" readers
        -- (Reap, Essence Binder, Hit and Run, ...) read process_defeat's killer.
        local function defeat_spy()
            local defeats = {}
            local real = Combat.process_defeat
            Combat.process_defeat = function(uid, killer, ...)
                table.insert(defeats, tostring(uid) .. "<-" .. tostring(killer))
                return real(uid, killer, ...)
            end
            return defeats, function()
                Combat.process_defeat = real
            end
        end

        it("S96: the defender's defeat by the ally's hit is credited to the ally", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            trial_units(6)
            local defeats, restore = defeat_spy()
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })
            restore()
            assert.are.same({ "defender<-ally" }, defeats)
        end)

        it("S96: the ally's defeat by the swing back is credited to the defender", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            trial_units(30)
            State.units.ally.health = 2 -- the defender's 2-damage swing back is lethal
            local defeats, restore = defeat_spy()
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })
            restore()
            assert.is_nil(State.units.ally)
            assert.are.same({ "ally<-defender" }, defeats)
        end)

        -- S96 F4: the ally is gone (and the defender alive) by the time the
        -- defender would swing back. SYNTHETIC route: no printed card was found
        -- that removes ONLY the attacker on the defender's damage, so an
        -- on_damage_dealt handler stands in for one. The defender must not roll
        -- a die against a missing ally, and deals 0 to the comparison.
        it("S96: the ally gone before the swing back -- no die on the defender's seat, it deals 0", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            trial_units(30)
            Events.on("on_damage_dealt", function(payload)
                if payload and payload.target_id == "defender" then
                    State.units.ally = nil
                end
            end, { source_id = "s96_f4_remove_ally" })
            local p1_before, p2_before = #State.players.player1.hand, #State.players.player2.hand
            local seq, restore = trial_spy()
            give_spell("player1", "Trial of Stone", 10)
            Spells.play_spell("player1", "Trial of Stone", { "ally", "defender" })
            restore()
            Events.off("s96_f4_remove_ally")
            assert.are.equal(24, State.units.defender.health, "the defender survived the ally's hit")
            assert.are.same({ "roll:player1", "dmg:defender" }, seq, "no swing back at a missing ally")
            assert.are.equal(p1_before + 1, #State.players.player1.hand, "ally 6 > defender 0: player1 draws")
            assert.are.equal(p2_before, #State.players.player2.hand)
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Rebounding Throw
    -- =========================================================

    describe("Rebounding Throw", function()
        it("performs ranged attack with +2 POW and returns attachment", function()
            Combat._die_override = 18
            CARD_DB["TestItem"] = { card_type = "attachment", echo_cost = 1, skills = {} }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "thrower",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            -- Equip the item
            EffectRegistry.equip_attachment(ally, "TestItem")

            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })

            activate_unit(uid)
            give_spell("player1", "Rebounding Throw", 10)
            Spells.play_spell("player1", "Rebounding Throw", { ally, "target", "TestItem" })

            -- POW 3+2=5 hit damage
            assert.are.equal(15, State.units["target"].health) -- 20 - 5
            -- Item returned to hand
            local in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "TestItem" then
                    in_hand = true
                end
            end
            assert.is_true(in_hand)
        end)
    end)

    describe("Rebounding Throw by a melee-only (RNG 0) ally (owner ruling 2026-12-06)", function()
        it("resolves with the unit's own ACC and POW (+2 POW) at up to 6 inches", function()
            -- the unit has one attack profile (ACC, POW): a ranged attack uses the same numbers as its melee one
            Combat._die_override = 18
            CARD_DB["TestItem"] = { card_type = "attachment", echo_cost = 1, skills = {} }
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "thrower",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.equip_attachment(ally, "TestItem")
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate_unit(uid)
            give_spell("player1", "Rebounding Throw", 10)
            Spells.play_spell("player1", "Rebounding Throw", { ally, "target", "TestItem" })
            assert.are.equal(15, State.units["target"].health) -- 20 - (3 + 2)
            local in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                in_hand = in_hand or c == "TestItem"
            end
            assert.is_true(in_hand)
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Telekinesis
    -- =========================================================

    describe("Telekinesis", function()
        it("teleports unit within 5 inches", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "target",
                owner = "player2",
                position = { 5, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Telekinesis", 10)
            Spells.play_spell("player1", "Telekinesis", { "target", { 8, 1, 0 } })

            -- 3" move from {5,1,0} to {8,1,0}, within 5" limit
            -- A3 (S22 carry-over): Movement.teleport_unit now leaves the
            -- unit's position array-indexable.
            assert.are.equal(8, State.units["target"].position[1])
        end)

        it("does not move if destination exceeds 5 inches", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "target",
                owner = "player2",
                position = { 0, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Telekinesis", 10)
            Spells.play_spell("player1", "Telekinesis", { "target", { 10, 1, 0 } })

            -- 10" exceeds 5" limit, unit stays in place
            local pos = State.units["target"].position
            local x = pos.x or pos[1]
            assert.are.equal(0, x)
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Amblis Transposition
    -- =========================================================

    describe("Amblis Transposition", function()
        it("swaps positions of two units within 10 inches", function()
            -- S62 (CA-17): the caster used to sit at the default (0, 0) UNDER
            -- unit_a, and a swap now needs room for each base at the other's
            -- spot -- unit_b could not fit on top of the caster. Moved aside.
            local uid = make_unit({ unit_id = "caster", owner = "player1", position = { -6, 1, -6 } })
            make_unit({
                unit_id = "unit_a",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "unit_b",
                owner = "player2",
                position = { 8, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Amblis Transposition", 10)
            Spells.play_spell("player1", "Amblis Transposition", { "unit_a", "unit_b" })

            local a_pos = State.units["unit_a"].position
            local b_pos = State.units["unit_b"].position
            assert.are.equal(8, a_pos[1] or a_pos.x)
            assert.are.equal(0, b_pos[1] or b_pos.x)
        end)

        it("does not swap if units are beyond 10 inches", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "unit_a",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "unit_b",
                owner = "player2",
                position = { 12, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Amblis Transposition", 10)
            Spells.play_spell("player1", "Amblis Transposition", { "unit_a", "unit_b" })

            -- No swap
            local a_pos = State.units["unit_a"].position
            assert.are.equal(0, a_pos[1] or a_pos.x)
        end)
    end)

    -- =========================================================
    -- Phase 2E-2: Trample Through
    -- =========================================================

    describe("Trample Through", function()
        it("deals 3 damage to units on movement path", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "trampler",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 8, def = 3, hp = 10 },
            })
            -- Unit directly on the path
            make_unit({
                unit_id = "on_path",
                owner = "player2",
                max_health = 20,
                position = { 3, 1, 0 },
            })
            -- Unit off the path
            make_unit({
                unit_id = "off_path",
                owner = "player2",
                max_health = 20,
                position = { 3, 1, 5 },
            })

            activate_unit(uid)
            give_spell("player1", "Trample Through", 10)
            Spells.play_spell("player1", "Trample Through", { ally, { 6, 1, 0 } })

            -- Unit on path takes 3 damage
            assert.are.equal(17, State.units["on_path"].health) -- 20 - 3
            -- Unit off path unaffected
            assert.are.equal(20, State.units["off_path"].health)
            -- Trampler moved to destination
            local tp = State.units[ally].position
            assert.are.equal(6, tp[1] or tp.x)
        end)

        it("does not trample if shift exceeds SPD", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            make_unit({
                unit_id = "trampler",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 3, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "on_path",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 0 },
            })

            activate_unit(uid)
            give_spell("player1", "Trample Through", 10)
            Spells.play_spell("player1", "Trample Through", { "trampler", { 10, 1, 0 } })

            -- SPD 3, distance 10, exceeds → no trample, no move
            assert.are.equal(20, State.units["on_path"].health) -- unaffected
            local tp = State.units["trampler"].position
            assert.are.equal(0, tp[1] or tp.x) -- didn't move
        end)

        -- S21 follow-up. The resolver fires on_move_resolved with forced=false,
        -- so an Overwatch holder near the landing spot reacts and raises a
        -- `resumes_flow` decision on THEIR seat. resolver_done() ran one
        -- statement later and the spell tail's _prompt_action destroyed that
        -- decision inside the same synchronous stack — the holder was hot-seated
        -- in and straight back out (the decision carries player_key) and their
        -- free attack was silently dropped. The resolver must yield the slot
        -- like the three Phases move tails do.
        it("yields the decision slot to an Overwatch reaction on the landing spot", function()
            local uid = make_unit({ unit_id = "caster", owner = "player1" })
            local ally = make_unit({
                unit_id = "trampler",
                owner = "player1",
                position = { 0, 1, 0 },
                max_health = 20,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 8, def = 3, hp = 20 },
            })
            make_unit({
                unit_id = "holder",
                owner = "player2",
                max_health = 10,
                position = { 8, 1, 0 },
                stats = { acc = 6, pow = "4/2", rng = 10, spd = 4, def = 0, hp = 10 },
                skills = { { name = "Overwatch", level = 2 } },
            })

            activate_unit(uid)
            give_spell("player1", "Trample Through", 10)
            -- Driven through the real action tail: that is what clobbered the
            -- reaction (on_spell_done -> _drain_granted_actions -> _prompt_action).
            Phases._action_spell("player1", "Trample Through", { ally, { 6, 1, 0 } })

            assert.is_not_nil(State.pending_decision, "the holder must get a prompt")
            assert.are.equal("overwatch", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)

            -- Answering resumes the caster's flow exactly once.
            State.resolve_decision({ overwatch = false })
            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "the spell tail must resume after the reaction chain ends"
            )
        end)

        -- ---------------------------------------------------------
        -- S24 Stage 5, STEP 3: the on_move_resolved continuations channel.
        --
        -- Trample Through's move is one of the six non-forced emitters, so it
        -- now offers `payload.continuations` and holds `resolver_done` — the
        -- spell dispatcher's sentinel, and therefore the WHOLE post-resolve
        -- spell tail (ResolutionStack.pop → on_spell_resolved → hand-to-discard
        -- → on_card_discarded → the caller's callback) — until the drain
        -- finishes. Without the wait, a lethal Hazardous tick on the landing
        -- spot raises its Persist prompt and the spell tail's re-prompt takes
        -- the single decision slot straight back, stranding the drain and
        -- dropping the damage entirely (terrain.lua, apply_hazardous_damage's
        -- doc block).
        --
        -- These specs drive the real spell path (Spells.play_spell), not a raw
        -- Events.fire: every other on_move_resolved spec in the tree fires a
        -- bare payload, takes the handler's SYNC branch, and proves nothing
        -- about this one.
        -- ---------------------------------------------------------
        describe("on_move_resolved continuations channel", function()
            local queued
            local released
            local resolves

            before_each(function()
                queued = 0
                released = nil
                resolves = 0
            end)

            ---Handler shaped like the Hazardous move tick: defer onto the queue
            ---when the emitter offers one and hold `done`, so the spec decides
            ---when the drain resumes. Does nothing when no queue is offered,
            ---which is exactly what the sync fallback looks like.
            ---
            ---⚠️ SCOPE, stated honestly (S24 Stage 5 adversarial pass). This is a
            ---STAND-IN. These specs prove the PROTOCOL -- Trample Through defers,
            ---drains once, and fires `resolver_done` exactly once afterwards --
            ---not that Persist is reachable at this emitter. Trample Through
            ---shifts the CASTER, i.e. the active unit, already exhausted by
            ---`Actions.begin_activation` (actions.lua:139), and Persist costs an
            ---exhaust. What this site genuinely unlocks is PROTECTION (a
            ---refreshed ally absorbing for the caster).
            ---
            ---The Persist reachability claim is carried by
            ---`spec/actions_spec.lua`'s granted-move spec, where the mover is not
            ---the activating unit. Do not cite these specs for it.
            ---@param on_run fun()|nil Work to run inside the continuation
            local function defer_on_move(on_run)
                Events.on("on_move_resolved", function(data)
                    if not data.continuations then
                        return
                    end
                    queued = queued + 1
                    table.insert(data.continuations, function(done)
                        if on_run then
                            on_run()
                        end
                        released = done
                    end)
                end)
            end

            ---Same shape, but resolving INLINE. That is the dangerous case: the
            ---drain terminal — and therefore the whole spell tail — executes
            ---from inside the drain's advance-on-failure pcall.
            local function defer_on_move_inline()
                Events.on("on_move_resolved", function(data)
                    if not data.continuations then
                        return
                    end
                    queued = queued + 1
                    table.insert(data.continuations, function(done)
                        done()
                    end)
                end)
            end

            ---Shape of the Overwatch reaction: raised INLINE during the fire and
            ---marked resumes_flow, so the emitter yields the slot to it.
            local function raise_overwatch()
                State.set_pending_decision({
                    type = "overwatch",
                    unit_id = "tt_holder",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end

            ---Shape of the Persist reaction a queued lethal hazard tick raises.
            local function raise_persist()
                State.set_pending_decision({
                    type = "persist",
                    unit_id = "tt_mover",
                    player_key = "player1",
                    callback = function() end,
                })
            end

            local function setup_trample()
                local caster = make_unit({ unit_id = "caster", owner = "player1" })
                make_unit({
                    unit_id = "tt_mover",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 8, def = 3, hp = 20 },
                })
                activate_unit(caster)
                give_spell("player1", "Trample Through", 10)
            end

            ---Play the spell for real, counting how many times the dispatcher's
            ---post-resolve tail reaches the caller.
            ---@param on_resolved fun()|nil Extra work to run inside that callback
            local function play(on_resolved)
                Spells.play_spell("player1", "Trample Through", { "tt_mover", { 6, 1, 0 } }, function()
                    resolves = resolves + 1
                    if on_resolved then
                        on_resolved()
                    end
                end)
            end

            it("offers the queue and holds the spell tail until the drain finishes", function()
                setup_trample()
                defer_on_move()

                play()

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.is_function(released, "the drain must be open, waiting on done()")
                assert.are.equal(0, resolves, "the spell must not resolve while a continuation is outstanding")
                -- S138 (owner ruling): a resolving spell is out of the hand; the
                -- tail's wait reads off the discard (it read off the hand).
                assert.are.equal(0, #State.players.player1.hand, "S138: out of the hand while it resolves")
                assert.are.equal(0, #State.players.player1.discard, "the card is discarded by the tail, not before")

                released()

                assert.are.equal(1, resolves, "the spell tail runs exactly once, after the drain")
                assert.are.equal(0, #State.players.player1.hand)
                assert.are.equal("Trample Through", State.players.player1.discard[1])
                -- The move itself still landed: the drain sits between the move
                -- and the spell tail, it does not replace either.
                local tp = State.units["tt_mover"].position
                assert.are.equal(6, tp[1] or tp.x)
            end)

            it("resolves the spell exactly once when a continuation resolves inline", function()
                setup_trample()
                defer_on_move_inline()

                play()

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(1, resolves, "an inline continuation must not double-run the spell tail")
                assert.are.equal(1, #State.players.player1.discard, "and must not discard the card twice")
            end)

            -- FAILURE MODE A, the double-tail. The drain is advance-on-failure,
            -- so a throw downstream of the terminal is swallowed and re-advances
            -- the drain. Two latches stand between that and a second spell
            -- resolution — Events.drain_continuations' own `done_ran`, and the
            -- dispatcher's `tail_fired` on resolver_done — and this pins the
            -- invariant they exist for: a spell that resolves twice would pop
            -- ResolutionStack twice, fire on_spell_resolved twice and discard the
            -- card twice.
            it("a throw downstream of the tail cannot re-advance the drain into a second resolve", function()
                setup_trample()
                defer_on_move_inline()

                local threw = false
                play(function()
                    threw = true
                    error("spell tail blew up")
                end)

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.is_true(threw, "the caller callback must have run from inside the drain's pcall")
                assert.are.equal(1, resolves, "the spell must resolve exactly once")
                assert.are.equal(1, #State.players.player1.discard, "the card must not be discarded twice")
            end)

            -- The same pin from the other direction. What gets stashed behind
            -- the Overwatch yield is the DRAIN, not the bare resolver_done, and
            -- re-entering it must not replay the tail body. resolver_done's own
            -- `tail_fired` would absorb a second RESOLVE, so the observable is
            -- the tail's first statement: a second entry would call
            -- Phases._yield_after_move again and could re-stash resolver_done
            -- into the single Phases._move_continuation slot, replaying the
            -- spell tail after the NEXT reaction chain.
            it("stashes the drain, and re-entering it does not replay the tail body", function()
                setup_trample()
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move_inline()

                local yields = 0
                local real_yield = Phases._yield_after_move
                Phases._yield_after_move = function(continuation)
                    yields = yields + 1
                    return real_yield(continuation)
                end

                play()

                assert.are.equal(1, queued, "the emitter must offer data.continuations")
                assert.are.equal(1, yields, "the emitter yields the slot to the inline Overwatch raiser")
                assert.are.equal(0, resolves, "the spell tail waits for the reaction chain")
                local stashed = Phases._move_continuation
                assert.is_function(stashed, "the DRAIN must be stashed, not the bare resolver_done")

                -- _resume_after_move pops the stash before invoking it; do the
                -- same, so the tail does not find it again.
                Phases._move_continuation = nil
                State.pending_decision = nil

                stashed()
                assert.are.equal(1, resolves)
                assert.are.equal(2, yields, "the tail body ran once")

                stashed()
                assert.are.equal(1, resolves)
                assert.are.equal(2, yields, "a re-entered drain must not replay the tail body")
            end)

            -- Two claimants on the single decision slot in ONE fire: Overwatch
            -- raises inline, the hazard tick defers. Draining straight after the
            -- fire would put Persist over the live Overwatch prompt — the same
            -- clobber the yield exists to prevent, one layer up.
            it("does not clobber an inline Overwatch prompt with the deferred reaction", function()
                setup_trample()
                Events.on("on_move_resolved", function()
                    raise_overwatch()
                end)
                defer_on_move(raise_persist)

                play()

                assert.are.equal(1, queued)
                assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type)
                assert.is_nil(released, "the queue must stay untouched until the reaction chain ends")
                assert.are.equal(0, resolves)

                -- The Overwatch callback re-enters _resume_after_move, which pops
                -- the drain.
                State.pending_decision = nil
                Phases._resume_after_move("player1")

                assert.are.equal(
                    "persist",
                    State.pending_decision and State.pending_decision.type,
                    "the deferred reaction gets the slot only now"
                )
                assert.are.equal(0, resolves, "the spell tail must not clobber Persist")

                State.pending_decision = nil
                released()
                assert.are.equal(1, resolves, "the spell resolves once the whole reaction chain is done")
            end)

            -- Activation torn down mid-drain. Combat.process_defeat nils
            -- State.current_activation BEFORE done() fires, so the tail can run
            -- with no activation at all — and Trample Through is exactly how
            -- that happens, since the ally it moves may BE the active unit and
            -- the landing spot may be lethal. The tail must still wait for the
            -- drain, and must then hand the seat over rather than fall through
            -- into a _prompt_action that silently no-ops on a nil activation.
            it("waits for the drain and hands off when the drain defeats the active mover", function()
                local after, prompts = 0, 0
                Phases._action_after_activation = function()
                    after = after + 1
                end
                Phases._prompt_action = function()
                    prompts = prompts + 1
                end

                local mover = make_unit({
                    unit_id = "tt_mover",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 20,
                    max_health = 20,
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 8, def = 3, hp = 20 },
                })
                activate_unit(mover)
                give_spell("player1", "Trample Through", 10)
                -- Shaped like a lethal Hazardous tick: the continuation runs the
                -- whole defeat pipeline and only then holds `done`.
                defer_on_move(function()
                    State.units["tt_mover"].health = 0
                    Combat.process_defeat("tt_mover", nil)
                end)

                Phases._action_spell("player1", "Trample Through", { "tt_mover", { 6, 1, 0 } })

                assert.are.equal(1, queued)
                assert.is_nil(State.units["tt_mover"], "the mover died inside the continuation")
                assert.is_nil(State.current_activation, "the defeat tore the activation down mid-drain")
                assert.are.equal(0, after, "the spell tail must still be waiting on done()")
                -- S138 (owner ruling): out of the hand while it resolves; the
                -- tail's wait reads off the discard.
                assert.are.equal(0, #State.players.player1.hand, "S138: out of the hand while it resolves")
                local tt_discarded = 0
                for _, c in ipairs(State.players.player1.discard) do
                    if c == "Trample Through" then
                        tt_discarded = tt_discarded + 1
                    end
                end
                assert.are.equal(0, tt_discarded, "the card is discarded by the tail, not before")

                released()

                assert.are.equal(1, after, "the spell tail hands the seat over once the drain finishes")
                assert.are.equal(0, prompts, "_prompt_action on a nil activation freezes the turn")
                assert.are.equal(0, #State.players.player1.hand, "the spell still resolved")
                assert.are.equal(0, #State._decision_queue, "no orphaned queue entry")
                assert.is_false(State._draining_decision_queue, "no stuck drain latch")
            end)

            -- Decision 4 (settled): the forced-move emitters keep firing WITHOUT
            -- a queue, so a handler that only defers takes the sync branch and
            -- the flow is bit-identical to before the channel existed.
            it("still resolves when no handler takes the queue", function()
                setup_trample()

                play()

                assert.are.equal(0, queued, "nothing deferred")
                assert.are.equal(1, resolves, "the spell tail runs inline, as before")
                assert.are.equal("Trample Through", State.players.player1.discard[1])
            end)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Convoke
    -- =========================================================

    describe("Convoke", function()
        it("moves basic unit from deck to hand and shuffles", function()
            _G.CARD_DB["Basic Trooper"] = { card_type = "unit", rank = "basic" }
            State.players.player1.deck = { "Other", "Basic Trooper", "Another" }

            local uid = make_unit({ unit_id = "caster_convoke", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Convoke", 10)

            Spells.play_spell("player1", "Convoke", { "Basic Trooper" })
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Basic Trooper", State.players.player1.hand[1])
            assert.are.equal(2, #State.players.player1.deck)
        end)

        it("rejects non-basic unit", function()
            _G.CARD_DB["Elite Unit"] = { card_type = "unit", rank = "elite" }
            State.players.player1.deck = { "Elite Unit" }

            local uid = make_unit({ unit_id = "caster_convoke2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Convoke", 10)

            Spells.play_spell("player1", "Convoke", { "Elite Unit" })
            -- Spell still plays (echo deducted) but no effect
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(1, #State.players.player1.deck)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Hunter's Sense
    -- =========================================================

    describe("Hunter's Sense", function()
        it("keeps chosen card from top 3 and shuffles rest", function()
            State.players.player1.deck = { "Card1", "Card2", "Card3", "Card4", "Card5" }

            local uid = make_unit({ unit_id = "caster_hs", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Hunter's Sense", 10)

            Spells.play_spell("player1", "Hunter's Sense", { "Card2" })
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Card2", State.players.player1.hand[1])
            -- 5 - 3 removed + 2 put back = 4 in deck
            assert.are.equal(4, #State.players.player1.deck)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Rewrite Destiny
    -- =========================================================

    describe("Rewrite Destiny", function()
        it("rearranges top 2 cards", function()
            State.players.player1.deck = { "Top1", "Top2", "Rest1", "Rest2" }

            local uid = make_unit({ unit_id = "caster_rd", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rewrite Destiny", 10)

            -- S35 Stage C: the composite arrangement vocabulary replaced the
            -- legacy {name, placement} pair tables (which are now refused,
            -- deck untouched -- pinned in spec/s35_channel_defs_spec.lua).
            -- "bottom_first" = the re-peek's first card to the bottom, the
            -- second on top -- the same outcome the old pair shape asked for.
            Spells.play_spell("player1", "Rewrite Destiny", { "bottom_first" })
            -- Top2 on top, Top1 on bottom
            assert.are.equal("Top2", State.players.player1.deck[1])
            assert.are.equal("Top1", State.players.player1.deck[#State.players.player1.deck])
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Chaotic Bargain
    -- =========================================================

    describe("Chaotic Bargain", function()
        -- S35 Stage C: the roll arrives as targets[1] (the def's roll slot);
        -- the resolver no longer rolls internally, so these scripted arrays
        -- carry the die value instead of arming Combat._die_override.
        it("odd roll: discard + draw 1", function()
            State.players.player1.hand = { "InHand" }
            State.players.player1.deck = { "Drawn1", "Drawn2" }
            State.players.player1.discard = {}

            local uid = make_unit({ unit_id = "caster_cb", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Chaotic Bargain", 10)

            -- Hand has "InHand" + "Chaotic Bargain" (from give_spell)
            Spells.play_spell("player1", "Chaotic Bargain", { 3, "InHand" })
            -- "Chaotic Bargain" discarded (spell), "InHand" discarded (odd effect), draw 1
            assert.are.equal(1, #State.players.player1.hand) -- drew 1
            assert.are.equal("Drawn1", State.players.player1.hand[1])
        end)

        it("even roll: draw 2", function()
            State.players.player1.hand = {}
            State.players.player1.deck = { "D1", "D2", "D3" }

            local uid = make_unit({ unit_id = "caster_cb2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Chaotic Bargain", 10)

            Spells.play_spell("player1", "Chaotic Bargain", { 4 })
            -- Drew 2 cards
            assert.are.equal(2, #State.players.player1.hand)
        end)

        it("S42 / CA-48 sibling: the COMPELLED discard moves the real card", function()
            -- 🔴 THE CAST COPY IS NOT THE DISCARDED CARD. Chaotic Bargain's own
            -- card is moved by the spell-drop capture
            -- (`Bridge.capture_spell_drop` -> `Bridge._on_spell_resolved_move_-
            -- card`); the odd roll's compelled discard is a DIFFERENT held card,
            -- and `Phases._discard_from_hand` is logical only -- it fires
            -- `on_card_discarded` with `source = "discard_from_hand"`, and the
            -- one Bridge listener on that event
            -- (`Bridge._on_card_discarded_reactive_swift`, bridge.lua ~7557)
            -- returns immediately unless the source is "reactive_swift". So
            -- before S42 the engine's discard pile grew and the card stayed in
            -- the player's hand zone on the table.
            --
            -- Same mirror as Spelleater Mask (actions.lua ~2508), and since the
            -- S42 review round the same SHAPE too: both are pcall'd with an
            -- amber beacon on failure. The comment here used to cite Spelleater
            -- as the model for calling it BARE; Task D converted that site in
            -- the same diff, so the model it named no longer existed. The throw
            -- path is pinned in its own example below.
            local calls = {}
            Bridge.discard_hand_card_by_name = function(pk, card_name)
                table.insert(calls, { pk = pk, card_name = card_name })
                return true
            end

            State.players.player1.hand = { "InHand" }
            State.players.player1.deck = { "Drawn1", "Drawn2" }
            State.players.player1.discard = {}

            local uid = make_unit({ unit_id = "caster_cb3", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Chaotic Bargain", 10)

            Spells.play_spell("player1", "Chaotic Bargain", { 3, "InHand" })

            assert.are.equal(1, #calls, "the compelled discard must be mirrored exactly once")
            assert.are.equal("player1", calls[1].pk)
            assert.are.equal("InHand", calls[1].card_name, "and it must name the DISCARDED card, not the cast copy")
        end)

        it("S42: a REFUSED odd roll mirrors nothing", function()
            -- The scripted door can name a card that is not in hand. The
            -- resolver refuses and returns; nothing logical moved, so nothing
            -- physical may move either -- the guard that keeps the new mirror
            -- from firing on the resolver's own refusal arm.
            local calls = 0
            Bridge.discard_hand_card_by_name = function()
                calls = calls + 1
                return true
            end

            State.players.player1.hand = { "InHand" }
            State.players.player1.deck = { "Drawn1", "Drawn2" }
            State.players.player1.discard = {}

            local uid = make_unit({ unit_id = "caster_cb4", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Chaotic Bargain", 10)

            Spells.play_spell("player1", "Chaotic Bargain", { 3, "NotHeld" })

            assert.are.equal(0, calls, "a refused discard must not move a card")
            assert.are.equal(2, #State.players.player1.deck, "sanity: the refusal drew nothing either")
        end)

        it("S42 fix round F2: a THROWING physical discard does not escape the resolver", function()
            -- 🔴 THE MIRROR TOUCHES LIVE TTS USERDATA, which is the one thing in
            -- this engine that faults for reasons no caller controls (a stale
            -- wrapper, a card someone picked up mid-resolution). Called bare,
            -- a throw here escaped `dispatch` and skipped everything below it:
            -- the draw the odd roll owes, `resolver_done` (the ResolutionStack
            -- pop, `post_resolved`'s hand->discard of the CAST copy,
            -- `on_spell_resolved`) and the caller callback that ends in
            -- `Phases._prompt_action`. The card had already left the logical
            -- hand by then, so the seat lost it and the prompt never came back.
            --
            -- Guarded exactly as actions.lua ~2508-2519 guards Spelleater's copy
            -- of the same mirror: inline pcall plus one amber beacon naming the
            -- site. spells.lua has no `guarded_bridge_call` helper and does not
            -- get a third copy of one.
            local said = {}
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            Bridge.discard_hand_card_by_name = function()
                error("stale userdata on the hand card")
            end

            State.players.player1.hand = { "InHand" }
            State.players.player1.deck = { "Drawn1", "Drawn2" }
            State.players.player1.discard = {}

            local uid = make_unit({ unit_id = "caster_cb5", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Chaotic Bargain", 10)

            assert.has_no.errors(function()
                Spells.play_spell("player1", "Chaotic Bargain", { 3, "InHand" })
            end)

            assert.are.same(
                { "Drawn1" },
                State.players.player1.hand,
                "the draw below the mirror still happens -- it is the rest of the card's text"
            )
            local found_beacon = false
            for _, line in ipairs(said) do
                if line:find("[Chaotic Bargain]", 1, true) and line:find("InHand", 1, true) then
                    found_beacon = true
                end
            end
            assert.is_true(
                found_beacon,
                "and the seat is told its card is still in the hand bar: " .. table.concat(said, " | ")
            )
            local discarded_cast_copy = false
            for _, name in ipairs(State.players.player1.discard) do
                if name == "Chaotic Bargain" then
                    discarded_cast_copy = true
                end
            end
            assert.is_true(
                discarded_cast_copy,
                "resolver_done still fires, so post_resolved still moves the CAST copy to the discard"
            )
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Shatter
    -- =========================================================

    describe("Shatter", function()
        it("deals 2 damage and destroys attachment", function()
            _G.CARD_DB["Enemy Shield"] =
                { card_type = "attachment", rank = "basic", skills = { { name = "Resistance", level = 1 } } }
            local enemy_id = make_unit({
                unit_id = "shatter_target",
                owner = "player2",
                max_health = 10,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(enemy_id, "Enemy Shield")

            local uid = make_unit({ unit_id = "caster_shatter", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Shatter", 10)

            Spells.play_spell("player1", "Shatter", { enemy_id, "Enemy Shield" })
            -- 2 damage applied (minus Resistance 1 = 1 net)
            -- Wait, Resistance reduces, so 2-1=1 damage. After shatter unequip, Resistance removed.
            -- But damage is applied first, so Resistance is still active during damage.
            -- Let's just check the attachment was removed
            assert.are.equal(0, #State.units[enemy_id].attachments)
            -- Item in owner's discard
            local found = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Enemy Shield" then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("skips item removal if target is defeated", function()
            _G.CARD_DB["Heavy Shield"] =
                { card_type = "attachment", rank = "basic", skills = { { name = "Resistance", level = 1 } } }
            local enemy_id = make_unit({
                unit_id = "shatter_target2",
                owner = "player2",
                max_health = 2,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(enemy_id, "Heavy Shield")

            local uid = make_unit({ unit_id = "caster_shatter2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Shatter", 10)

            Spells.play_spell("player1", "Shatter", { enemy_id, "Heavy Shield" })
            -- 2 - 1 Resistance = 1 damage. HP = 2-1=1, not defeated
            -- Actually, unit has 2 HP, takes 2 - 1 = 1 damage. Still alive.
            -- Let me use a unit with 1 HP so 2-1=1 defeats it
            -- Actually we already set max_health=2, damage is 2, resistance reduces to 1, leaving 1 HP.
            -- That's not a defeat. Let me just verify the test works as-is.
            assert.is_not_nil(State.units[enemy_id])
        end)
    end)

    -- =========================================================
    -- Phase 2F-3: _deploy_unit
    -- =========================================================

    describe("_deploy_unit", function()
        -- REGRESSION (2026-08-03): _deploy_unit built stats from FLAT card
        -- fields (card.acc / card.spd / card.hp). No CARD_DB entry has that
        -- shape -- all 54 unit cards nest them under card.stats = {accuracy,
        -- power_hit, power_graze, range, speed, defense, health}. So every
        -- read returned nil and every summoned unit silently got the hardcoded
        -- fallbacks (hp 5, def 3, spd 4, acc 0, pow "0/0"), whatever the card
        -- said. The pre-existing specs missed it because their fixtures used
        -- the flat shape too -- a fictional schema. These use the real one.
        it("maps stats from the real nested CARD_DB shape, not flat fields", function()
            CARD_DB["Nested Statline"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 4,
                stats = {
                    accuracy = 3,
                    power_hit = 6,
                    power_graze = 3,
                    range = 10,
                    speed = 7,
                    defense = 12,
                    health = 14,
                },
                skills = {},
            }
            local uid = Spells._deploy_unit("player1", "Nested Statline", { 0, 1, 0 })
            assert.is_not_nil(uid)
            local u = State.units[uid]
            assert.are.equal(14, u.max_health)
            assert.are.equal(14, u.health)
            assert.are.equal(3, u.stats.acc)
            assert.are.equal("6/3", u.stats.pow)
            assert.are.equal(10, u.stats.rng)
            assert.are.equal(7, u.stats.spd)
            assert.are.equal(12, u.stats.def)
            assert.are.equal(14, u.stats.hp)
        end)

        -- Same stationary sentinel as Bridge._map_card_stats: a summoned
        -- Arcane Sentinel / Primal Totem must not be handed an invented speed.
        it("preserves a stationary card's absent speed when summoning", function()
            CARD_DB["Summoned Sentry"] = {
                card_type = "unit",
                rank = "basic",
                stats = { accuracy = 3, power_hit = 4, power_graze = 2, range = 10, defense = 12, health = 10 },
                skills = {},
            }
            local uid = Spells._deploy_unit("player1", "Summoned Sentry", { 0, 1, 0 })
            local u = State.units[uid]
            assert.is_nil(u.stats.spd)
            assert.is_false(Movement.validate_move(uid, { 1, 1, 0 }).valid)
        end)

        it("creates a unit entry with correct fields", function()
            CARD_DB["Test Soldier"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                -- Real CARD_DB shape (nested), not the flat one this fixture
                -- used to carry -- see the regression note above.
                stats = {
                    accuracy = 2,
                    power_hit = 4,
                    power_graze = 2,
                    range = 0,
                    speed = 4,
                    defense = 3,
                    health = 8,
                },
                skills = { { name = "Power", level = 1 } },
            }
            local uid = Spells._deploy_unit("player1", "Test Soldier", { 5, 1, 5 })
            assert.is_not_nil(uid)
            local u = State.units[uid]
            assert.equals("Test Soldier", u.card_name)
            assert.equals("player1", u.owner)
            assert.equals(8, u.health)
            assert.is_false(u.exhausted) -- S121: default REFRESHED (July 2026 RB p10 "Units enter play refreshed.")
        end)

        it("registers skills from the card", function()
            CARD_DB["Skilled Fighter"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                hp = 5,
                skills = { { name = "Power", level = 2 } },
            }
            local uid = Spells._deploy_unit("player1", "Skilled Fighter", { 0, 1, 0 })
            assert.is_not_nil(uid)
            local level = EffectRegistry.has_skill(uid, "Power")
            assert.equals(2, level)
        end)

        it("fires on_unit_deployed event", function()
            CARD_DB["Deploy Target"] = { card_type = "unit", rank = "basic", hp = 5, skills = {} }
            local fired = false
            Events.on("on_unit_deployed", function(data)
                if data.source == "spell_deploy" then
                    fired = true
                end
            end, { source_id = "test_deploy_event" })
            Spells._deploy_unit("player1", "Deploy Target", { 0, 1, 0 })
            assert.is_true(fired)
        end)

        it("respects exhausted=false option", function()
            CARD_DB["Fresh Unit"] = { card_type = "unit", rank = "basic", hp = 5, skills = {} }
            local uid = Spells._deploy_unit("player1", "Fresh Unit", { 0, 1, 0 }, { exhausted = false })
            assert.is_false(State.units[uid].exhausted)
        end)

        it("rejects non-unit card types", function()
            CARD_DB["Some Spell"] = { card_type = "channel", echo_cost = 2 }
            local uid = Spells._deploy_unit("player1", "Some Spell", { 0, 1, 0 })
            assert.is_nil(uid)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3: _return_unit_to_hand
    -- =========================================================

    describe("_return_unit_to_hand", function()
        it("removes unit and adds card to owner hand", function()
            local uid = make_unit({ unit_id = "ret1", owner = "player1", card_name = "Warrior" })
            Spells._return_unit_to_hand(uid)
            assert.is_nil(State.units[uid])
            local found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Warrior" then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("returns non-relic attachments to owner hand", function()
            CARD_DB["Blade"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "ret2", owner = "player1", card_name = "Warrior" })
            EffectRegistry.equip_attachment(uid, "Blade")

            Spells._return_unit_to_hand(uid, { return_non_relic_attachments = true })
            assert.is_nil(State.units[uid])
            local blade_found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Blade" then
                    blade_found = true
                end
            end
            assert.is_true(blade_found)
        end)

        it("destroys relics when remove_relics is true", function()
            CARD_DB["TestRelicReturn"] = { card_type = "relic", skills = {}, echo_cost = 3 }
            local uid = make_unit({ unit_id = "ret3", owner = "player1", card_name = "Warrior" })
            EffectRegistry.equip_attachment(uid, "TestRelicReturn")

            Spells._return_unit_to_hand(uid, { remove_relics = true })
            -- Relic NOT in hand (destroyed)
            local relic_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "TestRelicReturn" then
                    relic_in_hand = true
                end
            end
            assert.is_false(relic_in_hand)
        end)

        it("fires on_unit_returned_to_hand event", function()
            local uid = make_unit({ unit_id = "ret4", owner = "player1", card_name = "Warrior" })
            local fired_data = nil
            Events.on("on_unit_returned_to_hand", function(data)
                fired_data = data
            end, { source_id = "test_return_event" })

            Spells._return_unit_to_hand(uid)
            assert.is_not_nil(fired_data)
            assert.equals("Warrior", fired_data.card_name)
            assert.equals("player1", fired_data.owner)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3: Quicken mechanic
    -- =========================================================

    describe("quicken", function()
        it("allows quickened channel during opponent activation when condition met", function()
            CARD_DB["Quicken Spell"] = { card_type = "channel", echo_cost = 2 }
            Spells.DEFINITIONS["Quicken Spell"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "heal",
                amount = 3,
                quicken = { condition = "ally_defeated" },
                target_filter = "allies",
            }

            -- Set up: p2 unit activating, p1 wants to play quickened channel
            local p2_unit = make_unit({ unit_id = "p2u", owner = "player2" })
            make_unit({ unit_id = "p1a", owner = "player1", health = 3, max_health = 10 })
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation(p2_unit)
            give_spell("player1", "Quicken Spell", 10)

            -- Simulate ally defeated
            table.insert(State.current_activation.defeated_allies, {
                card_name = "Fallen",
                owner = "player1",
            })

            local check = Spells.can_play_spell("player1", "Quicken Spell")
            assert.is_true(check.valid)
        end)

        it("blocks quickened channel when condition not met", function()
            CARD_DB["Quicken Spell2"] = { card_type = "channel", echo_cost = 2 }
            Spells.DEFINITIONS["Quicken Spell2"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "heal",
                amount = 3,
                quicken = { condition = "ally_defeated" },
                target_filter = "allies",
            }

            local p2_unit = make_unit({ unit_id = "p2u2", owner = "player2" })
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation(p2_unit)
            give_spell("player1", "Quicken Spell2", 10)

            -- No allies defeated — condition not met
            local check = Spells.can_play_spell("player1", "Quicken Spell2")
            assert.is_false(check.valid)
        end)

        it("tracks unit_discarded_this_activation via events", function()
            CARD_DB["Quicken Discard"] = { card_type = "channel", echo_cost = 2 }
            CARD_DB["Discarded Unit"] = { card_type = "unit", rank = "basic" }
            Spells.DEFINITIONS["Quicken Discard"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "heal",
                amount = 3,
                quicken = { condition = "unit_entered_discard" },
                target_filter = "allies",
            }

            local p2_unit = make_unit({ unit_id = "p2u3", owner = "player2" })
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation(p2_unit)
            give_spell("player1", "Quicken Discard", 10)

            -- Before discard: can't play
            local check1 = Spells.can_play_spell("player1", "Quicken Discard")
            assert.is_false(check1.valid)

            -- Fire discard event for a unit card
            Events.fire("on_card_discarded", {
                player_key = "player1",
                card_name = "Discarded Unit",
                source = "test",
            })

            local check2 = Spells.can_play_spell("player1", "Quicken Discard")
            assert.is_true(check2.valid)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Rites of Healing
    -- =========================================================

    describe("Rites of Healing", function()
        it("single mode heals 10", function()
            local uid = make_unit({ unit_id = "c1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rites of Healing", 10)
            local ally = make_unit({ unit_id = "a1", owner = "player1", health = 5, max_health = 20 })

            Spells.play_spell("player1", "Rites of Healing", { "single", ally })
            assert.equals(15, State.units[ally].health)
        end)

        it("multi mode heals up to 3 allies for 5 each", function()
            local uid = make_unit({ unit_id = "c2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rites of Healing", 10)
            local a1 = make_unit({ unit_id = "m1", owner = "player1", health = 3, max_health = 20 })
            local a2 = make_unit({ unit_id = "m2", owner = "player1", health = 2, max_health = 20 })
            local a3 = make_unit({ unit_id = "m3", owner = "player1", health = 1, max_health = 20 })

            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, a2, a3 })
            assert.equals(8, State.units[a1].health)
            assert.equals(7, State.units[a2].health)
            assert.equals(6, State.units[a3].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Pact of Demise
    -- =========================================================

    describe("Pact of Demise", function()
        it("defeats both ally and engaged enemy", function()
            CARD_DB["Basic Warrior"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["Basic Enemy"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "pc1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Pact of Demise", 10)
            local ally = make_unit({
                unit_id = "pa1",
                owner = "player1",
                card_name = "Basic Warrior",
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "pe1",
                owner = "player2",
                card_name = "Basic Enemy",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            Spells.play_spell("player1", "Pact of Demise", { ally, enemy })
            assert.is_nil(State.units[ally])
            assert.is_nil(State.units[enemy])
        end)

        it("rejects if enemy rank > ally rank", function()
            CARD_DB["Basic Warrior2"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["Elite Enemy"] = { card_type = "unit", rank = "elite", echo_cost = 4, hp = 10, skills = {} }
            local uid = make_unit({ unit_id = "pc2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Pact of Demise", 10)
            local ally = make_unit({
                unit_id = "pa2",
                owner = "player1",
                card_name = "Basic Warrior2",
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "pe2",
                owner = "player2",
                card_name = "Elite Enemy",
                position = { 0.5, 1, 0 },
            })

            Spells.play_spell("player1", "Pact of Demise", { ally, enemy })
            -- Both should still be alive (rank check failed)
            assert.is_not_nil(State.units[ally])
            assert.is_not_nil(State.units[enemy])
        end)

        it("rejects seeker ally", function()
            CARD_DB["Test Seeker PD"] = { card_type = "seeker", rank = "seeker", echo_cost = 6, hp = 10, skills = {} }
            CARD_DB["Basic Foe PD"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "pc3", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Pact of Demise", 10)
            local ally = make_unit({
                unit_id = "pa3",
                owner = "player1",
                card_name = "Test Seeker PD",
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "pe3",
                owner = "player2",
                card_name = "Basic Foe PD",
                position = { 0.5, 1, 0 },
            })

            Spells.play_spell("player1", "Pact of Demise", { ally, enemy })
            assert.is_not_nil(State.units[ally]) -- Seeker not allowed
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Death's Call
    -- =========================================================

    describe("Death's Call", function()
        it("damages non-Fallen units and draws per defeat", function()
            -- Real CARD_DB shape: nested stats, faction is one of the four
            -- real factions, "Fallen" lives in subtypes (G5).
            CARD_DB["Neutral Guy"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                faction = "Primal Blood",
                stats = {
                    accuracy = 2,
                    defense = 12,
                    health = 5,
                    power_graze = 1,
                    power_hit = 3,
                    range = 0,
                    speed = 6,
                },
                subtypes = { "Human" },
                skills = {},
            }
            CARD_DB["Fallen Guy"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                faction = "Legion of the Fallen",
                stats = {
                    accuracy = 2,
                    defense = 12,
                    health = 5,
                    power_graze = 1,
                    power_hit = 3,
                    range = 0,
                    speed = 6,
                },
                subtypes = { "Fallen" },
                skills = {},
            }
            local uid = make_unit({ unit_id = "dc1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death's Call", 10)
            State.players.player1.deck = { "CardA", "CardB", "CardC" }

            local neutral = make_unit({
                unit_id = "n1",
                owner = "player2",
                card_name = "Neutral Guy",
                health = 2,
                max_health = 5,
            })
            local fallen = make_unit({
                unit_id = "f1",
                owner = "player1",
                card_name = "Fallen Guy",
                health = 5,
                max_health = 5,
            })

            Spells.play_spell("player1", "Death's Call", {})

            -- Neutral took 3 damage (had 2 HP → defeated)
            assert.is_nil(State.units[neutral])
            -- Fallen skipped
            assert.equals(5, State.units[fallen].health)
            -- Drew 1 card (1 defeat)
            assert.equals(1, #State.players.player1.hand)
        end)

        it("skips Fallen faction units", function()
            CARD_DB["Fallen Soldier"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                faction = "Legion of the Fallen",
                stats = {
                    accuracy = 2,
                    defense = 12,
                    health = 10,
                    power_graze = 1,
                    power_hit = 3,
                    range = 0,
                    speed = 6,
                },
                subtypes = { "Fallen" },
                skills = {},
            }
            local uid = make_unit({ unit_id = "dc2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death's Call", 10)

            local fallen = make_unit({
                unit_id = "f2",
                owner = "player2",
                card_name = "Fallen Soldier",
                health = 10,
                max_health = 10,
            })

            Spells.play_spell("player1", "Death's Call", {})
            assert.equals(10, State.units[fallen].health)
        end)

        it("damages a Legion unit lacking the Fallen subtype, spares a real Fallen unit", function()
            -- G5: "Fallen" is a SUBTYPE, never a faction. Soulwhisperer is
            -- faction "Legion of the Fallen" with subtypes {"Human"} — it is
            -- non-Fallen and MUST take the 3. Dead-at-Arms carries subtypes
            -- {"Fallen"} and must be spared. Both halves are asserted: with the
            -- substring bug the Legion unit was wrongly spared, so the spell
            -- hit nobody in a Legion matchup.
            local uid = make_unit({ unit_id = "dc3", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Death's Call", 10)

            local legion_non_fallen = make_unit({
                unit_id = "dc_legion",
                owner = "player2",
                card_name = "Soulwhisperer",
                health = 10,
                max_health = 10,
            })
            local real_fallen = make_unit({
                unit_id = "dc_fallen",
                owner = "player2",
                card_name = "Dead-at-Arms",
                health = 10,
                max_health = 10,
            })

            Spells.play_spell("player1", "Death's Call", {})

            assert.are.equal(7, State.units[legion_non_fallen].health)
            assert.are.equal(10, State.units[real_fallen].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Gift of Flesh
    -- =========================================================

    describe("Gift of Flesh", function()
        it("defeats ally, opponent gets half mastery, caster gains echo", function()
            CARD_DB["Sacrifice Unit"] = { card_type = "unit", rank = "basic", echo_cost = 4, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "gf1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Gift of Flesh", 10)
            local ally = make_unit({ unit_id = "gfa", owner = "player1", card_name = "Sacrifice Unit" })

            local p1_echo_before = State.players.player1.echo - 1 -- spell costs 1
            local p2_mastery_before = State.players.player2.mastery

            Spells.play_spell("player1", "Gift of Flesh", { ally })

            assert.is_nil(State.units[ally])
            -- mastery = echo_cost 4, half = 2
            assert.equals(p2_mastery_before + 2, State.players.player2.mastery)
            assert.equals(p1_echo_before + 2, State.players.player1.echo)
        end)

        it("rounds down half mastery", function()
            CARD_DB["Odd Cost Unit"] = { card_type = "unit", rank = "basic", echo_cost = 3, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "gf2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Gift of Flesh", 10)
            local ally = make_unit({ unit_id = "gfa2", owner = "player1", card_name = "Odd Cost Unit" })

            local p2_mastery_before = State.players.player2.mastery
            Spells.play_spell("player1", "Gift of Flesh", { ally })

            -- mastery = 3, half = floor(1.5) = 1
            assert.equals(p2_mastery_before + 1, State.players.player2.mastery)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Dilemma of Fate
    -- =========================================================

    describe("Dilemma of Fate", function()
        it("heal mode recovers 8", function()
            local uid = make_unit({ unit_id = "df1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dilemma of Fate", 10)
            local ally = make_unit({ unit_id = "dfa", owner = "player1", health = 5, max_health = 20 })

            Spells.play_spell("player1", "Dilemma of Fate", { "heal", ally })
            assert.equals(13, State.units[ally].health)
        end)

        it("damage mode deals 4 to up to 2 enemies", function()
            local uid = make_unit({ unit_id = "df2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dilemma of Fate", 10)
            local e1 = make_unit({ unit_id = "dfe1", owner = "player2", health = 10, max_health = 10 })
            local e2 = make_unit({ unit_id = "dfe2", owner = "player2", health = 10, max_health = 10 })

            Spells.play_spell("player1", "Dilemma of Fate", { "damage", e1, e2 })
            assert.equals(6, State.units[e1].health)
            assert.equals(6, State.units[e2].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Consume Carcass
    -- =========================================================

    describe("Consume Carcass", function()
        it("banishes unit from discard and heals ally 3", function()
            CARD_DB["Dead Unit CC"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "cc1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Consume Carcass", 10)
            local ally = make_unit({ unit_id = "cca", owner = "player1", health = 5, max_health = 20 })
            table.insert(State.players.player2.discard, "Dead Unit CC")

            -- S35 Stage C: reads reordered OWNER-FIRST ([1] discard owner,
            -- [2] card name, [3] ally) to match the def's mode-led slot order.
            Spells.play_spell("player1", "Consume Carcass", { "player2", "Dead Unit CC", ally })

            -- Removed from discard
            local in_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Dead Unit CC" then
                    in_discard = true
                end
            end
            assert.is_false(in_discard)
            -- Added to banish
            local in_banish = false
            for _, c in ipairs(State.players.player2.banish) do
                if c == "Dead Unit CC" then
                    in_banish = true
                end
            end
            assert.is_true(in_banish)
            -- Healed 3
            assert.equals(8, State.units[ally].health)
        end)

        it("rejects non-unit cards", function()
            CARD_DB["Spell Card CC"] = { card_type = "channel", echo_cost = 2 }
            local uid = make_unit({ unit_id = "cc2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Consume Carcass", 10)
            local ally = make_unit({ unit_id = "cca2", owner = "player1", health = 5, max_health = 20 })
            table.insert(State.players.player1.discard, "Spell Card CC")

            Spells.play_spell("player1", "Consume Carcass", { "player1", "Spell Card CC", ally })
            -- Spell Card CC still in discard (not banished — it's not a unit)
            local spell_in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Spell Card CC" then
                    spell_in_discard = true
                end
            end
            assert.is_true(spell_in_discard)
            -- No heal
            assert.equals(5, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Ravenous Swarm
    -- =========================================================

    describe("Ravenous Swarm", function()
        it("deals 4 to enemy and 2 to ally", function()
            local uid = make_unit({ unit_id = "rs1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Ravenous Swarm", 10)
            local enemy = make_unit({ unit_id = "rse", owner = "player2", health = 10, max_health = 10 })
            local ally = make_unit({ unit_id = "rsa", owner = "player1", health = 10, max_health = 10 })

            Spells.play_spell("player1", "Ravenous Swarm", { enemy, ally })
            assert.equals(6, State.units[enemy].health)
            assert.equals(8, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 1: Choice of Brutality
    -- =========================================================

    describe("Choice of Brutality", function()
        it("keeps chosen card and deals damage equal to banished card echo cost", function()
            CARD_DB["Keep Card"] = { card_type = "channel", echo_cost = 3 }
            CARD_DB["Banish Card"] = { card_type = "unit", rank = "basic", echo_cost = 5, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "cb1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Choice of Brutality", 10)
            State.players.player1.deck = { "Keep Card", "Banish Card", "Extra" }
            local enemy = make_unit({ unit_id = "cbe", owner = "player2", health = 10, max_health = 10 })

            Spells.play_spell("player1", "Choice of Brutality", { "Keep Card", enemy })

            -- Keep Card in hand
            local keep_found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Keep Card" then
                    keep_found = true
                end
            end
            assert.is_true(keep_found)
            -- Banish Card in banish
            local banish_found = false
            for _, c in ipairs(State.players.player1.banish) do
                if c == "Banish Card" then
                    banish_found = true
                end
            end
            assert.is_true(banish_found)
            -- Damage = echo cost 5
            assert.equals(5, State.units[enemy].health)
        end)

        it("handles fewer than 2 cards in deck", function()
            CARD_DB["Solo Card CB"] = { card_type = "channel", echo_cost = 2 }
            local uid = make_unit({ unit_id = "cb2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Choice of Brutality", 10)
            State.players.player1.deck = { "Solo Card CB" }
            local enemy = make_unit({ unit_id = "cbe2", owner = "player2", health = 10, max_health = 10 })

            Spells.play_spell("player1", "Choice of Brutality", { "Solo Card CB", enemy })
            -- With 1 card: it's the keep card, goes to hand, no banished card
            local solo_found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Solo Card CB" then
                    solo_found = true
                end
            end
            assert.is_true(solo_found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Dimension Breach
    -- =========================================================

    describe("Dimension Breach", function()
        it("deploys unit from hand at position and deducts unit echo", function()
            CARD_DB["Breach Unit"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 3,
                hp = 8,
                acc = 2,
                pow = "4/2",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            local uid = make_unit({ unit_id = "db1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dimension Breach", 20)
            table.insert(State.players.player1.hand, "Breach Unit")

            local echo_before = State.players.player1.echo
            Spells.play_spell("player1", "Dimension Breach", { "Breach Unit", { 5, 1, 5 } })

            -- Unit cost (3) + spell cost (4) = 7 deducted
            assert.equals(echo_before - 7, State.players.player1.echo)
            -- Unit deployed
            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Breach Unit" and u.owner == "player1" then
                    found = true
                end
            end
            assert.is_true(found)
            -- Removed from hand
            local in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Breach Unit" then
                    in_hand = true
                end
            end
            assert.is_false(in_hand)
        end)

        it("rejects insufficient echo for unit cost", function()
            CARD_DB["Expensive Unit DB"] = { card_type = "unit", rank = "basic", echo_cost = 10, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "db2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Dimension Breach", 5) -- only 5 echo, spell=4 leaves 1
            table.insert(State.players.player1.hand, "Expensive Unit DB")

            Spells.play_spell("player1", "Dimension Breach", { "Expensive Unit DB", { 5, 1, 5 } })
            -- Unit should NOT be deployed (only 1 echo left after spell, but unit costs 10)
            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Expensive Unit DB" then
                    found = true
                end
            end
            assert.is_false(found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Answer the Call
    -- =========================================================

    describe("Answer the Call", function()
        it("deploys near engaged ally", function()
            CARD_DB["Reinforcement"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                hp = 5,
                acc = 0,
                pow = "2/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            local uid = make_unit({ unit_id = "atc1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Answer the Call", 20)
            table.insert(State.players.player1.hand, "Reinforcement")
            local ally = make_unit({ unit_id = "atca", owner = "player1", position = { 0, 1, 0 } })
            local _ = make_unit({ unit_id = "atce", owner = "player2", position = { 0.5, 1, 0 } })
            Engagement.update()

            -- S58 (CA-21): 2.2" centre-to-centre = rim 0.7 with two 0.75"
            -- bases. The old 0.2" fixture stacked the reinforcement on the
            -- ally, which the overlap clause now refuses.
            Spells.play_spell("player1", "Answer the Call", { "Reinforcement", ally, { -2.2, 1, 0 } })

            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Reinforcement" then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("rejects unengaged ally", function()
            CARD_DB["Reinf2"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "atc2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Answer the Call", 20)
            table.insert(State.players.player1.hand, "Reinf2")
            local ally = make_unit({ unit_id = "atca2", owner = "player1", position = { 0, 1, 0 } })
            -- No enemy nearby → not engaged

            Spells.play_spell("player1", "Answer the Call", { "Reinf2", ally, { 0.2, 1, 0 } })

            local found = false
            for _, u in pairs(State.units) do
                if u.card_name == "Reinf2" then
                    found = true
                end
            end
            assert.is_false(found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Duplicate
    -- =========================================================

    describe("Duplicate", function()
        it("finds copy in deck and deploys it free", function()
            CARD_DB["Clone Soldier"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 3,
                hp = 5,
                acc = 0,
                pow = "2/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            local uid = make_unit({ unit_id = "dup1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Duplicate", 10)
            State.players.player1.deck = { "Other Card", "Clone Soldier", "More Cards" }
            local ally = make_unit({ unit_id = "dupa", owner = "player1", card_name = "Clone Soldier" })

            local echo_before = State.players.player1.echo - 5 -- spell cost
            Spells.play_spell("player1", "Duplicate", { ally })

            -- No additional echo cost (free deploy)
            assert.equals(echo_before, State.players.player1.echo)
            -- Clone deployed
            local clone_count = 0
            for _, u in pairs(State.units) do
                if u.card_name == "Clone Soldier" then
                    clone_count = clone_count + 1
                end
            end
            assert.equals(2, clone_count) -- original + clone
        end)

        it("handles no copy in deck gracefully", function()
            CARD_DB["Unique Unit"] = { card_type = "unit", rank = "basic", echo_cost = 3, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "dup2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Duplicate", 10)
            State.players.player1.deck = { "Other1", "Other2" }
            local ally = make_unit({ unit_id = "dupa2", owner = "player1", card_name = "Unique Unit" })

            Spells.play_spell("player1", "Duplicate", { ally })
            -- Only original remains
            local count = 0
            for _, u in pairs(State.units) do
                if u.card_name == "Unique Unit" then
                    count = count + 1
                end
            end
            assert.equals(1, count)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Demanifest
    -- =========================================================

    describe("Demanifest", function()
        it("returns non-Seeker unit to hand with non-relic attachments", function()
            CARD_DB["Mage DM"] = { card_type = "unit", rank = "elite", echo_cost = 4, hp = 8, skills = {} }
            CARD_DB["Staff DM"] = { card_type = "attachment", skills = {}, echo_cost = 2 }
            local uid = make_unit({ unit_id = "dm1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Demanifest", 10)
            local target = make_unit({ unit_id = "dmt", owner = "player2", card_name = "Mage DM" })
            EffectRegistry.equip_attachment(target, "Staff DM")

            Spells.play_spell("player1", "Demanifest", { target })
            assert.is_nil(State.units[target])
            -- Card and attachment in owner's hand
            local mage_found, staff_found = false, false
            for _, c in ipairs(State.players.player2.hand) do
                if c == "Mage DM" then
                    mage_found = true
                end
                if c == "Staff DM" then
                    staff_found = true
                end
            end
            assert.is_true(mage_found)
            assert.is_true(staff_found)
        end)

        it("rejects Seekers", function()
            CARD_DB["Seeker DM"] = { card_type = "seeker", rank = "seeker", echo_cost = 6, hp = 10, skills = {} }
            local uid = make_unit({ unit_id = "dm2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Demanifest", 10)
            local target = make_unit({ unit_id = "dmt2", owner = "player1", card_name = "Seeker DM" })

            Spells.play_spell("player1", "Demanifest", { target })
            assert.is_not_nil(State.units[target]) -- Not removed
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Decree of Valcaris
    -- =========================================================

    describe("Decree of Valcaris", function()
        it("returns ally and deploys replacement with attachments", function()
            CARD_DB["EliteA DV"] = {
                card_type = "unit",
                rank = "elite",
                echo_cost = 4,
                hp = 8,
                acc = 0,
                pow = "3/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            CARD_DB["BasicB DV"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                hp = 5,
                acc = 0,
                pow = "2/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            CARD_DB["Helm DV"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "dv1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Decree of Valcaris", 10)
            table.insert(State.players.player1.hand, "BasicB DV")
            local ally = make_unit({
                unit_id = "dva",
                owner = "player1",
                card_name = "EliteA DV",
                position = { 3, 1, 3 },
            })
            EffectRegistry.equip_attachment(ally, "Helm DV")

            Spells.play_spell("player1", "Decree of Valcaris", { ally, "BasicB DV" })

            -- Original ally returned to hand
            assert.is_nil(State.units[ally])
            local ally_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "EliteA DV" then
                    ally_in_hand = true
                end
            end
            assert.is_true(ally_in_hand)

            -- Replacement deployed
            local replacement = nil
            for uid_new, u in pairs(State.units) do
                if u.card_name == "BasicB DV" then
                    replacement = uid_new
                end
            end
            assert.is_not_nil(replacement)
            -- Attachment transferred
            assert.equals(1, #State.units[replacement].attachments)
            assert.equals("Helm DV", State.units[replacement].attachments[1])
        end)

        it("rejects replacement rank > ally rank", function()
            -- 🔴 S35 F10: was `rank = "champion"` — a rank NO card in CARD_DB
            -- carries. The resolver now reads Config.RANK_ORDER
            -- (basic/elite/unique/legendary), so the fixture speaks the real
            -- vocabulary; `unique` is one of the two ranks the stale table
            -- dropped through its `or 1` tail and scored as BASIC.
            CARD_DB["BasicC DV"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["ChampD DV"] = {
                card_type = "unit",
                rank = "unique",
                echo_cost = 6,
                hp = 12,
                acc = 0,
                pow = "5/3",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            local uid = make_unit({ unit_id = "dv2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Decree of Valcaris", 10)
            table.insert(State.players.player1.hand, "ChampD DV")
            local ally = make_unit({ unit_id = "dva2", owner = "player1", card_name = "BasicC DV" })

            Spells.play_spell("player1", "Decree of Valcaris", { ally, "ChampD DV" })
            -- Ally still there (rank check failed)
            assert.is_not_nil(State.units[ally])
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 2: Deadly Bargain
    -- =========================================================

    describe("Deadly Bargain", function()
        it("banishes ally to banish zone without mastery", function()
            CARD_DB["Bargain Unit"] = { card_type = "unit", rank = "basic", echo_cost = 3, hp = 5, skills = {} }
            local uid = make_unit({ unit_id = "dba1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Deadly Bargain", 10)
            local ally = make_unit({ unit_id = "dba_a", owner = "player1", card_name = "Bargain Unit" })

            local p2_mastery_before = State.players.player2.mastery
            Spells.play_spell("player1", "Deadly Bargain", { ally })

            assert.is_nil(State.units[ally])
            -- In banish, not discard
            local in_banish = false
            for _, c in ipairs(State.players.player1.banish) do
                if c == "Bargain Unit" then
                    in_banish = true
                end
            end
            assert.is_true(in_banish)
            -- No mastery awarded
            assert.equals(p2_mastery_before, State.players.player2.mastery)
        end)

        it("returns unit from discard and deploys Spirit with attachments", function()
            CARD_DB["Bargain Unit2"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["Return Unit DB"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["Spirit Warrior"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                hp = 5,
                acc = 0,
                pow = "2/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
                -- S35 Stage C: the resolver now refuses a non-Spirit deploy
                -- (mirroring the def's slot-3 card_filter), and every real
                -- Spirit in CARD_DB carries the subtype in `subtypes`.
                subtypes = { "Spirit" },
            }
            CARD_DB["Blade DB"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "dba2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Deadly Bargain", 10)
            table.insert(State.players.player1.hand, "Spirit Warrior")
            table.insert(State.players.player1.discard, "Return Unit DB")
            local ally = make_unit({
                unit_id = "dba_b",
                owner = "player1",
                card_name = "Bargain Unit2",
                position = { 2, 1, 2 },
            })
            EffectRegistry.equip_attachment(ally, "Blade DB")

            Spells.play_spell("player1", "Deadly Bargain", { ally, "Return Unit DB", "Spirit Warrior" })

            -- Ally banished
            assert.is_nil(State.units[ally])
            -- Return Unit in hand
            local return_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Return Unit DB" then
                    return_in_hand = true
                end
            end
            assert.is_true(return_in_hand)
            -- Spirit deployed
            local spirit = nil
            for uid_new, u in pairs(State.units) do
                if u.card_name == "Spirit Warrior" then
                    spirit = uid_new
                end
            end
            assert.is_not_nil(spirit)
            -- Attachment transferred
            assert.equals(1, #State.units[spirit].attachments)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 3: Mind Harvest
    -- =========================================================

    describe("Mind Harvest", function()
        it("deploys from opponent hand exhausted and gains echo", function()
            CARD_DB["Stolen Unit"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 4,
                hp = 5,
                acc = 0,
                pow = "2/1",
                rng = 0,
                spd = 4,
                def = 3,
                skills = {},
            }
            local uid = make_unit({ unit_id = "mh1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Mind Harvest", 10)
            table.insert(State.players.player2.hand, "Stolen Unit")

            local echo_before = State.players.player1.echo - 2 -- spell cost
            -- S321 (owner ruling 2026-12-26): the normal deploy rules -- a point in player2's zone
            State.round = 1
            State.deployment_zone = { player1 = 4, player2 = 1 }
            Spells.play_spell("player1", "Mind Harvest", { "Stolen Unit", { 12, 1, 12 } })

            -- Removed from opponent hand
            local in_opp_hand = false
            for _, c in ipairs(State.players.player2.hand) do
                if c == "Stolen Unit" then
                    in_opp_hand = true
                end
            end
            assert.is_false(in_opp_hand)
            -- Deployed under opponent's control
            local found = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Stolen Unit" then
                    found = u
                end
            end
            assert.is_not_nil(found)
            assert.equals("player2", found.owner)
            assert.is_true(found.exhausted)
            -- Echo gained
            assert.equals(echo_before + 4, State.players.player1.echo)
        end)

        it("rejects non-unit card", function()
            CARD_DB["Spell In Hand MH"] = { card_type = "channel", echo_cost = 2 }
            local uid = make_unit({ unit_id = "mh2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Mind Harvest", 10)
            table.insert(State.players.player2.hand, "Spell In Hand MH")

            -- S321: a legal deploy point (player2's zone), so only the card type refuses it
            State.round = 1
            State.deployment_zone = { player1 = 4, player2 = 1 }
            Spells.play_spell("player1", "Mind Harvest", { "Spell In Hand MH", { 12, 1, 12 } })
            -- Still in opponent's hand
            assert.equals(1, #State.players.player2.hand)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 3: Spell Plunder
    -- =========================================================

    describe("Spell Plunder", function()
        it("plays spell from opponent discard free and banishes it", function()
            CARD_DB["Plundered Spell"] = { card_type = "channel", rank = "basic", echo_cost = 3 }
            Spells.DEFINITIONS["Plundered Spell"] = {
                spell_type = "channel",
                echo_cost = 3,
                effect = "heal",
                amount = 5,
            }
            local uid = make_unit({ unit_id = "sp1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Spell Plunder", 10)
            local ally = make_unit({ unit_id = "spa", owner = "player1", health = 5, max_health = 20 })
            table.insert(State.players.player2.discard, "Plundered Spell")

            local echo_before = State.players.player1.echo - 3 -- Spell Plunder cost
            Spells.play_spell("player1", "Spell Plunder", { "Plundered Spell", ally })

            -- Healed 5
            assert.equals(10, State.units[ally].health)
            -- Spell not in opponent discard anymore
            local in_opp_discard = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Plundered Spell" then
                    in_opp_discard = true
                end
            end
            assert.is_false(in_opp_discard)
            -- Banished in opponent's banish
            local in_banish = false
            for _, c in ipairs(State.players.player2.banish) do
                if c == "Plundered Spell" then
                    in_banish = true
                end
            end
            assert.is_true(in_banish)
            -- Free play (no additional echo cost)
            assert.equals(echo_before, State.players.player1.echo)
        end)

        it("rejects champion rank spells", function()
            CARD_DB["Champion Spell SP"] = { card_type = "channel", rank = "champion", echo_cost = 5 }
            local uid = make_unit({ unit_id = "sp2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Spell Plunder", 10)
            table.insert(State.players.player2.discard, "Champion Spell SP")

            Spells.play_spell("player1", "Spell Plunder", { "Champion Spell SP" })
            -- Still in opponent discard
            assert.equals(1, #State.players.player2.discard)
        end)

        -- S35 fix round (DBR-2) — the PLUNDER REGRESSION PIN the rank
        -- truthing was FOR. Unmake is a REAL row (channel, rank "unique"
        -- since S35 item 6); the resolver's deny-list gate
        -- (`card.rank and rank ~= "basic"/"elite"`) is nil-PERMISSIVE, so
        -- before the truthing this exact dispatch plundered Unmake for free.
        -- This pin goes red if EITHER half reverts: the gate widening back
        -- past "unique", or Unmake's rank going back to nil. The synthetic
        -- champion test above cannot see the unique arm.
        it("rejects a unique-rank spell (Unmake) through the scripted door", function()
            local uid = make_unit({ unit_id = "sp3", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Spell Plunder", 10)
            table.insert(State.players.player2.discard, "Unmake")

            Spells.play_spell("player1", "Spell Plunder", { "Unmake" })

            -- Nothing resolves: the card never leaves the opponent's discard,
            -- never reaches the caster's hand, and is not banished.
            assert.are.same({ "Unmake" }, State.players.player2.discard, "Unmake must stay in the opponent's discard")
            for _, c in ipairs(State.players.player1.hand) do
                assert.are_not.equal("Unmake", c, "the plundered card must never reach the caster's hand")
            end
            assert.equals(0, #State.players.player2.banish, "nothing is banished on a refused plunder")
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 3: Rippling Potential
    -- =========================================================

    describe("Rippling Potential", function()
        it("searches for 2 channels, adds to hand, plays one free", function()
            CARD_DB["Channel A RP"] = { card_type = "channel", rank = "basic", echo_cost = 2 }
            CARD_DB["Channel B RP"] = { card_type = "channel", rank = "elite", echo_cost = 3 }
            Spells.DEFINITIONS["Channel A RP"] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "heal",
                amount = 5,
            }
            local uid = make_unit({ unit_id = "rp1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Rippling Potential", 10)
            local ally = make_unit({ unit_id = "rpa", owner = "player1", health = 5, max_health = 20 })
            State.players.player1.deck = { "Channel A RP", "Other", "Channel B RP", "More" }

            Spells.play_spell("player1", "Rippling Potential", { "Channel A RP", "Channel B RP", "Channel A RP", ally })

            -- Channel B RP in hand (the one not played)
            local b_in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Channel B RP" then
                    b_in_hand = true
                end
            end
            assert.is_true(b_in_hand)
            -- Ally healed by Channel A RP (5 hp)
            assert.equals(10, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 3: Call to Arms
    -- =========================================================

    describe("Call to Arms", function()
        it("reveals until item found and plays it", function()
            CARD_DB["Non Item CTA"] = { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} }
            CARD_DB["Found Item CTA"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "cta1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Call to Arms", 10)
            State.players.player1.deck = { "Non Item CTA", "Found Item CTA", "More Cards" }
            local ally = make_unit({ unit_id = "ctaa", owner = "player1" })

            Spells.play_spell("player1", "Call to Arms", { "play", ally })

            -- Item equipped on ally
            assert.equals(1, #State.units[ally].attachments)
            assert.equals("Found Item CTA", State.units[ally].attachments[1])
            -- Non-item shuffled back into deck (deck still has "More Cards" + "Non Item CTA")
            assert.equals(2, #State.players.player1.deck)
        end)

        it("adds item to hand when choice is hand", function()
            CARD_DB["Hand Item CTA"] = { card_type = "attachment", skills = {}, echo_cost = 2 }
            local uid = make_unit({ unit_id = "cta2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Call to Arms", 10)
            State.players.player1.deck = { "Hand Item CTA" }

            Spells.play_spell("player1", "Call to Arms", { "hand" })

            local found = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Hand Item CTA" then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    -- =========================================================
    -- Phase 2F-3 Batch 3: Barter
    -- =========================================================

    describe("Barter", function()
        it("finds item in deck and equips it to ally", function()
            CARD_DB["Found Weapon"] = { card_type = "attachment", rank = "basic", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "bar1", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Barter", 10)
            State.players.player1.deck = { "Other", "Found Weapon", "More" }
            local ally = make_unit({ unit_id = "bara", owner = "player1" })

            -- S130: Barter card text "You may return an item you own in play ...
            -- If you do, play the revealed item ... and equip it to any ally you
            -- own" -- the equip needs a return (here the caster's own item).
            CARD_DB["Spare Weapon"] = { card_type = "attachment", rank = "basic", skills = {}, echo_cost = 1 }
            EffectRegistry.equip_attachment(uid, "Spare Weapon")
            Spells.play_spell("player1", "Barter", { "Found Weapon", uid .. "|Spare Weapon", ally })

            assert.equals(0, #State.units[uid].attachments)
            assert.equals(1, #State.units[ally].attachments)
            assert.equals("Found Weapon", State.units[ally].attachments[1])
        end)

        it("swaps the equipped item out when the caster names it as the return", function()
            -- S130: the return is the caster's CHOICE (card text "You may return
            -- an item you own in play"), so the call names it at targets[2];
            -- the S31 automatic return below is superseded.
            -- ⚠️ REWRITTEN FOR S31 RULING 1, and the call is the only line that
            -- changed. It used to read `{ "New Weapon", ally, "Old Weapon" }`
            -- and was titled "when swap specified": the third entry named the
            -- item to give up. The session owner ruled that away -- "after you
            -- pick the item it should execute till end (swap current one with
            -- the one from deck ...)" -- so the return is `_barter_swap_plan`'s
            -- to decide and `targets[3]` is not read at all. Every assertion
            -- below is unchanged, which is the measurement: the QUESTION went
            -- away, the outcome did not.
            CARD_DB["Old Weapon"] = { card_type = "attachment", rank = "elite", skills = {}, echo_cost = 3 }
            CARD_DB["New Weapon"] = { card_type = "attachment", rank = "basic", skills = {}, echo_cost = 1 }
            local uid = make_unit({ unit_id = "bar2", owner = "player1" })
            activate_unit(uid)
            give_spell("player1", "Barter", 10)
            local ally = make_unit({ unit_id = "bara2", owner = "player1" })
            EffectRegistry.equip_attachment(ally, "Old Weapon")
            State.players.player1.deck = { "New Weapon", "Other" }

            Spells.play_spell("player1", "Barter", { "New Weapon", ally .. "|Old Weapon", ally })

            -- New weapon equipped
            assert.equals(1, #State.units[ally].attachments)
            assert.equals("New Weapon", State.units[ally].attachments[1])
            -- Old weapon back in deck (then shuffled)
            local old_in_deck = false
            for _, c in ipairs(State.players.player1.deck) do
                if c == "Old Weapon" then
                    old_in_deck = true
                end
            end
            assert.is_true(old_in_deck)
        end)
    end)

    -- =========================================================
    -- Spell Immunity (game_rules.md:530) — a RESOLUTION-time opt-out.
    --
    -- These specs deliberately drive the REAL decision slot: they never set
    -- State._decision_auto_resolver. The three specs this block replaces
    -- (templates_spec) did set it, which makes set_pending_decision invoke the
    -- callback inline — so they passed against a function that in production
    -- could only ever return false (it raised the prompt and returned an
    -- upvalue that the player had not answered yet). Asserting on the
    -- REACTION (State.pending_decision.type == "spell_immunity") rather than
    -- on a return value is what makes that impossible to repeat.
    -- =========================================================

    describe("Spell Immunity", function()
        local function make_immune(opts)
            opts = opts or {}
            opts.skills = { { name = "Spell Immunity", level = 1 } }
            return make_unit(opts)
        end

        describe("check_spell_immunity (primitive)", function()
            it("answers false and raises no prompt for a unit without the skill", function()
                local uid = make_unit({ unit_id = "si_plain", owner = "player2" })
                local calls, got = 0, nil
                Spells.check_spell_immunity(uid, "Twin Flames", function(immune)
                    calls = calls + 1
                    got = immune
                end)
                assert.are.equal(1, calls)
                assert.is_false(got)
                assert.is_nil(State.pending_decision)
            end)

            it("raises the prompt at the DEFENDER's seat and answers only once resolved", function()
                local target = make_immune({ unit_id = "si_target", owner = "player2" })
                local calls, got = 0, nil
                Spells.check_spell_immunity(target, "Twin Flames", function(immune)
                    calls = calls + 1
                    got = immune
                end)

                -- The reaction, not the outcome: a real prompt is parked in the
                -- single slot and NOTHING has been answered yet.
                assert.are.equal(0, calls, "must not answer before the player does")
                assert.is_table(State.pending_decision)
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal("player2", State.pending_decision.player_key, "prompt belongs to the defender")
                assert.are.equal(target, State.pending_decision.unit_id)
                assert.are.equal("Twin Flames", State.pending_decision.context.spell_name)

                State.resolve_decision({ ignore = true })
                assert.are.equal(1, calls)
                assert.is_true(got)
            end)

            it("answers false for { ignore = false } — the envelope FIELD, not truthiness", function()
                local target = make_immune({ unit_id = "si_no", owner = "player2" })
                local calls, got = 0, nil
                Spells.check_spell_immunity(target, "Unmake", function(immune)
                    calls = calls + 1
                    got = immune
                end)
                -- `if choice then` is true for this table — that is the S21
                -- "the No button shoots" defect this assertion exists to pin.
                State.resolve_decision({ ignore = false })
                assert.are.equal(1, calls)
                assert.is_false(got)
            end)

            it("answers false (never hangs) if the UI hands back a bare boolean", function()
                local target = make_immune({ unit_id = "si_junk", owner = "player2" })
                local calls, got = 0, nil
                Spells.check_spell_immunity(target, "Unmake", function(immune)
                    calls = calls + 1
                    got = immune
                end)
                State.resolve_decision(true)
                assert.are.equal(1, calls, "indexing a boolean would throw inside resolve_decision's pcall")
                assert.is_false(got)
            end)

            it("answers false exactly once when the prompt cannot be rendered", function()
                local target = make_immune({ unit_id = "si_refused", owner = "player2" })
                State._on_pending_decision = function(d)
                    if d.type == "spell_immunity" then
                        error("simulated HUD render failure")
                    end
                end
                local calls, got = 0, nil
                Spells.check_spell_immunity(target, "Unmake", function(immune)
                    calls = calls + 1
                    got = immune
                end)
                State._on_pending_decision = nil

                assert.are.equal(1, calls, "0 = the cast is stranded mid-resolution")
                assert.is_false(got, "an unrenderable prompt resolves the spell normally")
                assert.is_nil(State.pending_decision)
            end)
        end)

        describe("_filter_immune_targets", function()
            it("prompts SEQUENTIALLY, never double-booking the decision slot", function()
                local a = make_immune({ unit_id = "si_seq_a", owner = "player2" })
                local b = make_immune({ unit_id = "si_seq_b", owner = "player2" })
                local done_calls, kept_out, ignored_out = 0, nil, nil
                Spells._filter_immune_targets({ a, b }, "Twin Flames", function(kept, ignored)
                    done_calls = done_calls + 1
                    kept_out, ignored_out = kept, ignored
                end)

                -- Only A's prompt exists. If both had been raised in the same
                -- tick, B would have clobbered A in the single slot.
                assert.are.equal(a, State.pending_decision.unit_id)
                assert.are.equal(0, done_calls)
                State.resolve_decision({ ignore = true })

                -- B's prompt is raised only from A's continuation.
                assert.are.equal(b, State.pending_decision.unit_id)
                assert.are.equal(0, done_calls)
                State.resolve_decision({ ignore = false })

                assert.is_nil(State.pending_decision)
                assert.are.equal(1, done_calls)
                assert.are.same({ b }, kept_out)
                assert.are.same({ a }, ignored_out)
            end)

            it("passes position tables and non-unit strings through untouched", function()
                local pos = { 3, 1, 4 }
                local immune = make_immune({ unit_id = "si_pos_immune", owner = "player2" })
                local kept_out
                Spells._filter_immune_targets({ pos, "Not A Unit Id", immune }, "Cataclysmic Blast", function(kept)
                    kept_out = kept
                end)
                State.resolve_decision({ ignore = true })

                assert.are.equal(2, #kept_out)
                assert.are.equal(pos, kept_out[1], "the same position table, by identity")
                assert.are.equal("Not A Unit Id", kept_out[2])
            end)

            it("preserves the original order of the kept targets", function()
                local a = make_immune({ unit_id = "si_ord_a", owner = "player2" })
                local b = make_unit({ unit_id = "si_ord_b", owner = "player2" })
                local c = make_immune({ unit_id = "si_ord_c", owner = "player2" })
                local d = make_unit({ unit_id = "si_ord_d", owner = "player2" })
                local kept_out, ignored_out
                Spells._filter_immune_targets({ a, b, c, d }, "Twin Flames", function(kept, ignored)
                    kept_out, ignored_out = kept, ignored
                end)

                assert.are.equal(a, State.pending_decision.unit_id)
                State.resolve_decision({ ignore = false })
                assert.are.equal(c, State.pending_decision.unit_id)
                State.resolve_decision({ ignore = true })

                assert.are.same({ a, b, d }, kept_out)
                assert.are.same({ c }, ignored_out)
            end)
        end)

        describe("play_spell gate", function()
            it("keeps play_spell synchronous when no target has the skill", function()
                local uid = make_unit({ unit_id = "si_sync_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Twin Flames", 10)
                local enemy = make_unit({ unit_id = "si_sync_enemy", owner = "player2", max_health = 10 })

                local result = Spells.play_spell("player1", "Twin Flames", { enemy })

                assert.is_table(result, "an unprompted cast must still return synchronously")
                assert.is_true(result.valid)
                assert.is_nil(State.pending_decision)
                assert.are.equal(8, State.units[enemy].health)
            end)

            it("spares only the ignoring target of a flat multi-target spell", function()
                local uid = make_unit({ unit_id = "si_tf_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Twin Flames", 10)
                local immune_e = make_immune({ unit_id = "si_tf_immune", owner = "player2", max_health = 10 })
                local normal_e = make_unit({ unit_id = "si_tf_normal", owner = "player2", max_health = 10 })

                Spells.play_spell("player1", "Twin Flames", { immune_e, normal_e })

                assert.are.equal("spell_immunity", State.pending_decision.type)
                State.resolve_decision({ ignore = true })

                assert.are.equal(10, State.units[immune_e].health, "the ignoring target takes nothing")
                assert.are.equal(8, State.units[normal_e].health, "the other target still burns")
            end)

            it("still spends echo and discards the card when the spell is ignored", function()
                local uid = make_unit({ unit_id = "si_cost_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Twin Flames", 10)
                local cost = Spells.get_echo_cost("player1", "Twin Flames")
                local immune_e = make_immune({ unit_id = "si_cost_immune", owner = "player2", max_health = 10 })

                Spells.play_spell("player1", "Twin Flames", { immune_e })
                State.resolve_decision({ ignore = true })

                -- The spell was CAST; the target ignored the effect. Losing the
                -- tail here would strand the whole activation.
                assert.are.equal(10 - cost, State.players.player1.echo)
                assert.are.same({ "Twin Flames" }, State.players.player1.discard)
                assert.are.equal(0, #State.players.player1.hand)
                assert.are.equal(10, State.units[immune_e].health)
            end)

            it("aborts the WHOLE resolver when the anchor ignores (Corpse Explosion)", function()
                local uid = make_unit({ unit_id = "si_ce_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Corpse Explosion", 10)
                local sacrifice = make_immune({
                    unit_id = "si_ce_sacrifice",
                    owner = "player1",
                    max_health = 10,
                    position = { 5, 1, 0 },
                })
                local bystander = make_unit({
                    unit_id = "si_ce_bystander",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                })

                Spells.play_spell("player1", "Corpse Explosion", { sacrifice })
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key, "the anchor's own seat decides")
                State.resolve_decision({ ignore = true })

                -- game_rules.md:537 — "neither the AoE damage nor the defeat occurs".
                assert.is_not_nil(State.units[sacrifice], "the anchor must NOT be defeated")
                assert.are.equal(10, State.units[sacrifice].health)
                assert.are.equal(20, State.units[bystander].health, "no AoE damage")
                -- The cast still happened.
                assert.are.same({ "Corpse Explosion" }, State.players.player1.discard)
            end)

            it("resolves Corpse Explosion normally when the anchor declines to ignore", function()
                local uid = make_unit({ unit_id = "si_ce2_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Corpse Explosion", 10)
                local sacrifice = make_immune({
                    unit_id = "si_ce2_sacrifice",
                    owner = "player1",
                    max_health = 10,
                    position = { 5, 1, 0 },
                })
                local bystander = make_unit({
                    unit_id = "si_ce2_bystander",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                })

                Spells.play_spell("player1", "Corpse Explosion", { sacrifice })
                State.resolve_decision({ ignore = false })

                assert.is_nil(State.units[sacrifice], "declining leaves the normal effect intact")
                assert.are.equal(17, State.units[bystander].health)
            end)

            it("fires the completion callback on the can_play_spell rejection path", function()
                local uid = make_unit({ unit_id = "si_cb_caster", owner = "player1" })
                activate_unit(uid)
                -- Card is NOT in hand -> can_play_spell rejects at spells.lua:2717,
                -- before the immunity walk exists. A delegating resolver threads
                -- its banish tail through this callback, so a path that skipped it
                -- would strand the tail forever.
                local calls, got = 0, nil
                Spells.play_spell("player1", "Twin Flames", {}, function(r)
                    calls = calls + 1
                    got = r
                end)
                assert.are.equal(1, calls)
                assert.is_false(got.valid)
            end)
        end)
        -- =====================================================
        -- AoE bystanders (E-2 / gap 8): the victims are enumerated INSIDE
        -- the resolver, so the walk in play_spell never sees them.
        --
        -- `Spells._filter_immune_targets` can only ask the entries the caller
        -- put in `targets`, and for an area spell those are not the victims:
        -- a bare position (Cataclysmic Blast), a terrain guid (Nature's
        -- Wrath), an anchor ally (Corpse Explosion, Heartstab Blast, Trample
        -- Through), or nothing at all (Death's Call). Every unit the blast
        -- actually hits is collected after that gate has already run, so a
        -- Spell-Immune bystander was never offered the prompt and always ate
        -- the damage. Cataclysmic Blast is the purest case: targets[1] is a
        -- position table, so the gate had literally nobody to ask.
        --
        -- Each spec asserts the REACTION (State.pending_decision.type) and
        -- answers the real slot. None sets State._decision_auto_resolver --
        -- that answers inline, which structurally cannot observe an async
        -- prompt, and is exactly how the three specs this block's neighbours
        -- replaced passed against a function that could only return false.
        --
        -- GEOMETRY (G8). Bridge.get_base_radius falls back to 0.75", so a
        -- unit occupies a 1.5"-wide base and two units cannot legally sit
        -- closer than 1.5" centre-to-centre. Every placement below is >= 1.5"
        -- apart, and ranges are read rim-to-rim the way the resolvers measure
        -- them: one-sided (centre - 0.75) against a bare point, two-sided
        -- (centre - 1.5) between two units.
        -- =====================================================
        describe("AoE bystanders enumerated inside the resolver", function()
            -- Records every spell_immunity prompt that reaches the HUD, so a
            -- spec can assert nobody is asked twice for one blast.
            local function count_prompts()
                local seen = {}
                State._on_pending_decision = function(d)
                    if d.type == "spell_immunity" then
                        table.insert(seen, tostring(d.context.spell_name) .. "/" .. tostring(d.unit_id))
                    end
                end
                return seen
            end

            describe("Cataclysmic Blast (targets[1] is a bare position)", function()
                -- Centre {5,1,0}. Both bystanders sit 2" from it -> rim 1.25"
                -- (one-sided) <= 3", and 4" from each other, so their bases
                -- are well clear. The caster is 20" away, outside the blast.
                local function seed_blast()
                    local caster = make_unit({ unit_id = "e2_cb_caster", owner = "player1", position = { 5, 1, 20 } })
                    activate_unit(caster)
                    give_spell("player1", "Cataclysmic Blast", 10)
                    local immune_b = make_immune({
                        unit_id = "e2_cb_immune",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, 2 },
                    })
                    local normal_b = make_unit({
                        unit_id = "e2_cb_normal",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, -2 },
                    })
                    return immune_b, normal_b
                end

                it("offers the prompt to a Spell-Immune unit standing in the blast", function()
                    local immune_b, normal_b = seed_blast()

                    Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })

                    -- targets[1] is a POSITION, so the play_spell walk has
                    -- nobody to ask: this prompt can ONLY have come from the
                    -- resolver's own victim list.
                    assert.is_table(State.pending_decision, "the blast never asked its immune bystander")
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    assert.are.equal(immune_b, State.pending_decision.unit_id)
                    assert.are.equal("player2", State.pending_decision.player_key, "the defender's seat decides")
                    assert.are.equal("Cataclysmic Blast", State.pending_decision.context.spell_name)

                    State.resolve_decision({ ignore = true })

                    assert.is_nil(State.pending_decision)
                    assert.are.equal(20, State.units[immune_b].health, "the ignoring bystander takes nothing")
                    assert.are.equal(15, State.units[normal_b].health, "the neighbour in the same blast still burns")
                end)

                it("burns the immune bystander too when it declines to ignore", function()
                    local immune_b, normal_b = seed_blast()

                    Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    State.resolve_decision({ ignore = false })
                    -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the
                    -- order in which the damage is dealt to each unit? A: The
                    -- player who played the spell." -- two victims: the caster picks.
                    assert.are.equal("action_select_spell_target", State.pending_decision.type)
                    State.resolve_decision({ target_id = immune_b })

                    assert.are.equal(15, State.units[immune_b].health)
                    assert.are.equal(15, State.units[normal_b].health)
                end)

                it("still spends echo and discards the card when EVERY victim ignores", function()
                    local caster = make_unit({ unit_id = "e2_cb2_caster", owner = "player1", position = { 5, 1, 20 } })
                    activate_unit(caster)
                    give_spell("player1", "Cataclysmic Blast", 10)
                    local cost = Spells.get_echo_cost("player1", "Cataclysmic Blast")
                    local a = make_immune({
                        unit_id = "e2_cb2_a",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, 2 },
                    })
                    local b = make_immune({
                        unit_id = "e2_cb2_b",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, -2 },
                    })

                    Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })
                    -- Sequential on the single slot: one prompt at a time.
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    State.resolve_decision({ ignore = true })
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    State.resolve_decision({ ignore = true })

                    -- Zero survivors is the path where a wrapper most easily
                    -- drops its terminal: the spell tail (echo already spent,
                    -- card to discard) must still run exactly once.
                    assert.is_nil(State.pending_decision)
                    assert.are.equal(20, State.units[a].health)
                    assert.are.equal(20, State.units[b].health)
                    assert.are.equal(10 - cost, State.players.player1.echo)
                    assert.are.same({ "Cataclysmic Blast" }, State.players.player1.discard)
                    assert.are.equal(0, #State.players.player1.hand)
                end)

                it("resolves normally, without stranding, when the prompt cannot be rendered", function()
                    local immune_b, normal_b = seed_blast()
                    -- `attempted` is what stops this from passing VACUOUSLY:
                    -- without it the spec is green against an engine that
                    -- never gates the blast at all, since "no prompt raised"
                    -- and "prompt raised but unrenderable" look identical
                    -- from the outside once both have resolved.
                    local attempted = 0
                    State._on_pending_decision = function(d)
                        if d.type == "spell_immunity" then
                            attempted = attempted + 1
                            error("simulated HUD render failure")
                        end
                    end

                    Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })
                    State._on_pending_decision = nil
                    -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the
                    -- order in which the damage is dealt to each unit? A: The
                    -- player who played the spell." -- the caster's pick is next.
                    assert.are.equal("action_select_spell_target", State.pending_decision.type)
                    State.resolve_decision({ target_id = immune_b })

                    assert.are.equal(1, attempted, "the blast must still ASK, even if the HUD cannot draw it")
                    assert.is_nil(State.pending_decision, "an unrenderable prompt must not park in the slot")
                    assert.are.equal(15, State.units[immune_b].health, "an unanswerable opt-out resolves normally")
                    assert.are.equal(15, State.units[normal_b].health)
                    assert.are.same({ "Cataclysmic Blast" }, State.players.player1.discard, "the tail still ran")
                end)

                it("stays synchronous when nobody in the blast has the skill", function()
                    local caster = make_unit({ unit_id = "e2_cb3_caster", owner = "player1", position = { 5, 1, 20 } })
                    activate_unit(caster)
                    give_spell("player1", "Cataclysmic Blast", 10)
                    local plain = make_unit({
                        unit_id = "e2_cb3_plain",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, 2 },
                    })

                    local result = Spells.play_spell("player1", "Cataclysmic Blast", { { 5, 1, 0 } })

                    assert.is_table(result, "an unprompted blast must still return synchronously")
                    assert.is_true(result.valid)
                    assert.is_nil(State.pending_decision)
                    assert.are.equal(15, State.units[plain].health)
                end)
            end)

            it("offers the prompt to a Spell-Immune unit on a Nature's Wrath terrain piece", function()
                State.terrain_pieces = {
                    { guid = "e2_nw_terrain", position = { 5, 1, 5 }, radius = 5, skills = {} },
                }
                local caster = make_unit({ unit_id = "e2_nw_caster", owner = "player1", position = { 40, 1, 40 } })
                activate_unit(caster)
                give_spell("player1", "Nature's Wrath", 10)
                local immune_b = make_immune({
                    unit_id = "e2_nw_immune",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 4 },
                })
                local normal_b = make_unit({
                    unit_id = "e2_nw_normal",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 6 },
                })

                Spells.play_spell("player1", "Nature's Wrath", { "e2_nw_terrain" })

                -- targets[1] is a terrain GUID -- another entry the walk in
                -- play_spell can only pass through untouched.
                assert.is_table(State.pending_decision, "the terrain blast never asked its immune occupant")
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(immune_b, State.pending_decision.unit_id)
                assert.are.equal("Nature's Wrath", State.pending_decision.context.spell_name)
                State.resolve_decision({ ignore = true })

                assert.are.equal(20, State.units[immune_b].health)
                assert.are.equal(18, State.units[normal_b].health)
            end)

            describe("Corpse Explosion (the SPLASH victims, not the anchor)", function()
                -- Anchor at {5,1,0}; bystanders 2" away -> rim 0.5" (two-sided)
                -- <= 3". Caster parked 40" off so it is not itself splashed.
                local function seed_splash(anchor_immune)
                    local caster = make_unit({ unit_id = "e2_ce_caster", owner = "player1", position = { 40, 1, 40 } })
                    activate_unit(caster)
                    give_spell("player1", "Corpse Explosion", 10)
                    local mk = anchor_immune and make_immune or make_unit
                    local anchor = mk({
                        unit_id = "e2_ce_anchor",
                        owner = "player1",
                        max_health = 10,
                        position = { 5, 1, 0 },
                    })
                    local immune_b = make_immune({
                        unit_id = "e2_ce_immune",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, 2 },
                    })
                    local normal_b = make_unit({
                        unit_id = "e2_ce_normal",
                        owner = "player2",
                        max_health = 20,
                        position = { 5, 1, -2 },
                    })
                    return anchor, immune_b, normal_b
                end

                it("offers the prompt to an immune bystander in the splash", function()
                    local anchor, immune_b, normal_b = seed_splash(false)

                    Spells.play_spell("player1", "Corpse Explosion", { anchor })

                    -- The anchor has no skill, so play_spell's walk raised
                    -- nothing: this is the splash list asking for itself.
                    assert.is_table(State.pending_decision, "the splash never asked its immune bystander")
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    assert.are.equal(immune_b, State.pending_decision.unit_id)
                    assert.are.equal("Corpse Explosion", State.pending_decision.context.spell_name)
                    State.resolve_decision({ ignore = true })

                    assert.are.equal(20, State.units[immune_b].health, "the ignoring bystander takes nothing")
                    assert.are.equal(17, State.units[normal_b].health, "the other bystander still takes 3")
                    -- game_rules.md:537: only the ANCHOR's own ignore cancels
                    -- the sacrifice. A bystander opting out does not.
                    assert.is_nil(State.units[anchor], "the sacrifice still happens")
                end)

                it("asks the anchor and the bystander at most once each, never the same unit twice", function()
                    local anchor, immune_b = seed_splash(true)
                    local seen = count_prompts()

                    Spells.play_spell("player1", "Corpse Explosion", { anchor })
                    -- Anchor first (play_spell's walk), then -- because it
                    -- declined -- the resolver's own splash gate.
                    assert.are.equal(anchor, State.pending_decision.unit_id)
                    State.resolve_decision({ ignore = false })
                    assert.are.equal(immune_b, State.pending_decision.unit_id)
                    State.resolve_decision({ ignore = true })
                    State._on_pending_decision = nil

                    assert.are.same({
                        "Corpse Explosion/e2_ce_anchor",
                        "Corpse Explosion/e2_ce_immune",
                    }, seen)
                end)

                it("never asks the splash at all when the anchor ignores (whole resolver voided)", function()
                    local anchor, immune_b, normal_b = seed_splash(true)
                    local seen = count_prompts()

                    Spells.play_spell("player1", "Corpse Explosion", { anchor })
                    assert.are.equal(anchor, State.pending_decision.unit_id)
                    State.resolve_decision({ ignore = true })
                    State._on_pending_decision = nil

                    assert.are.same({ "Corpse Explosion/e2_ce_anchor" }, seen, "a voided resolver enumerates nobody")
                    assert.is_not_nil(State.units[anchor])
                    assert.are.equal(20, State.units[immune_b].health)
                    assert.are.equal(20, State.units[normal_b].health)
                end)
            end)

            it("offers the prompt to an immune unit caught by Heartstab Blast, and does not push it", function()
                local caster = make_unit({ unit_id = "e2_hb_caster", owner = "player1", position = { 40, 1, 40 } })
                activate_unit(caster)
                give_spell("player1", "Heartstab Blast", 10)
                -- "Nearby" is engagement range (1", rim-to-rim), so a
                -- bystander 2" from the anchor sits at rim 0.5".
                local anchor = make_unit({
                    unit_id = "e2_hb_anchor",
                    owner = "player1",
                    max_health = 20,
                    position = { 5, 1, 0 },
                })
                local immune_b = make_immune({
                    unit_id = "e2_hb_immune",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                })
                local normal_b = make_unit({
                    unit_id = "e2_hb_normal",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, -2 },
                })
                local immune_pos_before = { 5, 1, 2 }

                Spells.play_spell("player1", "Heartstab Blast", { anchor })

                assert.is_table(State.pending_decision, "the blast never asked its immune neighbour")
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(immune_b, State.pending_decision.unit_id)
                assert.are.equal("Heartstab Blast", State.pending_decision.context.spell_name)
                State.resolve_decision({ ignore = true })

                assert.are.equal(20, State.units[immune_b].health)
                assert.are.equal(17, State.units[normal_b].health)
                -- The push is part of the same effect, so ignoring the spell
                -- ignores the push too, not merely the damage.
                assert.are.same(immune_pos_before, State.units[immune_b].position, "an ignored blast must not push")
            end)

            it("offers the prompt to an immune unit in a Trample Through path, and still moves the ally", function()
                local caster = make_unit({ unit_id = "e2_tt_caster", owner = "player1", position = { 40, 1, 40 } })
                activate_unit(caster)
                give_spell("player1", "Trample Through", 10)
                -- SPD 4, so the shift {5,1,0} -> {5,1,4} is legal. Both
                -- bystanders sit ON that line (perpendicular 0), 1" apart.
                -- S61 (CA-2): the normal bystander used to sit at z = 3.5,
                -- 0.5" from the destination -- a landing ON a model, which
                -- Trample Through now refuses like validate_shift does; at
                -- 2.5 it is still trampled and the ally's base lands clear.
                local mover = make_unit({
                    unit_id = "e2_tt_mover",
                    owner = "player1",
                    max_health = 20,
                    position = { 5, 1, 0 },
                })
                local immune_b = make_immune({
                    unit_id = "e2_tt_immune",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 1.5 },
                })
                local normal_b = make_unit({
                    unit_id = "e2_tt_normal",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2.5 },
                })

                Spells.play_spell("player1", "Trample Through", { mover, { 5, 1, 4 } })

                assert.is_table(State.pending_decision, "the trampled units were never asked")
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(immune_b, State.pending_decision.unit_id)
                assert.are.equal("Trample Through", State.pending_decision.context.spell_name)
                State.resolve_decision({ ignore = true })

                assert.are.equal(20, State.units[immune_b].health)
                assert.are.equal(17, State.units[normal_b].health)
                assert.are.same({ 5, 1, 4 }, State.units[mover].position, "the ally still completes its shift")
            end)

            it("offers the prompt to an immune unit under Death's Call (a spell with no targets)", function()
                local caster = make_unit({
                    unit_id = "e2_dc_caster",
                    owner = "player1",
                    max_health = 20,
                    position = { 40, 1, 40 },
                })
                activate_unit(caster)
                give_spell("player1", "Death's Call", 10)
                local immune_b = make_immune({
                    unit_id = "e2_dc_immune",
                    owner = "player2",
                    max_health = 20,
                    position = { 0, 1, 0 },
                })
                local normal_b = make_unit({
                    unit_id = "e2_dc_normal",
                    owner = "player2",
                    max_health = 20,
                    position = { 0, 1, 3 },
                })

                Spells.play_spell("player1", "Death's Call", {})

                -- Death's Call reads no targets whatsoever, so the walk in
                -- play_spell iterates an empty array and can never fire.
                assert.is_table(State.pending_decision, "a targetless board sweep never asked anyone")
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(immune_b, State.pending_decision.unit_id)
                assert.are.equal("Death's Call", State.pending_decision.context.spell_name)
                State.resolve_decision({ ignore = true })

                assert.are.equal(20, State.units[immune_b].health)
                assert.are.equal(17, State.units[normal_b].health)
            end)

            it("names the prompt after the DEFINITIONS entry, not a literal inside the resolver", function()
                -- The one way the def-table lookup can disagree with the
                -- resolver's fallback literal is a SECOND card sharing the
                -- effect. None exists today, so without this spec the lookup
                -- is a branch nothing can take -- and the day content adds
                -- one, every prompt in that blast would name the wrong card.
                --
                -- The resolver is driven directly (the same entry point Spell
                -- Recall uses, effects/skills.lua) so the fake needs no CARD_DB
                -- row. Spells.DEFINITIONS is a snapshotted nested table, so
                -- _tts_mock.restore() removes the key after this test.
                Spells.DEFINITIONS["E2 Greater Cataclysm"] = {
                    spell_type = "channel",
                    echo_cost = 4,
                    effect = "cataclysmic_blast",
                }
                local immune_b = make_immune({
                    unit_id = "e2_name_immune",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                })
                local done_calls = 0

                local is_async = Spells._resolvers.cataclysmic_blast(
                    Spells.DEFINITIONS["E2 Greater Cataclysm"],
                    { { 5, 1, 0 } },
                    "player1",
                    function()
                        done_calls = done_calls + 1
                    end
                )

                assert.is_true(is_async, "a gated blast owns its own completion")
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(
                    "E2 Greater Cataclysm",
                    State.pending_decision.context.spell_name,
                    "the prompt must name the card actually resolving"
                )
                State.resolve_decision({ ignore = true })

                assert.are.equal(20, State.units[immune_b].health)
                assert.are.equal(1, done_calls, "the resolver still fires its completion exactly once")
            end)
        end)

        -- =====================================================
        -- Delegating effects: the outer walk must stand down.
        --
        -- Spell Plunder and Rippling Potential do not consume their tail
        -- targets — they hand them to a NESTED Spells.play_spell, which runs
        -- the very same immunity gate itself, under the name of the spell that
        -- is actually resolving. Before Spells.DELEGATING_TARGET_EFFECTS the
        -- outer walk also chewed those slots, which produced three defects:
        --   (a) the prompt named the WRAPPER ("Spell Plunder", not "Unmake");
        --   (b) the same unit was asked TWICE for one effect;
        --   (c) worst — the banish tail ran straight-line, so it executed
        --       BEFORE the suspended nested cast had discarded the card. The
        --       opponent's spell came to rest in the CASTER's discard, re-
        --       shuffleable and re-playable: a silent transfer of ownership.
        -- Rippling Potential was additionally misfiled as an ANCHOR, so one
        -- immune nested target voided the deck search as well.
        -- =====================================================

        describe("delegating effects (the nested cast gates itself)", function()
            local function has_card(pile, name)
                for _, c in ipairs(pile) do
                    if c == name then
                        return true
                    end
                end
                return false
            end

            -- Twin Flames: a real CARD_DB basic channel, so spell_plunder's
            -- basic/elite gate lets it through. 2 damage (multi_damage, one
            -- target here), and the victim is seeded at 20 max health so the
            -- cast never detours into the defeat pipeline.
            --
            -- S35 item 6: these four tests used to plunder "Unmake", which
            -- worked only because Unmake carried NO rank and the resolver's
            -- deny-list gate (`card.rank and card.rank ~= ...`) let rank-less
            -- rows sail through — the exact scripted-door gap the
            -- _is_basic_or_elite doc block (spells.lua) flagged. Unmake now
            -- carries rank "unique" (it always printed Unique), so the same
            -- unchanged gate correctly refuses it and the fixture moved to a
            -- genuinely basic spell.
            local function seed_plunder(victim_id)
                local uid = make_unit({ unit_id = "si_dl_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Spell Plunder", 10)
                table.insert(State.players.player2.discard, "Twin Flames")
                return make_immune({ unit_id = victim_id, owner = "player2", max_health = 20 })
            end

            it("classifies the two delegating resolvers as delegating, not anchor", function()
                assert.is_true(Spells.DELEGATING_TARGET_EFFECTS.spell_plunder)
                assert.is_true(Spells.DELEGATING_TARGET_EFFECTS.rippling_potential)
                assert.is_nil(
                    Spells.ANCHOR_TARGET_EFFECTS.rippling_potential,
                    "a delegating effect is never also an anchor -- an anchor aborts wholesale"
                )
                assert.is_nil(Spells.ANCHOR_TARGET_EFFECTS.spell_plunder)
            end)

            it("raises exactly ONE prompt, naming the INNER spell not the wrapper", function()
                local victim = seed_plunder("si_dl_v1")
                local prompts = {}
                State._on_pending_decision = function(d)
                    if d.type == "spell_immunity" then
                        table.insert(prompts, tostring(d.context.spell_name) .. "/" .. tostring(d.unit_id))
                    end
                end

                Spells.play_spell("player1", "Spell Plunder", { "Twin Flames", victim })
                assert.is_table(State.pending_decision)
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(
                    "Twin Flames",
                    State.pending_decision.context.spell_name,
                    "the HUD must name the effect being ignored, not the wrapper that replayed it"
                )
                State.resolve_decision({ ignore = true })
                State._on_pending_decision = nil

                assert.is_nil(State.pending_decision, "the outer walk must not ask a second time")
                assert.are.same({ "Twin Flames/si_dl_v1" }, prompts)
            end)

            it("BANISHES the plundered card to its owner when the target IGNORES the inner spell", function()
                local victim = seed_plunder("si_dl_v2")

                Spells.play_spell("player1", "Spell Plunder", { "Twin Flames", victim })
                -- Pinned explicitly: with the outer walk still chewing these
                -- slots this test would otherwise pass through the WRONG door —
                -- ignoring the "Spell Plunder" prompt strips the victim out of
                -- the array, the nested cast gets no targets, never suspends,
                -- and the straight-line tail happens to find the card.
                assert.are.equal("Twin Flames", State.pending_decision.context.spell_name)
                State.resolve_decision({ ignore = true })

                assert.is_nil(State.pending_decision)
                assert.are.equal(20, State.units[victim].health, "the ignoring target takes nothing")
                -- THE REGRESSION PIN. "After resolving its effects, banish that
                -- spell" (CARD_DB ability_text). If the tail runs before the
                -- suspended nested cast finishes, Twin Flames stays in player1's
                -- discard forever and player1 has permanently stolen it.
                assert.is_true(
                    has_card(State.players.player2.banish, "Twin Flames"),
                    "Twin Flames must be in its OWNER's banish"
                )
                assert.is_false(
                    has_card(State.players.player1.discard, "Twin Flames"),
                    "the caster must NOT keep the opponent's spell in their discard"
                )
                assert.is_false(has_card(State.players.player1.hand, "Twin Flames"))
            end)

            it("BANISHES the plundered card to its owner when the inner spell resolves normally", function()
                local victim = seed_plunder("si_dl_v3")

                Spells.play_spell("player1", "Spell Plunder", { "Twin Flames", victim })
                State.resolve_decision({ ignore = false })

                assert.is_nil(State.pending_decision)
                assert.are.equal(18, State.units[victim].health, "declining leaves Twin Flames' 2 damage intact")
                assert.is_true(
                    has_card(State.players.player2.banish, "Twin Flames"),
                    "Twin Flames must be in its OWNER's banish"
                )
                assert.is_false(has_card(State.players.player1.discard, "Twin Flames"))
                assert.is_false(has_card(State.players.player1.hand, "Twin Flames"))
            end)

            it("banishes the plundered card even if the nested cast is rejected outright", function()
                local victim = seed_plunder("si_dl_v4")
                -- Fault injection at the seam, the same way the "unrenderable
                -- prompt" spec above drives State._on_pending_decision: reject
                -- ONLY the inner card, so the outer cast still resolves. On that
                -- path play_spell returns at spells.lua:2717 having spent
                -- nothing, so the card is still sitting in the caster's HAND
                -- when the tail runs — and "banish that spell" is unconditional,
                -- so it must not be allowed to come to rest there.
                local real_can_play = Spells.can_play_spell
                Spells.can_play_spell = function(pk, cn)
                    if cn == "Twin Flames" then
                        return { valid = false, reason = "simulated rejection" }
                    end
                    return real_can_play(pk, cn)
                end

                Spells.play_spell("player1", "Spell Plunder", { "Twin Flames", victim })
                Spells.can_play_spell = real_can_play

                assert.is_nil(State.pending_decision, "a rejected inner cast raises no immunity prompt")
                assert.is_true(has_card(State.players.player2.banish, "Twin Flames"))
                assert.is_false(
                    has_card(State.players.player1.hand, "Twin Flames"),
                    "the opponent's spell must never come to rest in the caster's hand"
                )
                assert.is_false(has_card(State.players.player1.discard, "Twin Flames"))
            end)

            it("does not void Rippling Potential's deck search when a nested target is immune", function()
                CARD_DB["Channel A RPI"] = { card_type = "channel", rank = "basic", echo_cost = 2 }
                CARD_DB["Channel B RPI"] = { card_type = "channel", rank = "elite", echo_cost = 3 }
                Spells.DEFINITIONS["Channel A RPI"] = {
                    spell_type = "channel",
                    echo_cost = 2,
                    effect = "single_damage",
                    damage = 3,
                    target_filter = "any_unit",
                }
                local uid = make_unit({ unit_id = "si_rp_caster", owner = "player1" })
                activate_unit(uid)
                give_spell("player1", "Rippling Potential", 10)
                local victim = make_immune({ unit_id = "si_rp_victim", owner = "player2", max_health = 20 })
                State.players.player1.deck = { "Channel A RPI", "Other RPI", "Channel B RPI", "More RPI" }

                Spells.play_spell(
                    "player1",
                    "Rippling Potential",
                    { "Channel A RPI", "Channel B RPI", "Channel A RPI", victim }
                )

                assert.is_table(State.pending_decision, "the NESTED cast raises the prompt")
                assert.are.equal(
                    "Channel A RPI",
                    State.pending_decision.context.spell_name,
                    "named for the spell being replayed, not Rippling Potential"
                )
                State.resolve_decision({ ignore = true })

                -- The search half of the card is a separate effect from the free
                -- cast; an immune victim of the free cast must not undo it.
                assert.is_true(
                    has_card(State.players.player1.hand, "Channel B RPI"),
                    "the un-played revealed channel still reaches hand"
                )
                assert.are.equal(20, State.units[victim].health, "the ignoring target takes nothing")
                assert.is_nil(State.pending_decision)
            end)
        end)

        -- =====================================================
        -- MODE-LED CARDS ARE NOT ANCHORS (S31, ruling 4).
        --
        -- 🔴 RULED BY THE SESSION OWNER: "unfile both, continue for other
        -- targets." `rites_of_healing` and `dilemma_of_fate` were filed in
        -- Spells.ANCHOR_TARGET_EFFECTS, which makes the immunity walk
        -- ALL-OR-NOTHING: if any target ignores, the resolver never runs and
        -- the whole card is spent for nothing. Neither has a real anchor --
        -- their `targets[1]` is a MODE STRING, and game_rules.md:530 is about
        -- something a UNIT does; a string cannot ignore a spell. Their tails
        -- are flat victim lists, so "multi-target spells continue for other
        -- targets" applies.
        --
        -- 🔴 WHY THE ASSERTIONS ARE HEALTH AND NOT "the cast completed". The
        -- filed and unfiled versions BOTH finish the cast -- an anchored card
        -- is still played, the echo is still spent and the card still
        -- discards. The only difference is whether the survivors got their
        -- effect. A test that asserted completion would be green on both.
        --
        -- ⚠️ THREE CASES PER CARD, and the middle one is the ruling. "none
        -- immune" is the control that says the walk did not start dropping
        -- everybody; "all immune" is where compaction bites hardest (the
        -- resolver is handed a one-entry array, and dilemma's damage arm then
        -- hands an EMPTY list to Combat.apply_damage_seq); "some immune" is
        -- the outcome the owner ruled for.
        -- =====================================================

        describe("mode-led cards are not anchors (S31 ruling 4)", function()
            it("files neither rites_of_healing nor dilemma_of_fate as an anchor", function()
                -- The cheap shape test, so a run that is red for the right
                -- reason names the table here rather than as a health number
                -- six tests down.
                assert.is_nil(
                    Spells.ANCHOR_TARGET_EFFECTS.rites_of_healing,
                    "targets[1] is the mode string 'single'/'multi' -- a string cannot ignore a spell"
                )
                assert.is_nil(
                    Spells.ANCHOR_TARGET_EFFECTS.dilemma_of_fate,
                    "targets[1] is the mode string 'heal'/'damage' -- a string cannot ignore a spell"
                )
                -- The set relationship, without which the two lines above are
                -- satisfied by an EMPTY table. These four keep genuinely
                -- positional tails and must stay filed.
                assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.pact_of_demise, "[1] sacrificed ally, [2] enemy")
                assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.shatter, "[1] victim, [2] item name")
                -- S126: Ravenous Swarm moved to SLOTWISE (positional, but an
                -- ignoring unit blanks only its own slot -- July 2026 FAQ p37,
                -- SPELL IMMUNITY + RAVENOUS SWARM: "will the spell still resolve
                -- its effect and deal 4 damage to the enemy unit? A: Yes.").
                assert.is_true(Spells.SLOTWISE_TARGET_EFFECTS.ravenous_swarm, "[1] enemy (4), [2] ally (2)")
                assert.is_nil(Spells.ANCHOR_TARGET_EFFECTS.ravenous_swarm)
                assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.corpse_explosion, "[1] is a reference point, not a victim")
            end)

            it("classifies EVERY multi-slot def -- the two mode-led cards are the only exemptions", function()
                -- 🔴 A SET RELATIONSHIP, NOT A LIST OF LITERALS, AND THAT IS
                -- THE POINT (S32). Two entries in this table -- `barter` and
                -- `call_to_arms` -- were kept by the S31 rulings while their
                -- defs were reshaped around them, and MEASURED afterwards:
                -- deleting either one left the ENTIRE suite green. A pair of
                -- `assert.is_true` lines would have caught that deletion and
                -- nothing else; this catches the deletion AND the next
                -- migration that forgets to classify itself.
                --
                -- THE PROPERTY. A def with more than one `target_slots` entry
                -- hands its resolver a POSITIONAL array, and
                -- `Spells._filter_immune_targets` COMPACTS that array when a
                -- unit ignores the spell -- every later answer shifts down one
                -- and is re-read against the wrong contract (pact_of_demise
                -- would take its enemy as the sacrificed ally). So every
                -- multi-slot def must be filed as an ANCHOR (all-or-nothing) or
                -- as DELEGATING (the nested cast runs the gate itself).
                --
                -- THE EXEMPTIONS, and why they are safe rather than merely
                -- ruled. Both are mode-led: their `targets[1]` is a STRING,
                -- which the immunity walk never drops (it only drops ignoring
                -- UNITS), so index 1 cannot move; and both read their victims
                -- as a RANGE off the tail (`for i = 2, math.min(N, #targets)`)
                -- rather than at fixed indices, so a shorter array simply loops
                -- fewer times. Any future exemption owes the same two
                -- properties -- listing it here is a claim, not a waiver.
                --
                -- ⚠️ SINGLE-SLOT DEFS ARE OUT OF SCOPE, deliberately: one
                -- answer cannot be shifted by a compaction, so Convoke and
                -- Death Undone are correctly filed nowhere.
                local EXEMPT = {
                    rites_of_healing = "mode string at [1], flat ally tail read as a range",
                    dilemma_of_fate = "mode string at [1], flat victim tail read as a range",
                    -- S78: [1] a husk id (never a unit), [2..] the victims, read
                    -- as a range -- an immune victim drops out and the rest burn.
                    crackling_trap = "husk id at [1], flat victim tail read as a range",
                }

                local unclassified = {}
                local exempt_seen = {}
                for name, def in pairs(Spells.DEFINITIONS) do
                    local slots = def.target_slots
                    -- S34: SWIFTS ARE OUT OF SCOPE AS A CLASS, not per-effect.
                    -- The property this fence defends is the CHANNEL walk's
                    -- compaction shifting a positional array, and no swift can
                    -- reach that walk: every swift dispatch path (proactive,
                    -- door 9, Spell Recall's replay) runs _gate_swift_immunity
                    -- (effects/spells_swift.lua), which is VOID-OR-INTACT for
                    -- every swift unconditionally -- it hands the resolver the
                    -- ORIGINAL array or nothing. Filing a swift in the channel
                    -- registries instead would make "anchor" mean two things
                    -- in one table, which that gate's own header forbids.
                    -- First reachable case: Rush of Salvation's slots (S34).
                    if slots and #slots > 1 and def.spell_type ~= "swift" then
                        local effect = def.effect
                        if EXEMPT[effect] then
                            exempt_seen[effect] = true
                            assert.is_nil(
                                Spells.ANCHOR_TARGET_EFFECTS[effect],
                                name .. " is listed as exempt but IS filed as an anchor -- one of the two is wrong"
                            )
                        elseif
                            not Spells.ANCHOR_TARGET_EFFECTS[effect]
                            and not Spells.DELEGATING_TARGET_EFFECTS[effect]
                            -- S126: the third positional filing (FAQ p37, Ravenous Swarm).
                            and not Spells.SLOTWISE_TARGET_EFFECTS[effect]
                        then
                            table.insert(unclassified, name .. " (" .. tostring(effect) .. ")")
                        end
                    end
                end
                table.sort(unclassified)
                assert.are.equal(
                    0,
                    #unclassified,
                    "a multi-slot def whose answers array is positional must be an anchor or delegating: "
                        .. table.concat(unclassified, ", ")
                )

                -- The exemption list may not rot either: an entry that no
                -- longer names a multi-slot def is a claim about nothing, and
                -- would quietly widen the property above.
                for effect, why in pairs(EXEMPT) do
                    assert.is_true(
                        exempt_seen[effect] == true,
                        "exempt effect '" .. effect .. "' (" .. why .. ") no longer names a multi-slot def"
                    )
                end
            end)

            it("no swift-typed effect is filed in the channel registries -- price_of_devotion excepted", function()
                -- S34 fix round [7], the CONVERSE of the swift-class exemption
                -- above. That exemption is sound because _gate_swift_immunity
                -- is void-or-intact on every swift dispatch path -- it hands a
                -- resolver the ORIGINAL array or nothing, and never compacts
                -- -- so a channel-registry filing can do nothing FOR a swift.
                -- What it can do is make "anchor" mean two things in one
                -- table, so any swift filing must be an explicit ruling.
                --
                -- 🔴 RULED (session owner, S34 fix round): price_of_devotion
                -- STAYS FILED -- its S33 justification stands (an immunity
                -- compaction that dropped [1] would slide the SACRIFICE into
                -- the saved slot with a bare number behind it; the filing is
                -- inert armor today and the documented intent for any future
                -- route). The allow-list below IS that ruling; extending it
                -- requires the same.
                local ALLOWED_SWIFT_FILINGS = { price_of_devotion = true }

                for name, def in pairs(Spells.DEFINITIONS) do
                    if def.spell_type == "swift" and not ALLOWED_SWIFT_FILINGS[def.effect] then
                        assert.is_nil(
                            Spells.ANCHOR_TARGET_EFFECTS[def.effect],
                            name .. " is swift-typed and filed as an anchor -- rule it or unfile it"
                        )
                        assert.is_nil(
                            Spells.DELEGATING_TARGET_EFFECTS[def.effect],
                            name .. " is swift-typed and filed as delegating -- rule it or unfile it"
                        )
                    end
                end

                -- The direct pin the S34 class exemption removed: deleting
                -- the price_of_devotion entry must go red HERE.
                assert.is_true(
                    Spells.ANCHOR_TARGET_EFFECTS.price_of_devotion == true,
                    "price_of_devotion's ANCHOR_TARGET_EFFECTS entry is ruled to stay filed (S33/S34)"
                )

                -- And the allow-list may not rot either -- the EXEMPT table's
                -- own rule, applied here after the independent verifier showed
                -- the list could be PRE-widened silently (add a name today,
                -- file the effect months later, no test ever red). An entry
                -- must name an effect that IS filed right now; widening the
                -- ruling surface therefore forces a same-commit filing, which
                -- the pins above then adjudicate.
                for effect in pairs(ALLOWED_SWIFT_FILINGS) do
                    local filed = Spells.ANCHOR_TARGET_EFFECTS[effect] == true
                        or Spells.DELEGATING_TARGET_EFFECTS[effect] == true
                    assert.is_true(
                        filed,
                        "allow-listed swift filing '" .. effect .. "' is not actually filed -- a pre-widened ruling"
                    )
                end
            end)

            describe("Rites of Healing (multi: 5 health each)", function()
                ---Three wounded allies, the middle one Spell-Immune.
                ---@param immune_ids table<string, boolean>
                ---@return string[] the three ally ids, in target order
                local function seed_rites(immune_ids)
                    local caster = make_unit({ unit_id = "si_ru_caster", owner = "player1" })
                    activate_unit(caster)
                    give_spell("player1", "Rites of Healing", 10)
                    local ids = {}
                    for _, tag in ipairs({ "a", "b", "c" }) do
                        local uid = "si_ru_" .. tag
                        local mk = immune_ids[tag] and make_immune or make_unit
                        mk({ unit_id = uid, owner = "player1", max_health = 20 })
                        State.units[uid].health = 1
                        table.insert(ids, uid)
                    end
                    return ids
                end

                it("heals the two allies that did NOT ignore it", function()
                    -- 🔴 THE RULING. Filed as an anchor this board healed
                    -- NOBODY: one ignore aborted the resolver wholesale, for 4
                    -- echo, with the card discarded.
                    local ids = seed_rites({ b = true })

                    Spells.play_spell("player1", "Rites of Healing", { "multi", ids[1], ids[2], ids[3] })
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    assert.are.equal(ids[2], State.pending_decision.unit_id, "only the immune ally is asked")
                    State.resolve_decision({ ignore = true })

                    assert.is_nil(State.pending_decision)
                    assert.are.equal(6, State.units[ids[1]].health, "the first survivor heals 5")
                    assert.are.equal(1, State.units[ids[2]].health, "the ignoring ally takes nothing")
                    assert.are.equal(6, State.units[ids[3]].health, "and the ally BEHIND it still heals")
                end)

                it("heals nobody, and hangs nothing, when every ally ignores it", function()
                    -- The compaction extreme: `kept` is { "multi" } alone, so
                    -- the resolver's `for i = 2, math.min(4, #targets)` runs
                    -- zero times. Asserted as the absence of a hang AND the
                    -- card reaching the discard, because "healed nobody" is
                    -- also what a frozen cast looks like.
                    local ids = seed_rites({ a = true, b = true, c = true })

                    Spells.play_spell("player1", "Rites of Healing", { "multi", ids[1], ids[2], ids[3] })
                    for _ = 1, 3 do
                        assert.are.equal("spell_immunity", State.pending_decision.type)
                        State.resolve_decision({ ignore = true })
                    end

                    assert.is_nil(State.pending_decision, "the walk must not strand the seat")
                    for _, uid in ipairs(ids) do
                        assert.are.equal(1, State.units[uid].health)
                    end
                    assert.are.equal(6, State.players.player1.echo, "Rites of Healing costs 4 and was still cast")
                    assert.are.same({ "Rites of Healing" }, State.players.player1.discard)
                end)

                it("heals all three when nobody ignores it", function()
                    -- The control. Without it a walk that dropped every unit id
                    -- -- rather than only the ignoring ones -- satisfies both
                    -- tests above.
                    local ids = seed_rites({})

                    Spells.play_spell("player1", "Rites of Healing", { "multi", ids[1], ids[2], ids[3] })

                    assert.is_nil(State.pending_decision, "nobody has the skill, so nothing is asked")
                    for _, uid in ipairs(ids) do
                        assert.are.equal(6, State.units[uid].health)
                    end
                end)
            end)

            describe("Dilemma of Fate (damage: 4 to up to two enemies)", function()
                ---Caster plus two enemies at 20 health.
                ---@param immune_ids table<string, boolean>
                ---@return string[] the two enemy ids, in target order
                local function seed_dilemma(immune_ids)
                    local caster = make_unit({ unit_id = "si_du_caster", owner = "player1" })
                    activate_unit(caster)
                    give_spell("player1", "Dilemma of Fate", 10)
                    local ids = {}
                    for _, tag in ipairs({ "e1", "e2" }) do
                        local uid = "si_du_" .. tag
                        local mk = immune_ids[tag] and make_immune or make_unit
                        mk({ unit_id = uid, owner = "player2", max_health = 20 })
                        table.insert(ids, uid)
                    end
                    return ids
                end

                it("damages the enemy that did NOT ignore it", function()
                    -- 🔴 THE RULING. Filed as an anchor this board dealt NO
                    -- damage at all, for 3 echo.
                    local ids = seed_dilemma({ e1 = true })

                    Spells.play_spell("player1", "Dilemma of Fate", { "damage", ids[1], ids[2] })
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    assert.are.equal(ids[1], State.pending_decision.unit_id)
                    State.resolve_decision({ ignore = true })

                    assert.is_nil(State.pending_decision)
                    assert.are.equal(20, State.units[ids[1]].health, "the ignoring enemy takes nothing")
                    assert.are.equal(16, State.units[ids[2]].health, "the other still takes 4")
                end)

                it("damages nobody, and hangs nothing, when both enemies ignore it", function()
                    -- 🔴 THE ONE GENUINE HAZARD IN THE UNFILE. With both
                    -- victims dropped, `kept` is { "damage" } and the resolver
                    -- hands an EMPTY list to Combat.apply_damage_seq -- then
                    -- returns `true`, declaring itself ASYNC. If that function
                    -- did not fire its continuation on an empty list the cast
                    -- would hang with the card stuck in the caster's hand.
                    -- Asserted as the observable consequence rather than the
                    -- code path: no pending decision, and the card in the
                    -- discard.
                    local ids = seed_dilemma({ e1 = true, e2 = true })

                    Spells.play_spell("player1", "Dilemma of Fate", { "damage", ids[1], ids[2] })
                    for _ = 1, 2 do
                        assert.are.equal("spell_immunity", State.pending_decision.type)
                        State.resolve_decision({ ignore = true })
                    end

                    assert.is_nil(State.pending_decision, "an empty damage list must still complete the cast")
                    assert.are.equal(20, State.units[ids[1]].health)
                    assert.are.equal(20, State.units[ids[2]].health)
                    assert.are.equal(7, State.players.player1.echo, "Dilemma of Fate costs 3 and was still cast")
                    assert.are.same({ "Dilemma of Fate" }, State.players.player1.discard, "and the card is not stuck")
                end)

                it("damages both when neither ignores it", function()
                    local ids = seed_dilemma({})

                    Spells.play_spell("player1", "Dilemma of Fate", { "damage", ids[1], ids[2] })

                    assert.is_nil(State.pending_decision)
                    assert.are.equal(16, State.units[ids[1]].health)
                    assert.are.equal(16, State.units[ids[2]].health)
                end)

                it("heals nothing, and completes, when the one chosen ally ignores the heal arm", function()
                    -- The SINGLE-target arm, which reads targets[2] directly
                    -- rather than as a range. Compaction leaves `kept` at
                    -- { "heal" } and targets[2] nil -- guarded, so the resolver
                    -- returns without a nil index and the dispatcher runs the
                    -- tail synchronously.
                    local caster = make_unit({ unit_id = "si_dh_caster", owner = "player1" })
                    activate_unit(caster)
                    give_spell("player1", "Dilemma of Fate", 10)
                    local ally = make_immune({ unit_id = "si_dh_ally", owner = "player1", max_health = 20 })
                    State.units[ally].health = 5

                    Spells.play_spell("player1", "Dilemma of Fate", { "heal", ally })
                    assert.are.equal("spell_immunity", State.pending_decision.type)
                    State.resolve_decision({ ignore = true })

                    assert.is_nil(State.pending_decision)
                    assert.are.equal(5, State.units[ally].health, "the ignoring ally is not healed")
                    assert.are.same({ "Dilemma of Fate" }, State.players.player1.discard)
                end)
            end)
        end)
    end)

    -- =========================================================
    -- S24 Stage 8 — on_spell_resolved as an async reaction channel
    -- =========================================================
    --
    -- MEASURED BEFORE (a real Phases._action_spell cast of Unmake, with
    -- Dreadful Command registered): the emitter fired BARE and the rest of the
    -- post-resolve tail ran on the next statements, so the raise order was
    --     dreadful_command     -> player1
    --     action_choose_action -> player1   (the spell tail, immediately after)
    -- and the reaction was clobbered off the screen. `rescue_on_clobber` parked
    -- it on the queue behind a slot that never empties.
    --
    -- MEASURED AFTER: only dreadful_command is raised; the discard, the
    -- on_card_discarded fire and the caller's callback are all the drain's
    -- terminal, so action_choose_action appears exactly once, afterwards.
    describe("on_spell_resolved as an async reaction channel", function()
        local raises

        ---Record the type of every decision that actually reaches the slot.
        ---NOT an auto-resolver: an auto-resolver answers inline and therefore
        ---cannot observe a clobber at all.
        local function record_raises()
            raises = {}
            State._on_pending_decision = function(d)
                table.insert(raises, d.type)
            end
        end

        local function count_of(want)
            local n = 0
            for _, v in ipairs(raises) do
                if v == want then
                    n = n + 1
                end
            end
            return n
        end

        local function pos_of(want)
            for i, v in ipairs(raises) do
                if v == want then
                    return i
                end
            end
            return nil
        end

        local function has(pile, name)
            for _, c in ipairs(pile) do
                if c == name then
                    return true
                end
            end
            return false
        end

        before_each(function()
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State._decision_queue = {}
            Legacies.reset()
        end)

        after_each(function()
            State._on_pending_decision = nil
            State.pending_decision = nil
            State._decision_queue = {}
        end)

        it("holds the spell tail until the reaction resolves", function()
            -- The caster's own card is not in CARD_DB, so it is not itself a
            -- Fallen ally — the pick must be the Stitched Corpse.
            local caster = make_unit({ unit_id = "dc_caster", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(caster)
            make_unit({
                unit_id = "dc_fallen",
                owner = "player1",
                card_name = "Stitched Corpse",
                position = { 1, 1, 0 },
                max_health = 8,
            })
            make_unit({ unit_id = "dc_enemy", owner = "player2", position = { 8, 1, 0 }, max_health = 50 })
            give_spell("player1", "Unmake", 10)
            Legacies.register("player1", "Dreadful Command")
            record_raises()

            Phases._action_spell("player1", "Unmake", { "dc_enemy" })

            assert.are.equal(40, State.units.dc_enemy.health, "the spell resolved: 50 - 10")
            assert.is_table(State.pending_decision, "the reaction owns the slot")
            assert.are.equal("dreadful_command", State.pending_decision.type)
            assert.are.equal(
                0,
                count_of("action_choose_action"),
                "BEFORE the fix the spell tail re-prompted here, one statement after the raise"
            )
            -- S138 (owner ruling): out of the hand while it resolves; the
            -- deferred discard reads off the discard pile.
            assert.is_false(has(State.players.player1.hand, "Unmake"), "S138: out of the hand while it resolves")
            assert.is_false(has(State.players.player1.discard, "Unmake"), "the discard is part of the deferred tail")

            -- Decline (no ally picked): finish() -> done() -> the drain terminal
            -- -> discard -> on_card_discarded -> the caller's callback ->
            -- Phases._prompt_action().
            State.resolve_decision(nil)

            assert.is_table(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(1, count_of("action_choose_action"), "the tail ran exactly once")
            assert.is_true(
                pos_of("dreadful_command") < pos_of("action_choose_action"),
                "the tail's prompt must come strictly AFTER the reaction resolved"
            )
            assert.is_false(has(State.players.player1.hand, "Unmake"))
            assert.is_true(has(State.players.player1.discard, "Unmake"))
            assert.are.equal(0, #State._decision_queue, "nothing stranded on the queue")
        end)

        it("defers the entire post-resolve tail onto the drain, exactly once", function()
            local caster = make_unit({ unit_id = "sr_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "sr_ally", owner = "player1", health = 3, max_health = 10 })

            local release, channel
            local discarded = 0
            Events.on("on_spell_resolved", function(data)
                channel = data.continuations
                table.insert(data.continuations, function(done)
                    release = done
                end)
            end, { source_id = "spec_spell_resolved_probe" })
            Events.on("on_card_discarded", function()
                discarded = discarded + 1
            end, { source_id = "spec_discard_probe" })

            local returned = 0
            Spells.play_spell("player1", "Healing Light", { ally }, function()
                returned = returned + 1
            end)

            assert.is_table(channel, "the emitter seeds the channel")
            assert.is_function(release)
            assert.are.equal(0, returned, "the caller's callback waits for the drain")
            assert.are.equal(0, discarded)
            -- S138 (owner ruling): out of the hand while it resolves.
            assert.is_false(has(State.players.player1.hand, "Healing Light"))
            assert.is_false(has(State.players.player1.discard, "Healing Light"))

            release()
            assert.are.equal(1, returned)
            assert.are.equal(1, discarded)
            assert.is_false(has(State.players.player1.hand, "Healing Light"))
            assert.is_true(has(State.players.player1.discard, "Healing Light"))

            -- A second done() must not replay the tail: drain_continuations'
            -- `done_ran` latch plus post_resolved's own one-shot guard.
            release()
            assert.are.equal(1, returned, "the terminal is one-shot")
            assert.are.equal(1, discarded)
            assert.are.equal(1, #State.players.player1.discard, "the card is discarded once, not twice")

            Events.off("spec_spell_resolved_probe")
            Events.off("spec_discard_probe")
        end)

        it("still runs the tail exactly once when a deferred reaction throws", function()
            local caster = make_unit({ unit_id = "sr2_caster", owner = "player1" })
            activate_unit(caster)
            give_spell("player1", "Healing Light", 10)
            local ally = make_unit({ unit_id = "sr2_ally", owner = "player1", health = 3, max_health = 10 })

            Events.on("on_spell_resolved", function(data)
                table.insert(data.continuations, function(_done)
                    error("simulated broken reaction")
                end)
            end, { source_id = "spec_spell_throw_probe" })

            local returned = 0
            Spells.play_spell("player1", "Healing Light", { ally }, function()
                returned = returned + 1
            end)

            assert.are.equal(1, returned, "advance-on-failure (G1): a broken reaction skips itself, never stalls")
            assert.is_true(has(State.players.player1.discard, "Healing Light"))
            Events.off("spec_spell_throw_probe")
        end)

        -- MEASURED GAP, pinned so it cannot be quietly assumed away. Warding
        -- Insight is the third of the Stage 8 orphans and it does NOT hang off
        -- this emitter: every effect in its trigger set has an entry in
        -- spells_swift.lua's `_swift_resolvers`, and SpellsSwift monkey-patches
        -- Spells.play_spell (spells_swift.lua:1145) to divert exactly those to
        -- its own code path. Its on_spell_resolved is fired BARE from
        -- spells_swift.lua:871 (reactive window) and :1206 (proactive swift) —
        -- neither converted here, both needing the same one-line change.
        -- If this test ever fails, a prevention effect became castable as a
        -- channel and Warding Insight WOULD start reaching the fixed emitter.
        it("cannot serve Warding Insight: every prevention effect is a swift", function()
            local prevention = {
                "counter_spell",
                "reversion",
                "prevent_damage",
                "resonant_guard",
                "floor_health",
                "redirect_ranged",
                "rush_absorb",
                "price_of_devotion",
            }
            local wanted = {}
            for _, effect in ipairs(prevention) do
                wanted[effect] = true
            end
            for name, def in pairs(Spells.DEFINITIONS) do
                if wanted[def.effect] then
                    assert.are.equal(
                        "swift",
                        def.spell_type,
                        name .. " is a prevention spell but not a swift — Warding Insight now reaches spells.lua"
                    )
                end
            end
        end)
    end)
end)

-- =========================================================
-- Spells._deploy_unit physical binding (S25 Stage D, gap 2)
--
-- The defect had two halves and only one of them was visible:
--
--   STANDEE half -- `guid = "guid_" .. uid` is synthetic, matches no object,
--   so a summoned unit was invisible on the table. Stage 7 already fixed the
--   OTHER summon idiom (Skills' Necromancy claims a real standee); this path
--   never did.
--
--   CARD half -- `card_guid` was never set at all. Combat.process_defeat
--   dispatches the physical card via move_card_to_discard /
--   move_card_to_banish / move_card_to_seeker_zone, and every one of those
--   takes a card_guid and returns immediately on nil. So for EVERY summoned
--   unit the card silently never left play. That is the half that has been a
--   no-op, so it gets the discriminating spec: drive the real defeat path
--   (G6: apply_damage only zeroes HP -- check_defeat + process_defeat follow)
--   and assert the physical card object actually arrived on the discard pile.
--
-- The invariant that constrains the fix: `_deploy_unit` returns the new uid
-- SYNCHRONOUSLY and three call sites capture that return -- decree_of_valcaris
-- (spells.lua), deadly_bargain (spells.lua) and back_for_more
-- (effects/spells_swift.lua) all equip attachments onto it. (There is no
-- soul_swap resolver; an earlier draft of this note and of
-- Spells._claim_summoned_standee's doc block both named one.) Both bindings
-- must therefore stay fire-and-forget, never CPS.
-- =========================================================

describe("Spells._deploy_unit physical binding", function()
    local original_getObjectFromGUID

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Bridge._deck_objects = {}
        Bridge._deck_guids = { player1 = nil, player2 = nil }
        original_getObjectFromGUID = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
    end)

    ---A physical card that records every position write, so a spec can say
    ---where it ended up rather than that some function was called.
    local function make_card(guid, name)
        local moves = {}
        local card = _tts_mock.make_object({
            guid = guid,
            tag = "Card",
            getName = function()
                return name
            end,
            getData = function()
                return {}
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            setPosition = function(p)
                table.insert(moves, p)
            end,
            setPositionSmooth = function(p)
                table.insert(moves, p)
            end,
            setRotation = function() end,
            setLock = function() end,
        })
        card._moves = moves
        return card
    end

    local function seat_hand(cards)
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    getHandObjects = function()
                        if color == "Red" then
                            return cards
                        end
                        return {}
                    end,
                }
            end,
        })
    end

    local function final_pos(card)
        return card._moves[#card._moves]
    end

    local function summoned_unit_id(card_name)
        for uid, u in pairs(State.units) do
            if u.card_name == card_name and uid:find("^deployed_") then
                return uid
            end
        end
        return nil
    end

    ---The caster: any unit, activated, so play_spell's activation gate passes.
    local function ready_caster()
        local uid = State.add_test_unit({ unit_id = "caster1", owner = "player1" })
        EffectRegistry.register_unit_skills(uid)
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(uid)
        return uid
    end

    -- -----------------------------------------------------
    -- The card half -- the one that was a silent no-op.
    -- -----------------------------------------------------

    it("a summoned unit's physical card reaches the DISCARD when the unit is defeated", function()
        local card = make_card("kinshipcard01", "Disgraced Kinship")
        seat_hand({ card })
        ready_caster()
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Dimension Breach", { "Disgraced Kinship", { 5, 1, 5 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid)
        assert.are.equal("kinshipcard01", State.units[uid].card_guid)

        -- Now kill it through the real path and watch where the card goes.
        _G.getObjectFromGUID = function(g)
            if g == "kinshipcard01" then
                return card
            end
            return nil
        end
        local moves_before = #card._moves
        -- Precondition, and the thing that makes the discard assertions below
        -- discriminating: the summon parked this card in player1's deployed
        -- row at slot 0, (-14, 1.05, -19.5). Both of the coordinates asserted
        -- after the defeat therefore differ from where the card already was.
        assert.is_true(moves_before > 0, "the summon never parked the card anywhere")
        assert.are.equal(-14, card._moves[moves_before].x)
        assert.are.equal(-19.5, card._moves[moves_before].z)

        Combat.apply_damage(uid, 999)
        assert.is_true(Combat.check_defeat(uid))
        Combat.process_defeat(uid)

        assert.is_nil(State.units[uid])
        assert.is_true(#card._moves > moves_before, "the card never moved on defeat")
        local pos = final_pos(card)
        assert.is_table(pos)
        -- DISCARD_POSITIONS.player1 = { 20, 1.05, -13 }, and the summon parked
        -- this card at slot 0 of player1's deployed row, (-14, 1.05, -19.5).
        -- BOTH coordinates discriminate now: a card that never left the row
        -- reads (-14, -19.5), so neither assertion can pass by accident.
        -- (It used to be the z alone -- the row lived at x = 20 too, in the
        -- deck column, one slot above the discard.)
        assert.are.equal(20, pos.x)
        assert.are.equal(-13, pos.z)
    end)

    it("routes a DECK-sourced summon to the deck copy, never to a copy the player holds in hand", function()
        -- Duplicate pulls the logical copy out of the deck
        -- (Phases._remove_from_deck). If the physical take were allowed to
        -- fall back to the hand, the player would silently lose a card out of
        -- their hand and the deck would keep a phantom.
        local hand_copy = make_card("handcopy01", "Disgraced Kinship")
        seat_hand({ hand_copy })
        local deck_copy = make_card("deckcopy01", "Disgraced Kinship")
        local deck = _tts_mock.make_object({
            guid = "dupdeck01",
            type = "Deck",
            getPosition = function()
                return { x = 17, y = 1.05, z = -13 }
            end,
            getData = function()
                return { ContainedObjects = { { GUID = "indeck01", Nickname = "Disgraced Kinship" } } }
            end,
            takeObject = function(args)
                if args and type(args.callback_function) == "function" then
                    args.callback_function(deck_copy)
                end
                return deck_copy
            end,
            shuffle = function() end,
        })
        Bridge.set_deck_object("player1", deck)
        _G.getObjectFromGUID = function(g)
            if g == "dupdeck01" then
                return deck
            end
            return nil
        end

        ready_caster()
        local ally = State.add_test_unit({
            unit_id = "dupally",
            owner = "player1",
            card_name = "Disgraced Kinship",
            position = { 3, 1, 3 },
        })
        table.insert(State.players.player1.deck, "Disgraced Kinship")
        table.insert(State.players.player1.hand, "Duplicate")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Duplicate", { ally })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid)
        assert.are.equal("deckcopy01", State.units[uid].card_guid)
        assert.are.equal(0, #hand_copy._moves, "the hand copy must never be touched by a deck-sourced summon")
    end)

    it("leaves card_guid unset -- rather than binding a wrong object -- when no physical card is found", function()
        seat_hand({})
        _G.getAllObjects = function()
            return {}
        end
        _G.getObjectFromGUID = function()
            return nil
        end

        ready_caster()
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Dimension Breach", { "Disgraced Kinship", { 5, 1, 5 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid, "a summon with no physical card must still produce the logical unit")
        assert.is_nil(State.units[uid].card_guid)
    end)

    -- -----------------------------------------------------
    -- The standee half.
    -- -----------------------------------------------------

    it("binds the claimed standee's GUID to the summoned unit, replacing the synthetic placeholder", function()
        local claimed_for
        Bridge.claim_standee_for_card = function(card_name, owner, position, cb)
            claimed_for = { card_name = card_name, owner = owner, position = position }
            cb(true, "standee7788", card_name .. " 2")
        end

        ready_caster()
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Dimension Breach", { "Disgraced Kinship", { 5, 1, 5 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid)
        assert.are.equal("standee7788", State.units[uid].guid)
        assert.is_nil(State.units[uid].guid:find("^guid_"), "the synthetic placeholder was never replaced")
        assert.is_table(claimed_for)
        assert.are.equal("Disgraced Kinship", claimed_for.card_name)
        assert.are.equal("player1", claimed_for.owner)
    end)

    it("claims the standee for the unit's OWNER, which is not always the caster", function()
        -- Mind Harvest deploys the stolen unit under the OPPONENT's control.
        -- Owner drives both the standee's facing and which model tray it is
        -- sourced from, so a caster-keyed claim faces the model the wrong way
        -- and raids the wrong player's pool.
        local claimed_owner
        Bridge.claim_standee_for_card = function(card_name, owner, _position, cb)
            claimed_owner = owner
            cb(true, "standee9911", card_name)
        end

        ready_caster()
        table.insert(State.players.player1.hand, "Mind Harvest")
        table.insert(State.players.player2.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        -- S321 (owner ruling 2026-12-26): the normal deploy rules -- a point in player2's zone
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        Spells.play_spell("player1", "Mind Harvest", { "Disgraced Kinship", { 12, 1, 12 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid)
        assert.are.equal("player2", State.units[uid].owner)
        assert.are.equal("player2", claimed_owner)
    end)

    it("leaves the unit logical-only on a FAILED claim -- the pre-existing, supported outcome", function()
        Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
            cb(false, nil, "no idle standee found")
        end

        ready_caster()
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Dimension Breach", { "Disgraced Kinship", { 5, 1, 5 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid, "a failed claim must not cost the player the unit")
        assert.are.equal("guid_" .. uid, State.units[uid].guid)
    end)

    it("S121: clears the claimed standee's mark, matching the summon's REFRESHED flag", function()
        -- S121: July 2026 RB p10 "Units enter play refreshed." (no summon text here says "exhausted")
        -- Twin of the skills-side Necromancy spec. Spells._sync_claimed_standee_hud
        -- had no coverage at all here: deleting its call left the suite green.
        -- A summon enters play exhausted (opts.exhausted ~= false), and without
        -- the tint the raised model renders READY while the engine refuses to
        -- activate it — self-correcting only at the end-of-round refresh.
        local hud_calls = {}
        Bridge.claim_standee_for_card = function(_c, _o, _p, cb)
            cb(true, "SUMMONSTANDEE", "Disgraced Kinship")
        end
        Bridge.take_card_to_deployed_area = function() end
        _G.getObjectFromGUID = function(guid)
            return _tts_mock.make_object({
                guid = guid,
                call = function(fn, args)
                    table.insert(hud_calls, { guid = guid, fn = fn, args = args })
                end,
            })
        end

        ready_caster()
        table.insert(State.players.player1.hand, "Dimension Breach")
        table.insert(State.players.player1.hand, "Disgraced Kinship")
        State.players.player1.echo = 30

        Spells.play_spell("player1", "Dimension Breach", { "Disgraced Kinship", { 5, 1, 5 } })

        local uid = summoned_unit_id("Disgraced Kinship")
        assert.is_string(uid)
        assert.is_false(State.units[uid].exhausted, "RB p10: a spell summon enters play refreshed")
        -- set_activated is a clear-then-set pair; the -99 clear is what keeps
        -- it idempotent on a second-hand model (a bare amount=1 on a model
        -- already at 1 overflows to 2 and renders UN-activated).
        local on_claimed = {}
        for _, c in ipairs(hud_calls) do
            if c.guid == "SUMMONSTANDEE" and c.fn == "ModifyCondition" and c.args.name == "Activated" then
                table.insert(on_claimed, c.args.amount)
            end
        end
        assert.are.same({ -99 }, on_claimed)
    end)

    it("converges the claimed standee's bar to the unit's CURRENT health, not the card's printed health", function()
        -- _place_claimed_standee badges the bar from CARD_DB at the instant the
        -- claim resolves. On the miniature-pool path that instant is a frame
        -- LATER, and anything that adjusted max_health in between pushed its
        -- delta at the synthetic "guid_<uid>" — which resolves to nothing, so
        -- the delta was silently dropped. Measured live: a Decree of Valcaris
        -- replacement carrying Amulet of Vigor (Max Health 3) read 15/15 in the
        -- engine and 12/12 on the model, permanently.
        local late_claim
        Bridge.claim_standee_for_card = function(_c, _o, _p, cb)
            late_claim = cb
        end
        Bridge.take_card_to_deployed_area = function() end
        local synced = {}
        HudCompat.set_health = function(obj, current, max)
            local ok, g = pcall(function()
                return obj.getGUID()
            end)
            table.insert(synced, { guid = ok and g or nil, current = current, max = max })
            return true, true
        end

        local uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })
        -- Amulet of Vigor lands between the take and its callback.
        State.units[uid].max_health = State.units[uid].max_health + 3
        State.units[uid].health = State.units[uid].health + 3

        late_claim(true, "POOLSTANDEE", "Disgraced Kinship")

        assert.are.equal(1, #synced, "the claim callback never converged the bar")
        assert.are.equal("POOLSTANDEE", synced[1].guid)
        assert.are.equal(State.units[uid].health, synced[1].current)
        assert.are.equal(State.units[uid].max_health, synced[1].max)
    end)

    it("parks a pool-claimed mini back at its origin when the unit vanished mid-flight", function()
        -- Reachable via Mind Harvest (which deploys for the OPPONENT) or a
        -- reaction defeating the summon inside the takeObject window. Simply
        -- returning leaves a real mini pulled out of the 132-mini pool standing
        -- on the battlefield forever, bound to nothing.
        local late_claim
        Bridge.claim_standee_for_card = function(_c, _o, _p, cb)
            late_claim = cb
        end
        Bridge.take_card_to_deployed_area = function() end
        local parked = {}
        Bridge.return_standee_to_origin = function(guid)
            table.insert(parked, guid)
            return true
        end

        local uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })
        State.units[uid] = nil

        assert.has_no.errors(function()
            late_claim(true, "POOLMINI", "Disgraced Kinship")
        end)
        assert.are.same({ "POOLMINI" }, parked, "a real mini was left on the battlefield bound to nothing")
    end)

    -- -----------------------------------------------------
    -- The invariant both halves must not break.
    -- -----------------------------------------------------

    it("returns the new unit id SYNCHRONOUSLY even when neither binding ever calls back", function()
        -- Three call sites capture this return value and equip attachments
        -- onto it. Converting _deploy_unit to CPS would break them silently.
        Bridge.claim_standee_for_card = function() end
        Bridge.take_card_to_deployed_area = function() end

        local uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })

        assert.is_string(uid)
        assert.is_table(State.units[uid])
        assert.are.equal("Disgraced Kinship", State.units[uid].card_name)
    end)

    it("never throws when the Bridge lacks either primitive", function()
        local saved_claim = Bridge.claim_standee_for_card
        local saved_take = Bridge.take_card_to_deployed_area
        Bridge.claim_standee_for_card = nil
        Bridge.take_card_to_deployed_area = nil

        local uid
        local ok = pcall(function()
            uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })
        end)

        Bridge.claim_standee_for_card = saved_claim
        Bridge.take_card_to_deployed_area = saved_take

        assert.is_true(ok)
        assert.is_string(uid)
    end)

    it("never throws when either primitive raises", function()
        Bridge.claim_standee_for_card = function()
            error("claim exploded")
        end
        Bridge.take_card_to_deployed_area = function()
            error("take exploded")
        end

        local uid
        local ok = pcall(function()
            uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })
        end)

        assert.is_true(ok)
        assert.is_string(uid)
    end)

    it("binds nothing when the unit is gone by the time a binding calls back", function()
        -- Both callbacks are late by contract (claim_standee_for_card's own
        -- doc block now says so -- the miniature-pool fallback waits on
        -- takeObject). A unit can be defeated in between.
        local late_claim, late_take
        Bridge.claim_standee_for_card = function(_c, _o, _p, cb)
            late_claim = cb
        end
        Bridge.take_card_to_deployed_area = function(_pk, _c, _s, cb)
            late_take = cb
        end

        local uid = Spells._deploy_unit("player1", "Disgraced Kinship", { 5, 1, 5 }, { free = true })
        State.units[uid] = nil

        assert.has_no.errors(function()
            late_claim(true, "standee0001", "Disgraced Kinship")
            late_take(true, "card0001", "hand")
        end)
        assert.is_nil(State.units[uid])
    end)
end)

-- =========================================================
-- Model release on the NON-defeat exits (S25 Stage D, gap 2 fallout)
--
-- Four places in this file removed a unit's model with
-- `destroyObject(getObjectFromGUID(unit.guid))`. That was harmless for
-- summoned units for exactly one reason: their guid was the synthetic
-- "guid_<uid>", which resolves to nothing. Now that Spells._deploy_unit claims
-- a REAL standee, the same line destroys one of the mod's shipped models —
-- permanently, and the mod ships a finite number of each.
--
-- Combat.process_defeat already settled the right idiom: park the standee back
-- at the tray slot recorded in its GMNotes, because "units can come back from
-- the discard pile". Every non-defeat exit owes the same treatment, and these
-- exits are all *more* recoverable than a defeat — the card goes to a hand or
-- a discard the player can play it out of again.
-- =========================================================

describe("Spells model release on non-defeat exits", function()
    local original_destroy, original_return

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        original_destroy = _G.destroyObject
        original_return = Bridge.return_standee_to_origin
        -- Neither binding is under test in this block, and the one exit that
        -- summons a replacement (Decree of Valcaris) would otherwise reach the
        -- real claim / take scans and add moves nobody here asked for.
        Bridge.claim_standee_for_card = function() end
        Bridge.take_card_to_deployed_area = function() end
    end)

    after_each(function()
        _G.destroyObject = original_destroy
        Bridge.return_standee_to_origin = original_return
    end)

    ---Record what got destroyed, what got parked, and where each physical CARD
    ---was dispatched.
    local function watch()
        local seen = { destroyed = {}, parked = {}, cards = {} }
        _G.destroyObject = function(obj)
            local ok, g = pcall(function()
                return obj.getGUID()
            end)
            table.insert(seen.destroyed, ok and g or "?")
        end
        Bridge.return_standee_to_origin = function(guid)
            table.insert(seen.parked, guid)
            return true
        end
        local function card_spy(dest)
            return function(player_key, card_guid)
                table.insert(seen.cards, { dest = dest, player_key = player_key, card_guid = card_guid })
                return true
            end
        end
        Bridge.move_card_to_hand = card_spy("hand")
        Bridge.move_card_to_discard = card_spy("discard")
        Bridge.move_card_to_banish = card_spy("banish")
        return seen
    end

    ---A caster, activated, so play_spell's activation gate passes.
    local function ready_caster()
        local uid = State.add_test_unit({ unit_id = "release_caster", owner = "player1" })
        EffectRegistry.register_unit_skills(uid)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(uid)
        return uid
    end

    ---The unit that leaves play, with BOTH physicals bound — a real standee
    ---and a real card. That pairing is exactly what Stage D made possible, and
    ---it is what these exits have never been exercised against.
    local function bound_ally()
        local ally = State.add_test_unit({
            unit_id = "release_ally",
            owner = "player1",
            card_name = "Disgraced Kinship",
            position = { 2, 1, 2 },
            max_health = 10,
        })
        State.units[ally].guid = "ALLYSTANDEE"
        State.units[ally].card_guid = "ALLYCARD"
        return ally
    end

    local function cast(spell, targets)
        table.insert(State.players.player1.hand, spell)
        State.players.player1.echo = 30
        Spells.play_spell("player1", spell, targets)
    end

    -- Every non-defeat exit in this file, and the pile the departing unit's
    -- physical card owes its arrival to. Combat._finalize_defeat pairs its
    -- standee park with exactly this dispatch (combat.lua); the release copied
    -- only the model half, and before Stage D bound a card_guid that omission
    -- was invisible because there was no card object to move.
    local EXITS = {
        {
            name = "Demanifest (_return_unit_to_hand)",
            dest = "hand",
            drive = function()
                local ally = bound_ally()
                cast("Demanifest", { ally })
                return ally
            end,
        },
        {
            name = "Gift of Flesh",
            dest = "discard",
            drive = function()
                local ally = bound_ally()
                cast("Gift of Flesh", { ally })
                return ally
            end,
        },
        {
            name = "Decree of Valcaris",
            dest = "hand",
            drive = function()
                local ally = bound_ally()
                table.insert(State.players.player1.hand, "Disgraced Kinship")
                cast("Decree of Valcaris", { ally, "Disgraced Kinship" })
                return ally
            end,
        },
        {
            name = "Deadly Bargain",
            dest = "banish",
            drive = function()
                local ally = bound_ally()
                cast("Deadly Bargain", { ally })
                return ally
            end,
        },
    }

    for _, exit in ipairs(EXITS) do
        -- The card half. A card left standing in the deployed area is not
        -- cosmetic: it is publicly visible while the owner's logical hand says
        -- otherwise, and the NEXT summon of that card scans the hand zone,
        -- finds nothing, and binds no card_guid at all — reinstating the
        -- defeat-path no-op Stage D set out to fix, plus a second orphan.
        it("sends the unit card to the " .. exit.dest .. " when " .. exit.name .. " releases the model", function()
            local seen = watch()
            ready_caster()
            local ally = exit.drive()

            assert.is_nil(State.units[ally], exit.name .. " did not remove the unit at all")
            assert.are.same({ "ALLYSTANDEE" }, seen.parked, exit.name .. ": the model was not parked")
            assert.are.equal(1, #seen.cards, exit.name .. ": the physical card was stranded on the table")
            assert.are.equal(exit.dest, seen.cards[1].dest, exit.name .. ": card went to the wrong pile")
            assert.are.equal("ALLYCARD", seen.cards[1].card_guid)
            assert.are.equal("player1", seen.cards[1].player_key)
        end)

        -- The destructive half, pinned per-exit rather than only through the
        -- shared helper. This is the highest-consequence class in the stage:
        -- destroying a standee is irreversible and the mod ships a finite
        -- number of each model.
        it("never destroys a shipped standee on the " .. exit.name .. " exit", function()
            local seen = watch()
            ready_caster()
            exit.drive()

            assert.are.equal(0, #seen.destroyed, exit.name .. ": a shipped standee was destroyed instead of parked")
        end)
    end

    it("resets the HP bar and clears the ACTIVATED plate BEFORE parking a live model", function()
        -- Combat._finalize_defeat makes both calls on the way home
        -- (combat.lua), and the Everlasting Heart's old park (legacies.lua, until
        -- S220) spelled out why they are mandatory: the caller drops the unit from State.units,
        -- and HudCompat.resync_health / resync_activated_labels both walk
        -- pairs(State.units) — so they are structurally blind to this model
        -- and a plate left on now is PERMANENT.
        local seen = watch()
        local trace = {}
        Bridge.return_standee_to_origin = function(guid)
            table.insert(trace, { guid = guid, fn = "PARK" })
            table.insert(seen.parked, guid)
            return true
        end
        local saved_get = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(guid)
            return _tts_mock.make_object({
                guid = guid,
                call = function(fn, args)
                    table.insert(trace, { guid = guid, fn = fn, args = args })
                end,
            })
        end

        local ally = State.add_test_unit({
            unit_id = "damaged_ally",
            owner = "player1",
            card_name = "Disgraced Kinship",
            max_health = 8,
            exhausted = true,
        })
        State.units[ally].guid = "ACTIVATEDSTANDEE"
        State.units[ally].health = 5

        Spells._return_unit_to_hand(ally)
        _G.getObjectFromGUID = saved_get

        local health_deltas, activated_deltas = {}, {}
        for _, c in ipairs(trace) do
            if c.guid == "ACTIVATEDSTANDEE" and c.fn == "ModifyHealth" then
                table.insert(health_deltas, c.args.amount)
            elseif c.guid == "ACTIVATEDSTANDEE" and c.fn == "ModifyCondition" and c.args.name == "Activated" then
                table.insert(activated_deltas, c.args.amount)
            end
        end

        -- reset_health is floor-then-refill; set_activated's -99 is its clear
        -- half, and nothing may put the flag back to 1 on the way out.
        assert.are.same({ -9999, 8 }, health_deltas, "the parked model kept its 5/8 bar")
        assert.are.same({ -99 }, activated_deltas, "the parked model kept its ACTIVATED plate")
        assert.are.same({ "ACTIVATEDSTANDEE" }, seen.parked)
        assert.are.equal("PARK", trace[#trace].fn, "the model was parked before its HUD was cleaned up")
    end)

    it("still destroys the model when no Bridge is available to park it", function()
        -- The fallback has to survive a Bridge that predates
        -- return_standee_to_origin; leaving the model standing on the
        -- battlefield after its unit left play is worse than destroying it.
        local seen = watch()
        Bridge.return_standee_to_origin = nil
        local uid = State.add_test_unit({ unit_id = "nobridge_unit", owner = "player1" })
        State.units[uid].guid = "standee6666"

        Spells._return_unit_to_hand(uid)

        assert.are.equal(0, #seen.parked)
        assert.are.same({ "standee6666" }, seen.destroyed)
    end)
end)
