-- S261 (S260 review): Caldera's Fist takes a destroyed item's ranged bonus back off on EVERY attack path.
--
-- July 2026 FAQ p24-25, WILL OF THE FORGE: "If a unit is equipped with an item that grants an effect that increases
-- [POW] or damage has that item destroyed by the Caldera's Fist ability, does the increase in [POW] or damage still
-- apply? A: No." The engine recomputes the attacker's damage before and after the item goes
-- (Legacies._attack_damage_now) with the damage's `source_context.attack_type`. Actions.perform_attack passed it;
-- the free / granted attack core, the granted AP-action attack, Fang of the Damned's attack, the skill attacks and
-- perform_attack's own Rush-of-Salvation absorber hit did not -- so a Hunter's Bow's Ranged Expert (+1 POW on a
-- ranged attack only) was read as 0 both times and stayed in the damage after the bow was destroyed.
--
-- Board: Red's Reckless Researcher `x` (ranged) carries a Hunter's Bow (Ranged Expert 1, Range 3); Red holds
-- Caldera's Fist and answers it with "cf1": destroy the bow, +2 damage on Red's own attack. Blue's Fleshripper `d`
-- stands 3.5" away. Die 15: a hit. The figure that must land: the attack's damage (the bow's +1 in it) - 1 + 2.
--
-- Every fixture unit and card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RESEARCHER = "Reckless Researcher" -- elite, ACC 3, RNG 4, Overwhelm
local FLESHRIPPER = "Fleshripper" -- DEF 12, HP 18
local BOW = "Hunter's Bow" -- Ranged Expert 1, Range 3
local FANG = "Fang of the Damned"
local RUSH = "Rush of Salvation"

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

local said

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
    said = {}
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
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
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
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
end)

local function chat()
    return table.concat(said, "\n")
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

---The board, Caldera's Fist answered "cf1" (the bow, +2) whenever offered; returns a table filled as the attack runs:
---`result` (the attack's result, its damage as rolled), `offers` (Caldera's Fist offers seen).
local function board(opts)
    opts = opts or {}
    Legacies.register("player1", "Caldera's Fist")
    card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER, opts.x_health)
    local ok, why = EffectRegistry.equip_attachment("x", BOW, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip the bow: " .. tostring(why))
    card_unit("d", "player2", { 0, 1, 3.5 }, FLESHRIPPER)
    if opts.absorber then
        card_unit("ab", "player2", { 4, 1, 3.5 }, FLESHRIPPER)
    end
    activate("x")
    local seen = { offers = 0, result = nil }
    local real_resolve = Combat.resolve_attack
    stub(Combat, "resolve_attack", function(a, t, ty, dv, o)
        local r = real_resolve(a, t, ty, dv, o)
        if a == "x" and not (o and o.preview) then
            seen.result = r
            seen.attack_type = ty
        end
        return r
    end)
    State._decision_auto_resolver = function(d)
        if d.type == "calderas_fist" then
            seen.offers = seen.offers + 1
            return { card_name = "cf1" }
        end
        if d.type == "knockback_decision" then
            return { distance = 0 }
        end
        return nil
    end
    Combat._die_override = 15
    Combat._die_override_persist = true
    return seen
end

---Pass every prompt still up (the auto-resolver answers the rest).
local function drive(answer)
    for _ = 1, 40 do
        local pd = State.pending_decision
        if not pd then
            return
        end
        State.resolve_decision(answer and answer(pd) or nil)
    end
end

---The ranged damage the attack rolled must be the Researcher's printed hit with the bow's +1; the landed damage
---must be that - 1 (the bow leaves) + 2 (Caldera's Fist).
local function assert_landed(seen, victim, extra)
    local s = chat()
    assert.are.equal(1, seen.offers, "PRECONDITION: one Caldera's Fist offer: " .. s)
    assert.is_table(seen.result, "PRECONDITION: the attack rolled: " .. s)
    assert.are.equal("ranged", seen.attack_type, "PRECONDITION: a ranged attack")
    assert.are.equal("hit", seen.result.result_type, "PRECONDITION: die 15 hits: " .. s)
    local printed = Bridge._map_card_stats(CARD_DB[RESEARCHER])
    local pow_hit = tonumber(tostring(printed.pow):match("^(%d+)"))
    assert.is_number(pow_hit, "fixture: the Researcher's printed POW " .. tostring(printed.pow))
    local rolled = seen.result.damage
    assert.are.equal(pow_hit + 1 + (extra or 0), rolled, "PRECONDITION: the roll counted the bow's Ranged Expert 1")
    local lost = 18 - State.units[victim].health
    assert.are.equal(rolled - 1 + 2, lost, "the bow's +1 leaves with it (FAQ p25), Caldera's +2 lands: " .. s)
    for _, a in ipairs(State.units.x and State.units.x.attachments or {}) do
        assert.are_not.equal(BOW, a, "the bow was destroyed")
    end
end

describe("S261 CA -- Caldera's Fist and a destroyed Hunter's Bow, on every attack path", function()
    it("CA1. control: a ranged attack action (Actions.perform_attack)", function()
        local seen = board()
        Actions.perform_attack("x", "d", "ranged", function() end)
        drive()
        assert_landed(seen, "d")
    end)

    it("CA2. a free ranged attack (Actions._resolve_free_attack)", function()
        local seen = board()
        local got = {}
        Actions._resolve_free_attack("x", "d", "ranged", nil, function(r)
            got[#got + 1] = r
        end)
        drive()
        assert.are.equal(1, #got, chat())
        assert_landed(seen, "d")
    end)

    it("CA3. a granted ranged attack (Actions.execute_granted_attack)", function()
        local seen = board()
        table.insert(State.current_activation.granted_actions, { unit_id = "x", action = "attack" })
        local got = {}
        Actions.execute_granted_attack("x", "d", "ranged", function(r)
            got[#got + 1] = r
        end)
        drive()
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason))
        assert_landed(seen, "d")
    end)

    it("CA4. a granted AP-action ranged attack (Actions.execute_granted_ap_action)", function()
        local seen = board()
        table.insert(State.current_activation.granted_actions, { unit_id = "x", action = "ap_action", ap_budget = 1 })
        local got = {}
        Actions.execute_granted_ap_action("x", "attack", { target_id = "d", attack_type = "ranged" }, function(r)
            got[#got + 1] = r
        end)
        drive()
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason))
        assert_landed(seen, "d")
    end)

    it("CA5. Fang of the Damned's ranged attack (Actions.use_fang)", function()
        local seen = board()
        State.units.x.max_health = 30
        State.units.x.health = 30
        local ok, why = EffectRegistry.equip_attachment("x", FANG, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equip Fang: " .. tostring(why))
        local got = {}
        Actions.use_fang("x", "d", "ranged", function(r)
            got[#got + 1] = r
        end)
        drive()
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason))
        assert_landed(seen, "d")
    end)

    it("CA6. a skill attack: Overwhelm (ranged)", function()
        local seen = board()
        local got = {}
        APSkills.use_skill("x", "Overwhelm", { "d" }, function(r)
            got[#got + 1] = r
        end)
        drive()
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid ~= false, tostring(got[1].reason))
        assert_landed(seen, "d")
    end)

    it("CA7. a ranged attack action whose damage a Rush of Salvation absorber takes (perform_attack)", function()
        local seen = board({ absorber = true })
        State.players.player2.hand = { RUSH }
        local rushed = 0
        local base = State._decision_auto_resolver
        State._decision_auto_resolver = function(pd)
            local w = pd.type == "swift_reaction" and pd.context and pd.context.window_type
            if w == "attack_declared" and pd.player_key == "player2" and rushed == 0 then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 0, 1, 5.1 } } }
            end
            return base(pd)
        end
        Actions.perform_attack("x", "d", "ranged", function() end)
        drive()
        assert.are.equal(1, rushed, "PRECONDITION: Rush of Salvation cast: " .. chat())
        assert.are.equal(18, State.units.d.health, "PRECONDITION: the absorber took it: " .. chat())
        assert_landed(seen, "ab")
    end)

    it("CA9. Divine Retribution's own attack (a ranged answer from the ally whose damage was prevented)", function()
        local seen = board()
        Legacies.register("player1", "Divine Retribution")
        local base = State._decision_auto_resolver
        local offered = 0
        State._decision_auto_resolver = function(d)
            if d.type == "divine_retribution" then
                offered = offered + 1
                return { attack = true }
            end
            return base(d)
        end
        -- Blue's attack on x was fully prevented (the event the damage pipeline fires, combat.lua `prevented`):
        -- "that ally may perform an attack against that enemy". d stands 3.5" away: out of melee, in range 4.
        assert.is_false(Combat.validate_melee_attack("x", "d").valid, "PRECONDITION: no melee from x to d")
        assert.is_true(Combat.validate_ranged_attack("x", "d").valid, "PRECONDITION: x can shoot d")
        Events.fire("on_damage_prevented", { source = "attack", target_id = "x", source_unit_id = "d", amount = 4 })
        drive()
        assert.are.equal(1, offered, "PRECONDITION: Divine Retribution offered its attack: " .. chat())
        assert_landed(seen, "d")
    end)
end)

describe("S261 CA -- the agent view names the damage that lands (AB.calderas_after / item_damage_share)", function()
    it(
        "CA8. a free ranged attack with the bow: Red's Caldera's Fist prompt reads 4 -> 5, the engine lands 5",
        function()
            local seen = board()
            dofile("lua/agent_view.lua")
            local AV = AgentView
            AV.C.me = "player1"
            AV._rc = {}
            AV.cur = AV.cur or { id = 0 }
            AV.journal_register()
            local info = nil
            local base = State._decision_auto_resolver
            State._decision_auto_resolver = function(d)
                if d.type == "calderas_fist" then
                    local t = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
                    info = type(t) == "table" and table.concat(t, "\n") or tostring(t)
                end
                return base(d)
            end
            Actions._resolve_free_attack("x", "d", "ranged", nil, function() end)
            drive()
            assert_landed(seen, "d")
            local rolled = seen.result.damage
            local landed = 18 - State.units.d.health
            assert.is_string(info, "the prompt was read")
            assert.truthy(info:find("the attack deals " .. rolled .. " -> " .. landed, 1, true), info)
        end
    )
end)

-- =========================================================================
-- CR. Retaliations and free hits (Combat.resolve_retaliation)
-- =========================================================================
--
-- Every retaliation and engagement free hit resolves as a MELEE attack (combat.lua Combat.resolve_retaliation:
-- Combat.resolve_attack(..., "melee", ...); Counterattack and Riposte answer through it too,
-- Templates.answer_card_attack). Its damage named no attack_type, so Caldera's Fist recounted the retaliator's
-- damage with none: a destroyed item's melee-only bonus would have stayed in. (No shipped ITEM grants a melee-only
-- bonus today -- Melee Expert sits on Reaper's Edge, a relic, which Caldera's Fist cannot destroy -- so the
-- recount's attack type is read directly here, beside the landed figure.)

local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local REVENANT = "Armored Revenant" -- Cleave, Counterattack
local HELMET = "Horned Helmet" -- Knockback 4, Power 1

describe("S261 CR -- Caldera's Fist on a retaliation recounts it as the melee attack it is", function()
    ---Spy on Caldera's recount: the attack types it was asked for, for the unit `uid`.
    local function spy_recount(uid)
        local types = {}
        local real = Legacies._attack_damage_now
        stub(Legacies, "_attack_damage_now", function(a, t, r, ty)
            if a == uid then
                types[#types + 1] = tostring(ty)
            end
            return real(a, t, r, ty)
        end)
        return types
    end

    ---Red's Armored Revenant `rev` (Horned Helmet; Red holds Caldera's Fist) beside Blue's Raider `a`. Caldera's
    ---Fist is answered "cf1" (the Helmet, +2) only on `rev`'s own swing; declined on Blue's.
    local function retal_board()
        Legacies.register("player1", "Caldera's Fist")
        card_unit("rev", "player1", { 0, 1, 0 }, REVENANT)
        local ok, why = EffectRegistry.equip_attachment("rev", HELMET, nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equip the Helmet: " .. tostring(why))
        card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER, 40)
        State.units.a.max_health = 40
        local seen = { offers = 0 }
        local real_resolve = Combat.resolve_attack
        stub(Combat, "resolve_attack", function(x, t, ty, dv, o)
            local r = real_resolve(x, t, ty, dv, o)
            if x == "rev" and not (o and o.preview) then
                seen.result = r
            end
            return r
        end)
        State._decision_auto_resolver = function(d)
            if d.type == "calderas_fist" then
                if d.context and d.context.attacker_id == "rev" then
                    seen.offers = seen.offers + 1
                    return { card_name = "cf1" }
                end
                return nil
            end
            if d.type == "knockback_decision" then
                return { distance = 0 }
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        return seen
    end

    local function assert_recount(seen, types)
        local s = chat()
        assert.are.equal(1, seen.offers, "PRECONDITION: one Caldera's Fist offer on the retaliator's swing: " .. s)
        assert.is_table(seen.result, s)
        assert.are.equal("hit", seen.result.result_type, "PRECONDITION: die 15 hits: " .. s)
        local lost = 40 - State.units.a.health
        assert.are.equal(seen.result.damage - 1 + 2, lost, "the Helmet's Power 1 leaves, Caldera's +2 lands: " .. s)
        assert.is_true(#types >= 2, "the recount ran (before and after): " .. s)
        for _, ty in ipairs(types) do
            assert.are.equal("melee", ty, "the retaliation is recounted as a melee attack")
        end
    end

    it("CR1. a retaliation (Combat.resolve_retaliation, kind retaliation)", function()
        local seen = retal_board()
        local types = spy_recount("rev")
        local done = 0
        Combat.resolve_retaliation("rev", "a", function()
            done = done + 1
        end, "retaliation")
        drive()
        assert.are.equal(1, done, chat())
        assert_recount(seen, types)
    end)

    it("CR2. an engagement free hit (Combat.resolve_retaliation, kind free_hit)", function()
        local seen = retal_board()
        local types = spy_recount("rev")
        local done = 0
        Combat.resolve_retaliation("rev", "a", function()
            done = done + 1
        end, "free_hit")
        drive()
        assert.are.equal(1, done, chat())
        assert_recount(seen, types)
    end)

    it("CR3. the Revenant's Counterattack after Blue's melee attack (through the attack's own door)", function()
        local seen = retal_board()
        local types = spy_recount("rev")
        activate("a")
        local r = nil
        Actions.perform_attack("a", "rev", "melee", function(res)
            r = res
        end)
        drive()
        assert.is_table(r, "the attack resolved: " .. chat())
        assert_recount(seen, types)
    end)
end)
