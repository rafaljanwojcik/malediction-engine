-- S205 (Nar'Tak stage 8): Demand Spell -- Helena, Bane of the Striga.
--
--   "Demand Spell 2 (1AP): This unit performs a melee attack. Before resolving damage, the defender's owner may
--   discard a spell. If they don't, this attack deals 2 extra damage."
--
-- Rulings (docs/decisions.md, Nar'Tak stage 8):
--   * a 1 AP skill attack, MELEE only, against an enemy Helena could melee now (APSkills.skill_attack_type "melee");
--     the Feign Opening / Discharge Spell shape (_run_skill_attack): a skill attack, not the unit's attack action;
--   * the defender's owner answers AFTER the roll is final (after the after-the-roll swifts) and BEFORE any damage
--     step (Knockback's pre-damage push, the damage pipeline's prevention prompts); every result deals damage (no
--     result type misses), so the defender is asked on every attack;
--   * hidden information: asked even with no spell in hand (only the decline then), through `optional_discard`
--     (hand-gated for the other seat, the generic waiting line);
--   * a discard is a discard (Phases._discard_from_hand: on_card_discarded); a decline adds N to the attack's one
--     damage packet (Resistance once on the total), kept on every class;
--   * reload at the prompt: class B, as every prompt between an attack's roll and its damage: the attack is lost (no
--     damage), the AP stays spent, one notice says so.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local HELENA = "Helena, Bane of the Striga" -- acc 4, pow 5/3, rng 0, def 14, hp 18
local RAIDER = "Boneclaw Raider" -- def 12, hp 12
local BEHEMOTH = "Behemoth Khuyakine" -- Resistance 1, def 12, hp 14
local HEAL = "Healing Light" -- channel
local DROWN = "Drown in Oblivion" -- swift
local FILLER = "Tarok Beast" -- a unit card
local OUTBURST = "Brutal Outburst" -- swift: +3 ACC after the roll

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.set_bot_driving(false)
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local saved_print
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    State.set_bot_driving(false)
    State.hot_seat = nil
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function ap()
    return State.current_activation and State.current_activation.ap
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

---Red's Helena at the origin, Blue's `foe` (default the Raider) 2 inches east (melee reach); Blue holds `hand`.
local function board(hand, foe, foe_x)
    card_unit("he", "player1", { 0, 1, 0 }, HELENA)
    card_unit("en", "player2", { foe_x or 2, 1, 0 }, foe or RAIDER)
    State.players.player1.echo = 5
    State.players.player2.echo = 5
    State.players.player2.hand = hand or { HEAL, FILLER }
end

local function begin()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    local r = Actions.begin_activation("he")
    assert(r and r.valid ~= false, "activation refused")
end

---The production seat door: Phases._action_activate, the skill menu, then the target picker.
local function door()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    Phases._action_activate("player1", "he")
    -- Blue holding a swift is offered it as the activation starts: it passes
    while pending_type() == "proactive_swift_window" do
        State.resolve_decision(nil)
    end
    assert.are.equal("action_choose_action", pending_type())
    local offered = false
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == "Demand Spell" then
            offered = true
        end
    end
    assert.is_true(offered, "Demand Spell is offered in the skill menu")
    State.resolve_decision({ action = "skill", skill_name = "Demand Spell" })
    assert.are.equal("action_select_skill_target", pending_type())
    State.resolve_decision({ target_id = "en" })
end

local function answer_incidental()
    State._on_pending_decision = function(d)
        if d.type == "concurrent_trigger_order" then
            State.resolve_decision({})
        end
    end
end

-- =========================================================================
describe("S205 Demand Spell: the declaration", function()
    it("DM0. a 1 AP skill attack, melee only, through the unit-target picker; grantable", function()
        local def = APSkills.DEFINITIONS["Demand Spell"]
        assert.is_table(def)
        assert.are.equal(1, def.ap_cost)
        assert.are.equal("demand_spell", def.effect)
        assert.are.equal("skill_attack", def.target_filter)
        assert.are.equal("melee", def.attack_kind)
        assert.is_true(EffectRegistry.is_skill_implemented("Demand Spell"))
        assert.is_nil(APSkills.grant_refusal(def, 1), "a 1 AP unit-target attack skill, as Feign Opening")
        assert.are.equal(2, EffectRegistry.has_skill(card_unit("he", "player1", { 0, 1, 0 }, HELENA), "Demand Spell"))
    end)

    it("DM1. melee only: an enemy out of melee reach is no target even when the unit could shoot it", function()
        board(nil, RAIDER, 6)
        begin()
        Events.on("on_compute_stat", function(p)
            if p.unit_id == "he" and p.stat_name == "rng" then
                p.value = (p.value or 0) + 8
            end
        end, { source_id = "s205_rng_buff", priority = 3 })
        assert.is_nil((APSkills.skill_attack_type("he", "Demand Spell", "en")))
        assert.is_false(APSkills.is_valid_target("he", "Demand Spell", "en"))
        -- control: an "any" attack skill read for the same pair shoots
        assert.are.equal("ranged", (APSkills.skill_attack_type("he", "Discharge Spell", "en")))
        State.units.en.position = { 2, 1, 0 }
        assert.are.equal("melee", (APSkills.skill_attack_type("he", "Demand Spell", "en")))
        assert.is_true(APSkills.is_valid_target("he", "Demand Spell", "en"))
    end)
end)

-- =========================================================================
describe("S205 Demand Spell: the defender's prompt", function()
    it("DM2. after the roll, before any damage: Blue is asked, only its spells are listed", function()
        board({ HEAL, FILLER, DROWN })
        answer_incidental()
        die(15) -- 15 + 4 = 19 >= 12: a hit for 5
        door()
        assert.are.equal("optional_discard", pending_type())
        local d = State.pending_decision
        assert.are.equal("player2", d.player_key, "the defender's owner")
        assert.are.equal("Demand Spell", d.context.source)
        assert.are.equal(12, State.units.en.health, "no damage yet")
        assert.are.equal("hit", d.context.result_type)
        assert.are.equal(15, d.context.die_value)
        assert.are.equal(5, d.context.damage)
        assert.are.equal(2, d.context.bonus)
        local c = {}
        for _, n in ipairs(d.context.candidates) do
            c[#c + 1] = n
        end
        table.sort(c)
        assert.are.same({ DROWN, HEAL }, c, "spells only, never the unit card")
        assert.is_truthy(tostring(d.context.decline_label):find("2 extra damage", 1, true))
        assert.are.equal(1, ap(), "the 1 AP is spent")
    end)

    it("DM3. a discard: the attack deals its normal damage; a real discard, public", function()
        board({ HEAL, FILLER })
        answer_incidental()
        die(15)
        local discarded = {}
        Events.on("on_card_discarded", function(p)
            discarded[#discarded + 1] = p.player_key .. ":" .. p.card_name
        end, { source_id = "s205_dm_discards" })
        door()
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(12 - 5, State.units.en.health)
        assert.are.same({ "player2:" .. HEAL }, discarded)
        assert.are.equal(0, count(State.players.player2.hand, HEAL))
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.is_truthy(chat():find("discards " .. HEAL, 1, true), chat())
        assert.are.equal("action_choose_action", pending_type(), "the activation goes on")
    end)

    it("DM4. a decline: 2 extra damage; the line names no card", function()
        board({ HEAL, FILLER })
        answer_incidental()
        die(15)
        door()
        State.resolve_decision("decline")
        assert.are.equal(12 - 7, State.units.en.health)
        assert.are.same({ HEAL, FILLER }, State.players.player2.hand)
        local c = chat()
        assert.is_truthy(c:find("2 extra damage", 1, true), c)
        assert.is_nil(c:find(HEAL, 1, true), c)
    end)

    it("DM4b. an answer naming a card not offered (a unit card, or a spell not held) is a decline", function()
        board({ HEAL, FILLER })
        answer_incidental()
        die(15)
        door()
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 7, State.units.en.health)
        assert.are.same({ HEAL, FILLER }, State.players.player2.hand)
    end)

    it("DM5. always asked: an empty hand and a hand with no spell both raise the prompt, with no card", function()
        board({})
        answer_incidental()
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type())
        assert.are.same({}, State.pending_decision.context.candidates)
        State.resolve_decision("decline")
        assert.are.equal(12 - 7, State.units.en.health)

        reset_all()
        board({ FILLER })
        answer_incidental()
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type())
        assert.are.same({}, State.pending_decision.context.candidates)
    end)

    it("DM6. a graze and a critical graze are asked too; the 2 lands on every class", function()
        board({ HEAL })
        answer_incidental()
        die(2) -- 2 + 4 = 6 < 12: a graze for 3
        door()
        assert.are.equal("graze", State.pending_decision.context.result_type)
        State.resolve_decision("decline")
        assert.are.equal(12 - 5, State.units.en.health)

        reset_all()
        board({ HEAL })
        answer_incidental()
        die(1)
        door()
        assert.are.equal("crit_graze", State.pending_decision.context.result_type)
        State.resolve_decision("decline")
        assert.are.equal(12 - 3, State.units.en.health)

        reset_all()
        board({ HEAL })
        answer_incidental()
        die(20) -- a critical hit: 5 + 3
        door()
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(12 - 8, State.units.en.health)
    end)

    it("DM7. Resistance applies once to the whole packet (5 + 2 - 1 = 6), and to the plain one (5 - 1)", function()
        board({ HEAL }, BEHEMOTH)
        answer_incidental()
        die(15) -- 19 >= 12
        door()
        State.resolve_decision("decline")
        assert.are.equal(14 - 6, State.units.en.health)

        reset_all()
        board({ HEAL }, BEHEMOTH)
        answer_incidental()
        die(15)
        door()
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(14 - 4, State.units.en.health)
    end)

    it("DM8. the defender's Andravon's Protection comes AFTER the Demand answer, on the total", function()
        board({ HEAL, FILLER, DROWN })
        Legacies._register_andravons_protection("player2")
        answer_incidental()
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type(), "Demand first")
        State.resolve_decision("decline")
        assert.are.equal("andravons_protection", pending_type(), "then the prevention, on 7")
        assert.are.equal(7, State.pending_decision.context.damage)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 4, State.units.en.health)
    end)

    it("DM9. a swift after the roll (Brutal Outburst's +3 ACC) is final before Blue is asked", function()
        board({ HEAL })
        State.players.player1.hand = { OUTBURST }
        State.players.player1.echo = 20
        die(6) -- 6 + 4 = 10 < 12, a graze; with the +3, 13: a hit
        local order = {}
        State._decision_auto_resolver = function(d)
            order[#order + 1] = d.type .. ":" .. tostring(d.player_key)
            if d.type == "proactive_swift_window" and d.player_key == "player1" then
                return { card_name = OUTBURST }
            elseif d.type == "action_select_spell_target" or d.type == "action_select_spell_slot_unit" then
                return { target_id = "he" } -- the Outburst's 2 on Helena, and her +3 ACC
            elseif d.type == "optional_discard" then
                return "decline"
            end
            return nil
        end
        begin()
        local res
        APSkills.use_skill("he", "Demand Spell", { "en" }, function(r)
            res = r
        end)
        assert.is_table(res, chat())
        local saw_swift, saw_demand = nil, nil
        for i, e in ipairs(order) do
            if e == "proactive_swift_window:player1" and not saw_swift then
                saw_swift = i
            end
            if e == "optional_discard:player2" then
                saw_demand = i
            end
        end
        assert.is_truthy(saw_swift, table.concat(order, ", "))
        assert.is_truthy(saw_demand, table.concat(order, ", "))
        assert.is_true(saw_swift < saw_demand)
        assert.are.equal(18 - 2, State.units.he.health, "the Outburst's 2 on Helena")
        assert.are.equal(12 - 7, State.units.en.health, "a hit (5) + 2: " .. chat())
        assert.are.equal("hit", res.result_type)
    end)
    it("DM9b. a Distract-converted hit keeps the declined 2 (S166 E1: 1 + 2 = 3)", function()
        card_unit("he", "player1", { 0, 1, 0 }, HELENA)
        State.add_test_unit({
            unit_id = "cust",
            owner = "player2",
            card_name = "s205 Distract dummy",
            max_health = 30,
            health = 30,
            position = { 1.6, 1, 0 },
            skills = { { name = "Distract", level = 1 } },
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
        })
        EffectRegistry.register_unit_skills("cust")
        State.players.player2.hand = { HEAL }
        local order = {}
        State._decision_auto_resolver = function(d)
            order[#order + 1] = d.type
            if d.type == "optional_discard" then
                return "decline"
            elseif d.type == "distract" then
                return { distract = true }
            end
            return nil
        end
        die(15)
        begin()
        APSkills.use_skill("he", "Demand Spell", { "cust" }, function() end)
        assert.is_true(State.units.cust.exhausted, "Distract was used: " .. table.concat(order, ", "))
        assert.are.equal(30 - 3, State.units.cust.health, chat())
    end)
end)

-- =========================================================================
describe("S205 Demand Spell: hidden information", function()
    local texts, saved_set
    before_each(function()
        texts = {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end)
    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    it("DM10. the HUD reads the same with and without a spell in hand; the button says what declining costs", function()
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        assert.is_true(UI_Decision.show(State.pending_decision))
        local with = texts.enginePromptText
        assert.is_truthy(tostring(with):find("DEMAND SPELL", 1, true), tostring(with))
        assert.is_truthy(tostring(with):find("hit", 1, true), tostring(with))
        assert.are.equal("Take 2 extra damage", texts.enginePromptBtn1)
        assert.are.equal(HEAL, texts.engineSwiftReactionBtn1)

        reset_all()
        texts = {}
        board({})
        answer_incidental()
        die(15)
        door()
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal(with, texts.enginePromptText, "no 'no card' wording: the hand is not revealed")
        assert.are.equal("Take 2 extra damage", texts.enginePromptBtn1)
    end)

    it("DM10b. with no spell to offer nothing is printed: no 'no valid entries' line tells the table", function()
        board({})
        answer_incidental()
        die(15)
        door()
        said = {}
        assert.is_true(UI_Decision.show(State.pending_decision))
        for _, line in ipairs(said) do
            assert.is_nil(line:find("no valid entries", 1, true), line)
        end
        assert.are.equal("Take 2 extra damage", texts.enginePromptBtn1)
    end)

    it("DM11. the attacker's seat sees only the generic waiting line; the prompt is hand-gated", function()
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal("player2", UI_Decision.prompt_seat())
        assert.are.equal(UI_Decision.WAITING_GENERIC_TEXT, UI_Decision.waiting_text("player2"))
        dofile("lua/agent_view.lua")
        assert.are.equal("gated", AgentView.CHOICE_CLASS.optional_discard)
        assert.is_true(AgentView.HAND_GATED.optional_discard == true)
    end)

    it("DM12. the defender's agent view: the roll, the damage with and without the 2, a decline row", function()
        board({ HEAL, DROWN })
        answer_incidental()
        die(15)
        door()
        local d = State.pending_decision
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local it_ = { pk = "player2", kind = "decision", decision = d }
        local opts = AgentView.options(it_)
        assert.are.equal(3, #opts)
        assert.are.same({ card_name = HEAL }, opts[1].send)
        assert.are.equal("decline", opts[3].send)
        assert.is_truthy(opts[3].label:find("2 extra damage", 1, true), opts[3].label)
        local info = AgentView.prompt_info(it_, d, d.context, opts) or ""
        assert.is_truthy(info:find("DEMAND SPELL", 1, true), info)
        assert.is_truthy(info:find("5 damage", 1, true), info)
        assert.is_truthy(info:find("7", 1, true), info)
        assert.is_nil(info:find("cast has paid", 1, true), info)
    end)
end)

-- =========================================================================
describe("S205 Demand Spell: seats", function()
    it("DM13. an undriven bot defender is not asked (never stalls): no discard, 2 extra damage", function()
        board({ HEAL })
        State.bot_players = { player2 = true }
        answer_incidental()
        die(15)
        door()
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(12 - 7, State.units.en.health)
        assert.are.same({ HEAL }, State.players.player2.hand)
    end)

    it("DM14. a driven bot defender and a remote seat are asked (the bot loop / the agent answers)", function()
        board({ HEAL })
        State.bot_players = { player2 = true }
        State.set_bot_driving(true)
        answer_incidental()
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)

        reset_all()
        board({ HEAL })
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        answer_incidental()
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type(), "a remote seat is asked like a human")
    end)

    it("DM15. a prompt that cannot be shown: no discard, the 2 extra damage, the line says why", function()
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        local d = State.pending_decision
        assert.are.equal("optional_discard", d.type)
        State.pending_decision = nil
        d.on_refused()
        assert.are.equal(12 - 7, State.units.en.health)
        assert.is_truthy(chat():find("could not be shown", 1, true), chat())
    end)
end)

-- =========================================================================
-- Fix round (review F1, F4, F5)
describe("S205 Demand Spell: fix round", function()
    it("DM17. the agent stakes read the damage if declined: lethal only with the 2 is flagged; control", function()
        board({ HEAL })
        State.units.en.health = 7 -- a hit for 5 leaves it at 2; 5 + 2 defeats it
        answer_incidental()
        die(15)
        door()
        local d = State.pending_decision
        assert.are.equal("optional_discard", d.type)
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local st = AgentView.prompt_stakes(d)
        assert.is_table(st)
        assert.is_true(st.lethal, "7 on a 7-hp unit")
        assert.are.equal(7, st.damage)

        reset_all()
        board({ HEAL })
        State.units.en.health = 8 -- 7 does not defeat it
        answer_incidental()
        die(15)
        door()
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local st2 = AgentView.prompt_stakes(State.pending_decision)
        assert.is_false(st2.lethal)
        assert.are.equal(7, st2.damage)
    end)

    it(
        "DM18. the decision body marks a Demand prompt (`demand`), names the target; a cast-cost one is unmarked",
        function()
            board({ HEAL })
            answer_incidental()
            die(15)
            door()
            local d = State.pending_decision
            assert.are.equal("en", d.unit_id, "the unit the defender's seat decides about: its own, the target")
            dofile("lua/agent_view.lua")
            AgentView.C.me = "player2"
            local item = { pk = "player2", kind = "decision", decision = d }
            AgentView.options(item)
            local res = AgentView._l.describe(item)
            assert.is_true(res.demand)
            assert.are.equal(AgentView.code("en"), res.unit)
            assert.is_true(res.unit_mine)
            -- control: the same prompt type without the Demand context (Syphon / Harvest's cast-cost offer)
            local plain = {
                type = "optional_discard",
                player_key = "player2",
                context = { source = "Syphon", card_name = HEAL, candidates = { HEAL } },
            }
            local item2 = { pk = "player2", kind = "decision", decision = plain }
            AgentView.options(item2)
            assert.is_nil(AgentView._l.describe(item2).demand)
        end
    )

    it("DM19. a discard mirrors the physical card once (Legacies._mirror_hand_discard); a decline does not", function()
        local calls = {}
        local saved = Legacies._mirror_hand_discard
        Legacies._mirror_hand_discard = function(pk, name, source)
            calls[#calls + 1] = tostring(pk) .. "|" .. tostring(name) .. "|" .. tostring(source)
        end
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        State.resolve_decision({ card_name = HEAL })
        local got = calls
        calls = {}
        reset_all()
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        State.resolve_decision("decline")
        Legacies._mirror_hand_discard = saved
        assert.are.same({ "player2|" .. HEAL .. "|Demand Spell" }, got)
        assert.are.same({}, calls)
    end)

    it(
        "DM20. clobbered by another prompt: the 2 land exactly once, the line says why, the activation goes on",
        function()
            board({ HEAL })
            answer_incidental()
            die(15)
            door()
            local d = State.pending_decision
            assert.are.equal("optional_discard", d.type)
            local other_answered = 0
            State.set_pending_decision({
                type = "s205_clobber_probe",
                player_key = "player1",
                context = {},
                callback = function()
                    other_answered = other_answered + 1
                end,
            })
            assert.are.equal(12 - 7, State.units.en.health, chat())
            assert.is_truthy(chat():find("could not be shown", 1, true), chat())
            assert.are.same({ HEAL }, State.players.player2.hand)
            -- the activation's own menu is up again (the raised probe was displaced by the attack's tail, or is next)
            local guard = 0
            while pending_type() == "s205_clobber_probe" and guard < 3 do
                guard = guard + 1
                State.resolve_decision(nil)
            end
            assert.are.equal("action_choose_action", pending_type(), chat())
            assert.are.equal("he", State.current_activation.unit_id)
            -- a late answer to the displaced prompt changes nothing
            d.callback("decline")
            assert.are.equal(12 - 7, State.units.en.health)
        end
    )

    it("DM21. the attack deals once: a second answer after the first (a defensive guard) deals nothing", function()
        board({ HEAL })
        answer_incidental()
        die(15)
        door()
        local d = State.pending_decision
        State.resolve_decision("decline")
        assert.are.equal(12 - 7, State.units.en.health)
        d.callback("decline")
        assert.are.equal(12 - 7, State.units.en.health, "no second damage packet")
    end)

    it("DM22. a game log that throws does not stop the attack (the chat line's GameLog.note is guarded)", function()
        local saved = GameLog and GameLog.note
        GameLog = GameLog or {}
        GameLog.note = function()
            error("s205 game log down")
        end
        board({ HEAL })
        answer_incidental()
        die(15)
        local ok, err = pcall(function()
            door()
            State.resolve_decision("decline")
        end)
        GameLog.note = saved
        assert.is_true(ok, tostring(err))
        assert.are.equal(12 - 7, State.units.en.health, chat())
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
describe("S205 Demand Spell: reload at the prompt (Flow class B)", function()
    it("DM16. the attack is lost: no damage, no discard, the AP stays spent, one notice names it", function()
        local store, n = {}, 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S205JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            return store[s] ~= nil and deep(store[s]) or nil
        end
        board({ HEAL })
        die(15)
        door()
        assert.are.equal("optional_discard", pending_type())
        assert.are.equal("B", Flow.CLASS.optional_discard)
        local saved = onSave()
        Actions._saved_activation = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal("he", State.current_activation.unit_id)
        assert.are.equal(1, ap(), "the AP stays spent")
        assert.are.equal(12, State.units.en.health, "no damage")
        assert.are.same({ HEAL }, State.players.player2.hand)
        local c = chat()
        assert.is_truthy(c:find("Demand Spell", 1, true), c)
        assert.is_truthy(c:find("no damage", 1, true), c)
    end)
end)
