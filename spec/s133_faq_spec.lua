-- S133 -- the July 2026 FAQ items S128, S130 and S131 left unbuilt
-- (docs/reference/faq_july2026_engine_check.md sections 1c-1e). Authority: card
-- text > the official rulebook / FAQ (docs/reference/faq_july2026.md) > the
-- owner's rulings ("FAQ is above my rulings", owner 2026-11-15) > older recorded
-- rulings. One `describe` per item; every unit, item and relic is a REAL CARD_DB
-- row; each describe quotes the text it pins.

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
require("effects.pack_spells_a")
require("effects.soul_mimicry")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble
local LONDRIEL = "Londriel, Spellwarden" -- Riposte, Spell Immunity 1; ACC 4, RNG 8, POW 5/3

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
    Phases._move_continuation = nil
    Phases._action_mode = nil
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
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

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
        health = health or stats.hp,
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

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Answer every spell_immunity prompt with `ignore`, recording who was asked;
---every other prompt takes the next of `script` (then nil).
local function immunity(ignore, script)
    local asked = {}
    local i = 0
    State._decision_auto_resolver = function(d)
        if d.type == "spell_immunity" then
            table.insert(asked, d.unit_id)
            return { ignore = ignore }
        end
        i = i + 1
        return script and script[i] or nil
    end
    return asked
end

-- ===========================================================================
describe("S133 SI -- SPELL IMMUNITY on an attack PERFORMED by an immune unit", function()
    -- July 2026 FAQ, SPELL IMMUNITY + SHIFTING WINDS: "Q: Can Shifting Winds
    -- redirect an attack performed by a unit with Spell Immunity? A: No, unless
    -- the unit with Spell Immunity allows it." SPELL IMMUNITY + BREWING FATE:
    -- "Q: Can Brewing Fate modify an attack performed by a unit with Spell
    -- Immunity? A: No, unless the unit with Spell Immunity allows it." SPELL
    -- IMMUNITY + DISEMBODY: "Q: If an enemy with the Spell Immunity ability
    -- scores a hit against an ally, can I play the Disembody spell to make that
    -- hit become a graze? A: No, unless the unit with Spell Immunity allows it."
    local function board()
        card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL) -- the immune attacker, RNG 8
        card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
        card_unit("C", "player2", { 13, 1, 0 }, RAIDER) -- within 6 of D
        assert.is_true(EffectRegistry.has_skill("L", "Spell Immunity") and true, "fixture: L is immune")
        assert.is_true(Combat.validate_ranged_attack("L", "D").valid, "fixture: L can shoot D")
        activate("L")
        die(15) -- 15 + 4 vs DEF 12: a hit, POW 5
    end

    it("SI1. Shifting Winds: the immune attacker IGNORES -- the attack is not redirected", function()
        board()
        State.players.player2.hand = { "Shifting Winds" }
        State.players.player2.echo = 20
        local asked = immunity(true, { { card_name = "Shifting Winds" }, { target_id = "C" } })
        Actions.perform_attack("L", "D", "ranged", function() end)
        assert.are.same({ "L" }, asked, "the attacker was asked: " .. chat())
        assert.are.equal(12, State.units.C.health, "no redirect")
        assert.are.equal(12 - 5, State.units.D.health, "the declared target is hit: " .. chat())
    end)

    it("SI2. Shifting Winds: the immune attacker ALLOWS -- the attack is redirected", function()
        board()
        State.players.player2.hand = { "Shifting Winds" }
        State.players.player2.echo = 20
        local asked = immunity(false, { { card_name = "Shifting Winds" }, { target_id = "C" } })
        Actions.perform_attack("L", "D", "ranged", function() end)
        assert.are.same({ "L" }, asked, "the attacker was asked")
        assert.are.equal(12, State.units.D.health, "redirected away from D")
        assert.are.equal(12 - 5, State.units.C.health, "C is hit: " .. chat())
    end)

    it("SI3. Brewing Fate: an ignoring attacker's attack keeps its ACC; an allowing one takes the -3", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            State.players.player2.hand = { "Brewing Fate" }
            State.players.player2.echo = 20
            local asked = immunity(ignore, { { card_name = "Brewing Fate" }, { card_name = "minus" } })
            local result
            Actions.perform_attack("L", "D", "ranged", function(r)
                result = r
            end)
            assert.are.same({ "L" }, asked, "the attacker was asked: " .. chat())
            assert.is_table(result, "the attack completed")
            assert.are.equal(ignore and 4 or 1, result.acc, "ignore = " .. tostring(ignore))
        end
    end)

    it("SI4. Disembody: an ignoring attacker's hit stays a hit; an allowing one's becomes a graze", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            State.players.player2.hand = { "Disembody" }
            State.players.player2.echo = 20
            local asked = immunity(ignore, { { card_name = "Disembody" } })
            Actions.perform_attack("L", "D", "ranged", function() end)
            assert.are.same({ "L" }, asked, "the attacker was asked: " .. chat())
            assert.are.equal(12 - (ignore and 5 or 3), State.units.D.health, "ignore = " .. tostring(ignore))
        end
    end)

    it("SI5. a Raider (no Spell Immunity) attacking: nobody is asked, Brewing Fate applies", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("R")
        die(15)
        State.players.player2.hand = { "Brewing Fate" }
        State.players.player2.echo = 20
        local asked = immunity(true, { { card_name = "Brewing Fate" }, { card_name = "minus" } })
        local result
        Actions.perform_attack("R", "D", "melee", function(r)
            result = r
        end)
        assert.are.same({}, asked)
        assert.are.equal(2 - 3, result.acc)
    end)
end)

-- ===========================================================================
describe("S133 LW -- IHRENIV: Last Wail may use an ability that costs AP", function()
    -- July 2026 FAQ, IHRENIV: "Q: When a Spirit I own is defeated, can it
    -- perform an ability that costs AP through its Last Wail action? A: Yes."
    -- SKILL_DB "Last Wail": "Whenever a Spirit ally you own is defeated, before
    -- removing it from the battlefield, you may have it perform an action that
    -- costs up to 2 AP." The Wail is the Spirit's own sub-activation, so Pray's
    -- per-activation cap is that sub-activation's.
    local REVENANT = "Armored Revenant" -- Spirit; DEF 12, HP 12
    local PRAYERBOOK = "Sacred Prayerbook" -- Inspire 2, Pray 4

    it("LW1. grant_refusal: Pray / Spell Focus refused in an ordinary grant, allowed in a Last Wail grant", function()
        for _, name in ipairs({ "Pray", "Curse", "Spell Focus" }) do
            local def = APSkills.DEFINITIONS[name]
            assert.is_string(APSkills.grant_refusal(def, 2), name .. ": refused in an Adrenaline-style grant")
            assert.is_nil(APSkills.grant_refusal(def, 2, { last_wail = true }), name .. ": allowed in a Last Wail")
        end
        -- Not built (no picker in the granted loop; a Battle Cry grant would be lost):
        for _, name in ipairs({ "Battle Cry", "Spell Recall" }) do
            assert.is_string(APSkills.grant_refusal(APSkills.DEFINITIONS[name], 2, { last_wail = true }), name)
        end
        -- S405 (the pin was wrong by this FAQ answer): Teleport runs its own position picker in a Last Wail grant;
        -- an ordinary grant still refuses it.
        assert.is_nil(APSkills.grant_refusal(APSkills.DEFINITIONS["Teleport"], 2, { last_wail = true }))
        assert.is_string(APSkills.grant_refusal(APSkills.DEFINITIONS["Teleport"], 2))
    end)

    it("LW2. a defeated Spirit with a Sacred Prayerbook Prays through its Last Wail", function()
        assert.is_true(Legacies.register("player1", "Last Wail"))
        card_unit("S", "player1", { 0, 1, 0 }, REVENANT, 1)
        assert.is_true(EffectRegistry.equip_attachment("S", PRAYERBOOK))
        card_unit("F", "player1", { 2.5, 1, 0 }, RAIDER) -- another ally within 6
        -- A ranged attacker 6 away: Pray provokes retaliation, and an engaged
        -- enemy's free hit would kill the 1-HP Wailing Spirit first.
        card_unit("E", "player2", { 0, 1, -6 }, "Akhenzan Shieldmage") -- RNG 8
        activate("E")
        die(15)
        State.players.player1.echo = 0
        local offered
        local chose = false
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                return { last_wail = true }
            elseif d.type == "action_granted_ap_choose" then
                if not chose then
                    chose = true
                    offered = {}
                    for _, s in ipairs(d.context.available_skills or {}) do
                        offered[s.skill_name] = true
                    end
                    return { action = "skill", skill_name = "Pray" }
                end
                return "end_granted"
            end
            return nil
        end
        Actions.perform_attack("E", "S", "ranged", function() end)
        assert.is_table(offered, "the Wail's granted prompt was raised: " .. chat())
        assert.is_true(offered.Pray, "Pray is offered inside the Last Wail")
        assert.are.equal(1, State.players.player1.echo, "Pray: +1 echo for the one other ally within 6: " .. chat())
        assert.is_nil(State.units.S, "the Spirit is then removed")
    end)
end)

-- ===========================================================================
describe("S133 DM -- DEATHSHROUD MIRE: a charge needs LoS, and Obscuring blocks it", function()
    -- July 2026 FAQ p18, DEATHSHROUD MIRE: "Q: Can a unit outside of this
    -- terrain charge an enemy on this terrain? A: Only if it can trace LoS."
    -- SKILL_DB "Obscuring": "Only units on this terrain can trace line of sight
    -- through it." A REAL Deathshroud Mire row (Concealing + Obscuring), no
    -- texture (so no tall/short region screens the line by itself).
    local function mire(cx, cz, half)
        Terrain.register_terrain({
            guid = "mire_" .. tostring(cx) .. "_" .. tostring(cz),
            card_name = "Deathshroud Mire",
            owner = "player1",
            position = { cx, 0, cz },
            footprint = Geometry.make_footprint({
                {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }, { cx, cz }, 0),
            rotation_y = 0,
        })
    end

    local function board()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 9, 1, 0 }, RAIDER)
    end

    it("DM1. control: no mire, the charge is legal", function()
        board()
        assert.is_true(Movement.validate_charge("A", "T").valid)
    end)

    it("DM2. the enemy stands ON the mire: the charger outside cannot charge it", function()
        board()
        mire(9, 0, 2.5)
        assert.is_true(Terrain.check_obscuring("A", "T"), "fixture: the line is obscured")
        local res = Movement.validate_charge("A", "T")
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("DM3. a mire between them blocks; one off the line does not; a charger ON the mire is waived", function()
        board()
        mire(4.5, 0, 1.5)
        assert.is_false(Movement.validate_charge("A", "T").valid, "through the mire")
        reset_all()
        board()
        mire(4.5, 8, 1.5)
        assert.is_true(Movement.validate_charge("A", "T").valid, "the mire is off the line")
        reset_all()
        board()
        mire(2, 0, 3)
        assert.is_true(Terrain.is_on_terrain("A", State.terrain_pieces[1]), "fixture: A is on the mire")
        assert.is_true(Movement.validate_charge("A", "T").valid, "only units on this terrain can trace through it")
    end)
end)

-- ===========================================================================
describe("S133 BO -- BRUTAL OUTBURST before the activation-start triggers", function()
    -- July 2026 FAQ, BRUTAL OUTBURST: "Q: Can you play this spell before
    -- resolving effects that trigger when you activate a unit (such as the
    -- Regeneration ability)? A: Yes." CARD_DB "Brutal Outburst": "Deal 2 damage
    -- to a unit. During this activation, it gets +3 ACC".
    local INGOR = "In'Gor, the Spiritbound" -- Regeneration 2, HP 16

    local function board(health)
        card_unit("I", "player1", { 0, 1, 0 }, INGOR, health)
        card_unit("E", "player2", { 0, 1, 12 }, RAIDER)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.players.player2.hand = { "Brutal Outburst" }
        State.players.player2.echo = 20
    end

    it("BO1. the opponent is offered Outburst first: 2 damage defeats a 2-health unit before Regeneration", function()
        board(2)
        local offers = {}
        State._decision_auto_resolver = function(d)
            if d.type == "proactive_swift_window" then
                table.insert(offers, (d.context.step or "quiet") .. ":" .. d.player_key)
                if d.context.step == "activation_start" then
                    return { card_name = "Brutal Outburst" }
                end
                return nil
            elseif d.type == "action_select_spell_target" or d.type == "action_select_spell_slot_unit" then
                return { target_id = "I" }
            end
            return nil
        end
        Actions.begin_activation("I", function() end)
        assert.are.equal("activation_start:player2", offers[1], "offered at the step: " .. chat())
        assert.is_nil(State.units.I, "defeated before Regeneration could heal it: " .. chat())
    end)

    it("BO2. a Pass at the step: Regeneration resolves, then the quiet point offers it again", function()
        board(10)
        local offers = {}
        State._decision_auto_resolver = function(d)
            if d.type == "proactive_swift_window" then
                table.insert(offers, (d.context.step or "quiet") .. ":" .. tostring(State.units.I.health))
                return nil
            end
            return nil
        end
        Actions.begin_activation("I", function() end)
        assert.are.equal("activation_start:10", offers[1], "before Regeneration: " .. chat())
        assert.are.equal(12, State.units.I.health, "Regeneration 2 resolved after the Pass")
    end)

    it("BO3. no Brutal Outburst in hand: no prompt at the step", function()
        board(10)
        State.players.player2.hand = { "Shifting Winds" }
        local offers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "proactive_swift_window" and d.context.step == "activation_start" then
                offers = offers + 1
            end
            return nil
        end
        Actions.begin_activation("I", function() end)
        assert.are.equal(0, offers)
        assert.are.equal(12, State.units.I.health)
    end)
end)

-- ===========================================================================
describe("S133 EK -- EVERKEEP RELIQUARY: a claim while resolving an attack", function()
    -- CARD_DB "Everkeep Reliquary": "At any time during the action phase, this
    -- unit may claim and equip a relic from the relic display. If it does,
    -- return the Everkeep Reliquary to the bottom of the relic deck." July 2026
    -- FAQ, EVERKEEP RELIQUARY: "Q: Can I use this relic's ability to claim
    -- another relic while resolving an attack? A: Yes."
    local function board()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("D", "Everkeep Reliquary"))
        State.relic_display = { "Spelleater Mask" }
        State.relic_deck = {}
        activate("A")
        die(15)
    end

    it("EK1. the DEFENDER's owner claims mid-attack, before the roll; the attack then completes", function()
        board()
        local seen
        State._decision_auto_resolver = function(d)
            if d.type == "everkeep_reliquary" then
                seen = { step = d.context.step, seat = d.player_key, rolled = chat():find("d20=") ~= nil }
                return { relic_name = "Spelleater Mask" }
            end
            return nil
        end
        local result
        Actions.perform_attack("A", "D", "melee", function(r)
            result = r
        end)
        assert.are.same({ step = "attack", seat = "player2", rolled = false }, seen)
        assert.are.equal(1, count(State.units.D.attachments, "Spelleater Mask"), "claimed")
        assert.are.equal(0, count(State.units.D.attachments, "Everkeep Reliquary"))
        assert.are.equal(1, count(State.relic_deck, "Everkeep Reliquary"), "to the relic deck")
        assert.is_table(result, "the attack completed: " .. chat())
        assert.is_true(State.units.D.health < 12, "and it hit")
    end)

    it("EK2. a Pass keeps the relic and the attack completes; no display, no prompt", function()
        board()
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "everkeep_reliquary" then
                asked = asked + 1
            end
            return nil
        end
        local result
        Actions.perform_attack("A", "D", "melee", function(r)
            result = r
        end)
        assert.are.equal(1, asked)
        assert.is_table(result)
        assert.are.equal(1, count(State.units.D.attachments, "Everkeep Reliquary"))
        assert.is_false(State.current_activation.everkeep_used == true, "the Pass is that step's, not the menu's")
        reset_all()
        board()
        State.relic_display = {}
        asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "everkeep_reliquary" then
                asked = asked + 1
            end
            return nil
        end
        local done = false
        Actions.perform_attack("A", "D", "melee", function()
            done = true
        end)
        assert.are.equal(0, asked)
        assert.is_true(done)
    end)
end)

-- ===========================================================================
describe("S133 SMY -- SOUL MIMICRY: the item shed at activation end can defeat the unit", function()
    -- CARD_DB "Soul Mimicry": "Choose an ally. Until the end of the activation,
    -- it has the abilities of another ally within 6 inches instead of its own."
    -- The copied Man-at-Arms lets the ally take a second item; at the end the
    -- most recent one is shed (ruling SM-e). July 2026 rulebook p27 "Health: A
    -- unit's health is their [HP] minus the damage they have suffered." -- an
    -- Amulet of Vigor (Max Health 3) shed from a unit on 2 health leaves -1.
    local KNIGHT = "Knight of Astaris" -- HP 12
    local BATTLEMASTER = "Astaris Battlemaster" -- Man-at-Arms

    ---@param active string "sh" (the source is active) or "kn" (the mimic is)
    local function mimic(active)
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("sh", "player1", { 2, 1, 0 }, BATTLEMASTER)
        card_unit("en", "player2", { 12, 1, 12 }, RAIDER)
        card_unit("en2", "player2", { -12, 1, 12 }, RAIDER) -- player2 still has a unit to activate
        Engagement.update()
        assert.is_true(EffectRegistry.equip_attachment("kn", "Shadow Shroud", nil, { reason = "play" }))
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        assert.is_true(Actions.begin_activation(active).valid)
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 10
        local r = Spells.play_spell("player1", "Soul Mimicry", { "kn", "sh" })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_truthy(EffectRegistry.has_skill("kn", "Man-at-Arms"), "fixture: the copied second slot: " .. chat())
        assert.is_true(EffectRegistry.equip_attachment("kn", "Amulet of Vigor", nil, { reason = "play" }))
        assert.are.equal(15, State.units.kn.max_health, "fixture: +3")
        State.units.kn.health = 2
    end

    for _, active in ipairs({ "sh", "kn" }) do
        it("SMY-" .. active .. ". the shed defeats the Knight; the end of the activation hands off", function()
            mimic(active)
            local before = State.players.player2.mastery or 0
            local raised = {}
            State._on_pending_decision = function(d)
                raised[#raised + 1] = tostring(d and d.type) .. ":" .. tostring(d and d.player_key)
            end
            Phases._prompt_action()
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ action = "end" })
            assert.is_nil(State.units.kn, "defeated by the lost +HP: " .. chat())
            assert.are.equal(1, count(State.players.player1.discard, "Amulet of Vigor"), "the Amulet was shed")
            assert.is_nil(State.current_activation, "the activation ended")
            assert.is_true(State.activation_order.last_player == "player1", "player1's activation is recorded")
            local d = State.pending_decision
            assert.is_table(d, "a prompt is up (no freeze): " .. chat())
            assert.are.equal("player2", d.player_key, "the hand-off went to player2 (" .. tostring(d.type) .. ")")
            assert.is_true((State.players.player2.mastery or 0) > before, "the opponent scores the defeat")
            local handoffs = 0
            for _, r in ipairs(raised) do
                if r == "action_select_unit:player2" then
                    handoffs = handoffs + 1
                end
            end
            assert.are.equal(1, handoffs, "exactly one hand-off: " .. table.concat(raised, ", "))
        end)
    end
end)
