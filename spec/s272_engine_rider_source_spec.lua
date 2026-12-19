-- S272 item 4 (triage #2): the damage a skill adds on its own -- Rend's and
-- Devastate's extra damage, Recoil, Decaying, Dire, Noxious Fumes -- reached
-- Combat.apply_damage with no name: no `source` (deliberately: the attack-only
-- readers must not see it) and no `skill_name`, so every log that names a
-- damage's cause said "an effect" (the agent's "[damage] M5 lost 3 health to an
-- effect", h3a_s4 R6) or nothing (GameLog.cause). The heal path already carries
-- `skill_name` (Combat.recover_health's on_health_recovered, S194/S270).
--
-- The fix carries `skill_name` on those contexts and changes nothing else:
-- `source` stays absent, so every attack-only reader sees the same apply.
-- Every unit below is its REAL CARD_DB row.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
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
require("hud_compat")
require("bridge")
require("game_log")

local ROGARTH = "Rogarth, the Breaker" -- Devastate
local MUQ = "Muq'Tovor, Bodybreaker" -- Rend 5
local ATHAN = "Athan, Prime Decimator" -- Recoil
local PENITENT = "Revalis Penitent" -- Decaying 2, Noxious Fumes 2
local BOAR = "Cursehost Boar" -- Dire
local GUARDIAN = "Brighthold Custodian"

describe("S272 -- a skill's own damage carries the skill's name", function()
    local seen, real_apply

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

    local function contexts_for(tid)
        local out = {}
        for _, s in ipairs(seen) do
            if s.tid == tid then
                table.insert(out, s.ctx)
            end
        end
        return out
    end

    local function named(tid, skill)
        for _, c in ipairs(contexts_for(tid)) do
            if type(c) == "table" and c.skill_name == skill then
                return c
            end
        end
        return nil
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        _G.printToAll = function() end
        seen = {}
        real_apply = Combat.apply_damage
        Combat.apply_damage = function(tid, amount, context, on_complete)
            table.insert(seen, { tid = tid, amount = amount, ctx = context })
            return real_apply(tid, amount, context, on_complete)
        end
    end)

    after_each(function()
        Combat.apply_damage = real_apply
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        _tts_mock.restore()
    end)

    it("R1. Devastate's extra damage names Devastate, keeps its attacker, and still has no `source`", function()
        card_unit("M", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("D", "player2", { 1.6, 1, 0 }, GUARDIAN)
        Events.fire("on_attack_resolved", {
            attacker_id = "M",
            target_id = "D",
            attack_type = "melee",
            result = { result_type = "crit_hit", is_critical = true, damage = 8 },
        })
        local c = named("D", "Devastate")
        assert.is_not_nil(c, "the extra damage names Devastate")
        assert.is_nil(c.source, "no `source`: the attack-only readers see the same apply")
        assert.are.equal("M", c.source_unit_id)
        local cause = GameLog.cause(c, "D")
        assert.is_truthy(cause:find(" (Devastate) from ", 1, true), "the game log names it: " .. cause)
    end)

    it("R2. Rend's extra damage names Rend", function()
        card_unit("M", "player1", { 0, 1, 0 }, MUQ)
        card_unit("D", "player2", { 1.6, 1, 0 }, GUARDIAN)
        State.units.D.health = 40
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        assert.is_true(Actions.begin_activation("M").valid)
        for _ = 1, 2 do
            -- the emitter's order: the hit is counted, then on_attack_resolved fires
            local r = { result_type = "hit", damage = 5 }
            Actions.note_hit("M", "D", "melee", r)
            Events.fire("on_attack_resolved", {
                attacker_id = "M",
                target_id = "D",
                attack_type = "melee",
                result = r,
            })
        end
        local c = named("D", "Rend")
        assert.is_not_nil(c, "the extra damage names Rend")
        assert.is_nil(c.source)
        assert.are.equal("M", c.source_unit_id)
    end)

    it("R3. Recoil's damage to its bearer names Recoil", function()
        card_unit("A", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("D", "player2", { 1.6, 1, 0 }, GUARDIAN)
        Events.fire("on_attack_resolved", {
            attacker_id = "A",
            target_id = "D",
            attack_type = "melee",
            result = { result_type = "graze", damage = 1 },
        })
        local c = named("A", "Recoil")
        assert.is_not_nil(c, "Recoil names itself")
        assert.is_nil(c.source)
    end)

    it("R3q. Recoil's queued arm (the attack emitter's continuations) names Recoil", function()
        card_unit("A", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("D", "player2", { 1.6, 1, 0 }, GUARDIAN)
        local data = {
            attacker_id = "A",
            target_id = "D",
            attack_type = "melee",
            result = { result_type = "graze", damage = 1 },
            continuations = {},
        }
        Events.fire("on_attack_resolved", data)
        assert.is_nil(named("A", "Recoil"), "PRECONDITION: queued, not applied inline")
        assert.is_true(#data.continuations >= 1, "PRECONDITION: Recoil queued a continuation")
        for _, k in ipairs(data.continuations) do
            k(function() end)
        end
        local c = named("A", "Recoil")
        assert.is_not_nil(c, "Recoil names itself on the queued arm")
        assert.is_nil(c.source)
    end)

    it("R4q. Decaying's queued arm (begin_activation with a callback, as Phases calls it) names Decaying", function()
        card_unit("P", "player1", { 0, 1, 0 }, PENITENT)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local done = false
        local res = Actions.begin_activation("P", function()
            done = true
        end)
        assert.is_true(res == nil or res.valid ~= false, "PRECONDITION: P activates")
        assert.is_true(done, "PRECONDITION: the async arm drained")
        local c = named("P", "Decaying")
        assert.is_not_nil(c, "Decaying names itself on the queued arm")
        assert.is_nil(c.source)
    end)

    it("R4. Decaying names Decaying; the enemy's Noxious Fumes and Dire name themselves", function()
        card_unit("P", "player1", { 0, 1, 0 }, PENITENT)
        card_unit("E", "player2", { 3, 1, 0 }, PENITENT)
        card_unit("B", "player2", { 1.3, 1, 0 }, BOAR)
        Engagement.update()
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        assert.is_true(Actions.begin_activation("P").valid)
        assert.is_not_nil(named("P", "Decaying"), "Decaying names itself")
        local fumes = named("P", "Noxious Fumes")
        assert.is_not_nil(fumes, "the enemy's Noxious Fumes names itself")
        assert.is_nil(fumes.source)
        assert.are.equal("E", fumes.dealt_by, "dealt_by unchanged (Relentless reads it)")
        if Engagement.is_engaged("P") then
            assert.is_not_nil(named("P", "Dire"), "Dire names itself")
        end
    end)
end)
