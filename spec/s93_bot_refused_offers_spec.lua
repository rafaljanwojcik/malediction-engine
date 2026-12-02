-- S93 (Stage 3 M6, fix 2): two harness red-line classes, both "the bot offers
-- something the engine then refuses".
--
--   A. "Skill Necromancy failed: no legal space to deploy the raised unit
--      nearby" -- the M6 S2 Necromancy entry (S2.necromancy_pick) was offered
--      for a caster the resolver's own placement search (_summon_position,
--      effects/skills.lua) finds boxed in. The bot now asks that search first,
--      through the pure read APSkills.summon_space_ok.
--
--   B. "No valid targets for Barter" -- Barter's slot 2 (the ally that wears
--      the tutored item) carries a candidate_filter that depends on slot 1's
--      answer (`_barter_swap_plan`: the bearer's own item must be of the same
--      rank or higher). The bot's liveness gate (_spell_live) only probed slot
--      1, and its slot-1 answer was the first item the deck lists. Once M6 S1
--      made the bot equip items at every level, a deck whose first item out-
--      ranks every ally's own item emptied slot 2 and the walk aborted. The bot
--      now asks the engine's own slot-2 synth (Phases._unit_slot_synth +
--      Phases._get_valid_spell_targets) for each slot-1 option, offers the cast
--      only when one leads somewhere, and answers slot 1 with such an option.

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
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MAULER = "Cabra Mauler" -- melee, no Clumsy, no Man-at-Arms
local MORRIDA = "Countess Morrida Umberland" -- Necromancy
local KINSHIP = "Disgraced Kinship" -- basic Fallen, 3 echo
local DEADARMS = "Dead-at-Arms" -- basic Fallen
local BASIC_ITEM = "Goredrinker Axe" -- rank basic
local BASIC_ITEM_2 = "Scout's Boots" -- rank basic
local ELITE_ITEM = "Horned Helmet" -- rank elite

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
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
        elseif type(v) == "table" and v.action == "spell" then
            table.insert(out, "spell:" .. v.card_name)
        elseif type(v) == "table" then
            table.insert(out, tostring(v.action))
        else
            table.insert(out, tostring(v))
        end
    end
    return out
end

local function index_of(list, w)
    for i, x in ipairs(list) do
        if x == w then
            return i
        end
    end
    return nil
end

local function said_any(pattern)
    for _, s in ipairs(said) do
        if s:find(pattern, 1, true) then
            return true
        end
    end
    return false
end

local BEARINGS = {
    { 1, 0 },
    { 0.7071, 0.7071 },
    { 0, 1 },
    { -0.7071, 0.7071 },
    { -1, 0 },
    { -0.7071, -0.7071 },
    { 0, -1 },
    { 0.7071, -0.7071 },
}

---One allied body on every spot the summon search tries around `uid` (three
---rim gaps x eight bearings, the SUMMON table in effects/skills.lua), except
---the spots named in `skip` ("<gap index>:<bearing index>").
local function box_in(uid, owner, skip)
    skip = skip or {}
    local u = State.units[uid]
    local cx, cz = u.position[1], u.position[3]
    local touching = Movement.base_radius_of(u, 0.75) + 0.75
    local n = 0
    for gi, gap in ipairs({ 0.25, 0.6, 1.0 }) do
        for bi, dir in ipairs(BEARINGS) do
            if not skip[gi .. ":" .. bi] then
                n = n + 1
                local r = touching + gap
                card_unit("wall_" .. n, owner, { cx + dir[1] * r, 1, cz + dir[2] * r }, DEADARMS)
            end
        end
    end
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 10
    State.players.player1.echo = 0
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._answer_counts = {}
    Bot._m6_plan = nil
    Bot.set_level("player2", "normal")
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "show_relic_display_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot.set_level("player2", "normal")
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S93 fix 2 A -- Necromancy is offered only where the engine can raise", function()
    it("fixture: the item and unit ranks are what this file assumes", function()
        assert.are.equal("basic", CARD_DB[BASIC_ITEM].rank)
        assert.are.equal("basic", CARD_DB[BASIC_ITEM_2].rank)
        assert.are.equal("elite", CARD_DB[ELITE_ITEM].rank)
        assert.are.equal("basic", CARD_DB[KINSHIP].rank)
    end)

    it("APSkills.summon_space_ok: true on an open board, false boxed in, false for no unit", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MORRIDA)
        assert.is_true(APSkills.summon_space_ok(me), "open board")
        box_in(me, "player2")
        assert.is_false(APSkills.summon_space_ok(me), "every candidate spot occupied")
        assert.is_false(APSkills.summon_space_ok("nobody"))
    end)

    it("summon_space_ok is a pure read: no unit, no pile and no position changes", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MORRIDA)
        State.players.player2.discard = { KINSHIP }
        local before_n = 0
        for _ in pairs(State.units) do
            before_n = before_n + 1
        end
        APSkills.summon_space_ok(me)
        local after_n = 0
        for _ in pairs(State.units) do
            after_n = after_n + 1
        end
        assert.are.equal(before_n, after_n)
        assert.are.same({ KINSHIP }, State.players.player2.discard)
        assert.are.same({ 0, 1, 0 }, State.units[me].position)
    end)

    it("a boxed-in Morrida with a basic Fallen in the discard: no Necromancy entry", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MORRIDA)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { KINSHIP }
        box_in(me, "player2")
        activate(me)
        assert.is_false(Engagement.is_engaged(me), "fixture: the walls are allies")
        assert.is_nil(index_of(words(menu(me)), "skill:Necromancy"))
    end)

    it("control: the same box with ONE bearing open offers Necromancy, and the raise lands there", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MORRIDA)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.discard = { KINSHIP }
        box_in(me, "player2", { ["1:5"] = true, ["2:5"] = true, ["3:5"] = true })
        activate(me)
        assert.is_true(index_of(words(menu(me)), "skill:Necromancy") ~= nil)
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.skill_name == "Necromancy" then
                pick = i
            end
        end
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        assert.are.equal("action_select_skill_necromancy", State.pending_decision.type)
        Bot.tick()
        local raised = {}
        for _, u in pairs(State.units) do
            if u.card_name == KINSHIP and u.owner == "player2" then
                table.insert(raised, u)
            end
        end
        assert.are.equal(1, #raised)
        assert.is_false(said_any("no legal space"), table.concat(said, " || "))
        -- "lands there": bearing 5 is { -1, 0 }, the only one left open.
        local rx, _, rz = Movement.xyz(raised[1].position)
        assert.is_true(rx < 0, "raised on the -x side, got x = " .. tostring(rx))
        assert.is_true(math.abs(rz) < 0.01, "raised on the z = 0 bearing, got z = " .. tostring(rz))
    end)

    it("a summon search that throws reads false (the resolver does not pcall it either)", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MORRIDA)
        assert.is_true(APSkills.summon_space_ok(me), "fixture: open board")
        stub(Movement, "base_radius_of", function()
            error("S93 test: a faulted placement search")
        end)
        assert.is_false(APSkills.summon_space_ok(me))
    end)
end)

-- =========================================================================
describe("S93 fix 2 B -- Barter is offered only when slot 2 has a bearer", function()
    local function barter_board(deck)
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        assert(EffectRegistry.equip_attachment(me, BASIC_ITEM), "fixture: equip")
        State.players.player2.hand = { "Barter" }
        State.players.player2.deck = deck
        activate(me)
        return me
    end

    local function castable_names(me)
        local out = {}
        for _, s in ipairs(Bot.castable_spells("player2", me)) do
            table.insert(out, s.card_name)
        end
        return out
    end

    it("fixture: the engine itself refuses this board (slot 2 empty for the elite item)", function()
        local me = barter_board({ ELITE_ITEM })
        assert.is_true(Spells.can_play_spell("player2", "Barter").valid, "Barter is playable")
        local synth = Phases._unit_slot_synth(
            "Barter",
            Spells.DEFINITIONS.Barter,
            Spells.DEFINITIONS.Barter.target_slots[2],
            2,
            { ELITE_ITEM },
            {},
            nil,
            "player2"
        )
        assert.are.same({}, Phases._get_valid_spell_targets("player2", synth))
        assert.is_true(State.units[me] ~= nil)
    end)

    it("every bearer's own item ranks below the only deck item: Barter is not castable", function()
        local me = barter_board({ ELITE_ITEM })
        assert.are.same({}, castable_names(me))
        assert.is_nil(index_of(words(menu(me)), "spell:Barter"))
    end)

    it("the same at Easy (items, and so this, apply at every level)", function()
        Bot.set_level("player2", "easy")
        local me = barter_board({ ELITE_ITEM })
        assert.are.same({}, castable_names(me))
    end)

    it("the M5 free-cast gate (Runefold / Spell Recall / Chaotic Impulse) agrees", function()
        barter_board({ ELITE_ITEM })
        assert.is_false(Bot._M5.free_cast_ok("player2", "Barter"))
    end)

    it("control: a basic item further down the deck makes Barter castable", function()
        local me = barter_board({ ELITE_ITEM, BASIC_ITEM_2 })
        assert.are.same({ "Barter" }, castable_names(me))
    end)

    it("the real chain: slot 1 answers the item that leads to a bearer, not the first listed", function()
        local me = barter_board({ ELITE_ITEM, BASIC_ITEM_2 })
        Phases._prompt_action()
        local d = State.pending_decision
        local pick = nil
        for i, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.action == "spell" and a.value.card_name == "Barter" then
                pick = i
            end
        end
        assert.is_truthy(pick, "Barter is on the menu")
        Bot._act({ decision = d, pk = "player2" }, Bot.decision_answers(d)[pick])
        local ds = State.pending_decision
        assert.are.equal("action_select_spell_slot_card_name", ds.type)
        assert.are.same({ card_name = BASIC_ITEM_2 }, Bot.choose(ds))
        for _ = 1, 4 do
            if not State.pending_decision or State.pending_decision.type == "action_choose_action" then
                break
            end
            Bot.tick()
        end
        assert.is_false(said_any("No valid targets for Barter"))
        local has = {}
        for _, a in ipairs(State.units[me].attachments or {}) do
            has[a] = true
        end
        assert.is_true(has[BASIC_ITEM_2], "the tutored item is worn")
        assert.is_nil(has[BASIC_ITEM], "the old one went back")
    end)

    it("slot 1's own card_filter still applies: a basic NON-item behind the elite item is no answer", function()
        -- Disgraced Kinship is basic rank (so the rank test alone would pass
        -- it) but not an attachment: Barter's own card_filter refuses it.
        local me = barter_board({ ELITE_ITEM, KINSHIP })
        assert.are.same({}, castable_names(me))
        assert.is_nil(index_of(words(menu(me)), "spell:Barter"))
    end)

    -- S129 amendment (engine S130): Barter's slot 2 is now the RETURN (card
    -- text: "You may return an item you own in play of the same rank or
    -- higher to your deck. If you do, play the revealed item ..."), read
    -- through Spells.barter_return_options -- the faulted read is that one.
    it("F2.leads_somewhere: a faulted return-option read reads false", function()
        barter_board({ BASIC_ITEM_2 })
        local def = Spells.DEFINITIONS.Barter
        assert.is_true(Bot._M6F2.leads_somewhere("player2", def, BASIC_ITEM_2, "Barter"), "fixture: leads")
        stub(Spells, "barter_return_options", function()
            error("S93 test: a faulted return read")
        end)
        assert.is_false(Bot._M6F2.leads_somewhere("player2", def, BASIC_ITEM_2, "Barter"))
    end)

    -- S129 amendment (engine S130): the S31 reading equipped a bearer with
    -- room for nothing. By the card the equip happens only "If you do"
    -- return an item, and FAQ p16 BARTER: "If I do not return an item ...
    -- (either by not having items on the battlefield or by choosing not to),
    -- do I reshuffle the revealed item into my deck? A: Yes." -- with no item
    -- in play the cast does nothing, so the bot does not offer it.
    it("no item in play to return: Barter would equip nothing, so it is not offered", function()
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 20, 1, 20 }, MAULER)
        State.players.player2.hand = { "Barter" }
        State.players.player2.deck = { ELITE_ITEM }
        activate(me)
        assert.are.same({}, castable_names(me))
    end)
end)

-- =========================================================================
describe("S93 fix 2 C -- Answer the Call: F2's shape test matches it too (slot 2: an engaged ally)", function()
    -- F2.dependent_slot matches Answer the Call (card_name slot 1, a
    -- candidate_filter unit slot 2 independent of slot 1). Controller ruling
    -- (S4 review): kept -- with no engaged own ally the walk would abort "No
    -- valid targets" anyway, so the cast is withheld at every level.
    local AtC = "Answer the Call"

    local function atc_board(engaged)
        local me = card_unit("me", "player2", { 0, 1, 0 }, MAULER)
        local r = Movement.base_radius_of(State.units[me], 0.75)
        local foe_x = engaged and (r + r + 0.25) or 20
        card_unit("foe", "player1", { foe_x, 1, 0 }, MAULER)
        State.players.player2.hand = { AtC, KINSHIP }
        Engagement.update()
        assert.are.equal(engaged, Engagement.is_engaged(me), "fixture: engagement")
        return me
    end

    local function castable(me)
        for _, s in ipairs(Bot.castable_spells("player2", me)) do
            if s.card_name == AtC then
                return true
            end
        end
        return false
    end

    it("fixture: F2.dependent_slot matches Answer the Call", function()
        assert.is_truthy(Bot._M6F2.dependent_slot(Spells.DEFINITIONS[AtC]))
    end)

    it("no engaged own ally: the free-cast gate is false (the slot-1 probe alone is live)", function()
        atc_board(false)
        local def = Spells.DEFINITIONS[AtC]
        assert.is_true(Phases._slot_has_candidates("player2", def, def.target_slots[1], nil), "slot 1 live")
        assert.is_false(Bot._M5.free_cast_ok("player2", AtC))
    end)

    it("no engaged own ally: not castable, at Normal and at Easy", function()
        local me = atc_board(false)
        activate(me)
        assert.is_false(castable(me))
        Bot.set_level("player2", "easy")
        assert.is_false(Bot._M5.free_cast_ok("player2", AtC))
        assert.is_false(castable(me))
    end)

    it("an engaged own ally: free-cast gate true and castable", function()
        local me = atc_board(true)
        assert.is_true(Bot._M5.free_cast_ok("player2", AtC))
        activate(me)
        assert.is_true(castable(me))
    end)
end)
