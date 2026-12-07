-- S199 -- DISRUPTOR (Nar'Tak stage 2) and the item that grants it, Intemerate Charm.
--
-- Card text (Intemerate Charm, Attachment / Item / Unique, 3 echo): "This unit gains: Max Health +5:
-- This unit gets +5 Health. Disruptor 3: During this unit's activation and the activation of enemies
-- within 3", spells your opponents play cost 3 extra echo." (Nar'Tak Bluebane prints Disruptor 4; it
-- stays unsupported here, so a printed Disruptor 4 is given the way s198 gives printed skills.)
--
-- Builder's rulings of 2026-12-07 (docs/decisions.md, "Nar'Tak", owner may overturn):
--   1. The surcharge applies to spells played by the bearer's owner's opponent, while the bearer is the
--      active unit or the active unit is an enemy of the bearer within 3" (rim to rim, with line of
--      effect: Movement.is_within), read when the spell is priced.
--   2. On one unit only the highest Disruptor applies; two bearers add up.
--   3. A free cast stays free; X-cost and other extra costs pay it; the surcharge is added first and the
--      reductions (Arcane, Spell Focus, Catalyst) apply to the raised price.
--   4. A defeated, removed or suppressed bearer does not apply.
--
-- The surcharge is read in Spells.get_echo_cost (Spells.disruptor_surcharge), so every door that
-- prices through it charges it. Every unit is a REAL CARD_DB row; the Charm arrives through the real
-- equip path (EffectRegistry.equip_attachment).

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
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local CHARM = "Intemerate Charm"
local RAIDER = "Boneclaw Raider" -- elite, HP 12, no cost skill
local ACC = "Liastrum Accumulator" -- Spell Focus 1 + Catalyst 2
local HEAL = "Healing Light" -- channel 2, an ally recovers 5
local DROWN = "Drown in Oblivion" -- swift 2, any time
local POD = "Price of Devotion" -- swift 2, reaction (ally_lethal_damage)
local LD = "Liastrum Decimation" -- channel, X cost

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
end

local saved_terrain
local saved_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    saved_terrain = Terrain.get_terrain_with_skill
    saved_print = _G.printToAll
end)

after_each(function()
    Terrain.get_terrain_with_skill = saved_terrain
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Bridge._pending_spell_drop = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

---A unit from its real CARD_DB row; `extra` appends printed skills (the Nar'Tak stand-in).
local function card_unit(id, owner, pos, card_name, opts)
    opts = opts or {}
    card_name = card_name or RAIDER
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(opts.extra or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Equip the Charm through the engine's equip path.
local function charm(id)
    local ok, why = EffectRegistry.equip_attachment(id, CHARM)
    assert.is_true(ok == true, "equip refused: " .. tostring(why))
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function in_hand(pk, name)
    for _, c in ipairs(State.players[pk].hand) do
        if c == name then
            return true
        end
    end
    return false
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

---Every charged cost a cast frame was built with (Spells.cast_frame_context).
local function charged_spy()
    local charged = {}
    local orig = Spells.cast_frame_context
    Spells.cast_frame_context = function(pk, name, c, extra)
        table.insert(charged, c)
        return orig(pk, name, c, extra)
    end
    return charged, function()
        Spells.cast_frame_context = orig
    end
end

local function price(pk, name, x)
    return Spells.get_echo_cost(pk, name, x)
end

---Red's active Boneclaw Raider `act` at the origin, Blue's Charm bearer `brg` whose CENTRE is `dist`
---inches east (default 4.4: rim 2.9" at the 0.75" fallback radius), a damaged Red ally beside the
---active unit, a Blue unit far off. 10 echo each unless `echo` says otherwise.
local function enemy_board(opts)
    opts = opts or {}
    card_unit("act", "player1", { 0, 1, 0 }, opts.active_card)
    card_unit("brg", "player2", { opts.dist or 4.4, 1, 0 })
    charm("brg")
    card_unit("ally", "player1", { 0, 1, -3 }, RAIDER, { health = 4 })
    card_unit("far", "player2", { -20, 1, -20 })
    State.players.player1.echo = opts.echo or 10
    State.players.player2.echo = 10
    activate("act")
end

-- =========================================================================
describe("S199 Disruptor: the card, the skill, the equip", function()
    it("F0. the real rows: the Charm prints Max Health 5 and Disruptor 3; the taxonomy has levels 3 and 4", function()
        local cd = CARD_DB[CHARM]
        assert.is_table(cd, "Intemerate Charm is in CARD_DB")
        assert.are.equal("attachment", cd.card_type)
        assert.are.equal("unique", cd.rank)
        assert.are.equal(3, cd.echo_cost)
        local lv = {}
        for _, s in ipairs(cd.skills) do
            lv[s.name] = s.level
        end
        assert.are.equal(5, lv["Max Health"])
        assert.are.equal(3, lv["Disruptor"])
        assert.is_table(SKILL_DB["Disruptor"], "Disruptor is in SKILL_DB")
        local levels = SKILL_DB["Disruptor"].levels or {}
        assert.truthy(tostring(levels[3] or levels["3"]):find("cost 3 extra echo", 1, true))
        assert.truthy(tostring(levels[4] or levels["4"]):find("cost 4 extra echo", 1, true))
        assert.are.equal(2, Spells.DEFINITIONS[HEAL].echo_cost)
        assert.are.equal(2, Spells.DEFINITIONS[DROWN].echo_cost)
        assert.are.equal(2, Spells.DEFINITIONS[POD].echo_cost)
        assert.is_true(Spells.DEFINITIONS[LD].x_cost == true)
    end)

    it("F1. Disruptor is a BUILTIN skill and reads implemented; the range is 3 inches", function()
        assert.is_true(EffectRegistry.BUILTIN_SKILLS["Disruptor"] == true)
        assert.is_true(EffectRegistry.is_skill_implemented("Disruptor"))
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Disruptor"])
        assert.are.equal(3, Spells.DISRUPTOR_RANGE_INCHES)
    end)

    it("F2. the equip grants Disruptor 3 and Max Health +5; the unequip takes both away", function()
        card_unit("brg", "player2", { 0, 1, 0 })
        assert.are.equal(12, State.units.brg.max_health)
        charm("brg")
        assert.are.equal(3, EffectRegistry.has_skill("brg", "Disruptor"))
        assert.are.equal(17, State.units.brg.max_health, "Max Health +5")
        local ok = EffectRegistry.unequip_attachment("brg", CHARM)
        assert.is_truthy(ok)
        assert.is_false(EffectRegistry.has_skill("brg", "Disruptor"))
        assert.are.equal(12, State.units.brg.max_health)
    end)
end)

-- =========================================================================
describe("S199 Disruptor: when it applies", function()
    it("P1. during the bearer's own activation the opponent's spells cost 3 more, its owner's do not", function()
        card_unit("brg", "player2", { 0, 1, 0 })
        charm("brg")
        card_unit("red", "player1", { -20, 1, 0 })
        activate("brg")
        -- catches: the bearer's own activation not counted (only the enemy arm)
        assert.are.equal(5, price("player1", DROWN))
        -- catches: the surcharge charged to the bearer's own side
        assert.are.equal(2, price("player2", DROWN))
        assert.are.equal(2, price("player2", HEAL))
        local total, list = Spells.disruptor_surcharge("player1")
        assert.are.equal(3, total)
        assert.are.same({ { unit_id = "brg", level = 3 } }, list)
    end)

    it("P2. during an enemy's activation within 3 inches: the enemy's channel costs 3 more", function()
        enemy_board()
        assert.is_true(Movement.is_within("brg", "act", 3), "fixture: the bearer is within 3 inches")
        assert.are.equal(5, price("player1", HEAL))
        assert.are.equal(5, price("player1", DROWN))
        assert.are.equal(2, price("player2", DROWN), "the bearer's side never pays it")
    end)

    it("P3. just outside 3 inches: no surcharge", function()
        enemy_board({ dist = 4.7 })
        assert.is_false(Movement.is_within("brg", "act", 3), "fixture: the bearer is outside 3 inches")
        -- catches: a wrong range (4 or more), or the range check dropped
        assert.are.equal(2, price("player1", HEAL))
    end)

    it("P4. an ally of the bearer is the active unit: no surcharge, however close", function()
        card_unit("brg", "player2", { 0, 1, 0 })
        charm("brg")
        card_unit("mate", "player2", { 1.6, 1, 0 })
        card_unit("red", "player1", { -20, 1, 0 })
        State.players.player1.echo = 10
        activate("mate")
        assert.is_true(Movement.is_within("brg", "mate", 3))
        -- catches: "a unit within 3" read without the enemy test
        assert.are.equal(2, price("player1", DROWN))
    end)

    it("P5. no activation in progress: no surcharge", function()
        card_unit("brg", "player2", { 0, 1, 0 })
        charm("brg")
        assert.is_nil(State.current_activation)
        assert.are.equal(2, price("player1", HEAL))
    end)
end)

-- =========================================================================
describe("S199 Disruptor: the three cast doors charge the raised price", function()
    it("D1. the channel door (Spells.play_spell): Healing Light charges 5", function()
        enemy_board()
        hand("player1", HEAL)
        local charged, restore = charged_spy()
        local got = cast("player1", HEAL, { "ally" })
        restore()
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(5, State.players.player1.echo)
        assert.are.same({ 5 }, charged)
        assert.are.equal(9, State.units.ally.health)
    end)

    it("D1b. the action-menu / card-drop door (Phases._action_spell) charges the same", function()
        enemy_board()
        hand("player1", HEAL)
        Phases._action_spell("player1", HEAL, { "ally" })
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("D2. the proactive swift door: Drown in Oblivion charges 5", function()
        enemy_board()
        hand("player1", DROWN)
        local charged, restore = charged_spy()
        local got = cast("player1", DROWN, {})
        restore()
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(5, State.players.player1.echo)
        assert.are.same({ 5 }, charged)
    end)

    ---Red's Charm bearer is the ACTIVE unit; Blue's ally `w` is about to suffer lethal damage.
    local function reactive_board(blue_echo)
        card_unit("act", "player1", { 0, 1, 0 })
        charm("act")
        card_unit("w", "player2", { -10, 1, 5 }, RAIDER, { health = 4 })
        card_unit("w2", "player2", { -10, 1, 8 }, RAIDER, { health = 5 })
        State.players.player1.echo = 10
        State.players.player2.echo = blue_echo
        activate("act")
        hand("player2", POD)
        Combat.apply_damage("w", 9, { source = "spell" }, function() end)
    end

    it("D3. the reactive swift door, the bearer active: Blue's Price of Devotion charges 5", function()
        reactive_board(10)
        assert.are.equal("swift_reaction", pending_type())
        local charged, restore = charged_spy()
        State.resolve_decision({ card_name = POD, targets = { "w", "w2", 4 } })
        restore()
        assert.are.equal(5, State.players.player2.echo)
        assert.are.same({ 5 }, charged)
    end)

    it("R1. a channel the caster can no longer afford is refused, nothing spent", function()
        enemy_board({ echo = 4 })
        hand("player1", HEAL)
        local check = Spells.can_play_spell("player1", HEAL)
        assert.is_false(check.valid)
        assert.are.equal("insufficient echo", check.reason)
        local got = cast("player1", HEAL, { "ally" })
        assert.is_false(got[1] and got[1].valid)
        assert.are.equal(4, State.players.player1.echo)
        assert.is_true(in_hand("player1", HEAL))
    end)

    it("R2. a reaction the responder can no longer afford is not offered", function()
        reactive_board(4)
        -- catches: the reactive scan pricing at the printed cost
        assert.are_not.equal("swift_reaction", pending_type())
        assert.are.equal(4, State.players.player2.echo)
        assert.is_true(in_hand("player2", POD))
    end)

    it("R3. the proactive window lists a swift only when the raised price is affordable", function()
        enemy_board({ echo = 4 })
        hand("player1", DROWN)
        local function listed()
            for _, c in ipairs(SpellsSwift.proactive_window_swifts("player1")) do
                if c == DROWN then
                    return true
                end
            end
            return false
        end
        assert.is_false(listed(), "4 echo does not cover 5")
        State.players.player1.echo = 5
        assert.is_true(listed(), "5 echo does")
    end)
end)

-- =========================================================================
describe("S199 Disruptor: the doors that charge outside Spells.pay_cast_cost", function()
    ---Red's Transmuter fires on the defeat of Blue's far unit during Red's activation.
    local function transmute()
        enemy_board()
        Legacies._register_liastrum_transmuter("player1")
        hand("player1", DROWN)
        Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
    end

    it("L1. Liastrum Transmuter: the raised price, then 2 fewer (2 + 3 - 2 = 3)", function()
        transmute()
        assert.are.equal("liastrum_transmuter", pending_type())
        State.resolve_decision({ card_name = DROWN })
        assert.is_false(in_hand("player1", DROWN), "fixture: the cast went through")
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("L2. the Transmuter's prompt quotes the price it charges (context.prices, the HUD label)", function()
        transmute()
        local d = State.pending_decision
        assert.are.equal("liastrum_transmuter", d and d.type)
        -- catches: the label computed from the printed cost (2 - 2 = 0)
        assert.are.same({ [DROWN] = 3 }, d.context.prices)
        local shown = nil
        local orig = UI_Decision._show_card_pick_panel
        UI_Decision._show_card_pick_panel = function(_title, entries)
            shown = entries
        end
        local ok, err = pcall(UI_Decision._show_liastrum_transmuter, d)
        UI_Decision._show_card_pick_panel = orig
        assert.is_true(ok, tostring(err))
        assert.are.equal(DROWN .. " (3)", shown and shown[1] and shown[1].label)
    end)

    it("L4. Soul Sacrifice pays the raised price in health (Griza active, no echo: 5 health)", function()
        enemy_board({ active_card = "Griza, Lingering Wound", echo = 0 })
        hand("player1", HEAL)
        local hp = State.units.act.health
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("soul_sacrifice", pending_type())
        assert.are.equal(5, State.pending_decision.context.cost)
        State.resolve_decision({ sacrifice = true })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(hp - 5, State.units.act.health)
    end)

    it("L3. Runefold Acquisition: the raised price plus its own 1 (2 + 3 + 1 = 6)", function()
        enemy_board()
        State.current_activation._runefold_available = true
        table.insert(State.players.player1.discard, HEAL)
        local ok, why, cost = Legacies.can_play_runefold("player1", HEAL)
        assert.is_true(ok, tostring(why))
        assert.are.equal(6, cost)
    end)
end)

-- =========================================================================
describe("S199 Disruptor: free casts, X costs and reductions", function()
    it("M1. a free cast stays free", function()
        enemy_board()
        hand("player1", HEAL)
        State.current_activation._free_next_spell = "player1"
        assert.are.equal(0, price("player1", HEAL))
        local got = cast("player1", HEAL, { "ally" })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("M2. an X-cost spell pays X + 3, and the X range shrinks with it", function()
        enemy_board({ echo = 6 })
        assert.are.equal(5, price("player1", LD, 2))
        assert.are.equal(4, price("player1", LD))
        -- 6 echo: X + 3 <= 6
        assert.are.equal(3, PackSpellsA.ld_max_x("player1"))
        State.units.brg.position = { 30, 1, 30 }
        assert.are.equal(6, PackSpellsA.ld_max_x("player1"), "control: no bearer in range")
    end)

    it("M3. Spell Focus comes off the raised price", function()
        enemy_board()
        State.current_activation.spell_focus_active = true
        assert.is_true(Spells.spell_focus_applies("player1"))
        assert.are.equal(4, price("player1", HEAL))
    end)

    it("M4. the surcharge is added FIRST: X = 1 with Arcane and Spell Focus prices 2, not 3", function()
        enemy_board()
        Terrain.get_terrain_with_skill = function(uid, skill)
            if uid == "act" and skill == "Arcane" then
                return { card_name = "Starcast Halls" }
            end
            return nil
        end
        State.current_activation.spell_focus_active = true
        -- 1 + 3 - 1 - 1 = 2; adding the surcharge after the floored reductions would give 0 + 3 = 3
        assert.are.equal(2, price("player1", LD, 1))
    end)

    it("M5. Catalyst is offered on the raised price: 5 -> 3", function()
        enemy_board()
        card_unit("acc", "player1", { 0, 1, 5 }, ACC)
        hand("player1", HEAL)
        local got = cast("player1", HEAL, { "ally" })
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(5, State.pending_decision.context.cost)
        assert.are.equal(3, State.pending_decision.context.reduced_cost)
        State.resolve_decision({ exhaust = true })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(7, State.players.player1.echo)
        assert.is_true(Spells.cast_cost_affordable("player1", 5))
    end)
end)

-- =========================================================================
describe("S199 Disruptor: stacking", function()
    it("S1. one unit: only the highest applies (printed Disruptor 4 and the Charm's 3 -> 4)", function()
        card_unit("act", "player1", { 0, 1, 0 })
        card_unit("nar", "player2", { 4.4, 1, 0 }, RAIDER, { extra = { { name = "Disruptor", level = 4 } } })
        State.players.player1.echo = 10
        activate("act")
        assert.are.equal(6, price("player1", HEAL), "printed 4 alone")
        charm("nar")
        -- catches: the levels of one unit summed (2 + 4 + 3 = 9)
        assert.are.equal(6, price("player1", HEAL))
    end)

    it("S2. two bearers both apply and add up (3 + 4)", function()
        enemy_board()
        card_unit("nar", "player2", { -4.4, 1, 0 }, RAIDER, { extra = { { name = "Disruptor", level = 4 } } })
        assert.are.equal(9, price("player1", HEAL))
        local total, list = Spells.disruptor_surcharge("player1")
        assert.are.equal(7, total)
        assert.are.same({ { unit_id = "brg", level = 3 }, { unit_id = "nar", level = 4 } }, list)
    end)
end)

-- =========================================================================
describe("S199 Disruptor: a bearer that is gone or suppressed", function()
    it("X1. unequipped: no surcharge", function()
        enemy_board()
        assert.are.equal(5, price("player1", HEAL))
        EffectRegistry.unequip_attachment("brg", CHARM)
        assert.are.equal(2, price("player1", HEAL))
    end)

    it("X2. a bearer at 0 health or mid-defeat, or removed from the table: no surcharge", function()
        enemy_board()
        State.units.brg._defeating = true
        assert.are.equal(2, price("player1", HEAL), "mid-defeat")
        State.units.brg._defeating = nil
        State.units.brg.health = 0
        assert.are.equal(2, price("player1", HEAL), "0 health")
        State.units.brg.health = 5
        assert.are.equal(5, price("player1", HEAL), "control: alive again")
        State.units.brg = nil
        assert.are.equal(2, price("player1", HEAL), "removed")
    end)

    it("X3. a bearer whose own abilities are suspended (Spirit Master's swap) does not apply", function()
        enemy_board()
        card_unit("master", "player2", { -20, 1, 20 })
        local inside = EffectRegistry.with_spirit_master_view("master", "brg", function()
            return price("player1", HEAL)
        end)
        assert.are.equal(2, inside)
        assert.are.equal(5, price("player1", HEAL), "restored after the view")
    end)
end)
