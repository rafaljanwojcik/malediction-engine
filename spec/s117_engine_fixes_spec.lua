-- S117 engine round, spec-first, every unit a REAL CARD_DB row. Candidates from
-- the play-console hand play-tests (play5 N / O / P). Only behaviour the
-- rulebook copy or the card's own text states literally was changed:
--
--   E1  Dreadful Command never fired on Corpse Explosion (or any spell with its
--       own resolver): SKILL_DB "whenever you play a damage-dealing spell";
--       and it fired in the OPPONENT's activation: "During an ally's
--       activation".
--   E2  A unit whose defeat was resolving was still a spell target (Chaotic
--       Impulse -> Ravenous Swarm's ally slot): game_rules.md section 11 "When
--       a model is removed from the battlefield: - It ceases to be a target of
--       any current abilities/effects."
--   E3  Tempest Scepter's free attacks printed no attack line (log only; the
--       ally being hit is the card's text: "each unit through which line of
--       sight was traced").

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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
require("flow")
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
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Terrain.reset()
    _tts_mock.restore()
end)

local function chat_has(fragment)
    for _, s in ipairs(said) do
        if s:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

---A unit built from its REAL CARD_DB row: stats and printed skills.
local function card_unit(id, owner, pos, card_name, health)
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
        health = health,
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
    Engagement.update()
    Actions.begin_activation(uid)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Answer every concurrent-trigger-order prompt with the default order.
local function skip_orders()
    local d = State.pending_decision
    for _ = 1, 6 do
        if not (d and d.type == "concurrent_trigger_order") then
            break
        end
        State.resolve_decision({})
        d = State.pending_decision
    end
    return d
end

---The unit ids a spell-target prompt offers (whatever list field it uses).
local function offered_ids(d)
    local ids = {}
    local ctx = d and d.context or {}
    for _, key in ipairs({ "targets", "valid_targets", "candidates" }) do
        for _, t in ipairs(ctx[key] or {}) do
            local id = type(t) == "table" and (t.unit_id or t.id) or t
            if type(id) == "string" then
                ids[id] = true
            end
        end
    end
    return ids
end

-- ===========================================================================
describe("S117 E1 -- Dreadful Command: every damage-dealing spell, an ally's activation only", function()
    ---Does the card's own text deal damage ("deal ... damage" in one sentence)?
    local function text_deals_damage(text)
        for sentence in (tostring(text):lower() .. "."):gmatch("([^%.]*)%.") do
            local at = sentence:find("%f[%a]deal%s")
            if at and sentence:find("damage", at, true) then
                return true
            end
        end
        return false
    end
    -- One branch of an opponent's choice: an owner question (S117 D list).
    local ASKED = { ["Dilemma of Fate"] = true }

    it("every spell whose printed text deals damage is in the damage set", function()
        local missing = {}
        for name, card in pairs(CARD_DB) do
            if (card.card_type == "channel" or card.card_type == "swift") and not ASKED[name] then
                if text_deals_damage(card.ability_text) then
                    local def = Spells.DEFINITIONS[name]
                    if not (def and Legacies._DAMAGE_EFFECTS[def.effect]) then
                        table.insert(missing, name .. " (" .. tostring(def and def.effect) .. ")")
                    end
                end
            end
        end
        table.sort(missing)
        assert.are.same({}, missing)
    end)

    it("no spell in the damage set lacks damage in its printed text", function()
        local wrong = {}
        for name, def in pairs(Spells.DEFINITIONS) do
            local card = CARD_DB[name]
            if Legacies._DAMAGE_EFFECTS[def.effect] and card and not text_deals_damage(card.ability_text) then
                table.insert(wrong, name .. " (" .. tostring(def.effect) .. ")")
            end
        end
        table.sort(wrong)
        assert.are.same({}, wrong)
    end)

    it("Corpse Explosion in an ally's activation offers the Fallen ally its action", function()
        Legacies.register("player1", "Dreadful Command")
        card_unit("arch", "player1", { 0, 1, 0 }, "Deadeye Archer")
        card_unit("corpse", "player1", { 6, 1, 0 }, "Stitched Corpse")
        card_unit("daa", "player1", { -6, 1, 0 }, "Dead-at-Arms")
        card_unit("en", "player2", { 6, 1, 2.5 }, "Boneclaw Raider")
        State.players.player1.hand = { "Corpse Explosion" }
        State.players.player1.echo = 20
        activate("arch")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Corpse Explosion" })
        State.resolve_decision({ target_id = "corpse" })
        local d = skip_orders()
        assert.is_nil(State.units.corpse, "That ally is defeated.")
        assert.are.equal("dreadful_command", d and d.type, table.concat(said, "\n"))
        local eligible = {}
        for _, id in ipairs(d.context.eligible) do
            eligible[id] = true
        end
        assert.is_true(eligible.daa)
    end)

    it("a damage spell resolved in the OPPONENT's activation grants nothing", function()
        Legacies.register("player1", "Dreadful Command")
        card_unit("daa", "player1", { -6, 1, 0 }, "Dead-at-Arms")
        card_unit("raid", "player2", { 6, 1, 0 }, "Boneclaw Raider")
        activate("raid")
        local before = State.pending_decision and State.pending_decision.type
        Events.fire("on_spell_resolved", { player_key = "player1", card_name = "Brutal Outburst" })
        local now = State.pending_decision and State.pending_decision.type
        assert.are_not.equal("dreadful_command", now)
        assert.are.equal(before, now, "nothing was raised")
    end)

    it("the same spell in the bearer's own ally's activation does grant (the control)", function()
        Legacies.register("player1", "Dreadful Command")
        card_unit("daa", "player1", { -6, 1, 0 }, "Dead-at-Arms")
        card_unit("arch", "player1", { 0, 1, 0 }, "Deadeye Archer")
        card_unit("raid", "player2", { 12, 1, 0 }, "Boneclaw Raider")
        activate("arch")
        Events.fire("on_spell_resolved", { player_key = "player1", card_name = "Brutal Outburst" })
        assert.are.equal("dreadful_command", State.pending_decision and State.pending_decision.type)
    end)
end)

-- ===========================================================================
describe("S117 E2 -- a unit whose defeat is resolving is no spell target", function()
    ---Chaotic Impulse (player2) reveals Ravenous Swarm; walk to the ally slot.
    local function swarm_ally_slot(enemy_id)
        local d = skip_orders()
        assert.are.equal("chaotic_impulse", d and d.type, table.concat(said, "\n"))
        State.resolve_decision({ play = true })
        d = State.pending_decision
        -- Slot 1: the enemy (4 damage).
        assert.is_true(offered_ids(d)[enemy_id] == true, "slot 1 offers the enemy")
        State.resolve_decision({ target_id = enemy_id })
        return State.pending_decision
    end

    it("an attack's kill: the 0-health unit is not offered as Ravenous Swarm's ally", function()
        Legacies.register("player2", "Chaotic Impulse")
        card_unit("raid", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("bers", "player2", { 0, 1, 1.6 }, "Bloodfrenzy Berserker", 1)
        card_unit("mate", "player2", { 8, 1, 8 }, "Boneclaw Raider")
        State.players.player2.deck = { "Ravenous Swarm", "Gift of Flesh" }
        State.players.player2.echo = 20
        activate("raid")
        die(15)
        Phases._prompt_action()
        State.resolve_decision({ action = "attack", target_id = "bers" })
        local d = swarm_ally_slot("raid")
        local ids = offered_ids(d)
        assert.is_true(ids.mate == true, "the living ally is offered: " .. table.concat(said, "\n"))
        assert.is_nil(ids.bers, "the defeated Berserker is not")
    end)

    it("Gift of Flesh's eaten ally is not offered while its defeat drains", function()
        Legacies.register("player2", "Chaotic Impulse")
        card_unit("boar", "player2", { 0, 1, 0 }, "Cursehost Boar")
        card_unit("other", "player2", { 4, 1, 0 }, "Cursehost Boar")
        card_unit("en", "player1", { 0, 1, 12 }, "Boneclaw Raider")
        State.players.player2.hand = { "Gift of Flesh" }
        State.players.player2.deck = { "Ravenous Swarm", "Gift of Flesh" }
        State.players.player2.echo = 20
        activate("boar")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Gift of Flesh" })
        State.resolve_decision({ target_id = "other" })
        local d = swarm_ally_slot("en")
        local ids = offered_ids(d)
        assert.is_true(ids.boar == true, "the caster is offered")
        assert.is_nil(ids.other, "the eaten ally is not")
    end)

    it("the mark is cleared once the defeat has resolved", function()
        card_unit("boar", "player2", { 0, 1, 0 }, "Cursehost Boar")
        card_unit("other", "player2", { 4, 1, 0 }, "Cursehost Boar")
        card_unit("en", "player1", { 0, 1, 12 }, "Boneclaw Raider")
        State.players.player2.hand = { "Gift of Flesh" }
        State.players.player2.echo = 20
        activate("boar")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Gift of Flesh" })
        State.resolve_decision({ target_id = "other" })
        assert.is_nil(State.units.other)
        assert.is_false(Spells.in_gift_of_flesh_drain("other"))
    end)
end)

-- ===========================================================================
describe("S117 E3 -- Tempest Scepter's free attacks print their attack line", function()
    it("an own unit on the line is attacked (the card's 'each unit') and the line names it", function()
        Legacies.register("player1", "Tempest Scepter")
        card_unit("lon", "player1", { 0, 1, 0 }, "Londriel, Spellwarden")
        State.units.lon.attachments = { "Tempest Scepter" }
        card_unit("gg", "player1", { 0, 1, 4 }, "Gateway Guardian")
        card_unit("cus", "player2", { 0, 1, 9 }, "Brighthold Custodian")
        State.players.player1.color = "Red"
        die(17)
        Events.fire("on_attack_resolved", { attacker_id = "lon", target_id = "cus", attack_type = "ranged" })
        assert.is_true(State.units.gg.health < State.units.gg.max_health, "the Guardian on the line was hit")
        assert.is_true(chat_has("vs Gateway Guardian (Tempest Scepter)"), table.concat(said, "\n"))
    end)
end)
