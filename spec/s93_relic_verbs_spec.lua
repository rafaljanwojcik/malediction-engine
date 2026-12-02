-- S93 (Stage 3 M6, stage 2): the relic actives and Runefold Acquisition get
-- an engine verb on the action menu (ruling M6-ctl-1: ONE door for a seat and
-- the bot).
--
--   { action = "relic", relic_button = <button_id> }  -- a button id from the
--       menu context's `available_active_relics` (ActiveRelics.get_available:
--       fang_melee | fang_ranged | spelleater | everkeep). Dispatches exactly
--       as the HUD button did: Phases._prompt_relic_attack_target /
--       _prompt_relic_spell_pick / _prompt_relic_swap.
--   { action = "legacy", legacy_name = "Runefold Acquisition" } -- an entry
--       of `available_legacies` (Legacies.get_available_actions) ->
--       Phases._prompt_runefold_pick.
--
-- Both are looked up in the LIVE list at answer time (a composed or stale
-- answer is refused: amber line, the menu again, bounded by the shared
-- unrecognised-answer streak -- never a throw). Both dispatch BEFORE the
-- Frenzied and Single Minded gates, as the HUD button did (it never reached
-- `_action_execute` at all). The HUD handlers onRelicBtnNClick /
-- onLegacyBtnNClick now resolve the menu with these verbs: one path.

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
require("effects.active_relics")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local CHANNEL = "Writhing Pain"

local said
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function relic_ids()
    local out = {}
    for _, e in ipairs(State.pending_decision.context.available_active_relics or {}) do
        out[e.button_id] = e
    end
    return out
end

local function said_has(fragment)
    for _, m in ipairs(said) do
        if m:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.hot_seat = true
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_relic_display_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S93 M6-ctl-1 -- the relic verb dispatches as the HUD button did", function()
    it("spelleater -> action_use_spelleater, and the pick heals 5 (the real Actions door)", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Spelleater Mask"))
        State.players.player1.hand = { CHANNEL }
        activate(m)
        Phases._prompt_action()
        assert.is_table(relic_ids().spelleater, "fixture: the button is offered")
        State.resolve_decision({ action = "relic", relic_button = "spelleater" })
        local d = State.pending_decision
        assert.are.equal("action_use_spelleater", d and d.type)
        assert.are.same({ CHANNEL }, d.context.valid_spells)
        State.resolve_decision({ spell_name = CHANNEL })
        assert.is_true(State.current_activation.spelleater_used)
        assert.are.equal(math.min(3 + 5, State.units[m].max_health), State.units[m].health)
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)

    it("fang_melee -> action_use_fang with attack_type melee and the engine's own targets", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Fang of the Damned"))
        activate(m)
        Phases._prompt_action()
        assert.is_table(relic_ids().fang_melee, "fixture: Fang (melee) is offered")
        State.resolve_decision({ action = "relic", relic_button = "fang_melee" })
        local d = State.pending_decision
        assert.are.equal("action_use_fang", d and d.type)
        assert.are.equal("melee", d.context.attack_type)
        assert.are.equal("Fang of the Damned", d.context.relic_name)
        assert.are.equal("foe", d.context.valid_targets[1].unit_id)
    end)

    it("everkeep -> everkeep_reliquary offering a COPY of the display", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Everkeep Reliquary"))
        State.relic_display = { "Reaper's Edge", "Veilpiercer" }
        activate(m)
        Phases._prompt_action()
        assert.is_table(relic_ids().everkeep, "fixture: Everkeep is offered")
        State.resolve_decision({ action = "relic", relic_button = "everkeep" })
        local d = State.pending_decision
        assert.are.equal("everkeep_reliquary", d and d.type)
        assert.are.same({ "Reaper's Edge", "Veilpiercer" }, d.context.available_relics)
    end)

    it("an UNAVAILABLE button is refused: amber line, the menu again, nothing spent", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        activate(m)
        Phases._prompt_action()
        local first = State.pending_decision
        State.resolve_decision({ action = "relic", relic_button = "fang_melee" })
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are_not.equal(first, State.pending_decision)
        assert.is_true(said_has("not available"), "the refusal names itself")
        assert.are.equal(3, State.units[m].health)
        assert.is_false(State.current_activation.fang_used == true)
    end)

    it("a relic the unit has but cannot use NOW (Fang at 3 HP) is refused the same way", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Fang of the Damned"))
        activate(m)
        Phases._prompt_action()
        assert.is_nil(relic_ids().fang_melee, "fixture: the engine does not offer it")
        State.resolve_decision({ action = "relic", relic_button = "fang_melee" })
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are.equal(3, State.units[m].health)
    end)

    it("a resent refused verb is BOUNDED: after the streak cap no prompt is up and the give-up is signalled", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        activate(m)
        Phases._prompt_action()
        local gave = State._decision_gave_up_count or 0
        for _ = 1, 10 do
            if not (State.pending_decision and State.pending_decision.type == "action_choose_action") then
                break
            end
            State.resolve_decision({ action = "relic", relic_button = "nope" })
        end
        assert.is_nil(State.pending_decision)
        assert.are.equal(gave + 1, State._decision_gave_up_count or 0)
    end)

    it("dispatches BEFORE the Single Minded gate, as the HUD button did", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Spelleater Mask"))
        State.players.player1.hand = { CHANNEL }
        activate(m)
        State.current_activation.single_minded = true
        State.current_activation.sm_choice = "move"
        Phases._prompt_action()
        State.resolve_decision({ action = "relic", relic_button = "spelleater" })
        assert.are.equal("action_use_spelleater", State.pending_decision.type)
        assert.is_false(said_has("Single Minded"))
    end)

    it("dispatches BEFORE the Frenzied gate, as the HUD button did", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Spelleater Mask"))
        State.players.player1.hand = { CHANNEL }
        activate(m)
        stub(Actions, "frenzied_charge_required", function()
            return true
        end)
        Phases._prompt_action()
        State.resolve_decision({ action = "relic", relic_button = "spelleater" })
        assert.are.equal("action_use_spelleater", State.pending_decision.type)
        assert.is_false(said_has("Frenzied"))
    end)
end)

-- =========================================================================
describe("S93 M6-ctl-1 -- the legacy verb (Runefold Acquisition)", function()
    local function seed_runefold(discard)
        Legacies.register("player1", "Runefold Acquisition")
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        activate(m)
        for _, c in ipairs(discard) do
            table.insert(State.players.player1.discard, c)
        end
        State.players.player1.echo = 20
        return m
    end

    it("legacy Runefold Acquisition -> runefold_pick listing the castable discard spells", function()
        seed_runefold({ "Twin Flames" })
        Phases._prompt_action()
        assert.are.equal(1, #State.pending_decision.context.available_legacies)
        State.resolve_decision({ action = "legacy", legacy_name = "Runefold Acquisition" })
        local d = State.pending_decision
        assert.are.equal("runefold_pick", d and d.type)
        assert.are.equal("Twin Flames", d.context.entries[1].name)
    end)

    it("a legacy NAME the menu does not offer is refused even while Runefold is up", function()
        seed_runefold({ "Twin Flames" })
        Phases._prompt_action()
        assert.are.equal(1, #State.pending_decision.context.available_legacies, "fixture: Runefold is offered")
        State.resolve_decision({ action = "legacy", legacy_name = "Ark's Vision" })
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.is_true(said_has("not available"))
    end)

    it("an unknown or unavailable legacy is refused: the menu again", function()
        seed_runefold({})
        Phases._prompt_action()
        assert.are.equal(0, #State.pending_decision.context.available_legacies, "fixture: nothing castable")
        State.resolve_decision({ action = "legacy", legacy_name = "Runefold Acquisition" })
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.is_true(said_has("not available"))
    end)

    it("RULE CHECK: Runefold has no per-activation cap -- it stays armed; only the one-channel gate refuses", function()
        -- "whenever you could normally play that spell": the printed rule has
        -- no per-activation cap, so `_runefold_available` staying set is
        -- correct; the normal spell gates (one channel per activation) bound it.
        seed_runefold({ "Twin Flames", "Writhing Pain" })
        assert.is_true(Legacies.can_play_runefold("player1", "Twin Flames"))
        State.current_activation.channel_played = true
        assert.is_false((Legacies.can_play_runefold("player1", "Writhing Pain")))
        assert.is_true(State.current_activation._runefold_available)
    end)
end)

-- =========================================================================
describe("S93 M6-ctl-1 -- the HUD buttons now go through the same verb", function()
    it("onRelicBtn1Click resolves the menu with { action = 'relic', relic_button } (one path)", function()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Spelleater Mask"))
        State.players.player1.hand = { CHANNEL }
        activate(m)
        Phases._prompt_action()
        UI_Decision.show(State.pending_decision)
        local seen = {}
        local real = Phases._action_execute
        stub(Phases, "_action_execute", function(choice)
            table.insert(seen, choice)
            return real(choice)
        end)
        onRelicBtn1Click(nil)
        assert.are.equal(1, #seen)
        assert.are.same({ action = "relic", relic_button = "spelleater" }, seen[1])
        assert.are.equal("action_use_spelleater", State.pending_decision.type)
    end)

    it("onLegacyBtn1Click resolves the menu with { action = 'legacy', legacy_name } (one path)", function()
        Legacies.register("player1", "Runefold Acquisition")
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        activate(m)
        table.insert(State.players.player1.discard, "Twin Flames")
        State.players.player1.echo = 20
        Phases._prompt_action()
        UI_Decision.show(State.pending_decision)
        local seen = {}
        local real = Phases._action_execute
        stub(Phases, "_action_execute", function(choice)
            table.insert(seen, choice)
            return real(choice)
        end)
        onLegacyBtn1Click(nil)
        assert.are.equal(1, #seen)
        assert.are.same({ action = "legacy", legacy_name = "Runefold Acquisition" }, seen[1])
        assert.are.equal("runefold_pick", State.pending_decision.type)
    end)
end)

-- =========================================================================
-- M6 final fix round (verifier V22): the LIVE lookup itself. The refusal
-- examples above use a unit whose live list is EMPTY, so any comparison --
-- even "always match" -- refuses them. Here the list is NOT empty (Fang of
-- the Damned is offered as fang_melee) and the verb names another id.
describe("S93 M6-ctl-1 -- the relic verb matches the NAMED button in a non-empty live list", function()
    local function fang_unit()
        local m = card_unit("m", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        assert(EffectRegistry.equip_attachment(m, "Fang of the Damned"))
        activate(m)
        Phases._prompt_action()
        local ids = relic_ids()
        assert.is_table(ids.fang_melee, "fixture: Fang (melee) is offered")
        assert.is_nil(ids.fang_ranged, "fixture: Fang (ranged) is not")
        assert.is_nil(ids.spelleater, "fixture: no Spelleater")
        return m
    end

    it("an id the live list does not hold is refused while another relic IS available", function()
        local m = fang_unit()
        local hp = State.units[m].health
        local first = State.pending_decision
        State.resolve_decision({ action = "relic", relic_button = "fang_ranged" })
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type, "the menu again, no relic prompt")
        assert.are_not.equal(first, d, "re-raised")
        assert.is_true(said_has("not available"), "the amber refusal")
        assert.is_false(State.current_activation.fang_used == true)
        assert.are.equal(hp, State.units[m].health, "nothing spent")
        -- A wholly foreign id, too.
        State.resolve_decision({ action = "relic", relic_button = "spelleater" })
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)

    it("positive control: the offered id opens the Fang prompt", function()
        fang_unit()
        State.resolve_decision({ action = "relic", relic_button = "fang_melee" })
        local d = State.pending_decision
        assert.are.equal("action_use_fang", d and d.type)
        assert.are.equal("melee", d.context.attack_type)
    end)
end)
