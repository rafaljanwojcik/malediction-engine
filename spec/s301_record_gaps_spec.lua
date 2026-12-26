-- S301: two record / display gaps closed, rules untouched.
--
--   A  A spell's attack (Rebounding Throw, Trial of Stone's two swings: Spells' _spell_attack) rolls and scores a
--      d20 like any attack but printed no result line and fired nothing a recorder could tap. It now prints the
--      shared attack line (Combat.announce_attack) and fires the record-only `on_spell_attack_result`; the match
--      recorder writes a `kind = "attack"` row for it (with `source`). `on_attack_result` is NOT fired for it (a
--      rules seam: Thunderous Devastation and others read it).
--   B  A relic handed over in the deploy-phase attachment swap fired no event (EffectRegistry.equip_attachment
--      fires on_item_equipped for items only: Hammerhaft's Heritage). The swap now fires the record-only
--      `on_attachment_swapped` per card moved; the recorder writes a `kind = "swap"` row. The claim row names the
--      relic, the husk and the claiming unit's card.
--
-- Every fixture unit, spell and attachment is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local Rec = Game.Recorder

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, RNG 0
local TRIAL = "Trial of Stone"
local THROW = "Rebounding Throw"
local SCOUT_BOOTS = "Scout's Boots"
local FILLER = "Valorous Command"
local REVENANT = "Armored Revenant"
local HELMET = "Horned Helmet"
local GAUNTLETS = "Feral Gauntlets"
local RELIC = "Boots of Celerity" -- relic

local said
local real_print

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

---Count the fires of each named event (a listener per name; the call goes on).
local function counters(names)
    local n = {}
    for _, name in ipairs(names) do
        n[name] = 0
        Events.on(name, function()
            n[name] = n[name] + 1
        end, { source_id = "s301_counter", priority = 1 })
    end
    return n
end

---The match recorder, its rows grouped by kind.
local function recorder()
    local rows = {}
    local h = Rec.install({
        emit = function(r)
            table.insert(rows, r)
        end,
        ids = {},
    })
    local function by(kind)
        local t = {}
        for _, r in ipairs(rows) do
            if r.kind == kind then
                t[#t + 1] = r
            end
        end
        return t
    end
    return h, by
end

local function chat()
    return table.concat(said, "\n")
end

local function lines_with(...)
    local needles = { ... }
    local k = 0
    for _, line in ipairs(said) do
        local all = true
        for _, s in ipairs(needles) do
            if not line:find(s, 1, true) then
                all = false
            end
        end
        if all then
            k = k + 1
        end
    end
    return k
end

-- =========================================================================
-- A. Spell attacks
-- =========================================================================

describe("S301 A -- a spell's attack prints its roll and is recorded, rules unchanged", function()
    local real_roll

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
        Flow._record = nil
        State.round = 2
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.bot_players = {}
        State.players.player1.deck = { FILLER, FILLER, FILLER }
        State.players.player2.deck = { FILLER, FILLER, FILLER }
        Combat._die_override = nil
        Combat._die_override_persist = false
        Phases._prompt_action = function() end
        said = {}
        real_print = _G.printToAll
        _G.printToAll = function(m)
            said[#said + 1] = tostring(m)
        end
        real_roll = Combat.roll_die
    end)

    after_each(function()
        Combat.roll_die = real_roll
        _G.printToAll = real_print
        State.set_bot_driving(false)
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.pending_decision = nil
        State._decision_queue = {}
        State.bot_players = {}
        Flow._record = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
        Events.restore(PRISTINE_EVENTS)
        _tts_mock.restore()
    end)

    local function dice(list)
        local i = 0
        Combat.roll_die = function(pk, cb, ctx)
            i = i + 1
            Combat._die_override = list[i] or list[#list]
            Combat._die_override_persist = false
            return real_roll(pk, cb, ctx)
        end
    end

    local function activate(uid)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = State.units[uid].owner
        Engagement.update()
        local r = Actions.begin_activation(uid)
        assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
    end

    local function cast(pk, name, targets)
        local got = {}
        Spells.play_spell(pk, name, targets, function(r)
            got[#got + 1] = r or true
        end)
        return got
    end

    it("A1. Rebounding Throw: one result line, one attack row with the roll; on_attack_result unfired", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("x", SCOUT_BOOTS, nil, { reason = "transfer" }) and true)
        State.players.player1.echo = 10
        State.players.player1.hand = { THROW }
        State.players.player2.hand = {}
        activate("x")
        dice({ 15 })
        local n = counters({ "on_attack_result", "on_attack_outcome", "on_attack_resolved", "on_spell_attack_result" })
        local h, by = recorder()
        local got = cast("player1", THROW, { "x", "d", SCOUT_BOOTS })
        h.stop()
        local s = chat()
        -- rules: the same hit for 4 + 2, the item back, the cast ends once
        assert.are.equal(12 - 6, State.units.d.health, s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, n.on_attack_result, "the rules seam's scope is unchanged")
        assert.are.equal(1, n.on_attack_outcome, s)
        assert.are.equal(0, n.on_attack_resolved, s)
        assert.are.equal(1, n.on_spell_attack_result, s)
        -- the line
        assert.are.equal(1, lines_with("Rebounding Throw attack", "d20=15", "acc=2", "= 17 vs def=12", "hit"), s)
        -- the row
        local atk = by("attack")
        assert.are.equal(1, #atk, s)
        assert.are.equal("Rebounding Throw attack", atk[1].source)
        assert.are.equal("x", atk[1].attacker)
        assert.are.equal("d", atk[1].target)
        assert.are.equal("player1", atk[1].seat)
        assert.are.equal("ranged", atk[1].attack_type)
        assert.are.equal("hit", atk[1].result)
        assert.are.equal(15, atk[1].die)
        assert.are.equal(17, atk[1].total)
        assert.are.equal(12, atk[1].def)
        assert.are.equal(6, atk[1].damage)
        -- the damage row names its dealer now (the attack was at its target)
        local dmg = by("dmg")
        assert.are.equal(1, #dmg, s)
        assert.are.equal("x", dmg[1].by)
    end)

    it("A2. Trial of Stone: a line and an attack row per swing; on_attack_result unfired", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player1.hand = { TRIAL }
        State.players.player2.hand = {}
        activate("x")
        dice({ 19, 3 })
        local n = counters({ "on_attack_result", "on_spell_attack_result" })
        local h, by = recorder()
        local got = cast("player1", TRIAL, { "x", "d" })
        h.stop()
        local s = chat()
        assert.are.equal(12 - 4, State.units.d.health, s)
        assert.are.equal(12 - 2, State.units.x.health, "the swing back grazes: " .. s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, n.on_attack_result, s)
        assert.are.equal(2, n.on_spell_attack_result, s)
        assert.are.equal(2, lines_with("Trial of Stone attack", "d20="), s)
        assert.are.equal(1, lines_with("Trial of Stone attack", "d20=19", "hit"), s)
        assert.are.equal(1, lines_with("Trial of Stone attack", "d20=3", "graze"), s)
        local atk = by("attack")
        assert.are.equal(2, #atk, s)
        assert.are.equal("x", atk[1].attacker)
        assert.are.equal(19, atk[1].die)
        assert.are.equal("hit", atk[1].result)
        assert.are.equal("Trial of Stone attack", atk[1].source)
        assert.are.equal("d", atk[2].attacker)
        assert.are.equal("player2", atk[2].seat)
        assert.are.equal(3, atk[2].die)
        assert.are.equal("graze", atk[2].result)
        assert.are.equal(2, atk[2].damage)
    end)

    it("A3. the game log line names the spell's attack (opts.log_tag)", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("x", SCOUT_BOOTS, nil, { reason = "transfer" }) and true)
        State.players.player1.echo = 10
        State.players.player1.hand = { THROW }
        State.players.player2.hand = {}
        activate("x")
        dice({ 15 })
        local tags = {}
        local real_ra = Combat.resolve_attack
        Combat.resolve_attack = function(a, t, ty, die, opts)
            tags[#tags + 1] = type(opts) == "table" and opts.log_tag or false
            return real_ra(a, t, ty, die, opts)
        end
        cast("player1", THROW, { "x", "d", SCOUT_BOOTS })
        Combat.resolve_attack = real_ra
        assert.are.same({ "Rebounding Throw attack" }, tags)
    end)
end)

-- =========================================================================
-- B. Deploy-phase relic swap; the claim row
-- =========================================================================

describe("S301 B -- a deploy-phase swap is recorded, relics included; the claim row names its unit", function()
    local saved = {}
    local function stub(tbl, key, fn)
        table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
        tbl[key] = fn
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.bot_players = {}
        State.remote_players = {}
        State.round = 2
        State.current_phase = "deploy"
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "item_equip",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
            swapped = { player1 = {}, player2 = {} },
        }
        State.players.player1.hand = {}
        State.players.player2.hand = {}
        UI_Decision.hide()
        said = {}
        stub(_G, "printToAll", function(msg)
            table.insert(said, tostring(msg))
        end)
        stub(_G, "broadcastToAll", function() end)
        stub(Bridge, "show_attack_target_buttons", function() end)
        stub(Bridge, "clear_unit_buttons", function() end)
        stub(Bridge, "hide_reinforcement_anchors", function() end)
        stub(Bridge, "get_deployable_cards", function()
            return {}
        end)
        stub(Bridge, "move_card_to_attachment_slot", function() end)
        stub(Bridge, "get_base_radius", function()
            return 0
        end)
        stub(Bridge, "within_rim", function(a, b, r)
            local ua, ub = State.units[a], State.units[b]
            if not ua or not ub then
                return false
            end
            return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= r + 0.001
        end)
    end)

    after_each(function()
        for i = #saved, 1, -1 do
            saved[i].tbl[saved[i].key] = saved[i].val
        end
        saved = {}
        State.bot_players = {}
        State.pending_decision = nil
        State._decision_queue = {}
        State.deploy_state = nil
        _tts_mock.restore()
    end)

    local function equip(uid, name, guid)
        assert(CARD_DB[name], "fixture drift: no CARD_DB row for " .. name)
        local ok, why = EffectRegistry.equip_attachment(uid, name, guid)
        assert(ok, "fixture: could not equip " .. name .. " on " .. uid .. ": " .. tostring(why))
    end

    local HOOKS = { "on_item_equipped", "on_item_destroyed", "on_item_unequipped", "on_attachment_swapped" }

    it("B1. a relic handed over: one swap row naming the new carrier; the item hooks stay silent", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        equip(b, RELIC, "gRelic")
        local n = counters(HOOKS)
        local h, by = recorder()
        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = b })
        State.resolve_decision({ target_id = a })
        h.stop()
        assert.are.same({ HELMET, RELIC }, State.units[a].attachments)
        assert.are.same({}, State.units[b].attachments)
        assert.are.equal(0, n.on_item_equipped, "a relic is no item (Hammerhaft's Heritage)")
        assert.are.equal(0, n.on_item_destroyed)
        assert.are.equal(1, n.on_attachment_swapped)
        local sw = by("swap")
        assert.are.equal(1, #sw, chat())
        assert.are.equal(RELIC, sw[1].card)
        assert.are.equal("relic", sw[1].card_type)
        assert.are.equal("b", sw[1].from_unit)
        assert.are.equal(REVENANT, sw[1].from_card)
        assert.are.equal("a", sw[1].to_unit)
        assert.are.equal(REVENANT, sw[1].to_card)
        assert.are.equal("player1", sw[1].seat)
        assert.are.equal(2, sw[1].round)
        assert.are.equal(0, #by("equip"), "no equip row for a relic, as before")
    end)

    it("B2. an item exchange: a swap row per card, the item hooks fire exactly as before", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        equip(b, GAUNTLETS, "gGaunt")
        local n = counters(HOOKS)
        local h, by = recorder()
        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = a })
        State.resolve_decision({ target_id = b })
        if State.pending_decision and State.pending_decision.type == "ability_choice" then
            State.resolve_decision("take1")
        end
        h.stop()
        assert.are.same({ GAUNTLETS }, State.units[a].attachments)
        assert.are.same({ HELMET }, State.units[b].attachments)
        -- the counts measured on the engine before S301 (each item: off with reason "swap", on with reason "swap")
        assert.are.equal(2, n.on_item_equipped)
        assert.are.equal(2, n.on_item_destroyed)
        assert.are.equal(2, n.on_attachment_swapped)
        local sw = by("swap")
        assert.are.equal(2, #sw)
        local seen = {}
        for _, r in ipairs(sw) do
            seen[r.card] = r.from_unit .. ">" .. r.to_unit
            assert.are.equal("attachment", r.card_type) -- CARD_DB names an item "attachment"
        end
        assert.are.equal("a>b", seen[HELMET])
        assert.are.equal("b>a", seen[GAUNTLETS])
        assert.are.equal(2, #by("equip"), "the equip rows are unchanged")
    end)

    it("B3. the claim row names the relic, the husk and the claiming unit", function()
        card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local h, by = recorder()
        -- Endgame.claim_relic's payload (lua/endgame.lua)
        Events.fire("on_relic_claimed", { unit_id = "a", husk_id = "husk_2", relic_name = RELIC, owner = "player1" })
        h.stop()
        local c = by("claim")
        assert.are.equal(1, #c)
        assert.are.equal("a", c[1].unit)
        assert.are.equal(REVENANT, c[1].card)
        assert.are.equal(RELIC, c[1].relic)
        assert.are.equal("husk_2", c[1].husk)
        assert.are.equal("player1", c[1].owner)
        assert.are.equal(Config.RELIC_CLAIM_MASTERY_BONUS, c[1].points)
    end)
end)
