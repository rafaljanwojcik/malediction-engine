-- S208 (Nar'Tak stage 11): the three simple spells.
--
--   Warana (Spell Channel, Basic, 2): "During this activation, an ally's next attack deals 2 extra damage.
--   Harvest 2: ..." (the Harvest half: spec/s208_warana_harvest_spec.lua)
--   Break the Striga (Spell Channel, Basic, 2): "During this activation, an ally's next attack deals X extra damage,
--   where X is the number of spells in the discard pile of the defender's owner."
--   Ritual of the Bloodfruit (Spell Swift, Elite, 3): "Until the end of this activation, an ally gets +1 POW, +2 SPD,
--   and +3 ACC."
--
-- Rulings (docs/decisions.md, Nar'Tak stage 11): Warana and Break the Striga follow Rites of Might, whose text is
-- the same ("During this activation, an ally's next attack deals X extra damage"): a CHOSEN ally (filter "allies"),
-- a one-shot on the attack's `bonus_damage` read (every result: hit, graze, critical hit, critical graze; a preview
-- does not spend it; any attack of that ally, a retaliation included, is "its next attack"), gone at the end of the
-- activation. Different spells stack; two casts of the SAME spell on one ally apply once (the Forced March ruling).
-- Break the Striga's X is read when the attack is made: the spell cards (channel and swift) in the discard pile of
-- the DEFENDER's owner at that moment. Ritual of the Bloodfruit: three named activation-scoped stat records (POW is
-- `pow_mod`), cleaned at the activation's end and rebuilt after a reload.
--
-- Every unit is a REAL CARD_DB row (Boneclaw Raider: ACC 2, POW 4/2, DEF 12, HP 12, SPD 6).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local WARANA = "Warana"
local STRIGA = "Break the Striga"
local RITUAL = "Ritual of the Bloodfruit"
local RITES = "Rites of Might"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light"
local UNMAKE = "Unmake"
local DROWN = "Drown in Oblivion"

local said

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
end

local saved_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health)
    card_name = card_name or RAIDER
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

local function cast(pk, name, targets)
    table.insert(State.players[pk].hand, name)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    assert.is_nil(State.pending_decision, "fixture: the cast raised a prompt")
    assert.is_true(got[1] ~= nil and got[1].valid == true, "cast refused: " .. tostring(got[1] and got[1].reason))
    return got[1]
end

---A melee attack of `a` on `t` with the die forced; returns the damage `t` lost.
local function attack(a, t, die)
    local before = State.units[t].health
    Combat._die_override = die
    local res
    Actions.perform_attack(a, t, "melee", function(r)
        res = r
    end)
    Combat._die_override = nil
    assert.is_true(res ~= nil and res.valid ~= false, "attack refused: " .. tostring(res and res.reason))
    return before - (State.units[t] and State.units[t].health or 0)
end

---Red's Raider `a` (active) engaged with Blue's Raider `e` (20 health, so nothing dies); a second Red Raider `b`
---engaged with `e` too. Red holds 20 echo.
local function board(opts)
    opts = opts or {}
    card_unit("a", "player1", { 0, 1, 0 })
    card_unit("b", "player1", { 2, 1, 1.5 })
    card_unit("e", "player2", { 0, 1, 1.5 })
    State.units.e.max_health = 30
    State.units.e.health = 30
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    if not opts.no_activate then
        activate("a")
    end
    assert.is_true(Combat.validate_melee_attack("a", "e").valid, "fixture: a can melee e")
end

local function records(kind)
    local out = {}
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if kind == nil or r.kind == kind then
            out[#out + 1] = r
        end
    end
    return out
end

local store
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

local function json_stub()
    store = {}
    local n = 0
    _G.JSON.encode = function(v)
        n = n + 1
        local key = "S208BJSON#" .. n
        store[key] = deep(v)
        return key
    end
    _G.JSON.decode = function(s)
        local v = store[s]
        if v == nil then
            return nil
        end
        return deep(v)
    end
end

local function round_trip()
    local saved = onSave()
    Actions._saved_activation = nil
    SpellsSwift.clear_open_reaction()
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Spells._activation_effects = {}
    State.init()
    onLoad(saved)
end

-- =========================================================================
describe("S208 the definitions", function()
    it("D1. the three cards are supported, priced and shaped as printed", function()
        for name, t in pairs({ [WARANA] = "channel", [STRIGA] = "channel", [RITUAL] = "swift" }) do
            assert.is_table(CARD_DB[name], name)
            assert.are.equal(t, CARD_DB[name].card_type, name)
            local def = Spells.DEFINITIONS[name]
            assert.is_table(def, name .. " has a definition")
            assert.are.equal(t, def.spell_type, name)
            assert.are.equal(CARD_DB[name].echo_cost, def.echo_cost, name)
            assert.is_nil(def.timing, name .. " has no reaction window")
        end
        -- the chosen ally: Rites of Might's filter for all three. The cards print "an ally", and the July 2026 FAQ
        -- (Entrap the Mind) calls a controlled enemy "just an ally", so a controlled unit is a legal target.
        assert.are.equal(Spells.DEFINITIONS[RITES].target_filter, Spells.DEFINITIONS[WARANA].target_filter)
        assert.are.equal("allies", Spells.DEFINITIONS[STRIGA].target_filter)
        assert.are.equal("allies", Spells.DEFINITIONS[RITUAL].target_filter)
        assert.are.equal(2, Spells.DEFINITIONS[WARANA].harvest)
        assert.is_nil(Spells.DEFINITIONS[STRIGA].harvest)
        -- not a damage spell (Legacies' damage list: Rites of Might is not either)
        for _, name in ipairs({ WARANA, STRIGA, RITUAL }) do
            assert.is_nil(Spells.DEFINITIONS[name].damage, name)
            assert.are_not.equal("damage_and_buff", Spells.DEFINITIONS[name].effect, name)
        end
    end)

    it("D2. Mystic Reverberation classes the three (swap: the ally is the spell's only unit answer)", function()
        assert.are.equal("swap", MysticReverberation.CLASS[WARANA])
        assert.are.equal("swap", MysticReverberation.CLASS[STRIGA])
        assert.are.equal("swap", MysticReverberation.CLASS[RITUAL])
    end)
end)

-- =========================================================================
describe("S208 Warana", function()
    it("W1. the next attack deals 2 extra on a hit; control: the same hit without Warana", function()
        board()
        assert.are.equal(4, attack("a", "e", 15), "control: a plain hit deals POW 4")
        reset_all()
        board()
        cast("player1", WARANA, { "a" })
        assert.are.equal(6, attack("a", "e", 15), "4 + 2")
    end)

    it("W2. a graze gets it too (2 + 2), and the bonus is then used up: the second attack deals 2", function()
        board()
        cast("player1", WARANA, { "a" })
        assert.are.equal(4, attack("a", "e", 3), "graze 2 + 2")
        assert.are.equal(2, attack("a", "e", 3), "used up by one attack")
        assert.is_true(records()[1].data.used == true)
    end)

    it("W3. only the chosen ally: another ally's attack gets nothing and leaves it up", function()
        board()
        cast("player1", WARANA, { "b" })
        assert.are.equal(4, attack("a", "e", 15), "a is not the ally Warana chose")
        assert.are.equal(2, Combat.preview_attack("b", "e", "melee", 15).bonus_damage, "still up for b")
    end)

    it("W4. a preview reports it and does not spend it", function()
        board()
        cast("player1", WARANA, { "a" })
        assert.are.equal(2, Combat.preview_attack("a", "e", "melee", 15).bonus_damage)
        assert.are.equal(2, Combat.preview_attack("a", "e", "melee", 15).bonus_damage)
        assert.are.equal(6, attack("a", "e", 15))
    end)

    it("W5. a retaliation of the ally is an attack: it takes the bonus (Rites of Might's reading)", function()
        board()
        cast("player1", WARANA, { "a" })
        local r = Combat.resolve_attack("a", "e", "melee", 15, { retaliation = true })
        assert.are.equal(2, r.bonus_damage)
        assert.are.equal(0, Combat.preview_attack("a", "e", "melee", 15).bonus_damage, "spent")
    end)

    it("W6. unused, it expires at the end of the activation", function()
        board()
        cast("player1", WARANA, { "a" })
        assert.are.equal(1, #records())
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(0, #records(), "the record is gone")
        assert.are.equal(0, Combat.effective_stat("a", "bonus_damage", { preview = true }))
    end)

    it("W7. two different spells stack on the same next attack: Warana + Rites of Might", function()
        board()
        cast("player1", WARANA, { "a" })
        -- one channel per activation (a Raider has no Dual Spell): the second record is the one a second resolution
        -- arms (a Dual Spell caster, or a Mystic Reverberation copy, reaches the same resolver)
        assert.is_false(Spells.can_play_spell("player1", RITES).valid, "fixture: one channel per activation")
        Spells._resolvers["rites_of_might"](Spells.DEFINITIONS[RITES], { "a" }, "player1")
        -- Rites' X: the engaged allies Red owns, a and b
        assert.are.equal(4 + 2 + 2, attack("a", "e", 15))
        assert.are.equal(0, Combat.preview_attack("a", "e", "melee", 15).bonus_damage, "both used up")
    end)

    it("W8. two casts of Warana on one ally apply once (the Forced March ruling), both are used", function()
        board()
        cast("player1", WARANA, { "a" })
        -- the second cast is armed directly (one channel per activation): the record a second resolution writes
        Spells._resolvers["warana"](Spells.DEFINITIONS[WARANA], { "a" }, "player1")
        assert.are.equal(2, #records())
        assert.are.equal(6, attack("a", "e", 15), "4 + 2, not 4 + 4")
        assert.are.equal(0, Combat.preview_attack("a", "e", "melee", 15).bonus_damage)
    end)

    it("W9. a reload keeps an unspent bonus; a spent one stays spent", function()
        json_stub()
        board()
        cast("player1", WARANA, { "a" })
        round_trip()
        assert.are.equal(2, Combat.preview_attack("a", "e", "melee", 15).bonus_damage, "unspent after the reload")
        assert.are.equal(6, attack("a", "e", 15))
        round_trip()
        assert.are.equal(0, Combat.preview_attack("a", "e", "melee", 15).bonus_damage, "spent stays spent")
    end)
end)

-- =========================================================================
describe("S208 Break the Striga", function()
    it("X1. X is read when the attack is made: the opponent's discard grows after the cast", function()
        board()
        State.players.player2.discard = {}
        cast("player1", STRIGA, { "a" })
        State.players.player2.discard = { HEAL, UNMAKE }
        assert.are.equal(4 + 2, attack("a", "e", 15))
    end)

    it("X2. only spell cards count, channel and swift; a unit card does not; banished cards do not", function()
        board()
        State.players.player2.discard = { HEAL, DROWN, RAIDER, "Tarok Beast" }
        State.players.player2.banished = { UNMAKE, UNMAKE }
        cast("player1", STRIGA, { "a" })
        assert.are.equal(2, NartakSpells.striga_x("e"))
        assert.are.equal(4 + 2, attack("a", "e", 3 + 12), "hit 4 + 2 spells")
    end)

    it("X3. the DEFENDER's owner's pile only: the caster's own discard (the Striga itself included) is not", function()
        board()
        State.players.player1.discard = { HEAL, UNMAKE, DROWN }
        State.players.player2.discard = { HEAL }
        cast("player1", STRIGA, { "a" })
        assert.is_true(#State.players.player1.discard >= 4, "fixture: the Striga is in Red's discard")
        assert.are.equal(1, NartakSpells.striga_x("e"))
        assert.are.equal(4 + 1, attack("a", "e", 15))
    end)

    it("X4. X = 0: the attack deals no extra and the bonus is still used up", function()
        board()
        State.players.player2.discard = { RAIDER }
        cast("player1", STRIGA, { "a" })
        assert.are.equal(4, attack("a", "e", 15))
        State.players.player2.discard = { HEAL, HEAL }
        assert.are.equal(4, attack("a", "e", 15), "the next attack is not 'the next attack' any more")
    end)

    it("X5. a graze takes X too; a preview reads the live X and does not spend it", function()
        board()
        State.players.player2.discard = { HEAL, UNMAKE, DROWN }
        cast("player1", STRIGA, { "a" })
        assert.are.equal(3, Combat.preview_attack("a", "e", "melee", 3).bonus_damage)
        table.insert(State.players.player2.discard, HEAL)
        assert.are.equal(4, Combat.preview_attack("a", "e", "melee", 3).bonus_damage)
        assert.are.equal(2 + 4, attack("a", "e", 3))
    end)

    it("X6. Striga stacks with Warana on the same attack (records armed by two resolutions)", function()
        board()
        State.players.player2.discard = { HEAL, UNMAKE, DROWN }
        cast("player1", STRIGA, { "a" })
        Spells._resolvers["warana"](Spells.DEFINITIONS[WARANA], { "a" }, "player1")
        assert.are.equal(4 + 3 + 2, attack("a", "e", 15))
    end)

    it("X7. a reload keeps it, and X is still read at the attack", function()
        json_stub()
        board()
        cast("player1", STRIGA, { "a" })
        round_trip()
        State.players.player2.discard = { HEAL }
        assert.are.equal(4 + 1, attack("a", "e", 15))
    end)

    it("X8. expires unused at the end of the activation", function()
        board()
        State.players.player2.discard = { HEAL }
        cast("player1", STRIGA, { "a" })
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.equal(0, #records())
        assert.are.equal(0, Combat.effective_stat("a", "bonus_damage", { defender_id = "e", preview = true }))
    end)
end)

-- =========================================================================
describe("S208 Ritual of the Bloodfruit", function()
    local function stats(uid)
        return {
            Combat.effective_stat(uid, "pow_mod"),
            Combat.effective_stat(uid, "spd"),
            Combat.effective_stat(uid, "acc"),
        }
    end

    it("R1. +1 POW, +2 SPD, +3 ACC on the ally until the end of the activation", function()
        board()
        assert.are.same({ 0, 6, 2 }, stats("a"), "control: the printed Raider")
        cast("player1", RITUAL, { "a" })
        assert.are.same({ 1, 8, 5 }, stats("a"))
        assert.are.same({ 0, 6, 2 }, stats("b"), "only the chosen ally")
        assert.are.equal(5, attack("a", "e", 15), "hit 4 + 1 POW")
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.same({ 0, 6, 2 }, stats("a"), "gone with the activation")
        assert.are.equal(0, #records())
    end)

    it("R2. +3 ACC turns a graze into a hit (die 8: 8 + 2 = 10 < 12; 8 + 5 = 13)", function()
        board()
        assert.are.equal("graze", Combat.preview_attack("a", "e", "melee", 8).result_type)
        cast("player1", RITUAL, { "a" })
        local r = Combat.preview_attack("a", "e", "melee", 8)
        assert.are.equal("hit", r.result_type)
        assert.are.equal(5, r.damage)
    end)

    it("R3. a swift: the other seat casts it on its own unit during Red's activation; it ends with it", function()
        board()
        card_unit("f", "player2", { -10, 1, -10 })
        State.players.player2.hand = { RITUAL }
        local list = SpellsSwift.proactive_window_swifts("player2")
        assert.is_true(list[1] == RITUAL, "offered at Blue's quiet-point window")
        local got
        Spells.play_spell("player2", RITUAL, { "f" }, function(r)
            got = r
        end)
        assert.is_true(got and got.valid == true, tostring(got and got.reason))
        assert.are.same({ 1, 8, 5 }, stats("f"))
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.same({ 0, 6, 2 }, stats("f"))
    end)

    it("R4. an enemy is not a target (an ally you own); two casts on one ally apply once", function()
        board()
        local targets = Phases._get_valid_spell_targets("player1", Spells.DEFINITIONS[RITUAL])
        local ids = {}
        for _, t in ipairs(targets) do
            ids[type(t) == "table" and t.unit_id or t] = true
        end
        assert.is_true(ids.a and ids.b, "own units are targets")
        assert.is_nil(ids.e, "the enemy is not")
        cast("player1", RITUAL, { "a" })
        cast("player1", RITUAL, { "a" })
        assert.are.same({ 1, 8, 5 }, stats("a"), "named: once")
        -- the resolver's own check (a replay that bypassed the slot filter): an enemy gets nothing
        local n = #records()
        Spells._resolvers["ritual_of_the_bloodfruit"](Spells.DEFINITIONS[RITUAL], { "e" }, "player1")
        assert.are.equal(n, #records())
        assert.are.same({ 0, 6, 2 }, stats("e"))
    end)

    it("fix round F4: a second cast on an ally holding a bonus is said in chat (and still resolves)", function()
        local function said_held(name)
            for _, m in ipairs(said) do
                if m:find("already has " .. name .. "'s bonus: a second cast adds nothing", 1, true) then
                    return true
                end
            end
            return false
        end
        board()
        cast("player1", RITUAL, { "a" })
        assert.is_false(said_held(RITUAL), "control: the first cast says nothing of it")
        cast("player1", RITUAL, { "a" })
        assert.is_true(said_held(RITUAL), table.concat(said, " | "))
        for _, name in ipairs({ WARANA, STRIGA }) do
            local def = Spells.DEFINITIONS[name]
            Spells._resolvers[def.effect](def, { "b" }, "player1")
            assert.is_false(said_held(name), name .. ": control")
            Spells._resolvers[def.effect](def, { "b" }, "player1")
            assert.is_true(said_held(name), name)
        end
    end)

    it("R5. a reload keeps the three bonuses; the activation's end then removes them", function()
        json_stub()
        board()
        cast("player1", RITUAL, { "a" })
        round_trip()
        assert.are.same({ 1, 8, 5 }, stats("a"))
        State.pending_decision = nil
        Actions.end_activation()
        assert.are.same({ 0, 6, 2 }, stats("a"))
    end)

    it("R6. the ally's defeat: its records are dropped (at the activation's end, or a reload)", function()
        json_stub()
        board()
        cast("player1", RITUAL, { "b" })
        assert.are.equal(3, #records())
        State.units.b = nil
        round_trip()
        assert.are.equal(0, #records(), "a reload drops a record whose ally left the table")
    end)

    it("R7. +2 SPD reaches the remaining move (the activation's move allowance reads the buffed SPD)", function()
        board()
        local per_unit = Movement.to_inches(1)
        local dest = { 0, 1, -7.5 / per_unit }
        assert.is_false(Movement.validate_move("a", dest).valid, "control: 7.5 inches is beyond SPD 6")
        cast("player1", RITUAL, { "a" })
        assert.are.equal(8, Combat.effective_stat("a", "spd"))
        assert.is_true(Movement.validate_move("a", dest).valid, "8 inches of movement")
    end)
end)
