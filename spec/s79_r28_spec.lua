-- S79 (register R-28): a PROACTIVE swift for the NON-active seat.
--
-- game_rules.md section 7.2: a swift "can be played at any time during the
-- Action phase, including during an opponent's activation". Until S79 a
-- proactive swift reached the engine only through the ACTIVE player's own
-- action menu / card drop.
--
-- Delegated rulings (S79):
--   R28-a  a `proactive_swift_window` at every QUIET POINT -- each time the
--          active player's `action_choose_action` menu is about to be raised --
--          offered to the NON-active seat: its proactive swifts (a swift that
--          is not reaction-only) that it could cast now. Cast one (then the
--          same seat is asked again) or Pass (the menu follows). No prompt at
--          all when nothing is castable, when that seat's reaction prompts are
--          off, or when it is a bot seat.
--   R28-b  no window between activations (`action_select_unit`).
--   R28-c  the cast spends nothing of the active unit's: no AP, no
--          channel_played / spell_played, no Spell Focus; no Soul Sacrifice;
--          Catalyst per its own rules.
--   R28-d  the window's owner may answer by DROPPING the card too.
--   R28-e  per-card audit (the five proactive swifts all read literally for a
--          non-active caster; none is refused at this door).
--
-- Real CARD_DB rows: Akhenzan Shieldmage (Protection 1, Resistance 1),
-- Boneclaw Raider (Dash 1, Nimble 1), Liastrum Accumulator (Spell Focus 1,
-- Catalyst 2).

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.soul_mimicry")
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

local SHIELDMAGE = "Akhenzan Shieldmage"
local RAIDER = "Boneclaw Raider"
local ACCUMULATOR = "Liastrum Accumulator" -- Spell Focus 1, Catalyst 2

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._pending_position_spell = nil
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

---Red's Raider "sm" is the active unit (no damage-reducing skill, so a spell's
---damage lands whole); Blue's Shieldmage "rd" stands far off.
local function board()
    card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

local function activate(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function give(pk, card, echo)
    table.insert(State.players[pk].hand, card)
    if echo then
        State.players[pk].echo = echo
    end
end

local function contains(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local function pending()
    return State.pending_decision
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local saved_print = nil
local said
local saved_discard_by_name

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    saved_discard_by_name = Bridge.discard_hand_card_by_name
end)

after_each(function()
    _G.printToAll = saved_print
    Bridge.discard_hand_card_by_name = saved_discard_by_name
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S79 R-28 -- R28-a: the quiet-point window opens at the non-active seat", function()
    it("A1. the menu raise becomes a proactive_swift_window at Blue, listing the castable swift", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local d = pending()
        assert.are.equal("proactive_swift_window", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.are.same({ "Drown in Oblivion" }, d.context.available_swifts)
        assert.are.equal("sm", d.context.unit_id)
    end)

    it("A2. Pass raises the active player's menu exactly as before", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", pending().player_key)
        -- Nothing was spent and nothing moved.
        assert.are.equal(5, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.hand, "Drown in Oblivion"))
    end)

    it("A3. the queue-mode raise (every action tail) opens the window too", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action({ queue = true })
        assert.are.equal("proactive_swift_window", ptype())
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("A4. the FIRST quiet point: Phases._action_activate offers it after the activation starts", function()
        board()
        give("player2", "Drown in Oblivion", 5)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Phases._action_activate("player1", "sm")
        assert.is_not_nil(State.current_activation)
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", pending().player_key)
    end)

    it("A5. a cast resolves for the caster, then the SAME seat is asked again, then the menu", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 7)
        give("player2", "Enforce Balance")
        give("player1", "Cabra Mauler")
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        for _ = 1, 8 do
            table.insert(State.players.player1.hand, "Twin Flames")
        end
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Drown in Oblivion" })
        -- Paid by the caster, discarded by the caster.
        assert.are.equal(5, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.discard, "Drown in Oblivion"))
        assert.is_false(contains(State.players.player2.hand, "Drown in Oblivion"))
        -- Red lost one card to the discard (S126: of the nine it holds).
        assert.are.equal(8, #State.players.player1.hand)
        -- Re-offered at the same quiet point, now with the card that is left.
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.same({ "Enforce Balance" }, pending().context.available_swifts)
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", pending().player_key)
    end)

    it("A6. a junk answer and a name the window did not offer both read as Pass", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Ward of Valcaris")
        Phases._prompt_action()
        State.resolve_decision("pass")
        assert.are.equal("action_choose_action", ptype())
        -- S79 F1 (R28-f): a Pass holds until the state changes -- change it.
        State.players.player2.echo = 6
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        State.resolve_decision({ card_name = "Ward of Valcaris" })
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(6, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.hand, "Ward of Valcaris"))
    end)
end)

-- =========================================================================
describe("S79 R-28 -- R28-a: no prompt at all (zero cost)", function()
    it("Z1. nothing in hand, a reaction-only swift, a channel: straight to the menu", function()
        board()
        activate("sm")
        State.players.player2.echo = 10
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
        give("player2", "Ward of Valcaris") -- reaction-only
        give("player2", "Shatter") -- a CHANNEL, though R-28 listed it
        give("player2", "Second Wind") -- a CHANNEL
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z2. a swift the seat cannot afford is not offered", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 1)
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z3. a swift with no legal target is not offered (Death Undone, nobody defeated)", function()
        board()
        activate("sm")
        give("player2", "Death Undone", 5)
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z4. the seat's reaction toggle off suppresses the window", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        State.players.player2.swift_prompts = false
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z5. a bot seat is never PROMPTED (S85 BOT3-w: its silent chooser declines; the menu follows)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        State.bot_players = { player2 = true }
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    it("Z7. not inside a declared-but-unresolved step (a resolution frame is pushed) -- R-9", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        ResolutionStack.push({ type = "spell", source_id = "Something" })
        Phases._prompt_action()
        ResolutionStack.pop()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z8. not inside a sub-activation (Last Wail / Entrap the Mind)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        State.current_activation.is_sub_activation = true
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Z9. the candidate list is PROACTIVE swifts only, even while a reaction window is open", function()
        board()
        activate("sm")
        give("player2", "Ward of Valcaris", 5)
        give("player2", "Drown in Oblivion")
        local seen = nil
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and seen == nil then
                -- Inside the open damage window: Ward is castable by
                -- can_play_spell here, and still not a proactive swift.
                seen = SpellsSwift.proactive_window_swifts("player2")
            end
            return nil
        end
        Combat.apply_damage("rd", 1, { source = "spell" }, function() end)
        State._decision_auto_resolver = nil
        assert.are.same({ "Drown in Oblivion" }, seen)
    end)

    it("Z6. the ACTIVE player's own proactive swift does not open a window at their own menu", function()
        board()
        activate("sm")
        give("player1", "Drown in Oblivion", 5)
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- R28-b: no window between activations", function()
    it("B1. the unit picker (action_select_unit) raises no window", function()
        board()
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_activate("player1")
        assert.are.equal("action_select_unit", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- R28-c: the active unit's resources are untouched", function()
    it("C1. no AP, no spell_played, no channel_played, no Spell Focus of the active owner", function()
        board()
        activate("sm")
        local act = State.current_activation
        local ap = act.ap
        act.spell_focus_active = true
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Drown in Oblivion" })
        assert.are.equal(ap, act.ap)
        assert.is_not_true(act.spell_played)
        assert.is_not_true(act.channel_played)
        assert.is_true(act.spell_focus_active)
        -- Full price: Spell Focus discounts only the active unit's owner.
        assert.are.equal(3, State.players.player2.echo)
    end)

    it("C2. the target walk runs at the CASTER's seat; Brutal Outburst lands on the active unit", function()
        board()
        activate("sm")
        local act = State.current_activation
        local hp = State.units.sm.health
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        assert.are.equal("action_select_spell_target", ptype())
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "sm" })
        assert.are.equal(hp - 2, State.units.sm.health)
        assert.are.equal(3, State.players.player2.echo)
        assert.is_not_true(act.spell_played)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", pending().player_key)
    end)

    it("C3. cancelling the target pick spends nothing and the menu follows", function()
        board()
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(5, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.hand, "Brutal Outburst"))
    end)

    it("C4. a cast that defeats the ACTIVE unit hands the turn off -- no menu for a dead unit", function()
        board()
        activate("sm")
        State.units.sm.health = 2
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        State.resolve_decision({ target_id = "sm" })
        assert.is_nil(State.units.sm)
        assert.is_nil(State.current_activation)
        -- Handed off: Blue's unit picker, not a dead menu and not an empty slot.
        assert.are.equal("action_select_unit", ptype())
        assert.are.equal("player2", pending().player_key)
    end)

    it(
        "C5. Soul Sacrifice is never the non-active caster's route (its bearer must be the caster's active unit)",
        function()
            board()
            activate("sm")
            assert.is_nil(Spells.soul_sacrifice_unit("player2", 2))
            give("player2", "Drown in Oblivion", 1)
            Phases._prompt_action()
            assert.are.equal("action_choose_action", ptype())
        end
    )

    it("C6. Catalyst still works: Blue's Accumulator within 6 inches of the active unit", function()
        board()
        card_unit("acc", "player2", { 3, 1, 0 }, ACCUMULATOR)
        Engagement.update()
        activate("sm")
        give("player2", "Enforce Balance", 1) -- costs 3, Catalyst brings it to 1
        give("player1", "Cabra Mauler")
        give("player1", "Cabra Mauler")
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("catalyst", ptype())
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ exhaust = true })
        assert.are.equal(0, State.players.player2.echo)
        assert.is_true(State.units.acc.exhausted)
        assert.is_true(contains(State.players.player2.discard, "Enforce Balance"))
    end)

    it("C7. the active player may counter it: the spell_play window opens at the ACTIVE seat", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player1", "Runefold Ward", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Drown in Oblivion" })
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", pending().player_key)
        assert.are.equal("spell_play", pending().context.window_type)
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- R28-d: the physical card drop answers the window", function()
    local function card_obj(guid)
        return {
            type = "Card",
            getGUID = function()
                return guid
            end,
            setPositionSmooth = function() end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
        }
    end

    it("D1. Blue drops the offered swift: it casts, and the captured card is the one discarded", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local saved_detect = Bridge.detect_zone_card
        local moved = {}
        local saved_move = Bridge.move_card_to_discard
        Bridge.detect_zone_card = function()
            return "Drown in Oblivion", "player2"
        end
        Bridge.move_card_to_discard = function(pk, guid)
            table.insert(moved, pk .. ":" .. tostring(guid))
        end
        local by_name = 0
        Bridge.discard_hand_card_by_name = function()
            by_name = by_name + 1
        end
        onObjectDrop("Blue", card_obj("g-drown"))
        Bridge.detect_zone_card = saved_detect
        Bridge.move_card_to_discard = saved_move
        assert.is_true(contains(State.players.player2.discard, "Drown in Oblivion"))
        assert.are.same({ "player2:g-drown" }, moved)
        assert.are.equal(0, by_name)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("D2. a card the ACTIVE player drops while Blue's window is up goes home; the window survives", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player1", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local saved_detect = Bridge.detect_zone_card
        Bridge.detect_zone_card = function()
            return "Drown in Oblivion", "player1"
        end
        onObjectDrop("Red", card_obj("g-red"))
        Bridge.detect_zone_card = saved_detect
        assert.are.equal("proactive_swift_window", ptype())
        assert.is_nil(Bridge._pending_spell_drop)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("D3. Blue drops a card the window did not offer: home, the window survives", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Ward of Valcaris")
        Phases._prompt_action()
        local saved_detect = Bridge.detect_zone_card
        Bridge.detect_zone_card = function()
            return "Ward of Valcaris", "player2"
        end
        onObjectDrop("Blue", card_obj("g-ward"))
        Bridge.detect_zone_card = saved_detect
        assert.are.equal("proactive_swift_window", ptype())
        assert.is_nil(Bridge._pending_spell_drop)
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("D4. a HUD-click cast (no drag) moves the physical card out of the caster's hand by name", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        local calls = {}
        Bridge.discard_hand_card_by_name = function(pk, name)
            table.insert(calls, pk .. ":" .. name)
        end
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Drown in Oblivion" })
        assert.are.same({ "player2:Drown in Oblivion" }, calls)
    end)

    it("D5. a dropped card whose cast is cancelled at the target pick flies home", function()
        board()
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        local saved_detect = Bridge.detect_zone_card
        local saved_home = Bridge.move_card_to_hand
        local homed = {}
        Bridge.detect_zone_card = function()
            return "Brutal Outburst", "player2"
        end
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(homed, pk .. ":" .. tostring(guid))
            return true
        end
        onObjectDrop("Blue", card_obj("g-bo"))
        assert.are.equal("action_select_spell_target", ptype())
        State.resolve_decision("cancel")
        Bridge.detect_zone_card = saved_detect
        Bridge.move_card_to_hand = saved_home
        assert.are.same({ "player2:g-bo" }, homed)
        assert.is_nil(Bridge._pending_spell_drop)
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- the renderer", function()
    local ui_calls
    local saved_set

    before_each(function()
        ui_calls = {}
        saved_set = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local function last(id, attr)
        local hit = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                hit = c
            end
        end
        return hit and hit.val or nil
    end

    it("R1. paints the prompt and the card panel at Blue with a Pass button; the sentence names no seat", function()
        board()
        activate("sm")
        local ok = UI_Decision.show({
            type = "proactive_swift_window",
            player_key = "player2",
            context = { unit_id = "sm", available_swifts = { "Drown in Oblivion", "Brutal Outburst" } },
        })
        assert.is_true(ok)
        local text = last("enginePromptText", "text")
        assert.is_truthy(text and text:find(RAIDER, 1, true), tostring(text))
        assert.is_truthy(text:find("2 available", 1, true), text)
        for _, seat in ipairs({ "Red", "Blue", "Player 1", "Player 2", "P1", "P2" }) do
            assert.is_falsy(text:find(seat, 1, true), "the sentence names a seat: " .. text)
        end
        assert.are.equal("Pass", last("enginePromptBtn2", "text"))
        assert.are.equal("true", last("enginePromptBtn2", "active"))
        assert.are.equal("Drown in Oblivion", UI_Decision._swift_reaction_slot(1))
        assert.are.equal("Brutal Outburst", UI_Decision._swift_reaction_slot(2))
    end)

    it("R2. the slot click and the HUD Pass resolve the window", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        onDecisionBtn2()
        assert.are.equal("action_choose_action", ptype())
        -- S79 F1 (R28-f): a Pass holds until the state changes -- change it.
        State.players.player2.echo = 6
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        UI_Decision.show(pending())
        onSwiftReactionBtn1Click(nil)
        assert.is_true(contains(State.players.player2.discard, "Drown in Oblivion"))
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- reload", function()
    it("L1. the type is class A in the census", function()
        assert.are.equal("A", Flow.CLASS.proactive_swift_window)
    end)

    it("L2. a reload while the window is up re-raises it from State (no abandoned notice)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        local rec = Flow.capture()
        assert.are.equal("A", rec.pending.class)
        -- The VM dies: closures and the slot are gone.
        State.pending_decision = nil
        State._decision_queue = {}
        Flow.load_record(rec)
        Flow.settle_logical()
        said = {}
        Flow.rehydrate_after_load()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", pending().player_key)
        for _, m in ipairs(said) do
            assert.is_falsy(m:find("abandoned", 1, true), m)
        end
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("L4. a reload during the window cast's target pick: nothing spent, the window is asked again", function()
        board()
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        assert.are.equal("action_select_spell_target", ptype())
        local rec = Flow.capture()
        State.pending_decision = nil
        State._decision_queue = {}
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        assert.are.equal(5, State.players.player2.echo)
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", pending().player_key)
    end)

    it("L3. a reload after the castable card left the hand lands on the menu, not a dead window", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local rec = Flow.capture()
        State.pending_decision = nil
        State.players.player2.hand = {}
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 R-28 -- the activation flags are the CASTER's activation's only", function()
    it("F1. a reactive swift answered by the non-active seat does not mark spell_played (Spell Strike)", function()
        board()
        activate("sm")
        local act = State.current_activation
        give("player2", "Ward of Valcaris", 5)
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                return { card_name = "Ward of Valcaris" }
            end
            return nil
        end
        Combat.apply_damage("rd", 1, { source = "spell" }, function() end)
        State._decision_auto_resolver = nil
        assert.is_true(contains(State.players.player2.discard, "Ward of Valcaris"))
        assert.is_not_true(act.spell_played)
    end)

    it("F2. the ACTIVE player's own cast still marks spell_played", function()
        board()
        activate("sm")
        give("player1", "Drown in Oblivion", 5)
        local r = Spells.play_spell("player1", "Drown in Oblivion", {})
        assert.is_true(r.valid)
        assert.is_true(State.current_activation.spell_played)
    end)
end)
