-- S93 (Stage 3 milestone 6, stage 3): the engine's silent picks for a bot
-- seat ask a bot chooser hook (ruling M6-ctl-2, the M5 `bot_would_pick`
-- shape): Essence Burst's target (Legacies.bot_essence_target), Enforce
-- Balance's discard (SpellsSwift.bot_enforce_discard) and a bot side's
-- section 14.4 trigger order (Events.bot_trigger_order). A hook that is absent,
-- throws or answers something the engine did not offer keeps today's sorted
-- default; an UNDRIVEN bot seat (State.bot_answers false) keeps it too; Easy
-- keeps it (M6-own-2). Same frame, no prompt.
--
-- Every fixture is a REAL CARD_DB row. Each example names what it catches.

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
require("effects.convoke")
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

local RAIDER = "Boneclaw Raider" -- 12 HP
local REVALIS = "Revalis Penitent" -- 9 HP: Bestow Regeneration 2, Decaying 2, Noxious Fumes 2
local SHIELDMAGE = "Akhenzan Shieldmage"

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

local function contains(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

before_each(function()
    _tts_mock.snapshot()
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
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    State.set_bot_driving(true)
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
-- E. Essence Burst
-- =========================================================================

---The bot (player1) holds Essence Burst; its healed ally a1 is engaged with
---e1 (sorted first) and e2. Fires the real on_spell_resolved handler inline.
local function burst(e1_hp, e2_hp, cost)
    Legacies._register_essence_burst("player1")
    card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 5)
    card_unit("e1", "player2", { 1.6, 1, 0 }, RAIDER, e1_hp)
    card_unit("e2", "player2", { -1.6, 1, 0 }, RAIDER, e2_hp)
    Engagement.update()
    assert.is_true(Engagement.is_engaged_with("a1", "e1"), "fixture")
    assert.is_true(Engagement.is_engaged_with("a1", "e2"), "fixture")
    Events.fire("on_spell_resolved", {
        player_key = "player1",
        card_name = "Healing Light",
        spell_cost = cost or 2,
        healed_ids = { "a1" },
    })
end

describe("S93 E -- Essence Burst: the bot strikes the kill, then the lowest health", function()
    it("E1. Normal: the kill (e2 at 2 HP) over the sorted-first e1", function()
        burst(12, 2, 2)
        -- catches: the engine still striking candidates()[1] for a bot
        assert.are.equal(12, State.units.e1.health)
        assert.is_true(State.units.e2 == nil or State.units.e2.health <= 0)
        assert.are.equal(1, Bot._answer_counts.m6_essence_diff)
    end)

    it("E2. no kill: the lowest health", function()
        burst(9, 6, 2)
        -- catches: an ordering by id or by highest health
        assert.are.equal(9, State.units.e1.health)
        assert.are.equal(4, State.units.e2.health)
    end)

    it("E3. the hook agreeing with the default is not counted as a change", function()
        burst(3, 9, 2)
        assert.are.equal(1, State.units.e1.health)
        assert.is_nil(Bot._answer_counts.m6_essence_diff)
    end)

    it("E4. Easy keeps the first sorted enemy (M6-own-2)", function()
        Bot.set_level("player1", "easy")
        burst(12, 2, 2)
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(2, State.units.e2.health)
    end)

    it("E5. an undriven bot seat keeps the first sorted enemy", function()
        State.set_bot_driving(false)
        burst(12, 2, 2)
        -- catches: the hook asked without State.bot_answers
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E6. a hook that throws, or names a unit not offered, keeps the default", function()
        stub(Legacies, "bot_essence_target", function()
            error("boom")
        end)
        burst(12, 2, 2)
        assert.are.equal(10, State.units.e1.health)
    end)

    it("E7. a hook naming an id outside the eligible list keeps the default", function()
        stub(Legacies, "bot_essence_target", function()
            return "a1"
        end)
        burst(12, 2, 2)
        -- catches: the hook's answer not validated against the eligible list
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(5, State.units.a1.health)
    end)

    it("E9. a kill means the damage that LANDS: Resistance saves e1, so e2 is the kill", function()
        Legacies._register_essence_burst("player1")
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER, 5)
        -- e1 sorts first and ties e2 on health, but Resistance 1 turns the 2 into 1
        card_unit("e1", "player2", { 1.6, 1, 0 }, "Stitched Corpse", 2)
        card_unit("e2", "player2", { -1.6, 1, 0 }, RAIDER, 2)
        Engagement.update()
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Healing Light",
            spell_cost = 2,
            healed_ids = { "a1" },
        })
        -- catches: the kill read off the printed cost (both read as kills, e1 by id)
        assert.are.equal(2, State.units.e1.health)
        assert.is_true(State.units.e2 == nil or State.units.e2.health <= 0)
    end)

    it("E8. a HUMAN Ihreniv seat is still asked (no hook)", function()
        State.bot_players = {}
        burst(12, 2, 2)
        assert.are.equal("essence_burst", ptype())
    end)
end)

-- =========================================================================
-- B. Enforce Balance
-- =========================================================================

---The bot (player1) active with a Raider; the human (player2) casts Enforce
---Balance from its window, keeping two cards in hand, so the bot discards
---down to two.
local function eb_board(bot_hand, echo)
    card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    local r = Actions.begin_activation("sm")
    assert(r and r.valid, "activation refused")
    State.players.player2.hand = { "Enforce Balance", "Shatter", "Shatter" }
    State.players.player2.echo = 5
    State.players.player1.hand = bot_hand
    State.players.player1.echo = echo or 4
    stub(Phases, "_prompt_action", Phases._prompt_action)
    Phases._prompt_action()
    State.resolve_decision({ card_name = "Enforce Balance" })
end

local HAND = { "Rites of Might", "Second Wind", "Momentum Weaver", "Cursehost Boar", "Healing Light" }

describe("S93 B -- Enforce Balance: the bot discards its least valuable cards", function()
    it("B1. Normal: the dead spells, then the unaffordable unit; it keeps the deployable unit and the heal", function()
        local hand = {}
        for _, c in ipairs(HAND) do
            hand[#hand + 1] = c
        end
        eb_board(hand)
        table.sort(State.players.player1.hand)
        -- catches: the alphabetical first card each time (Cursehost Boar, Healing Light, ...)
        assert.are.same({ "Cursehost Boar", "Healing Light" }, State.players.player1.hand)
        assert.is_true(contains(State.players.player1.discard, "Momentum Weaver"))
        assert.is_true((Bot._answer_counts.m6_enforce_diff or 0) >= 1)
    end)

    it("B2. Easy keeps the old alphabetical discard", function()
        Bot.set_level("player1", "easy")
        local hand = {}
        for _, c in ipairs(HAND) do
            hand[#hand + 1] = c
        end
        eb_board(hand)
        table.sort(State.players.player1.hand)
        assert.are.same({ "Rites of Might", "Second Wind" }, State.players.player1.hand)
    end)

    it("B3. unaffordable dearest goes first; affordable cards stay", function()
        -- 2 echo: Momentum Weaver (6) and Cabra Mauler (4) are unaffordable
        local hand = { "Momentum Weaver", "Cabra Mauler", "Cursehost Boar", "Healing Light" }
        eb_board(hand, 2)
        table.sort(State.players.player1.hand)
        -- catches: the unaffordable tier missing or sorted cheapest-first
        assert.are.same({ "Cursehost Boar", "Healing Light" }, State.players.player1.hand)
    end)

    it("B4. an attachment WITH a carrier is a live card: the cheaper non-unit goes, by name", function()
        local hand = { "Horned Helmet", "Cursehost Boar", "Healing Light" }
        eb_board(hand, 4)
        table.sort(State.players.player1.hand)
        -- one discard (caster keeps 2): Healing Light and Horned Helmet both
        -- cost 2 and are not units; the deployable Boar is kept
        -- catches: an attachment read as dead while 'sm' could wear it
        assert.are.same({ "Cursehost Boar", "Horned Helmet" }, State.players.player1.hand)
    end)

    it("B5. an undriven bot seat keeps the old alphabetical discard", function()
        State.set_bot_driving(false)
        local hand = {}
        for _, c in ipairs(HAND) do
            hand[#hand + 1] = c
        end
        eb_board(hand)
        table.sort(State.players.player1.hand)
        assert.are.same({ "Rites of Might", "Second Wind" }, State.players.player1.hand)
    end)

    it("B6. a hook naming a card not held keeps the default", function()
        stub(SpellsSwift, "bot_enforce_discard", function()
            return "Not In Hand"
        end)
        local hand = {}
        for _, c in ipairs(HAND) do
            hand[#hand + 1] = c
        end
        eb_board(hand)
        table.sort(State.players.player1.hand)
        assert.are.same({ "Rites of Might", "Second Wind" }, State.players.player1.hand)
    end)

    it("B7. the ranking itself (pure): dead < unaffordable (dearest first) < affordable < deployable unit", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        State.players.player1.echo = 4
        local order = Bot._M6S3.discard_order("player1", {
            "Cursehost Boar",
            "Healing Light",
            "Momentum Weaver",
            "Rites of Might",
            "Cabra Mauler",
        })
        -- catches: any tier swapped
        assert.are.same(
            { "Rites of Might", "Momentum Weaver", "Healing Light", "Cursehost Boar", "Cabra Mauler" },
            order
        )
        -- two unaffordable cards (2 echo): the dearest goes first
        State.players.player1.echo = 2
        order = Bot._M6S3.discard_order("player1", { "Cabra Mauler", "Momentum Weaver" })
        -- catches: the unaffordable tier sorted cheapest-first
        assert.are.same({ "Momentum Weaver", "Cabra Mauler" }, order)
        -- a reaction-only swift (Retribution, 3) is NOT dead: the reaction
        -- chooser plays it, though Bot.spell_exclusion rules it out of casts
        State.players.player1.echo = 4
        assert.is_not_nil(Bot.spell_exclusion("Retribution"), "fixture")
        order = Bot._M6S3.discard_order("player1", { "Retribution", "Rites of Might" })
        -- catches: every spell_exclusion card read as dead
        assert.are.same({ "Rites of Might", "Retribution" }, order)
    end)

    it("B9. an attachment the engine reports DEAD (G24) is dead even with a carrier", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        State.players.player1.echo = 4
        local real = EffectRegistry.attachment_implementation
        stub(EffectRegistry, "attachment_implementation", function(name)
            if name == "Horned Helmet" then
                return { dead = true, missing = { "Knockback", "Power" }, granted = {} }
            end
            return real(name)
        end)
        local order = Bot._M6S3.discard_order("player1", { "Healing Light", "Horned Helmet" })
        -- catches: G24's attachment_implementation(name).dead not honoured
        assert.are.same({ "Horned Helmet", "Healing Light" }, order)
    end)

    it("B8. no unit on the board: an attachment is dead", function()
        State.players.player1.echo = 4
        local order = Bot._M6S3.discard_order("player1", { "Healing Light", "Horned Helmet" })
        -- catches: the no-carrier rule missing
        assert.are.same({ "Horned Helmet", "Healing Light" }, order)
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        order = Bot._M6S3.discard_order("player1", { "Healing Light", "Horned Helmet" })
        -- with a carrier, both affordable non-units: the cheaper first, then by name
        assert.are.same({ "Healing Light", "Horned Helmet" }, order)
    end)
end)

-- =========================================================================
-- T. Trigger order (section 14.4) for a bot side
-- =========================================================================

---Two real Revalis Penitents (the bot's): rv2's Bestow Regeneration heals
---rv1 when rv1 activates, and rv1's own Decaying deals it 2.
local function revalis(rv1_hp, rv2_first)
    if rv2_first then
        -- registered first, so its Bestow Regeneration sorts BEFORE Decaying
        card_unit("rv2", "player1", { 4, 1, 0 }, REVALIS)
    end
    card_unit("rv1", "player1", { 0, 1, 0 }, REVALIS, rv1_hp)
    if not rv2_first then
        card_unit("rv2", "player1", { 4, 1, 0 }, REVALIS)
    end
    card_unit("far", "player2", { 14, 1, 14 }, RAIDER)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    stub(Phases, "_prompt_action", function() end)
    stub(Phases, "_action_after_activation", function() end)
    local orders = {}
    local real = Events._choose_concurrent_order
    stub(Events, "_choose_concurrent_order", function(ev, triggers, on_ordered)
        local labels = {}
        for _, t in ipairs(triggers) do
            labels[#labels + 1] = t.label
        end
        orders[#orders + 1] = labels
        return real(ev, triggers, on_ordered)
    end)
    Phases._action_activate("player1", "rv1")
    return orders
end

describe("S93 T -- a bot side's trigger order", function()
    it("T1. lethal Decaying goes LAST: the heal lands first and rv1 lives (Normal)", function()
        revalis(2)
        -- catches: the sorted order kept for a driven bot side (Decaying first kills rv1)
        assert.is_not_nil(State.units.rv1)
        assert.are.equal(2, State.units.rv1.health)
        assert.are.equal(1, Bot._answer_counts.m6_order_diff)
    end)

    it("T2. non-lethal Decaying goes BEFORE the heal so the heal is not wasted", function()
        -- rv2 registered first: the sorted order is heal first (8 -> 9 cap -> 7)
        revalis(8, true)
        -- harm first: 8 -> 6 -> 8
        -- catches: the sorted order kept, or 'harm last' applied when not lethal
        assert.are.equal(8, State.units.rv1.health)
        assert.are.equal(1, Bot._answer_counts.m6_order_diff)
    end)

    it("T2b. the same board under Easy keeps the wasteful sorted order (7)", function()
        Bot.set_level("player1", "easy")
        revalis(8, true)
        assert.are.equal(7, State.units.rv1.health)
    end)

    it("T2c. when the sorted order is already harm-first nothing is reordered", function()
        revalis(8)
        assert.are.equal(8, State.units.rv1.health)
        assert.is_nil(Bot._answer_counts.m6_order_diff)
    end)

    it("T3. Easy keeps the sorted order", function()
        Bot.set_level("player1", "easy")
        local ref = revalis(8)
        assert.is_true(#ref >= 1, "fixture: an order step was reached")
        assert.is_nil(Bot._answer_counts.m6_order_diff)
    end)

    it("T4. an undriven bot side keeps the sorted order", function()
        State.set_bot_driving(false)
        revalis(8, true)
        -- catches: the hook asked without State.bot_answers (it would reorder: 8)
        assert.are.equal(7, State.units.rv1.health)
        assert.is_nil(Bot._answer_counts.m6_order_diff)
    end)

    it("T5. a hook answering a non-permutation keeps the sorted order", function()
        local asked = 0
        stub(Events, "bot_trigger_order", function(_owner, _ev, entries)
            asked = asked + 1
            local keys = {}
            for i = 1, #entries do
                keys[i] = entries[1].key -- the right length, one key repeated
            end
            return keys
        end)
        revalis(8)
        assert.is_true(asked >= 1, "the hook was asked")
        -- catches: a repeated key accepted (its work would run twice)
        assert.are.equal(8, State.units.rv1.health)
    end)

    it("T6. the hook sees each trigger's key, label, description and unit", function()
        local seen = nil
        stub(Events, "bot_trigger_order", function(_owner, _ev, entries)
            seen = entries
            return nil
        end)
        revalis(8)
        assert.is_not_nil(seen)
        local descs = {}
        for _, e in ipairs(seen) do
            assert.is_string(e.key)
            assert.is_string(e.label)
            descs[e.description] = e.unit_id
        end
        assert.are.equal("rv1", descs["Decaying"])
        assert.are.equal("rv2", descs["Bestow Regeneration"])
    end)

    it("T7. the pure policy: a lethal self-harm last; a non-lethal one before its heal; others untouched", function()
        card_unit("rv1", "player1", { 0, 1, 0 }, REVALIS, 2)
        local e = {
            { key = "k1", description = "Noxious Fumes", unit_id = "rv1" },
            { key = "k2", description = "Decaying", unit_id = "rv1" },
            { key = "k3", description = "Bestow Regeneration", unit_id = "rv2" },
        }
        assert.are.same({ "k1", "k3", "k2" }, Bot._M6S3.trigger_order("player1", "on_activation_start", e))
        State.units.rv1.health = 8
        local e2 = {
            { key = "k1", description = "Bestow Regeneration", unit_id = "rv2" },
            { key = "k2", description = "Noxious Fumes", unit_id = "rv1" },
            { key = "k3", description = "Decaying", unit_id = "rv1" },
        }
        assert.are.same({ "k3", "k1", "k2" }, Bot._M6S3.trigger_order("player1", "on_activation_start", e2))
        -- no heal and no lethal harm: nil (keep the default)
        local e3 = {
            { key = "k1", description = "Devastate", unit_id = "x" },
            { key = "k2", description = "Pull", unit_id = "x" },
        }
        assert.is_nil(Bot._M6S3.trigger_order("player1", "on_attack_resolved", e3))
    end)
end)

describe("S93 R -- the hooks", function()
    it("R1. Bot.start re-installs all three hooks", function()
        Legacies.bot_essence_target = nil
        SpellsSwift.bot_enforce_discard = nil
        Events.bot_trigger_order = nil
        Bot.start()
        Bot.stop()
        State.set_bot_driving(true)
        -- catches: a hook installed only at load (a cleared field stays cleared)
        assert.are.equal(Bot._M6S3.essence_target, Legacies.bot_essence_target)
        assert.are.equal(Bot._M6S3.enforce_discard, SpellsSwift.bot_enforce_discard)
        assert.are.equal(Bot._M6S3.trigger_order, Events.bot_trigger_order)
    end)
end)
