-- S194: the game log's gaps (docs/TODO.md "Game log gaps").
--
-- 1. Every writer of a unit's health that does not go through Combat.apply_damage's
--    one write logs a line of its own: the Protection skill's and Martyr's
--    Vexillum's absorbs, Soul Sacrifice, Somber Surrender's sacrifice, a Max Health
--    change (an item equipped or lost), Everlasting Heart, Last Wail. A heal
--    (Combat.recover_health, the one heal writer) says before -> after and why.
-- 2. Each legacy that resolves visibly on the table writes a line naming itself.
-- 3. A Divine Retribution counter-attack's roll line is tagged, and its outcome is
--    logged, including after Andravon's Protection prevented all of the damage.
--
-- Hard rule throughout: a card still hidden (a peek, a draw, a discard from the
-- hand) is never named.

require("config")
require("cards")
require("state")
require("events")
require("game_log")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("phases")
require("endgame")
require("ui")

local function make_unit(id, owner, card_name, opts)
    opts = opts or {}
    local card = CARD_DB and CARD_DB[card_name]
    local stats = opts.stats or (card and card.stats) or { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 }
    State.units[id] = {
        card_name = card_name or "TestUnit",
        owner = owner,
        position = opts.position or { x = 0, y = 0, z = 0 },
        health = opts.health or (stats.hp or 10),
        max_health = opts.max_health or (stats.hp or 10),
        stats = stats,
        skills = opts.skills or {},
        attachments = opts.attachments or {},
        guid = opts.guid or id,
        exhausted = false,
    }
    return State.units[id]
end

---Bridge._map_card_stats, restated (this spec stubs Bridge).
local function map_stats(card)
    local s = card.stats or {}
    return {
        acc = s.accuracy or 0,
        pow = (s.power_hit or 0) .. "/" .. (s.power_graze or 0),
        rng = s.range or 0,
        spd = s.speed,
        def = s.defense or 3,
        hp = s.health or 5,
    }
end

---A real CARD_DB unit, its printed skills registered.
local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = map_stats(card)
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
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function setup_activation(unit_id)
    State.current_activation = {
        unit_id = unit_id,
        ap = Config.AP_PER_ACTIVATION,
        channel_played = false,
        ranged_attacks = 0,
        spell_played = false,
        melee_hits = {},
        granted_actions = {},
        defeated_allies = {},
        hazardous_applied = {},
        skill_usage = {},
        protection_uses = {},
        hits_scored_against = {},
        channels_played_from_hand = 0,
    }
end

local saved_bridge, saved_print

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.current_phase = "action"
    Events.reset()
    EffectRegistry.reset()
    Combat.reset()
    Engagement.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    if Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    GameLog.register()
    GameLog._memo = nil
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    -- a minimal Bridge: the seat words, and a deck reorder that reports success
    saved_bridge = _G.Bridge
    _G.Bridge = {
        seat_word = function(pk)
            local p = State.players[pk]
            return tostring((p and p.color) or pk)
        end,
        move_deck_top_to_bottom = function()
            return true
        end,
        -- rim-to-rim at the fallback 0.75" radius (spec/effects/legacies_spec.lua's stub)
        get_base_radius = function()
            return 0.75
        end,
        within_rim = function(uid_a, uid_b, range_inches)
            local ua, ub = State.units[uid_a], State.units[uid_b]
            if not ua or not ub then
                return false
            end
            local center = Movement.to_inches(Movement.distance(ua.position, ub.position))
            return math.max(0, center - 1.5) <= range_inches + 0.001
        end,
    }
    saved_print = _G.printToAll
    _G.printToAll = function() end
end)

after_each(function()
    _G.Bridge = saved_bridge
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local function log_text()
    return GameLog.text()
end

---The position of `fragment` in the log (plain find), asserted present.
local function at(fragment, from)
    local i = log_text():find(fragment, from or 1, true)
    assert.is_number(i, "missing from the log: " .. fragment .. "\n--- log ---\n" .. log_text())
    return i
end

local function absent(fragment)
    assert.is_nil(log_text():find(fragment, 1, true), "must not be in the log: " .. fragment .. "\n" .. log_text())
end

-- ===========================================================================
describe("S194 1 -- health written outside Combat.apply_damage", function()
    it("a heal says before -> after and what healed", function()
        make_unit("u", "player1", "Healer", { health = 7, max_health = 12 })
        Combat.recover_health("u", 2, { source = "skill", skill_name = "Regeneration" })
        at("Healer recovers 2 health: 7 -> 9 (Regeneration)")
    end)

    it("a heal capped at max health logs what was recovered", function()
        make_unit("u", "player1", "Healer", { health = 11, max_health = 12 })
        Combat.recover_health("u", 5, { source = "relic", source_unit_id = "b" })
        make_unit("b", "player1", "Bearer")
        at("Healer recovers 1 health: 11 -> 12")
    end)

    it("the Protection skill's absorb: the protector's own health line", function()
        card_unit("KN", "player1", { 0, 1, 0 }, "Knight of Astaris")
        card_unit("RG", "player1", { 1.5, 1, 0 }, "Rogarth, the Breaker")
        card_unit("EN", "player2", { 2.6, 1, 0 }, "Truestone Exemplar")
        local before = State.units.KN.health
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                return { absorb = true }
            end
            return nil
        end
        Combat.apply_damage("RG", 3, { source = "attack", source_unit_id = "EN" }, function() end)
        local after = State.units.KN.health
        assert.is_true(after < before, "fixture: the Knight absorbed")
        at("Knight of Astaris absorbs " .. (before - after) .. " damage for Rogarth, the Breaker (Protection")
        at(": " .. before .. " -> " .. after)
    end)

    it("Martyr's Vexillum's absorb: the bearer's health line", function()
        Legacies.register("player1", "Martyr's Vexillum")
        make_unit("bearer", "player1", "Standard Bearer", {
            position = { x = 0, y = 0, z = 0 },
            health = 20,
            max_health = 20,
            attachments = { "Martyr's Vexillum" },
        })
        make_unit("ally", "player1", "Ally", { position = { x = 1, y = 0, z = 0 }, health = 10, max_health = 10 })
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                return { absorb = true }
            end
            return nil
        end
        Combat.apply_damage("ally", 5, nil, function() end)
        assert.are.equal(15, State.units.bearer.health)
        at("Standard Bearer absorbs 5 damage for Ally (Martyr's Vexillum): 20 -> 15")
    end)

    it("Soul Sacrifice: the bearer pays the spell with health", function()
        State.add_test_unit({
            unit_id = "G",
            owner = "player1",
            card_name = "Griza, Lingering Wound",
            position = { 0, 1, 0 },
            skills = { { name = "Soul Sacrifice", level = 1 } },
            attachments = {},
            stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 14 },
            max_health = 14,
        })
        EffectRegistry.register_unit_skills("G")
        State.current_activation = { unit_id = "G", ap = 2 }
        State.players.player1.echo = 10
        State._decision_auto_resolver = function(d)
            if d.type == "soul_sacrifice" then
                return { sacrifice = true }
            end
            return nil
        end
        local ok = nil
        Spells.pay_cast_cost("player1", "Dimension Breach", 4, true, function(paid)
            ok = paid
        end)
        assert.is_true(ok)
        assert.are.equal(10, State.units.G.health, "fixture: paid with health")
        at("Griza, Lingering Wound takes 4 damage: 14 -> 10 (Soul Sacrifice")
        absent("Dimension Breach") -- the spell is named when it is played, not at its payment
    end)

    it("Somber Surrender: the sacrificed ally's damage, then the heal", function()
        make_unit("a", "player1", "Sacrificed", { health = 10, max_health = 10 })
        make_unit("b", "player1", "Healed", { health = 4, max_health = 10 })
        local def = Spells.DEFINITIONS["Somber Surrender"]
        SpellsSwift._swift_resolvers.sacrifice_heal(def, { "a", "b", 3 }, "player1", nil, nil)
        assert.are.equal(7, State.units.a.health)
        local i = at("Sacrificed takes 3 damage: 10 -> 7 (Somber Surrender)")
        at("Healed recovers 3 health: 4 -> 7", i)
    end)

    it("a Max Health item equipped and lost: max and current health", function()
        make_unit("u", "player1", "Footman", { health = 8, max_health = 8, stats = { hp = 8 } })
        EffectRegistry.equip_attachment("u", "Amulet of Vigor")
        assert.are.equal(11, State.units.u.health, "fixture: +3 Max Health")
        at("Footman: max health 8 -> 11, health 8 -> 11")
        State.units.u.health = 6
        EffectRegistry.unequip_attachment("u", "Amulet of Vigor", nil, { reason = "destroy" })
        at("Footman: max health 11 -> 8, health 6 -> 3")
    end)

    it("Everlasting Heart: the carrier is defeated and its card returns to hand", function()
        Legacies.register("player1", "Everlasting Heart")
        make_unit("u1", "player1", "Boneclaw Raider", { health = 0, attachments = { "Everlasting Heart" } })
        State.players.player1.hand = {}
        State.relic_deck = {}
        Events.fire("on_lethal_damage", { target_id = "u1", amount = 5, context = {} })
        assert.is_nil(State.units.u1, "fixture: the Heart took the unit")
        at("Everlasting Heart: Boneclaw Raider (Red) is defeated and returns to Red's hand")
    end)

    it("Last Wail: the Spirit acts once more at 1 health", function()
        Legacies.register("player1", "Last Wail")
        Actions._saved_activation = nil
        Legacies._last_wail_active = false
        Phases._run_granted_ap_action = function(_entry, finish)
            finish()
        end
        make_unit("spirit", "player1", "Armored Revenant", { health = 3, max_health = 12 })
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            end
            return nil
        end
        Combat.apply_damage("spirit", 5, {}, function() end)
        local i = at("Armored Revenant takes 5 damage: 3 -> 0")
        at("Last Wail: Armored Revenant acts once more at 1 health (up to 2 AP)", i)
        Legacies._last_wail_active = false
    end)
end)

-- ===========================================================================
describe("S194 2 -- the legacies' own lines", function()
    it("Cursed Resolve", function()
        Legacies.register("player1", "Cursed Resolve")
        State.players.player1.echo = 5
        State.players.player1.hand = { "Secret Card" }
        Phases._discard_from_hand("player1", "Secret Card")
        at("Cursed Resolve: Red gains 2 Echo")
        absent("Secret Card")
    end)

    it("Relentless Surge: a card discarded, the unit may move 3 inches", function()
        Legacies.register("player1", "Relentless Surge")
        Phases._prompt_action = function() end
        Phases._prompt_granted_move = function() end
        State.players.player1.hand = { "Secret Card" }
        make_unit("u1", "player1", "Storm Rider")
        setup_activation("u1")
        State._decision_auto_resolver = function(d)
            if d.type == "relentless_surge" then
                return { card_name = "Secret Card" }
            end
            return nil
        end
        Events.fire("on_activation_start", { unit_id = "u1" })
        at('Relentless Surge: Red discards a card; Storm Rider may move up to 3"')
        absent("Secret Card")
    end)

    it("Call the Fallen: the revealed card is named (the card says reveal)", function()
        Legacies.register("player1", "Call the Fallen")
        State.players.player1.deck = { "Stitched Corpse", "Hidden Deck Card" }
        State._decision_auto_resolver = function(d)
            if d.type == "call_the_fallen" then
                return { card_name = "Stitched Corpse" }
            end
            return nil
        end
        Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
        at("Call the Fallen: Red reveals Stitched Corpse and takes it into hand")
        absent("Hidden Deck Card")
    end)

    it("Hammerhaft's Heritage: the draw (unnamed) and the destroyed item's echo", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1.deck = { "Secret Draw", "Second" }
        State.players.player1.hand = {}
        Events.fire(
            "on_item_equipped",
            { unit_id = "u1", item_name = "Great Shield", owner = "player1", reason = "play" }
        )
        State.resolve_decision({ draw = true })
        at("Hammerhaft's Heritage: Red draws a card")
        absent("Secret Draw")
        Events.fire(
            "on_item_destroyed",
            { unit_id = "u1", item_name = "Winged Sandals", owner = "player1", reason = "destroy" }
        )
        at("Hammerhaft's Heritage: Red gains 3 Echo for a destroyed item")
    end)

    it("Liastrum Transmuter: a spell for 2 echo less", function()
        Legacies.register("player1", "Liastrum Transmuter")
        State.players.player1.echo = 5
        State.players.player1.hand = { "Liastrum Discharge" }
        make_unit("u1", "player1", "Footman")
        make_unit("e1", "player2", "Footman")
        make_unit("target", "player2", "Footman", { health = 20, max_health = 20 })
        setup_activation("u1")
        State._decision_auto_resolver = function(d)
            if d.type == "action_select_spell_target" then
                return { target_id = "target" }
            end
            return { card_name = "Liastrum Discharge" }
        end
        Events.fire("on_unit_defeated", { unit_id = "e1", owner = "player2", killer_owner = "player1" })
        local i = at("Liastrum Transmuter: Red plays a spell for 2 Echo less")
        at("Red casts Liastrum Discharge", i)
    end)

    it("Death's Whisper: the peek and the choice, the card never named", function()
        State.players.player1.deck = { "Peeked Card", "Other" }
        Legacies._enqueue_deaths_whisper("player1", "Peeked Card", function() end)
        State.resolve_decision({ place = "bottom" })
        at("Death's Whisper: Red looks at the top card of their deck and puts it on the bottom")
        State.players.player1.deck = { "Peeked Two", "Other" }
        Legacies._enqueue_deaths_whisper("player1", "Peeked Two", function() end)
        State.resolve_decision({ place = "top" })
        at("Death's Whisper: Red looks at the top card of their deck and keeps it on top")
        absent("Peeked")
    end)

    it("Warding Insight: the peek and the choice, the card never named", function()
        Legacies.register("player1", "Warding Insight")
        State.players.player1.deck = { "Peeked Card", "Other" }
        Events.fire("on_spell_resolved", { player_key = "player1", card_name = "Ward of Valcaris", cancelled = false })
        State.resolve_decision({ place = "bottom" })
        at("Warding Insight: Red looks at the top card of their deck and puts it on the bottom")
        absent("Peeked Card")
    end)

    it("Ark's Vision: the revealed card is named, with what it did", function()
        State.players.player1.deck = { "Footman", "Other" }
        State.players.player1.echo = 0
        Legacies._arks_vision_offer("player1", { cards = { "Footman" } }, function() end)
        State.resolve_decision({ card_name = "1" })
        at("Ark's Vision: Red reveals Footman, leaves it on top and gains 2 Echo")
    end)

    it("Molech's Augury: a revealed spell is drawn", function()
        Legacies.register("player1", "Molech's Augury")
        State.players.player1.deck = { "Liastrum Discharge", "Other" }
        State.players.player1.hand = {}
        Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "Barter" })
        at("Molech's Augury: Red reveals Liastrum Discharge (a spell) and draws it")
    end)

    it("Molech's Augury: a revealed non-spell kept or discarded", function()
        Legacies.register("player1", "Molech's Augury")
        State.players.player1.deck = { "Footman", "Other" }
        Events.fire("on_spell_played_from_discard", { player_key = "player1", card_name = "Barter" })
        State.resolve_decision({ place = "discard" })
        at("Molech's Augury: Red reveals Footman and discards it")
    end)

    it("Chaotic Impulse: the reveal and the discard", function()
        Legacies.register("player1", "Chaotic Impulse")
        State.players.player1.deck = { "Boneclaw Raider", "Other" }
        Events.fire("on_unit_defeated", {
            unit_id = "dead1",
            owner = "player1",
            card_name = "Boneclaw Raider",
        })
        local i = at("Chaotic Impulse: Red reveals Boneclaw Raider")
        at("Chaotic Impulse: Boneclaw Raider is discarded", i)
    end)

    it("Caldera's Fist: the destroyed item and the modifier", function()
        Legacies.register("player1", "Caldera's Fist")
        make_unit("attacker", "player1", "Forge Knight", { attachments = { "Great Shield" } })
        make_unit("target", "player2", "Target", { health = 10 })
        State._decision_auto_resolver = function(d)
            if d.type ~= "calderas_fist" then
                return nil
            end
            for _, opt in ipairs(d.context.options) do
                if opt.label:find("+2", 1, true) then
                    return { card_name = opt.name }
                end
            end
            return nil
        end
        Combat.apply_damage("target", 5, { source = "attack", source_unit_id = "attacker" }, function() end)
        local i = at("Caldera's Fist: Red destroys Great Shield on Forge Knight; the attack deals 2 more damage")
        at("Target takes 7 damage", i)
    end)

    it("Dreadful Command: the ally that may attack or move", function()
        Legacies.register("player1", "Dreadful Command")
        Phases._prompt_granted_choice = function() end
        make_unit("u1", "player1", "Caster", { position = { x = 10, y = 0, z = 0 } })
        card_unit("fallen1", "player1", { x = 0, y = 0, z = 0 }, "Stitched Corpse")
        setup_activation("u1")
        State._decision_auto_resolver = function(d)
            if d.type == "dreadful_command" then
                return { card_name = "fallen1" }
            end
            return nil
        end
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Twin Flames",
            card_type = "channel",
            targets = {},
            cancelled = false,
        })
        at("Dreadful Command: Stitched Corpse may attack or move")
    end)

    it("Runefold Acquisition: played from the discard, then banished", function()
        Legacies.register("player1", "Runefold Acquisition")
        make_unit("target", "player2", "Target", { health = 20 })
        make_unit("caster", "player1", "Caster")
        State.players.player1.discard = { "Liastrum Discharge" }
        State.players.player1.echo = 10
        setup_activation("caster")
        State.current_activation._runefold_available = true
        State._decision_auto_resolver = function()
            return nil
        end
        local result = Legacies.play_runefold_spell("player1", "Liastrum Discharge", { "target" })
        assert.is_truthy(result and result.valid, "fixture: the Runefold cast went through")
        local i = at("Runefold Acquisition: Red plays Liastrum Discharge from the discard pile")
        at("Runefold Acquisition: Liastrum Discharge is banished", i)
    end)

    it("Soul Tethering: a card discarded (unnamed), the copied ability named", function()
        Legacies.register("player1", "Soul Tethering")
        Phases._prompt_action = function() end
        CARD_DB["Fallen Grunt"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            echo_cost = 2,
            skills = { { name = "Power", level = 2 } },
        }
        CARD_DB["Fallen Target"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            echo_cost = 2,
            skills = {},
        }
        State.players.player1.hand = { "Fallen Grunt" }
        make_unit("ally1", "player1", "Fallen Target")
        make_unit("activator", "player1", "Activator")
        setup_activation("activator")
        Events.fire("on_activation_start", { unit_id = "activator" })
        State.resolve_decision({ card_name = "Fallen Grunt" })
        State.resolve_decision({ card_name = "ally1" })
        State.resolve_decision({ skill_name = "Power" })
        CARD_DB["Fallen Grunt"] = nil
        CARD_DB["Fallen Target"] = nil
        at("Soul Tethering: Red discards a card; Fallen Target gains Power 2 until the end of the activation")
        absent("Fallen Grunt")
    end)

    it("Essence Burst: its damage line names it", function()
        Legacies.register("player1", "Essence Burst")
        make_unit("ally1", "player1", "Ally", { health = 4 })
        make_unit("enemy1", "player2", "Enemy", { position = { x = 1, y = 0, z = 0 }, health = 20 })
        setup_activation("ally1")
        State.players.player1.echo = 10
        table.insert(State.players.player1.hand, "Healing Light")
        Engagement._engaged_pairs = { ["ally1|enemy1"] = { "ally1", "enemy1" } }
        Spells.play_spell("player1", "Healing Light", { "ally1" }, function() end)
        assert.are.equal(18, State.units.enemy1.health, "fixture: Essence Burst struck")
        at("Enemy takes 2 damage: 20 -> 18 (Essence Burst)")
    end)

    it("Tempest Scepter: each path attack's roll line is tagged", function()
        Legacies.register("player1", "Tempest Scepter")
        Combat._die_override = 15
        Combat._die_override_persist = true
        make_unit("attacker", "player1", "Stormcaller", {
            position = { x = 0, y = 0, z = 0 },
            attachments = { "Tempest Scepter" },
            stats = { hp = 10, acc = 10, def = 10, spd = 5, pow = "5/2", rng = 12 },
        })
        make_unit("path_unit", "player2", "Bystander", { position = { x = 5, y = 0, z = 0 }, health = 20 })
        make_unit("target", "player2", "Target", { position = { x = 10, y = 0, z = 0 }, health = 20 })
        Events.fire("on_attack_resolved", {
            attacker_id = "attacker",
            target_id = "target",
            attack_type = "ranged",
            result = { damage = 0, result_type = "miss" },
        })
        assert.is_true(State.units.path_unit.health < 20, "fixture: the path attack landed")
        at("Tempest Scepter: Stormcaller attacks Bystander (ranged): d20 15")
    end)
end)

-- ===========================================================================
describe("S194 3 -- Divine Retribution's counter-attack in the log", function()
    local RAIDER = "Boneclaw Raider"

    local function board()
        Legacies.register("player2", "Andravon's Protection")
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Secret Hand Card" }
        State._decision_auto_resolver = function(d)
            if d.type == "andravons_protection" then
                return { card_name = "Secret Hand Card" }
            end
            if d.type == "divine_retribution" then
                return { attack = true }
            end
            return nil
        end
    end

    it("Andravon's Protection prevents all 3: the full prevention, the tagged roll, the outcome", function()
        board()
        Combat._die_override = 15 -- 15 + ACC vs DEF: a hit
        Combat._die_override_persist = true
        local before = State.units.en.health
        Combat.apply_damage("dr", 3, { source = "attack", source_unit_id = "en" }, function() end)
        assert.are.equal(State.units.dr.max_health, State.units.dr.health, "fixture: all 3 prevented")
        local after = State.units.en.health
        assert.is_true(after < before, "fixture: the counter-attack landed")
        local a = at("Andravon's Protection prevented 3 of 3 damage to Boneclaw Raider")
        local b = at("Boneclaw Raider: all 3 damage prevented", a)
        local c = at("Divine Retribution: Boneclaw Raider attacks Boneclaw Raider (melee): d20 15", b)
        at("Boneclaw Raider takes " .. (before - after) .. " damage: " .. before .. " -> " .. after, c)
        absent("Secret Hand Card")
    end)

    it("a counter-attack that misses its damage still has its tagged roll line", function()
        board()
        Combat._die_override = 2 -- a graze
        Combat._die_override_persist = true
        Combat.apply_damage("dr", 3, { source = "attack", source_unit_id = "en" }, function() end)
        at("Divine Retribution: Boneclaw Raider attacks Boneclaw Raider (melee): d20 2")
    end)
end)
