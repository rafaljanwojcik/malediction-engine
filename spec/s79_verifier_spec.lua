-- S79 independent verifier: examples for the mutations the S79 builder / F1 specs
-- left green (see the verifier report). One example per gap, named V<n>.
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

local ARTILLERIST = "Conclave Artillerist" -- Pinpoint 1, Spell Strike 1

local function said_any(pattern)
    for _, m in ipairs(said) do
        if m:find(pattern, 1, true) then
            return true
        end
    end
    return false
end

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

local function window_hooks()
    local log = {}
    return {
        on_pass = function()
            table.insert(log, "pass")
        end,
        on_cast = function()
            table.insert(log, "cast")
        end,
    },
        log
end

-- =========================================================================
describe("S79 verifier -- R28-f fingerprint terms the F1 spec did not move", function()
    it("V1. dash_available, dash_used and sm_free_used each move the fingerprint", function()
        board()
        activate("sm")
        local fp = SpellsSwift.quiet_point_fingerprint
        local base = fp()
        for _, k in ipairs({ "dash_available", "dash_used", "sm_free_used" }) do
            local was = State.current_activation[k]
            State.current_activation[k] = was ~= true
            assert.are_not.equal(base, fp(), k)
            State.current_activation[k] = was
            assert.are.equal(base, fp(), k)
        end
    end)

    it("V2. a unit entering play moves the fingerprint even at 0 health on the origin", function()
        board()
        activate("sm")
        local base = SpellsSwift.quiet_point_fingerprint()
        State.units.zz = { unit_id = "zz", owner = "player2", health = 0, position = { 0, 0, 0 } }
        assert.are_not.equal(base, SpellsSwift.quiet_point_fingerprint())
    end)

    it("V3. a sub-inch move moves the fingerprint", function()
        board()
        activate("sm")
        local base = SpellsSwift.quiet_point_fingerprint()
        State.units.rd.position = { 14.5, 1, 14 }
        assert.are_not.equal(base, SpellsSwift.quiet_point_fingerprint())
    end)
end)

-- =========================================================================
describe("S79 verifier -- R28-f: every Pass path records the memo", function()
    it("V4. a not-offered answer is a recorded Pass: a no-op re-raise does not re-ask", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Ward of Valcaris")
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Ward of Valcaris" })
        assert.are.equal("action_choose_action", ptype())
        State.resolve_decision("bogus")
        assert.are.equal("action_choose_action", ptype())
    end)

    it("V5. a refused window render is a recorded Pass: a no-op re-raise does not re-ask", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        local refused = 0
        State._on_pending_decision = function(d)
            if d.type == "proactive_swift_window" and refused == 0 then
                refused = 1
                if State.pending_decision == d then
                    State.clear_pending_decision()
                end
                if d.on_refused and not d._resolved and not d._refused then
                    d._refused = true
                    d.on_refused(d)
                end
                State._drain_decision_queue()
            end
        end
        Phases._prompt_action()
        State._on_pending_decision = nil
        assert.are.equal(1, refused)
        assert.are.equal("action_choose_action", ptype())
        State.resolve_decision("bogus")
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 verifier -- R28-c / SS-a: per-seat flags", function()
    it("V6. the active player's own proactive swift does not cost them their channel", function()
        board()
        activate("sm")
        give("player1", "Drown in Oblivion", 10)
        give("player1", "Shatter")
        assert.is_true(Spells.play_spell("player1", "Drown in Oblivion", {}).valid)
        assert.is_not_true(State.current_activation.channel_played)
        assert.is_true(Spells.can_play_spell("player1", "Shatter").valid)
    end)

    it("V7. the other seat's later cast does not wipe the active seat's Spell Strike mark", function()
        card_unit("art", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
        Engagement.update()
        activate("art")
        local before = Combat.effective_stat("art", "pow_mod")
        give("player1", "Drown in Oblivion", 5)
        assert.is_true(Spells.play_spell("player1", "Drown in Oblivion", {}).valid)
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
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
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
    end)

    it("V8. quicken_holds is false with no activation in progress", function()
        State.current_activation = nil
        assert.is_false(Spells.quicken_holds("player2", Spells.DEFINITIONS["Consume Carcass"]))
        assert.is_false(Spells.quicken_holds("player2", Spells.DEFINITIONS["Ravenous Swarm"]))
    end)
end)

-- =========================================================================
describe("S79 verifier -- window membership and gates", function()
    it("V9. Death Undone is offered once a Blue ally was defeated this activation, and returns it", function()
        board()
        activate("sm")
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player2" })
        table.insert(State.players.player2.discard, RAIDER)
        give("player2", "Death Undone", 5)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.same({ "Death Undone" }, pending().context.available_swifts)
        State.resolve_decision({ card_name = "Death Undone" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ card_name = RAIDER })
        assert.is_true(contains(State.players.player2.hand, RAIDER))
        assert.are.equal(3, State.players.player2.echo)
    end)

    it("V10. no window while a reaction window is open (R-9), even with no resolution frame", function()
        board()
        activate("sm")
        give("player2", "Ward of Valcaris", 5)
        give("player2", "Drown in Oblivion")
        local raised, depth = nil, nil
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and raised == nil then
                depth = ResolutionStack.depth()
                local hooks = window_hooks()
                local saved = State.pending_decision
                raised = SpellsSwift.offer_proactive_window("player1", "sm", hooks)
                State.pending_decision = saved
            end
            return nil
        end
        Combat.apply_damage("rd", 1, { source = "spell" }, function() end)
        State._decision_auto_resolver = nil
        assert.are.equal(0, depth)
        assert.is_false(raised)
    end)

    it("V11. no window once the game has ended", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        State.game_result = { winner = "player1" }
        assert.is_false(SpellsSwift.offer_proactive_window("player1", "sm", window_hooks()))
        State.game_result = nil
        assert.is_true(SpellsSwift.offer_proactive_window("player1", "sm", window_hooks()))
    end)

    it("V12. raising the window clears the active unit's target buttons", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        local cleared = 0
        local saved = Bridge.clear_unit_buttons
        Bridge.clear_unit_buttons = function()
            cleared = cleared + 1
        end
        local ok = SpellsSwift.offer_proactive_window("player1", "sm", window_hooks())
        Bridge.clear_unit_buttons = saved
        assert.is_true(ok)
        assert.are.equal(1, cleared)
    end)
end)

-- =========================================================================
describe("S79 verifier -- the drop door's messages and paths", function()
    local function window_up(extra)
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        if extra then
            extra()
        end
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
    end

    it("V13. the active seat's own card, homed: 'returned to your hand'; not homed: 'Return the card'", function()
        window_up(function()
            give("player1", "Brutal Outburst", 5)
        end)
        Bridge.detect_zone_card = function()
            return "Brutal Outburst", "player1"
        end
        Bridge._card_owners = { ["g-red"] = "player1" }
        Bridge.move_card_to_hand = function()
            return true
        end
        onObjectDrop("Red", card_obj("g-red"))
        assert.is_true(said_any("The card was returned to your hand."))
        assert.is_false(said_any("Return the card to your hand."))
        said = {}
        Bridge._card_owners = {}
        onObjectDrop("Red", card_obj("g-red"))
        -- S193 review R-H6: the line no longer names a swift.
        assert.is_true(said_any("Wait — the other player is still deciding. Return the card to your hand."))
        assert.is_false(said_any("returned"))
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("V14. a not-offered card, homed: 'returned to its owner's hand'; not homed: 'return it to your hand'", function()
        window_up(function()
            give("player2", "Ward of Valcaris")
        end)
        Bridge.detect_zone_card = function()
            return "Ward of Valcaris", "player2"
        end
        Bridge._card_owners = { ["g-ward"] = "player2" }
        Bridge.move_card_to_hand = function()
            return true
        end
        onObjectDrop("Blue", card_obj("g-ward"))
        assert.is_true(said_any("it was returned to its owner's hand."))
        said = {}
        Bridge._card_owners = {}
        onObjectDrop("Blue", card_obj("g-ward"))
        assert.is_true(said_any("That card cannot be cast in this window — return it to your hand."))
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("V15. an unidentifiable card is diagnosed, not answered with the 'Wait' line", function()
        window_up()
        Bridge.detect_zone_card = function()
            return nil, nil
        end
        onObjectDrop("Blue", card_obj("g-unknown"))
        assert.is_false(said_any("Wait —"))
        assert.is_false(said_any("cannot be cast in this window"))
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("V16. a dropped non-unit object while the window is up is left alone, silently", function()
        window_up()
        local moved = false
        local obj = {
            type = "Generic",
            getGUID = function()
                return "guid_not_a_unit"
            end,
            setPositionSmooth = function()
                moved = true
            end,
            getPosition = function()
                return { x = 5, y = 1, z = 5 }
            end,
        }
        onObjectDrop("Red", obj)
        assert.is_false(moved)
        assert.is_false(said_any("Waiting for the opponent"))
        assert.are.equal("proactive_swift_window", ptype())
    end)
end)

-- =========================================================================
describe("S79 verifier -- EB-a details", function()
    local function eb_board()
        board()
        activate("sm")
        give("player2", "Enforce Balance", 5)
        State.players.player1.hand = { "Shatter", "Cabra Mauler", "Second Wind" }
    end

    it("V17. the prompt counts down and labels each entry with its card", function()
        eb_board()
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("enforce_balance_discard", ptype())
        -- EB-b (S79): 3 - 0 (Blue's hand without the cast card); was 2 / 1.
        assert.are.equal(3, pending().context.remaining)
        for _, e in ipairs(pending().context.entries) do
            assert.are.equal(e.name, e.label)
        end
        State.resolve_decision({ card_name = "Shatter" })
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal(2, pending().context.remaining)
    end)

    it("V18. each discard fires on_card_discarded for the OPPONENT's seat", function()
        eb_board()
        local seen = {}
        Events.on("on_card_discarded", function(data)
            if data.source == "enforce_balance" then
                table.insert(seen, data.player_key .. ":" .. data.card_name)
            end
        end, { source_id = "s79_verifier_spy" })
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        State.resolve_decision({ card_name = "Shatter" })
        State.resolve_decision({ card_name = "Second Wind" })
        -- EB-b (S79): the third card goes too (Blue counts 0), unprompted.
        assert.are.same({ "player1:Shatter", "player1:Second Wind", "player1:Cabra Mauler" }, seen)
    end)

    it("V19. a displacing raise settles the open discard with the first sorted card", function()
        eb_board()
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("enforce_balance_discard", ptype())
        State.set_pending_decision({
            type = "hammerhafts_heritage_draw",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        assert.is_false(contains(State.players.player1.hand, "Cabra Mauler"))
        assert.is_true(contains(State.players.player1.discard, "Cabra Mauler"))
    end)

    it("V20. the resolver driven bare (no completion) never prompts", function()
        board()
        activate("sm")
        State.players.player2.hand = { "Enforce Balance" }
        State.players.player1.hand = { "Shatter", "Cabra Mauler", "Second Wind" }
        State.pending_decision = nil
        SpellsSwift._swift_resolvers["enforce_balance"](Spells.DEFINITIONS["Enforce Balance"], {}, "player2", nil, nil)
        assert.is_nil(State.pending_decision)
        -- EB-b (S79): the Enforce Balance in Blue's hand is the cast card and is
        -- left out -- Blue counts 0, so all three go (was { "Shatter" }).
        assert.are.same({}, State.players.player1.hand)
    end)
    it("V21. the rendered discard panel answers a slot click (its type is registered for card picks)", function()
        eb_board()
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("enforce_balance_discard", ptype())
        assert.is_true(UI_Decision.show(pending()))
        onSwiftReactionBtn2Click()
        assert.is_false(contains(State.players.player1.hand, "Second Wind"))
        assert.is_true(contains(State.players.player1.discard, "Second Wind"))
    end)
end)

describe("S79 verifier -- the window renderer's title", function()
    it("V22. the card panel is titled SWIFT SPELL, not the reaction title", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local title = nil
        local saved = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if id == "engineSwiftReactionTitle" and attr == "text" then
                title = val
            end
        end
        local ok = UI_Decision.show(pending())
        _G.UI.setAttribute = saved
        assert.is_true(ok)
        assert.are.equal("SWIFT SPELL", title)
    end)
end)
