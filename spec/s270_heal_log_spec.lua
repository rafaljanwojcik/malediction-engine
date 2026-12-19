-- S270 item 3: heals reach the seat's events, named by their source; Fang of the Damned's 3 self-damage is named.
--   * the console (scripts/agent_bridge/bridge.lua AB.install_damage_log): C.log got "[damage]" lines only; a heal
--     (Dilemma of Fate's 8, Fang's +5 on a hit, Spelleater Mask's 5) made none, and Fang's own 3 read "lost 3 health
--     to an effect" (Actions.use_fang calls Combat.apply_damage(unit_id, 3) and Combat.recover_health(unit_id, 5)
--     with no context at all);
--   * the mod / mirror journal (lua/agent_view.lua H.on_damage_dealt, H.on_health_recovered): the same two names.
--
-- Every fixture unit is a REAL CARD_DB row; every heal and damage is the engine's own call.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human
local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local FANG = "Fang of the Damned"
local MASK = "Spelleater Mask"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
---Keep `tbl[key]` to put back at teardown (the bridge wraps engine functions for good).
local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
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
    State.round = 3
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
    stub(Bridge, "discard_hand_card_by_name", function() end)
    stub(Bridge, "discard_hand_card_with_retry", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
    keep(Combat, "apply_damage")
    keep(Combat, "recover_health")
    keep(Combat, "process_defeat")
    for _, name in ipairs({ "force_push", "force_pull", "teleport_unit", "fire_swap_moves" }) do
        keep(Movement, name)
    end
    keep(UI_Decision, "resolve")
    keep(Combat, "await_player_roll")
    keep(Combat, "resolve_attack")
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    if Events and Events.off then
        Events.off("agent_view_journal")
    end
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
    _tts_mock.restore()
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

---The console's bridge with its damage log installed; returns AB and the console's log.
local function console()
    rawset(_G, "GAME_REF", Game)
    local log = {}
    rawset(_G, "C", {
        me = "player1",
        log = log,
        offered = function(_, list)
            return list
        end,
    })
    local AB = dofile("scripts/agent_bridge/bridge.lua")
    AB.install_damage_log()
    return AB, log
end

---The mod's journal (the mirror reads its lines): AgentView installed for `pk`.
local function journal(pk)
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = pk
    AV.install(pk)
    return AV
end

local function find(list, s)
    for _, l in ipairs(list) do
        if tostring(l):find(s, 1, true) then
            return l
        end
    end
    return nil
end

---Fang of the Damned: `k` (hp 12, health 10) hits `e`; returns the use's result.
local function fang_hit()
    card_unit("k", "player1", { 0, 1, 0 }, RAIDER, 10)
    equip("k", FANG)
    card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
    activate("k")
    -- (a view was built before the step, as in a game: it arms the attack watch, AV.attack_watch_ensure)
    if AgentView and AgentView.attack_watch_ensure then
        AgentView.attack_watch_ensure()
    end
    Combat._die_override = 15
    Combat._die_override_persist = true
    local res = nil
    Actions.use_fang("k", "e", "melee", function(r)
        res = r
    end)
    assert.is_table(res, "PRECONDITION: Fang resolved")
    assert.is_true(State.current_activation.fang_used, "PRECONDITION: Fang used")
    return res
end

---Dilemma of Fate, the opponent's choice "heal" on Red's `a` (a Raider at 2 health).
local function dilemma_heal()
    card_unit("c", "player1", { -6, 1, 0 }, MASHR)
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 2)
    activate("c")
    State.players.player1.hand = { "Dilemma of Fate" }
    Phases._action_spell("player1", "Dilemma of Fate", { "heal", "a" })
    assert.are.equal(10, State.units.a.health, "PRECONDITION: healed 8")
end

describe("S270 item 3: the console's event lines", function()
    before_each(fresh)
    after_each(teardown)

    it("C1. Dilemma of Fate's heal is a line: who, old -> new, the amount, the spell", function()
        local _, log = console()
        dilemma_heal()
        assert.truthy(
            find(log, "[heal] \1a\1 (Boneclaw Raider) 2 -> 10 (healed 8, Dilemma of Fate)"),
            table.concat(log, " | ")
        )
    end)

    it(
        "C2. Fang of the Damned: its 3 is named, its +5 on a hit is a line naming it, the 3 is the unit's own",
        function()
            local AB, log = console()
            fang_hit()
            local all = table.concat(log, " | ")
            assert.truthy(find(log, "[damage] \1k\1 (Boneclaw Raider) lost 3 health to Fang of the Damned"), all)
            assert.falsy(find(log, "lost 3 health to an effect"), all)
            assert.truthy(find(log, "[heal] \1k\1 (Boneclaw Raider) 7 -> 12 (healed 5, Fang of the Damned)"), all)
            assert.are.equal(3, AB.self_lost_of("k"), "a cost the unit's own side paid")
        end
    )

    it("C3. Spelleater Mask's 5 is a line naming it", function()
        local _, log = console()
        card_unit("m", "player1", { 0, 1, 0 }, RAIDER, 4)
        equip("m", MASK)
        activate("m")
        State.players.player1.hand = { "Twin Flames" }
        local res = nil
        Actions.use_spelleater("m", "Twin Flames", function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "PRECONDITION: the Mask used")
        assert.truthy(
            find(log, "[heal] \1m\1 (Boneclaw Raider) 4 -> 9 (healed 5, Spelleater Mask)"),
            table.concat(log, " | ")
        )
    end)

    it("C4. a heal of no named source still makes a line; a heal at full health makes none", function()
        local _, log = console()
        card_unit("u", "player1", { 0, 1, 0 }, RAIDER, 5)
        Combat.recover_health("u", 2)
        Combat.recover_health("u", 2, { source = "skill", skill_name = "Regeneration" })
        State.units.u.health = State.units.u.max_health
        Combat.recover_health("u", 2, { source = "skill", skill_name = "Regeneration" })
        local all = table.concat(log, " | ")
        assert.truthy(find(log, "[heal] \1u\1 (Boneclaw Raider) 5 -> 7 (healed 2)"), all)
        assert.truthy(find(log, "[heal] \1u\1 (Boneclaw Raider) 7 -> 9 (healed 2, Regeneration)"), all)
        assert.are.equal(2, #log, all)
    end)
end)

describe("S270 item 3: the mod / mirror journal names the same sources", function()
    before_each(fresh)
    after_each(teardown)

    it("J1. Fang of the Damned's 3 and its +5", function()
        local AV = journal("player1")
        fang_hit()
        local ev = AV.journal_events("player1")
        local all = table.concat(ev, " | ")
        assert.truthy(all:find("10 -> 7 hp (Fang of the Damned)", 1, true), all)
        assert.falsy(all:find("10 -> 7 hp (an effect)", 1, true), all)
        assert.truthy(all:find("7 -> 12 hp (healed 5, Fang of the Damned)", 1, true), all)
    end)

    it("J2. Dilemma of Fate's heal names the spell", function()
        local AV = journal("player1")
        dilemma_heal()
        local all = table.concat(AV.journal_events("player1"), " | ")
        assert.truthy(all:find("2 -> 10 hp (healed 8, Dilemma of Fate)", 1, true), all)
    end)

    it("J3. one Fang use names one cost: a later effect's damage to the bearer is not Fang's", function()
        local AV = journal("player1")
        fang_hit()
        Combat.apply_damage("k", 1)
        local all = table.concat(AV.journal_events("player1"), " | ")
        assert.truthy(all:find("12 -> 11 hp (an effect)", 1, true), all)
    end)
end)

-- =========================================================================
describe("S270 fix round: what a heal or a cost is named for", function()
    before_each(fresh)
    after_each(teardown)

    ---Fang of the Damned used with its free attack MISSING (a natural 1): no +5.
    local function fang_miss()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER, 10)
        equip("k", FANG)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("k")
        if AgentView and AgentView.attack_watch_ensure then
            AgentView.attack_watch_ensure()
        end
        Combat._die_override = 1
        Combat._die_override_persist = true
        Actions.use_fang("k", "e", "melee", function() end)
        assert.is_true(State.current_activation.fang_used, "PRECONDITION: Fang used")
        assert.are.equal(7, State.units.k.health, "PRECONDITION: the 3 paid, no heal")
    end

    it("F1. console: after a Fang use that missed, a heal of no context is not named Fang", function()
        local _, log = console()
        fang_miss()
        Combat.recover_health("k", 5)
        local all = table.concat(log, " | ")
        assert.truthy(find(log, "[heal] \1k\1 (Boneclaw Raider) 7 -> 12 (healed 5)"), all)
        assert.falsy(all:find("12 (healed 5, Fang", 1, true), all)
    end)

    it("F2. console: a heal asking other than 5 after a Fang hit is not named Fang", function()
        local _, log = console()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER, 6)
        equip("k", FANG)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("k")
        AgentView.attack_watch_ensure()
        -- Fang's attack hits, but its +5 is spent elsewhere: set a record of a hit and no relic heal yet
        Combat._die_override = 15
        Combat._die_override_persist = true
        local real = Combat.recover_health
        Combat.recover_health = function() end -- the engine's own +5 suppressed for this case
        Actions.use_fang("k", "e", "melee", function() end)
        Combat.recover_health = real
        Combat.recover_health("k", 2)
        local all = table.concat(log, " | ")
        assert.truthy(all:find("(healed 2)", 1, true), all)
        assert.falsy(all:find("healed 2, Fang", 1, true), all)
    end)

    it("F3. journal: after a Fang use that missed, a heal of no context is not named Fang", function()
        local AV = journal("player1")
        fang_miss()
        Combat.recover_health("k", 2)
        local all = table.concat(AV.journal_events("player1"), " | ")
        assert.truthy(all:find("7 -> 9 hp (healed 2)", 1, true), all)
        assert.falsy(all:find("healed 2, Fang", 1, true), all)
    end)

    it("F4. console twin of J3: one Fang use names one cost; a later effect's damage is not Fang's", function()
        local _, log = console()
        fang_hit()
        Combat.apply_damage("k", 1)
        local all = table.concat(log, " | ")
        assert.truthy(find(log, "[damage] \1k\1 (Boneclaw Raider) lost 1 health to an effect"), all)
        assert.falsy(all:find("lost 1 health to Fang", 1, true), all)
    end)

    it("F5. console: a heal by another unit names the healer", function()
        local _, log = console()
        card_unit("u", "player1", { 0, 1, 0 }, RAIDER, 5)
        card_unit("h", "player1", { 3, 1, 0 }, MASHR)
        Combat.recover_health("u", 2, { source = "skill", skill_name = "Heal", source_unit_id = "h" })
        local all = table.concat(log, " | ")
        assert.truthy(find(log, "[heal] \1u\1 (Boneclaw Raider) 5 -> 7 (healed 2, Heal) from \1h\1 (Mashr)"), all)
    end)

    it("F6. relic_source names the relic only for the active bearer", function()
        local AV = journal("player1")
        fang_hit()
        -- another unit (not the bearer, not active)
        card_unit("o", "player1", { -5, 1, 0 }, RAIDER, 5)
        assert.is_nil(AV.relic_source("o", "cost"))
        -- the bearer, no longer the active unit
        -- (a fresh store: the cost was named once already by the damage line)
        assert.are.equal("Fang of the Damned", AV.relic_source("k", "cost", {}), "PRECONDITION: named while active")
        local act = State.current_activation
        State.current_activation = { unit_id = "o", fang_used = true }
        assert.is_nil(AV.relic_source("k", "cost", {}))
        State.current_activation = act
        -- the bearer without the relic
        State.units.k.attachments = {}
        assert.is_nil(AV.relic_source("k", "cost", {}))
    end)
end)

describe("S270 second fix round: a heal larger than a relic's 5 is not the relic's", function()
    before_each(fresh)
    after_each(teardown)

    it("F7. journal: after a Fang hit whose own +5 did not come, an 8-point heal is not named Fang", function()
        local AV = journal("player1")
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER, 6)
        equip("k", FANG)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("k")
        AgentView.attack_watch_ensure()
        Combat._die_override = 15
        Combat._die_override_persist = true
        local real = Combat.recover_health
        Combat.recover_health = function() end -- the engine's own +5 suppressed for this case
        Actions.use_fang("k", "e", "melee", function() end)
        Combat.recover_health = real
        assert.are.equal(3, State.units.k.health, "PRECONDITION: the 3 paid, no +5")
        Combat.recover_health("k", 8)
        local all = table.concat(AV.journal_events("player1"), " | ")
        assert.truthy(all:find("3 -> 11 hp (healed 8)", 1, true), all)
        assert.falsy(all:find("healed 8, Fang", 1, true), all)
    end)
end)
