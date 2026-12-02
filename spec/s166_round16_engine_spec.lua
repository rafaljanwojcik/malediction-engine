-- S166 round 16, the engine half (review13a E1; RULINGS_LOG item 36).
--
-- FAQ (docs/reference/faq_july2026.md, the critical graze follow-up): "When a critical graze is scored, does the
-- unit suffer extra damage from effects that say so? (Such as the Smite ability or Rites of Might spell) A: Yes."
-- Distract: "that hit becomes a critical graze instead". The handler set the damage to 1 and dropped Smite's 5.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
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
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S166 E1: Distract keeps an attack's named extra damage", function()
    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local seen_ctx
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        seen_ctx = nil
        Combat._die_override = 18
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(d)
            if d.type == "distract" then
                seen_ctx = d.context
                return { distract = true }
            end
            return nil
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        Combat._die_override = nil
        Combat._die_override_persist = nil
    end)

    local function pair(skill)
        local uid = make_unit({
            unit_id = "att",
            skills = { { name = skill, level = 1 } },
            stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
        })
        make_unit({
            unit_id = "cust",
            owner = "player2",
            max_health = 30,
            position = { 0.5, 1, 0 },
            skills = { { name = "Distract", level = 1 } },
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
        })
        activate(uid)
        return uid
    end

    it("a Smite hit turned into a critical graze deals 1 + Smite's 5 = 6", function()
        local uid = pair("Smite")
        APSkills.use_skill(uid, "Smite", { "cust" }, function() end)
        assert.is_true(State.units["cust"].exhausted, "Distract was used")
        assert.are.equal(24, State.units["cust"].health, "30 - (1 + 5)")
        assert.are.equal(6, seen_ctx and seen_ctx.after_distract, "the prompt states the figure after it")
    end)

    it("Wild Strike's 2 is 'on a hit' only: a critical graze is not a hit, 1 damage", function()
        local uid = pair("Wild Strike")
        APSkills.use_skill(uid, "Wild Strike", { "cust" }, function() end)
        assert.is_true(State.units["cust"].exhausted)
        assert.are.equal(29, State.units["cust"].health)
        assert.are.equal(1, seen_ctx and seen_ctx.after_distract)
    end)

    it("Focused Blast's 5 extra damage stays too (6)", function()
        local uid = make_unit({
            unit_id = "att",
            skills = { { name = "Focused Blast", level = 1 } },
            stats = { acc = 3, pow = "4/2", rng = 6, spd = 4, def = 3, hp = 10 },
        })
        make_unit({
            unit_id = "cust",
            owner = "player2",
            max_health = 30,
            position = { 4, 1, 0 },
            skills = { { name = "Distract", level = 1 } },
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
        })
        activate(uid)
        APSkills.use_skill(uid, "Focused Blast", { "cust" }, function() end)
        assert.is_true(State.units["cust"].exhausted, "Distract was used")
        assert.are.equal(24, State.units["cust"].health, "30 - (1 + 5)")
    end)

    it("a plain skill attack (Onslaught) converted: 1 damage, unchanged", function()
        local uid = pair("Onslaught")
        APSkills.use_skill(uid, "Onslaught", { "cust" }, function() end)
        assert.are.equal(29, State.units["cust"].health)
    end)

    it("an attack's named bonus_damage (the Rites of Might channel) is kept too", function()
        local uid = pair("Onslaught")
        Events.on("on_compute_stat", function(p)
            if p.unit_id == uid and p.stat_name == "bonus_damage" then
                p.value = p.value + 3
            end
        end, { source_id = "s166_rites_like" })
        APSkills.use_skill(uid, "Onslaught", { "cust" }, function() end)
        assert.are.equal(26, State.units["cust"].health, "30 - (1 + 3)")
        Events.off("s166_rites_like")
    end)
end)

-- S166 F1 (review13b; card text): Empower Spell / Witchcraft "whenever a unit suffers damage from a spell YOU play".
-- The handler checked only that the bearer was active, so the opponent's Retribution, cast in the bearer's
-- activation, reflected 6 for a 5-damage hit.
describe("S166 F1: Empower Spell counts only its own side's spells", function()
    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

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
        ResolutionStack.reset()
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        Combat._die_override = nil
        ResolutionStack.reset()
    end)

    local function scholar_attacks(skill)
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            health = 20,
            max_health = 20,
            position = { 0, 0, 0 },
            skills = { { name = skill, level = 1 } },
            stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 20 },
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(uid)
        local target = make_unit({
            unit_id = "t1",
            owner = "player2",
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            position = { 0.5, 0, 0 },
        })
        table.insert(State.players.player2.hand, "Retribution")
        State.players.player2.echo = 10
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Retribution" }
            end
            return nil
        end
        Combat._die_override = 15
        Actions.perform_attack(uid, target, "melee", function() end)
        return uid, target
    end

    it("the enemy's Retribution in an Empower Spell bearer's activation reflects exactly the hit (4, not 5)", function()
        local uid, target = scholar_attacks("Empower Spell")
        assert.equals(16, State.units[target].health)
        assert.equals(16, State.units[uid].health)
    end)

    it("the same for Witchcraft", function()
        local uid, target = scholar_attacks("Witchcraft")
        assert.equals(16, State.units[target].health)
        assert.equals(16, State.units[uid].health)
    end)

    it("the bearer's own side's spell damage still gets +1; the other side's does not", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 0, 0 },
            skills = { { name = "Empower Spell", level = 1 } },
        })
        make_unit({ unit_id = "e1", owner = "player2", health = 20, max_health = 20, position = { 5, 0, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation(uid)
        ResolutionStack.push({ type = "spell", source_id = "X", context = { player_key = "player1" } })
        Combat.apply_damage("e1", 3, { source = "spell" })
        ResolutionStack.pop()
        assert.equals(16, State.units.e1.health, "own spell: 3 + 1")
        ResolutionStack.push({ type = "spell", source_id = "Y", context = { player_key = "player2" } })
        Combat.apply_damage("e1", 3, { source = "spell" })
        ResolutionStack.pop()
        assert.equals(13, State.units.e1.health, "the other side's spell: 3")
        Combat.apply_damage("e1", 3, { source = "spell" })
        assert.equals(9, State.units.e1.health, "no caster known: the standing +1")
    end)
end)

-- S166 F3 (review13b; card text "reveal the top card of your deck"): Molech's Augury's spell draw is said aloud.
describe("S166 F3: Molech's Augury's reveal of a spell is public", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        ResolutionStack.reset()
        require("effects.legacies")
        Legacies.register("player1", "Molech's Augury")
    end)

    it("the drawn spell is named in a chat line", function()
        local said = {}
        local real = _G.printToAll
        _G.printToAll = function(msg)
            said[#said + 1] = tostring(msg)
        end
        State.players.player1.deck = { "Twin Flames", "Liastrum Stride" }
        State.players.player1.hand = {}
        State._decision_auto_resolver = function()
            return nil
        end
        Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "Liastrum Discharge" })
        _G.printToAll = real
        State._decision_auto_resolver = nil
        assert.are.equal("Twin Flames", State.players.player1.hand[1])
        local all = table.concat(said, "|")
        assert.truthy(all:find("[Molech's Augury] player1 reveals Twin Flames (a spell): drawn", 1, true), all)
    end)
end)
