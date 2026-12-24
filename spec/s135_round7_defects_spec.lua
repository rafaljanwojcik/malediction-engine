-- S135 -- the three engine defects play-test round 7 found by text
-- (data/play_tests/rules_check/round7.md: T-E1, U-E1, U-E2).
--
--   B  Battle Cry: "An ally you own ... performs an attack or a move". No attack
--      type; FAQ p11 "Can units make ranged attacks while engaged? A: Yes".
--      A granted attack offers EVERY legal (enemy, attack type) pair, so an
--      engaged archer may shoot the enemy it is engaged with. Shared by every
--      untyped grant (Valorous Command "An ally performs an attack", Dreadful
--      Command, the granted-AP sub-activation).
--   R  Rewrite Destiny: "Look at the top two cards of your deck." Ark's Vision:
--      "Whenever you look at one or more cards from the top of your deck ...".
--      FAQ p16: the reveal happens BEFORE the triggering effect finishes, and
--      the card may then be placed on the bottom.
--   A  Ark's Vision: "you may reveal one of them" -- optional, and the player
--      picks which (the `arks_vision` decision: "decline" | { card_name =
--      "<index into the looked-at cards>" }).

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local XBOW = "Citadel Crossbowman" -- basic, RNG 8, POW 3/1 (melee and ranged)
local RAIDER = "Boneclaw Raider" -- elite, 12 HP, melee only
local COMMANDER = "Warfront Commander" -- elite, Battle Cry
local WARD = "Neutralizing Ward" -- a swift spell
local LIGHT = "Healing Light" -- a channel spell
local PRIEST = "Valcarist Priest" -- a unit card

local said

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
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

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
    State.units[id].guid = "g_" .. id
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

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

local function has_pair(targets, uid, at)
    for _, t in ipairs(targets or {}) do
        if t.unit_id == uid and t.attack_type == at then
            return true
        end
    end
    return false
end

-- =========================================================================
-- B. A granted attack offers every attack type
-- =========================================================================

describe("S135 B -- a granted attack offers a ranged shot at an adjacent enemy (Battle Cry, FAQ p11)", function()
    local function board()
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cmd")
        assert.is_true(Engagement.is_engaged("xb"), "fixture: the crossbowman is engaged with foe")
        assert.is_true(Combat.validate_ranged_attack("xb", "foe").valid, "fixture: the shot itself is legal")
    end

    it("B1. Battle Cry's attack-or-move prompt lists BOTH pairs, and a ranged answer is executed", function()
        board()
        local entry = { unit_id = "xb", action = "attack_or_move" }
        table.insert(State.current_activation.granted_actions, entry)
        local continued = 0
        Phases._prompt_granted_choice(entry, function()
            continued = continued + 1
        end)
        assert.are.equal("action_granted_choose", pending_type())
        local targets = State.pending_decision.context.targets
        assert.is_true(has_pair(targets, "foe", "melee"), "the melee pair stays")
        assert.is_true(has_pair(targets, "foe", "ranged"), "the ranged pair is offered (it was not, round 7 T-E1)")

        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        assert.is_true(entry.consumed == true, "the grant was spent on the shot, not refused")
        assert.are.equal(1, continued)
        assert.is_true(State.units.foe.health < State.units.foe.max_health, "the shot landed")
    end)

    it("B2. Valorous Command's attack prompt (an untyped grant) lists the ranged pair too", function()
        board()
        local entry = { unit_id = "xb", action = "attack" }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._prompt_granted_attack(entry, function() end)
        assert.are.equal("action_granted_attack_target", pending_type())
        local targets = State.pending_decision.context.targets
        assert.is_true(has_pair(targets, "foe", "melee"))
        assert.is_true(has_pair(targets, "foe", "ranged"))
    end)

    it("B3. a typed grant (Arcane Mirroring's 'that same action') still offers only its own type", function()
        board()
        local entry = { unit_id = "xb", action = "attack", attack_type = "melee" }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._prompt_granted_attack(entry, function() end)
        local targets = State.pending_decision.context.targets
        assert.is_true(has_pair(targets, "foe", "melee"))
        assert.is_false(has_pair(targets, "foe", "ranged"))
    end)

    it("B4. the granted-AP sub-activation (Adrenaline Rush) lists the ranged pair too", function()
        board()
        local entry = { unit_id = "xb", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._run_granted_ap_action(entry, function() end)
        assert.are.equal("action_granted_ap_choose", pending_type())
        assert.is_true(has_pair(State.pending_decision.context.targets, "foe", "ranged"))
    end)

    it("B5. ONE Target button per enemy is painted; its Ranged half answers the ranged pair (S139)", function()
        board()
        local painted = nil
        local real_paint = Bridge.show_attack_target_buttons
        Bridge.show_attack_target_buttons = function(list, btn)
            painted = list
            return real_paint(list, btn)
        end
        local entry = { unit_id = "xb", action = "attack_or_move" }
        table.insert(State.current_activation.granted_actions, entry)
        local ok, err = pcall(function()
            Phases._prompt_granted_choice(entry, function() end)
        end)
        Bridge.show_attack_target_buttons = real_paint
        assert.is_true(ok, tostring(err))
        local n = 0
        for _, t in ipairs(painted or {}) do
            if t.unit_id == "foe" then
                n = n + 1
            end
        end
        assert.are.equal(1, n, "one button per standee -- two would overlap")

        local answer = nil
        local real_resolve = UI_Decision.resolve
        UI_Decision.resolve = function(choice)
            answer = choice
        end
        local obj = getObjectFromGUID("g_foe")
        local ok2, err2 = pcall(onUnitTargetRangedClick, obj, nil)
        UI_Decision.resolve = real_resolve
        assert.is_true(ok2, tostring(err2))
        assert.are.same({ target_id = "foe", attack_type = "ranged" }, answer)

        answer = nil
        UI_Decision.resolve = function(choice)
            answer = choice
        end
        local ok3, err3 = pcall(onUnitTargetClick, obj, nil, false)
        UI_Decision.resolve = real_resolve
        assert.is_true(ok3, tostring(err3))
        assert.are.same({ target_id = "foe", attack_type = "melee" }, answer, "a left-click stays melee")
    end)

    it("B6. the bot's granted-attack answers include the ranged pair", function()
        board()
        local d = {
            type = "action_granted_attack_target",
            player_key = "player1",
            context = { unit_id = "xb", targets = Phases._get_granted_attack_targets("xb") },
        }
        local seen = false
        for _, a in ipairs(Bot.SPECIFIC.action_granted_attack_target(d)) do
            local v = a.value
            if type(v) == "table" and v.target_id == "foe" and v.attack_type == "ranged" then
                seen = true
            end
        end
        assert.is_true(seen)
    end)
end)

-- =========================================================================
-- A / R. Ark's Vision: optional, the player picks, and Rewrite Destiny looks
-- =========================================================================

local function deck(list)
    State.players.player1.deck = list
    State.players.player1.hand = {}
    State.players.player1.discard = {}
    State.players.player1.echo = 5
end

local function rewrite(choice)
    local done = 0
    local async = Spells._resolvers["rewrite_destiny"](
        Spells.DEFINITIONS["Rewrite Destiny"],
        { choice },
        "player1",
        function()
            done = done + 1
        end
    )
    return async, function()
        return done
    end
end

describe("S135 R -- Rewrite Destiny triggers Ark's Vision before it arranges (FAQ p16)", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    it("R1. the look raises the Ark's Vision prompt naming both cards, before the arrangement", function()
        deck({ WARD, PRIEST, "C3", "C4" })
        local async, done = rewrite("both_bottom")
        assert.is_true(async == true, "the resolver waits for the reveal")
        assert.are.equal("arks_vision", pending_type())
        assert.are.equal(2, #State.pending_decision.context.entries)
        assert.are.equal(0, done(), "nothing is arranged before the reveal is answered")
        assert.are.same({ WARD, PRIEST, "C3", "C4" }, State.players.player1.deck)
    end)

    it("R2. reveal the spell on top: it is drawn, and the arrangement acts on the card left", function()
        deck({ WARD, PRIEST, "C3", "C4" })
        local _, done = rewrite("bottom_second") -- PRIEST to the bottom, WARD on top
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.same({ "C3", "C4", PRIEST }, State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("R3. reveal the SECOND card (a spell): it is drawn, the first card keeps its placement", function()
        deck({ PRIEST, LIGHT, "C3", "C4" })
        local _, done = rewrite("bottom_first") -- PRIEST to the bottom, LIGHT on top
        State.resolve_decision({ card_name = "2" })
        assert.are.same({ LIGHT }, State.players.player1.hand)
        assert.are.same({ "C3", "C4", PRIEST }, State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("R4. reveal a non-spell: +2 echo, nothing drawn, the arrangement as chosen", function()
        deck({ WARD, PRIEST, "C3", "C4" })
        local _, done = rewrite("both_top_swap")
        State.resolve_decision({ card_name = "2" })
        assert.are.equal(7, State.players.player1.echo)
        assert.are.same({}, State.players.player1.hand)
        assert.are.same({ PRIEST, WARD, "C3", "C4" }, State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("R5. decline: nothing revealed, the arrangement as chosen", function()
        deck({ WARD, PRIEST, "C3", "C4" })
        local _, done = rewrite("bottom_first")
        State.resolve_decision("decline")
        assert.are.equal(5, State.players.player1.echo)
        assert.are.same({}, State.players.player1.hand)
        assert.are.same({ PRIEST, "C3", "C4", WARD }, State.players.player1.deck)
        assert.are.equal(1, done())
    end)

    it("R5b. a draw of the SECOND card that fails puts it back on top: the arrangement follows the cards", function()
        deck({ PRIEST, LIGHT, "C3" })
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function()
            error("the box refused")
        end
        local ok, err = pcall(function()
            local _, done = rewrite("bottom_first") -- PRIEST to the bottom, LIGHT on top
            State.resolve_decision({ card_name = "2" })
            assert.are.equal(1, done())
        end)
        Phases.mirror_deck_takes_no_shuffle = real
        assert.is_true(ok, tostring(err))
        assert.are.same({}, State.players.player1.hand, "the take failed: nothing drawn")
        assert.are.same({ LIGHT, "C3", PRIEST }, State.players.player1.deck, "PRIEST still goes to the bottom")
    end)

    it("R6. without Ark's Vision the resolver is unchanged (synchronous, no prompt)", function()
        Legacies.reset()
        Events.restore(PRISTINE_EVENTS)
        deck({ WARD, PRIEST, "C3" })
        local _, done = rewrite("both_top_swap")
        assert.is_nil(pending_type())
        assert.are.same({ PRIEST, WARD, "C3" }, State.players.player1.deck)
        assert.are.equal(1, done())
    end)
end)

describe("S135 A -- Ark's Vision: 'you may reveal one of them'", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    it("A1. a single looked-at card still offers the decline", function()
        deck({ WARD, "C2" })
        Events.fire_async("on_cards_peeked", { player_key = "player1", cards = { WARD }, source = "deaths_whisper" })
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision("decline")
        assert.are.same({}, State.players.player1.hand, "declined: the spell is not drawn")
        assert.are.same({ WARD, "C2" }, State.players.player1.deck)
    end)

    it("A2. an answer naming no looked-at card is a decline, not a reveal of the first", function()
        deck({ PRIEST, "C2" })
        Events.fire_async("on_cards_peeked", { player_key = "player1", cards = { PRIEST }, source = "deaths_whisper" })
        State.resolve_decision({ card_name = "7" })
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("A3. the emitter waits: Molech's Augury does not draw the top spell before the reveal is answered", function()
        -- Molech's Augury: "reveal the top card of your deck. If it is a
        -- spell, draw that card." Ark's Vision first (FAQ: before the effect
        -- finishes); declining it leaves the spell for Molech's Augury.
        Legacies.register("player1", "Molech's Augury")
        deck({ WARD, "C2" })
        local finished = false
        Events.fire_async("on_spell_played_from_discard", { player_key = "player1" }, function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        assert.are.same({}, State.players.player1.hand, "nothing drawn while the reveal is open")
        State.resolve_decision("decline")
        assert.are.same({ WARD }, State.players.player1.hand, "Molech's Augury drew it after")
        assert.is_true(finished)
    end)

    it("A4. the bot reveals a spell when one is among the cards, else a non-spell; never declines", function()
        local d = {
            type = "arks_vision",
            player_key = "player2",
            context = { cards = { PRIEST, WARD }, entries = { { name = "1" }, { name = "2" } } },
        }
        local list = Bot.SPECIFIC.arks_vision(d)
        assert.are.same({ card_name = "2" }, list[1].value)
        d.context = { cards = { PRIEST, "C2" }, entries = { { name = "1" }, { name = "2" } } }
        list = Bot.SPECIFIC.arks_vision(d)
        assert.are.same({ card_name = "1" }, list[1].value)
    end)

    it("A5. the HUD renders the prompt (a pick panel plus Decline)", function()
        local ok = UI_Decision.show({
            type = "arks_vision",
            player_key = "player1",
            context = { cards = { WARD }, entries = { { label = WARD, name = "1" } } },
        })
        assert.is_true(ok)
    end)

    it("A6. an undriven bot seat is not asked: it reveals the spell", function()
        State.bot_players = { player1 = true }
        State._bot_driving = false
        deck({ PRIEST, WARD, "C3" })
        local ok = pcall(function()
            Events.fire_async("on_cards_peeked", {
                player_key = "player1",
                cards = { PRIEST, WARD },
                source = "rewrite_destiny",
                replaces_window = true,
            })
        end)
        State.bot_players = {}
        assert.is_true(ok)
        assert.is_nil(pending_type())
        assert.are.same({ WARD }, State.players.player1.hand)
    end)
end)

-- =========================================================================
-- S135 fix round
-- =========================================================================

describe("S135 N -- the Ranged half in the unit's OWN activation (S139: was a right-click) (FAQ p11)", function()
    local function button_for(uid)
        for _, e in ipairs(Bridge._unit_buttons or {}) do
            if e.unit_id == uid then
                return e
            end
        end
        return nil
    end

    it("N1. the menu paints the button also_ranged; the Ranged half shoots and still provokes the free hit", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("xb")
        Phases._prompt_action()
        assert.are.equal("action_choose_action", pending_type())
        local b = button_for("foe")
        assert.is_not_nil(b, "fixture: a Target button on foe")
        assert.is_true(b.also_ranged == true, "the tooltip's flag is painted in the normal activation")

        local free_hits = 0
        local real_ret = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(_ret, _attacker, cb, kind)
            if kind == "free_hit" then
                free_hits = free_hits + 1
            end
            cb()
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        local ok, err = pcall(onUnitTargetRangedClick, getObjectFromGUID("g_foe"), nil)
        Combat.resolve_retaliation = real_ret
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, free_hits, "the engaged ranged shot provokes exactly as before")
        assert.is_true(State.units.foe.health < State.units.foe.max_health, "the shot was made")
    end)

    it("N2. a melee-only unit's Ranged handler still swings melee, and its button is not also_ranged", function()
        card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("rd")
        Phases._prompt_action()
        local b = button_for("foe")
        assert.is_not_nil(b)
        assert.is_falsy(b.also_ranged)
        local answer = nil
        local real_resolve = UI_Decision.resolve
        UI_Decision.resolve = function(c)
            answer = c
        end
        local ok, err = pcall(onUnitTargetRangedClick, getObjectFromGUID("g_foe"), nil)
        UI_Decision.resolve = real_resolve
        assert.is_true(ok, tostring(err))
        assert.are.same({ action = "attack", target_id = "foe", attack_type = "melee" }, answer)
    end)

    it("N3. a left-click on the archer's button swings melee", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("xb")
        Phases._prompt_action()
        local answer = nil
        local real_resolve = UI_Decision.resolve
        UI_Decision.resolve = function(c)
            answer = c
        end
        local ok, err = pcall(onUnitTargetClick, getObjectFromGUID("g_foe"), nil, false)
        UI_Decision.resolve = real_resolve
        assert.is_true(ok, tostring(err))
        assert.are.same({ action = "attack", target_id = "foe", attack_type = "melee" }, answer)
    end)
end)

-- S139 (owner, 2026-11-16): "We could have the button split in two halves,
-- melee and ranged (if the text fits, if not maybe an icon if possible)".
describe("S139 -- the Target button is split into Melee and Ranged halves; the right-click is gone", function()
    local function recording_objects()
        local made = {}
        local real_get = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(guid)
            local obj = real_get(guid)
            if obj then
                made[guid] = made[guid] or {}
                obj.createButton = function(p)
                    table.insert(made[guid], p)
                end
                obj.getButtons = function()
                    local out = {}
                    for i, p in ipairs(made[guid]) do
                        out[i] = { index = i - 1, click_function = p.click_function }
                    end
                    return out
                end
                obj.removeButton = function(index)
                    made[guid][index + 1] = { click_function = "REMOVED" }
                end
            end
            return obj
        end
        return made, function()
            _G.getObjectFromGUID = real_get
        end
    end

    it("S1. an enemy that can be hit both ways gets a Melee and a Ranged button, side by side", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("xb")
        local made, restore = recording_objects()
        local ok, err = pcall(Phases._prompt_action)
        restore()
        assert.is_true(ok, tostring(err))
        local b = made.g_foe or {}
        assert.are.equal(2, #b)
        local by = {}
        for _, p in ipairs(b) do
            by[p.label] = p
        end
        assert.are.equal("onUnitTargetClick", by.Melee and by.Melee.click_function)
        assert.are.equal("onUnitTargetRangedClick", by.Ranged and by.Ranged.click_function)
        assert.are.equal(-by.Melee.position[1], by.Ranged.position[1], "mirrored about the standee")
        assert.is_true(math.abs(by.Melee.position[1]) > 0, "not stacked on one spot")
        assert.is_nil(by.Melee.tooltip:match("right%-click"))
        local entries = 0
        for _, e in ipairs(Bridge._unit_buttons) do
            if e.unit_id == "foe" then
                entries = entries + 1
            end
        end
        assert.are.equal(1, entries, "one click record per enemy")
    end)

    it("S2. an enemy that can only be hit one way keeps the single Target button", function()
        card_unit("rd", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("rd")
        local made, restore = recording_objects()
        local ok, err = pcall(Phases._prompt_action)
        restore()
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, #(made.g_foe or {}))
        assert.are.equal("Target", made.g_foe[1].label)
        assert.are.equal(0, made.g_foe[1].position[1])
    end)

    it("S3. a right-click on the Melee half is a melee attack (no hidden ranged answer)", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("xb")
        Phases._prompt_action()
        local answer = nil
        local real_resolve = UI_Decision.resolve
        UI_Decision.resolve = function(c)
            answer = c
        end
        local ok, err = pcall(onUnitTargetClick, getObjectFromGUID("g_foe"), nil, true)
        UI_Decision.resolve = real_resolve
        assert.is_true(ok, tostring(err))
        assert.are.same({ action = "attack", target_id = "foe", attack_type = "melee" }, answer)
    end)

    it("S4. clearing the buttons takes the Ranged half off too", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("xb")
        local made, restore = recording_objects()
        local ok, err = pcall(function()
            Phases._prompt_action()
            Bridge.clear_unit_buttons()
        end)
        restore()
        assert.is_true(ok, tostring(err))
        assert.are.equal(2, #made.g_foe)
        for _, p in ipairs(made.g_foe) do
            assert.are.equal("REMOVED", p.click_function)
        end
    end)
end)

describe("S135 U -- the granted prompts count ENEMIES, not pairs", function()
    it("U1. one enemy offered as melee AND ranged reads (1)", function()
        local texts = {}
        local ui = _G.UI
        local real_set = ui.setAttribute
        ui.setAttribute = function(id, k, v)
            if id == "enginePromptText" and k == "text" then
                texts[#texts + 1] = v
            end
            return real_set(id, k, v)
        end
        local two = {
            { unit_id = "foe", attack_type = "melee" },
            { unit_id = "foe", attack_type = "ranged" },
        }
        local ok, err = pcall(function()
            UI_Decision._show_action_granted_choose({ context = { card_name = "X", targets = two } })
            UI_Decision._show_action_granted_attack_target({ context = { card_name = "X", targets = two } })
            UI_Decision._show_action_granted_ap_choose({ context = { card_name = "X", targets = two } })
        end)
        ui.setAttribute = real_set
        assert.is_true(ok, tostring(err))
        assert.is_truthy(texts[1]:find("click target (1)", 1, true), texts[1])
        assert.is_truthy(texts[2]:find("(1 valid)", 1, true), texts[2])
        -- S151 live check (amended on purpose): the granted AP prompt names the verb, not a count, to fit two
        -- lines; the pair is still one enemy (no "(2)" anywhere)
        assert.is_truthy(texts[3]:find("attack", 1, true), texts[3])
        assert.is_nil(texts[3]:find("(2)", 1, true), texts[3])
    end)
end)

describe("S135 R7 -- a failed take of the SECOND card keeps both decks in one order", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    it("R7. the card goes back to position 2, and the arrangement mirrors the chosen card", function()
        deck({ PRIEST, LIGHT, "C3" })
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function()
            error("the box refused")
        end
        local real_reorder = Phases.mirror_deck_top_reorder
        local seen = nil
        Phases.mirror_deck_top_reorder = function(pk, choice)
            seen = { choice = choice, deck = { State.players.player1.deck[1], State.players.player1.deck[2] } }
            return real_reorder(pk, choice)
        end
        local ok, err = pcall(function()
            rewrite("bottom_first") -- PRIEST to the bottom
            State.resolve_decision({ card_name = "2" })
        end)
        Phases.mirror_deck_takes_no_shuffle = real
        Phases.mirror_deck_top_reorder = real_reorder
        assert.is_true(ok, tostring(err))
        assert.is_not_nil(seen, "the arrangement ran")
        assert.are.same({ PRIEST, LIGHT }, seen.deck, "the logical order is the physical one (nothing moved)")
        assert.are.equal("bottom_first", seen.choice, "the physical top card (PRIEST) is the one sent down")
        assert.are.same({ LIGHT, "C3", PRIEST }, State.players.player1.deck)
    end)
end)

describe("S135 W -- every look emitter WAITS for the reveal, then re-peeks the real top", function()
    before_each(function()
        Legacies.register("player1", "Ark's Vision")
    end)

    local function unit(id, owner, pos, skills)
        State.add_test_unit({ unit_id = id, owner = owner, card_name = RAIDER, position = pos, skills = skills or {} })
    end

    it("W1. Death's Whisper", function()
        Legacies.register("player1", "Death's Whisper")
        unit("b", "player1", { 0, 1, 0 }, { { name = "Death's Whisper", level = 1 } })
        unit("dead", "player2", { 2, 1, 0 })
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        Events.fire_async("on_unit_defeated", { unit_id = "dead", owner = "player2", card_name = RAIDER }, function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        assert.is_false(finished)
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        -- owner ruling 2026-12-23 (spec/s286_warding_insight_after_arks_vision_spec.lua): the card looked at was
        -- drawn, so "place it" has nothing to place: no second look at PRIEST (amended on purpose: this used to show
        -- the new top)
        assert.is_nil(State.pending_decision, "no deaths_whisper prompt for the next card")
        assert.are.same({ PRIEST, "C3" }, State.players.player1.deck)
        assert.is_true(finished)
    end)

    it("W2. Warding Insight", function()
        Legacies.register("player1", "Warding Insight")
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        Events.fire_async("on_spell_resolved", { player_key = "player1", card_name = "Ward of Valcaris" }, function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        assert.is_false(finished)
        State.resolve_decision({ card_name = "1" })
        -- owner ruling 2026-12-23 (spec/s286_warding_insight_after_arks_vision_spec.lua): Ark's Vision drew the card
        -- looked at; Warding Insight stops (amended on purpose: this used to offer PRIEST, the next card)
        assert.is_nil(State.pending_decision, "no warding_insight prompt for the next card")
        assert.are.same({ PRIEST, "C3" }, State.players.player1.deck)
        assert.is_true(finished)
    end)

    it("W3. Chaotic Impulse", function()
        Legacies.register("player1", "Chaotic Impulse")
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        Events.fire_async("on_unit_defeated", { unit_id = "gone", owner = "player1", card_name = RAIDER }, function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        assert.is_false(finished)
        assert.are.same({}, State.players.player1.discard, "nothing discarded while the reveal is open")
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.same({ PRIEST }, State.players.player1.discard, "the re-peeked top (a unit) is discarded")
        assert.is_true(finished)
    end)

    it("W4. Molech's Augury", function()
        Legacies.register("player1", "Molech's Augury")
        deck({ WARD, PRIEST, "C3" })
        local finished = false
        Events.fire_async("on_spell_played_from_discard", { player_key = "player1" }, function()
            finished = true
        end)
        assert.are.equal("arks_vision", pending_type())
        State.resolve_decision({ card_name = "1" })
        assert.are.same({ WARD }, State.players.player1.hand)
        assert.are.equal("molechs_augury", pending_type())
        assert.are.equal(PRIEST, State.pending_decision.context.card)
        State.resolve_decision({ place = "top" })
        assert.is_true(finished)
    end)
end)
