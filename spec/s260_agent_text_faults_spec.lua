-- S260: text faults in what an agent seat is shown (lua/agent_view.lua), seen in a recorded headless game (Sigrith v
-- Auric, both Hard). The connector's own faults (the AFTER / ECHO lines, a husk stop's exposure, the Divine
-- Retribution words) are in scripts/agent_bridge/tests/test_s260.py.
--
--   F1  Knockback after a Wild Strike hit: the prompt said "pending_damage 3" / "AT STAKE ... damage 3" and the unit
--       lost 5. Wild Strike: "On a hit, this attack deals 2 extra damage." The skill attack adds the +2 to the amount
--       it lands, not to result.damage; the pre-damage event now carries that amount (effects/skills.lua) and the
--       Knockback handler reads it (effects/registry.lua). The rule order is unchanged.
--   F3  Caldera's Fist destroying the ATTACKER's Horned Helmet: the [OPP] line said "deals 2 extra damage (6 -> 8)"
--       and the target lost 7. The destroyed item's own Power 1 leaves with it (July 2026 FAQ p24-25, WILL OF THE
--       FORGE: "does the increase in [POW] or damage still apply? A: No."; effects/legacies.lua recomputes it).
--   F4  Call to Arms' "equip the item to which ally?" named no item. S261 (amended): the card now reveals FIRST and
--       asks after (spec/s261_call_to_arms_order_spec.lua), so both prompts name the revealed item and its text; the
--       S260 line ("no item is revealed yet") described the old blind order and is gone.
--   F6  Hit and Run's free move after a kill was labelled with the last grant card in the lines (Valorous Command).
--   F7  BEST SHOTS said "no unit of yours that can move can still act" while one that could move had not activated:
--       a Totem read first took the mobile unit's slot (`mobile and best or still`).
--
-- Card texts:
--   Horned Helmet: [skills: Knockback 4, Power 1]
--   Hit and Run: "Whenever this unit defeats an enemy, it may perform a free move."
--   Call to Arms: "Reveal one card at a time from the top of your deck until you reveal an item. You may play it
--     without spending echo or add it to your hand. Shuffle the rest of the cards revealed this way into your deck."
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, ACC 2, POW 4/2, DEF 12, HP 12
local FLESHRIPPER = "Fleshripper" -- DEF 12, HP 18
local HELMET = "Horned Helmet" -- Knockback 4, Power 1
local SKIRMISHER = "Twinblades Skirmisher" -- Hit and Run, Onslaught
local TOTEM = "Primal Totem" -- no SPD
local CALL = "Call to Arms"
local MAULER = "Cabra Mauler" -- basic, ACC 3, POW 3/2, Knockback 4, Wild Strike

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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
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
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function text_of(x)
    if type(x) == "table" then
        return table.concat(x, "\n")
    end
    return tostring(x)
end

-- =========================================================================
describe("S260 F1: the Knockback prompt names the damage that lands", function()
    before_each(fresh)
    after_each(teardown)

    ---Blue's attacker `a` hits Red's Fleshripper `d` (die 15); the Knockback prompt is read and answered "no push".
    ---Returns the prompt's context pending_damage, the view's stakes damage and the damage `d` lost.
    local function knockback(card, item, go)
        card_unit("a", "player2", { 0, 1, 0 }, card)
        if item then
            local ok, why = EffectRegistry.equip_attachment("a", item, nil, { reason = "transfer" })
            assert.is_true(ok and true or false, "fixture: equip: " .. tostring(why))
        end
        card_unit("d", "player1", { 1.6, 1, 0 }, FLESHRIPPER)
        activate("a")
        local AV = view("player2")
        local pend, st, asked = nil, nil, 0
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                asked = asked + 1
                pend = d.context.pending_damage
                st = AV.prompt_stakes(d)
                return { distance = 0 }
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        go()
        assert.are.equal(1, asked, "PRECONDITION: one Knockback prompt")
        return pend, st, 18 - State.units.d.health
    end

    it("F1a. Wild Strike's hit: the prompt says 5, the hit lands 5", function()
        local pend, st, lost = knockback(MAULER, nil, function()
            APSkills.use_skill("a", "Wild Strike", { "d" }, function() end)
        end)
        assert.are.equal(5, lost, "PRECONDITION: 3 POW + 2 (Wild Strike)")
        assert.are.equal(5, pend)
        assert.are.equal(5, st.damage)
        assert.are.equal(5, st.pending)
    end)

    it("F1b. control: a plain attack's prompt keeps the result's damage, as landed", function()
        local pend, st, lost = knockback(RAIDER, HELMET, function()
            Actions.perform_attack("a", "d", "melee", function() end)
        end)
        assert.are.equal(5, lost, "4 POW + Power 1")
        assert.are.equal(5, pend)
        assert.are.equal(5, st.damage)
    end)
end)

-- =========================================================================
describe("S260 F3: Caldera's Fist names the damage that lands", function()
    before_each(fresh)
    after_each(teardown)

    ---Blue's Raider `a` with a Horned Helmet hits Red's Fleshripper `d`; Blue answers Caldera's Fist with `key`
    ---(cf1 = +2 on its own attack). Returns the [OPP] line Red reads, the info Blue reads at the prompt, and the
    ---damage `d` lost.
    local function caldera(key)
        Legacies.register("player2", "Caldera's Fist")
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        local ok, why = EffectRegistry.equip_attachment("a", HELMET, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equip: " .. tostring(why))
        card_unit("d", "player1", { 1.6, 1, 0 }, FLESHRIPPER)
        activate("a")
        local AV = view("player1")
        AV.journal_register()
        local line, info, offers = nil, nil, 0
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                return { distance = 0 }
            end
            if d.type == "calderas_fist" then
                offers = offers + 1
                line = AV.opp_answer_text(d, "me", { card_name = key }, "plain", function()
                    return false
                end)
                info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {}))
                return { card_name = key }
            end
            return nil
        end
        Combat._die_override = 15 -- 15 + 2 vs DEF 12: a hit, POW 4 + Power 1
        Combat._die_override_persist = true
        local result = nil
        Actions.perform_attack("a", "d", "melee", function(r)
            result = r
        end)
        assert.is_table(result, "the attack resolved")
        assert.are.equal(5, result.damage, "PRECONDITION: the roll counted the Helmet's Power 1")
        assert.are.equal(1, offers, "PRECONDITION: one Caldera's Fist offer")
        return line, info, 18 - State.units.d.health
    end

    it("F3a. +2 with the attacker's own Horned Helmet: 5 -> 6 (its Power 1 leaves with it), as dealt", function()
        local line, info, lost = caldera("cf1")
        assert.are.equal(6, lost, "the engine: 5 - 1 + 2")
        assert.is_string(line)
        assert.truthy(line:find("(5 -> 6;", 1, true), line)
        assert.truthy(line:find("the 1 Horned Helmet added leaves with it", 1, true), line)
        assert.falsy(line:find("5 -> 7", 1, true), line)
        assert.truthy(info:find("the attack deals 5 -> 6", 1, true), info)
    end)

    it("F3b. -2 with the same item: 5 -> 2, as dealt", function()
        local line, _, lost = caldera("cf2")
        assert.are.equal(2, lost, "the engine: 5 - 1 - 2")
        assert.truthy(line:find("(5 -> 2;", 1, true), line)
    end)

    it("F3c. control: the record of the damage is put back exactly (registry, handlers, slot)", function()
        Legacies.register("player2", "Caldera's Fist")
        card_unit("a", "player2", { 0, 1, 0 }, RAIDER)
        EffectRegistry.equip_attachment("a", HELMET, nil, { reason = "transfer" })
        card_unit("d", "player1", { 1.6, 1, 0 }, FLESHRIPPER)
        local AV = view("player1")
        local att, list, hs = State.units.a.attachments, EffectRegistry._by_unit.a, Events._handlers.on_compute_stat
        local n_eff = 0
        for _ in pairs(EffectRegistry._effects) do
            n_eff = n_eff + 1
        end
        local share = AV.item_damage_share("a", HELMET, "d", { result_type = "hit", attack_type = "melee" }, "melee")
        assert.are.equal(1, share)
        assert.are.equal(att, State.units.a.attachments)
        assert.are.equal(list, EffectRegistry._by_unit.a)
        assert.are.equal(hs, Events._handlers.on_compute_stat)
        local n2 = 0
        for _ in pairs(EffectRegistry._effects) do
            n2 = n2 + 1
        end
        assert.are.equal(n_eff, n2)
        assert.are.equal(1, Combat.effective_stat("a", "pow_mod", { attack_type = "melee" }), "Power 1 still on")
    end)
end)

-- =========================================================================
describe("S260 F4 (amended S261): Call to Arms' prompts name the revealed item", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "F4. the mode prompt and the ally prompt both name the item, with its text; nothing says 'not revealed'",
        function()
            local BOOTS = "Scout's Boots"
            card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("b", "player1", { 6, 1, 0 }, RAIDER)
            card_unit("e", "player2", { 30, 1, 0 }, RAIDER)
            State.players.player1.hand = { CALL }
            State.players.player1.deck = { "Healing Light", BOOTS, "Healing Light" }
            activate("c")
            Phases._action_spell("player1", CALL, nil)
            local pd = State.pending_decision
            assert.is_table(pd, "PRECONDITION: the mode prompt")
            assert.are.equal("action_select_spell_slot_mode", pd.type)
            local AV = view("player1")
            local info1 =
                text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = pd }, pd, pd.context, {}))
            State.resolve_decision({ card_name = "play" })
            local pd2 = State.pending_decision
            assert.is_table(pd2, "PRECONDITION: the ally prompt")
            assert.are.equal("action_select_spell_target", pd2.type)
            assert.truthy(pd2.context.prompt:find(BOOTS, 1, true), pd2.context.prompt)
            local info2 =
                text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = pd2 }, pd2, pd2.context, {}))
            local text = CARD_DB[BOOTS].ability_text
            for _, s in ipairs({ info1, info2 }) do
                assert.truthy(s:find("CALL TO ARMS: revealed " .. BOOTS, 1, true), s)
                if type(text) == "string" and text ~= "" then
                    assert.truthy(s:find(text, 1, true), s)
                end
                assert.falsy(s:find("not revealed", 1, true) or s:find("no item is revealed yet", 1, true), s)
            end
            -- the reveal is a read: the deck holds every card until the answer
            assert.are.equal(3, #State.players.player1.deck)
        end
    )
end)

-- =========================================================================
describe("S260 F6: Hit and Run's free move is labelled Hit and Run", function()
    before_each(fresh)
    after_each(teardown)

    it("F6. the grant names Hit and Run, not the last grant card in the lines", function()
        card_unit("s", "player2", { 0, 1, 0 }, SKIRMISHER)
        card_unit("e", "player1", { 20, 1, 0 }, RAIDER)
        activate("s")
        local AV = view("player2")
        -- the recorded game: a Valorous Command cast earlier in the same activation's lines
        AV.C.log = { "Blue casts Valorous Command on Twinblades Skirmisher." }
        Templates.offer_hit_and_run("s", function() end)
        local pd = State.pending_decision
        assert.is_table(pd, "PRECONDITION: the free move prompt")
        assert.are.equal("action_granted_move", pd.type)
        local info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = pd }, pd, pd.context, {}))
        assert.truthy(info:find("GRANT Hit and Run:", 1, true), info)
        assert.falsy(info:find("Valorous Command", 1, true), info)
        assert.truthy(info:find("free move", 1, true), info)
    end)
end)

-- =========================================================================
describe("S260 F7: BEST SHOTS names the closest unit that can still move", function()
    before_each(fresh)
    after_each(teardown)

    it("F7. a Totem nearer the enemy, read first, does not hide a mobile unit that has not activated", function()
        -- ids sort the Totem first: "a_totem" < "b_mob" < "z"
        card_unit("a_totem", "player1", { 0, 1, 0 }, TOTEM)
        card_unit("b_mob", "player1", { -12, 1, 0 }, SKIRMISHER)
        card_unit("z", "player2", { 40, 1, 0 }, RAIDER)
        local AV = view("player1")
        local ids = { "a_totem", "b_mob", "z" }
        assert.are.equal(0, #AV.shot_rows("player1", ids), "PRECONDITION: no attack is legal this round")
        local bs = AV.best_shots("player1", ids)
        assert.is_table(bs)
        assert.is_table(bs.none, "no shots: the closest pair")
        assert.are.equal(AV.code("b_mob"), bs.none.unit, "the unit that can move")
        assert.is_true(bs.none.spd > 0)
        assert.is_true(bs.none.moves > 0)
    end)

    it("F7 control: with no mobile unit able to act, the Totem is named (speed 0)", function()
        card_unit("a_totem", "player1", { 0, 1, 0 }, TOTEM)
        card_unit("b_mob", "player1", { -12, 1, 0 }, SKIRMISHER)
        State.units.b_mob.exhausted = true
        card_unit("z", "player2", { 40, 1, 0 }, RAIDER)
        local AV = view("player1")
        local bs = AV.best_shots("player1", { "a_totem", "b_mob", "z" })
        assert.are.equal(AV.code("a_totem"), bs.none.unit)
        assert.are.equal(0, bs.none.spd)
    end)
end)
