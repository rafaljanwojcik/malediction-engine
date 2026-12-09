-- S222 (Mad Jonru stage 10): Lobotomy in lua/effects/jonru_spells.lua and the one ability predicate
-- (EffectRegistry.abilities_lost) -- docs/dev/jonru_deck_plan.md row 10; docs/decisions.md, "Mad Jonru deck
-- stages 9-10".
--
--   Lobotomy (swift, elite, 3): "As a player chooses a unit to activate but before that unit is activated, choose a
--   non-Seeker enemy. That enemy loses all abilities until the end of the activation."
--
-- Rulings: castable in any player's activation (both seats are asked at enemy_activation_start: the activating unit's
-- opponent first, then its owner), on any non-Seeker enemy. The unit loses every NAMED ability (printed, items, relics'
-- named ones, granted; grants gained later in the duration are lost too); a lost Max Health can defeat it; Spell
-- Immunity may ignore the whole spell; the abilities come back at the end of the activation (items included); a
-- reload keeps the loss.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_PROMPT = Phases._prompt_action

local LOBO = "Lobotomy"
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; HP 12
local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1; HP 12
local EXEMPLAR = "Truestone Exemplar" -- Ironclad 2, Protection 2, Shield Wall 1
local GUARDIAN = "Gateway Guardian" -- Protection 2, Resistance 1, Spell Immunity 1
local GOREHORN = "Paxos Gorehorn" -- Frenzied 1, SPD 8
local MUQ = "Muq'Tovor, Bodybreaker" -- Regeneration 3, Rend 5
local SHAMAN = "Spirit Shaman" -- Battle Cry, Heal (AP skills)
local LONDRIEL = "Londriel, Spellwarden" -- a Seeker
local AMULET = "Amulet of Vigor" -- Max Health 3
local SHIELD = "Great Shield" -- Shield Wall 1 (+1 level instead), Defense 1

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
    Legacies.reset()
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
    end
    Bot._levels = {}
    Bot._cast_plan = nil
    State.set_bot_driving(false)
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    _G.__s222_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = _G.__s222_print
    Phases._prompt_action = REAL_PROMPT
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Actions._saved_activation = nil
    Flow._record = nil
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

---Answer prompts: a swift_reaction takes the next card of `script[seat]`, a unit target `target`, a spell_immunity
---prompt `immune`. Records "type:seat" (and the offered targets) of every prompt.
local function answers(script, target, immune)
    local seen = { offered = {} }
    local idx = { player1 = 0, player2 = 0 }
    State._decision_auto_resolver = function(d)
        seen[#seen + 1] = d.type .. ":" .. tostring(d.player_key)
        if d.type == "spell_immunity" then
            return { ignore = immune == true }
        end
        if d.type == "swift_reaction" then
            local list = script and script[d.player_key] or {}
            idx[d.player_key] = idx[d.player_key] + 1
            local c = list[idx[d.player_key]]
            if c then
                return { card_name = c }
            end
            return "decline"
        end
        if d.type == "action_select_spell_target" then
            for _, t in ipairs((d.context or {}).valid_targets or {}) do
                seen.offered[#seen.offered + 1] = type(t) == "table" and (t.unit_id or t.target_id) or t
            end
            table.sort(seen.offered)
            return { target_id = target }
        end
        return nil
    end
    return seen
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

local function lv(uid, name)
    return EffectRegistry.has_skill(uid, name)
end

---Red's Raider `a`; Blue's Knight `k` in melee with it; Blue's Seeker Londriel `s` and Red's Raider `b` further off.
local function board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("b", "player1", { -6, 1, -6 }, RAIDER)
    card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT)
    card_unit("s", "player2", { 10, 1, 10 }, LONDRIEL)
    State.players.player1.echo = 10
    State.players.player2.echo = 10
end

-- =========================================================================
describe("S222 L0 -- the card", function()
    it(
        "L0a. a supported elite swift of 3, Curse of Lethargy's window for any seat, one non-Seeker enemy slot",
        function()
            local c = CARD_DB[LOBO]
            assert.is_table(c)
            assert.are.equal("swift", c.card_type)
            assert.are.equal("elite", c.rank)
            assert.are.equal(3, c.echo_cost)
            local def = Spells.DEFINITIONS[LOBO]
            assert.are.equal("swift", def.spell_type)
            assert.are.equal(3, def.echo_cost)
            assert.are.equal("enemy_activation_start", def.timing.window)
            assert.is_true(def.timing.any_seat)
            assert.are.equal("enemies", def.target_slots[1].filter)
            assert.are.equal("seeker", def.target_slots[1].card_type_exclude)
            assert.is_true(SpellsSwift.is_reaction_only(LOBO))
            assert.are.equal("no_unit", MysticReverberation.CLASS[LOBO])
            assert.is_table(CARD_SPAWN_DB[LOBO])
        end
    )
end)

-- =========================================================================
describe("S222 L1 -- either seat, as a unit is chosen to activate", function()
    it("L1a. the activating unit's opponent casts it on the activating unit; non-Seeker enemies only", function()
        board()
        State.players.player1.hand = { LOBO }
        local seen = answers({ player1 = { LOBO } }, "k")
        activate("k")
        assert.are.same({ "k" }, seen.offered, "Blue's Knight only: not the Seeker, not Red's units")
        assert.is_true(EffectRegistry.abilities_lost("k"))
        assert.is_false(lv("k", "Protection"))
        assert.is_false(lv("k", "Shield Wall"))
        assert.are.equal(7, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.discard, LOBO))
        assert.is_truthy(chat():find("[Lobotomy] " .. KNIGHT, 1, true), chat())
        assert.is_truthy(table.concat(GameLog.lines(), " | "):find("loses all its abilities", 1, true))
    end)

    it("L1b. the ACTIVE seat is asked too (after the opponent) and may cast it on an enemy", function()
        board()
        State.players.player1.hand = { LOBO }
        State.players.player2.hand = { LOBO }
        local seen = answers({ player1 = { LOBO } }, "k")
        activate("a")
        local p2, p1 = nil, nil
        for i, s in ipairs(seen) do
            if s == "swift_reaction:player2" and not p2 then
                p2 = i
            elseif s == "swift_reaction:player1" and not p1 then
                p1 = i
            end
        end
        assert.is_truthy(p2, "the opponent is asked: " .. table.concat(seen, ","))
        assert.is_truthy(p1, "the active seat is asked: " .. table.concat(seen, ","))
        assert.is_true(p2 < p1, "the opponent first")
        assert.is_true(EffectRegistry.abilities_lost("k"))
        assert.is_false(EffectRegistry.abilities_lost("a"))
        assert.are.equal(1, count(State.players.player2.hand, LOBO), "Blue declined")
    end)

    it("L1c. control: without Lobotomy the active seat sees no second prompt", function()
        board()
        local seen = answers({})
        activate("a")
        assert.are.equal(0, #seen, table.concat(seen, ","))
        assert.is_false(EffectRegistry.abilities_lost("k"))
    end)

    it("L1d. not castable outside the window (no quiet-point cast)", function()
        board()
        answers({})
        activate("a")
        State.players.player1.hand = { LOBO }
        assert.are.equal(0, count(SpellsSwift.proactive_window_swifts("player1"), LOBO))
        assert.is_false(Spells.can_play_spell("player1", LOBO).valid)
    end)
end)

-- =========================================================================
describe("S222 L2 -- every named ability, from every source, and the return", function()
    it("L2a. printed, item, granted and later grants are lost; all come back at the end of the activation", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("k", SHIELD))
        EffectRegistry.grant_skill("k", { skill_name = "Resistance", source_id = "s222:grant", level = 1 })
        assert.are.equal(2, lv("k", "Shield Wall"), "control: Great Shield's +1")
        local def_before = Combat.effective_stat("k", "def")
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        for _, n in ipairs({ "Protection", "Shield Wall", "Defense", "Resistance" }) do
            assert.is_false(lv("k", n), n)
            assert.is_false(EffectRegistry.own_skill_level("k", n), n)
        end
        assert.are.equal(def_before - 1, Combat.effective_stat("k", "def"), "Defense 1 no longer applies")
        -- a grant gained later in the duration is lost too
        EffectRegistry.grant_skill("k", { skill_name = "Berserk", source_id = "s222:later", level = 2 })
        assert.is_false(lv("k", "Berserk"))
        assert.is_nil(EffectRegistry._by_unit.k, "no registry entry at all")
        Actions.end_activation()
        assert.is_false(EffectRegistry.abilities_lost("k"))
        assert.are.equal(1, lv("k", "Protection"))
        assert.are.equal(2, lv("k", "Shield Wall"))
        assert.are.equal(1, lv("k", "Defense"))
        assert.are.equal(1, lv("k", "Resistance"))
        assert.are.equal(2, lv("k", "Berserk"))
        assert.is_truthy(chat():find("regains its abilities", 1, true), chat())
    end)

    it("L2f. an item's Max Health is lost with its HP, and comes back with it", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("k", AMULET))
        assert.are.equal(15, State.units.k.max_health)
        State.units.k.health = 10
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        assert.is_false(lv("k", "Max Health"))
        assert.are.equal(12, State.units.k.max_health, "the Amulet's Max Health is lost")
        assert.are.equal(7, State.units.k.health, "health falls with it")
        Actions.end_activation()
        assert.are.equal(15, State.units.k.max_health)
        assert.are.equal(10, State.units.k.health, "the Max Health returns its HP")
    end)

    it("L2b. a Great Shield equipped during the loss bumps the printed Shield Wall when it comes back", function()
        board()
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        assert.is_true(EffectRegistry.equip_attachment("k", SHIELD))
        assert.is_false(lv("k", "Shield Wall"))
        Actions.end_activation()
        assert.are.equal(2, lv("k", "Shield Wall"))
        assert.are.equal(1, lv("k", "Defense"))
    end)

    it("L2c. the activating unit loses its AP skills (menu empty) and its activation-start triggers", function()
        card_unit("sh", "player1", { 0, 1, 0 }, SHAMAN)
        card_unit("e", "player2", { 0, 1, 1.5 }, RAIDER)
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "sh")
        activate("sh")
        assert.are.equal(0, #APSkills.get_available_skills("sh"))
        Actions.end_activation()
        assert.is_truthy(lv("sh", "Heal"), "control: back after")
    end)

    it("L2c'. Regeneration 3 does not heal a Muq'Tovor that lost it", function()
        card_unit("m", "player1", { 8, 1, 8 }, MUQ, 10)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "m")
        activate("m")
        assert.is_true(EffectRegistry.abilities_lost("m"))
        assert.are.equal(10, State.units.m.health)
    end)

    it("L2d. control: Muq'Tovor's Regeneration heals at its activation start without Lobotomy", function()
        card_unit("m", "player1", { 8, 1, 8 }, MUQ, 10)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        answers({})
        activate("m")
        assert.are.equal(13, State.units.m.health)
    end)

    it("L2e. control: a Gorehorn out of melee with a chargeable enemy is compelled to charge", function()
        card_unit("f", "player1", { 0, 1, 0 }, GOREHORN)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        answers({})
        activate("f")
        assert.is_true(State.current_activation.frenzied_must_charge, "control: compelled")
    end)

    it("L2e'. the same Gorehorn lobotomized as it activates is not compelled", function()
        card_unit("f", "player1", { 0, 1, 0 }, GOREHORN)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "f")
        activate("f")
        assert.is_true(EffectRegistry.abilities_lost("f"))
        assert.is_false(State.current_activation.frenzied_must_charge)
    end)
end)

-- =========================================================================
describe("S222 L3 -- Max Health defeat, Spell Immunity", function()
    it("L3a. losing a Max Health that holds the unit up defeats it (the normal defeat)", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("k", AMULET))
        State.units.k.health = 2
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        assert.is_nil(State.units.k, "defeated: " .. chat())
        assert.are.equal(1, count(State.players.player2.discard, KNIGHT))
        assert.is_truthy(chat():find("loses its bonus HP", 1, true), chat())
        assert.are.equal("a", State.current_activation and State.current_activation.unit_id, "Red's activation goes on")
    end)

    it("L3b. Spell Immunity: the enemy that ignores it keeps every ability; the card and echo are spent", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("g", "player2", { 0, 1, 1.5 }, GUARDIAN)
        State.players.player1.hand = { LOBO }
        local seen = answers({ player1 = { LOBO } }, "g", true)
        activate("a")
        assert.is_truthy(table.concat(seen, ","):find("spell_immunity:player2", 1, true), table.concat(seen, ","))
        assert.is_false(EffectRegistry.abilities_lost("g"))
        assert.are.equal(2, lv("g", "Protection"))
        assert.are.equal(7, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.discard, LOBO))
    end)

    it("L3c. control: the same enemy that does not ignore it loses Spell Immunity with the rest", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("g", "player2", { 0, 1, 1.5 }, GUARDIAN)
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "g", false)
        activate("a")
        assert.is_true(EffectRegistry.abilities_lost("g"))
        assert.is_false(lv("g", "Spell Immunity"))
    end)
end)

-- =========================================================================
describe("S222 L4 -- reload", function()
    local function reload()
        local rec = Flow.capture()
        local blob = State.serialize()
        Actions._saved_activation = nil
        SpellsSwift.clear_open_reaction()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Spells._activation_effects = {}
        State.init()
        State.deserialize(blob)
        EffectRegistry.rehydrate_after_load()
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
    end

    it(
        "L4a. a reload keeps the loss (no handler, no HP change) and the end of the activation still restores",
        function()
            board()
            assert.is_true(EffectRegistry.equip_attachment("k", AMULET))
            State.players.player1.hand = { LOBO }
            answers({ player1 = { LOBO } }, "k")
            activate("a")
            State._decision_auto_resolver = nil
            local hp, maxhp = State.units.k.health, State.units.k.max_health
            reload()
            assert.is_true(EffectRegistry.abilities_lost("k"))
            assert.is_false(lv("k", "Protection"))
            assert.is_nil(EffectRegistry._by_unit.k)
            assert.are.equal(hp, State.units.k.health)
            assert.are.equal(maxhp, State.units.k.max_health)
            Actions.end_activation()
            assert.is_false(EffectRegistry.abilities_lost("k"))
            assert.are.equal(1, lv("k", "Protection"))
            assert.are.equal(15, State.units.k.max_health)
        end
    )

    it("L4b. a save with no live activation: the reload restores the abilities (the record is abandoned)", function()
        board()
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        State._decision_auto_resolver = nil
        State.current_activation = nil
        reload()
        assert.is_false(EffectRegistry.abilities_lost("k"))
        assert.are.equal(1, lv("k", "Protection"))
    end)
end)

-- =========================================================================
describe("S222 L5 -- the bot and the agent", function()
    it("L5a. the opponent's pass values what the activating enemy would DO; its defences count nothing", function()
        card_unit("m", "player2", { 0, 1, 0 }, MUQ, 10) -- Rend 5, Regeneration 3, 8 HP short: 3 + 3
        card_unit("h", "player2", { 4, 1, 4 }, MUQ) -- unhurt: Rend alone, 3
        card_unit("sh", "player2", { 8, 1, 0 }, SHAMAN) -- Battle Cry and Heal (AP): 2 + 2
        card_unit("x", "player2", { 0, 1, 8 }, EXEMPLAR) -- Ironclad, Protection, Shield Wall: nothing it would do
        card_unit("r", "player2", { 5, 1, 5 }, RAIDER) -- Dash 1, Nimble: 1
        card_unit("s", "player2", { 10, 1, 10 }, LONDRIEL)
        Bot._levels = { player1 = "normal" }
        assert.are.equal(6, Bot.lobotomy_threat("m"))
        assert.are.equal(3, Bot.lobotomy_threat("h"))
        assert.are.equal(4, Bot.lobotomy_threat("sh"))
        assert.are.equal(0, Bot.lobotomy_threat("x"))
        assert.are.equal(1, Bot.lobotomy_threat("r"))
        assert.are.equal("m", Bot.lobotomy_plan("player1", "m").target)
        assert.are.equal("sh", Bot.lobotomy_plan("player1", "sh").target)
        assert.is_nil(Bot.lobotomy_plan("player1", "h"), "below Bot.LOBOTOMY_MIN")
        assert.is_nil(Bot.lobotomy_plan("player1", "x"), "a Truestone Exemplar merely activating: no cast")
        assert.is_nil(Bot.lobotomy_plan("player1", "r"))
        assert.is_nil(Bot.lobotomy_plan("player1", "s"), "a Seeker")
        Bot._levels = { player1 = "easy" }
        assert.is_nil(Bot.lobotomy_plan("player1", "m"), "Easy keeps its generic answer")
    end)

    ---A driven bot seat `pk` (Normal) answers the enemy_activation_start window silently (Bot.reaction_choice,
    ---the production chooser) as `uid` is activated; any prompt the cast raises is answered by Bot.decision_answers.
    local function bot_window(pk, uid)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, "normal")
        Bot._running = true
        local saved = SpellsSwift.bot_reaction_chooser
        SpellsSwift.bot_reaction_chooser = Bot.reaction_choice
        State._decision_auto_resolver = function(d)
            local a = (Bot.decision_answers(d) or {})[1]
            if a and type(a.before) == "function" then
                a.before()
            end
            return a and a.value or nil
        end
        local ok, err = pcall(function()
            State.activation_order = {
                last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
                player1_done = false,
                player2_done = false,
            }
            State.active_player = State.units[uid].owner
            Engagement.update()
            Actions.begin_activation(uid, function() end)
        end)
        Bot._running = nil
        SpellsSwift.bot_reaction_chooser = saved
        assert(ok, tostring(err))
    end

    it("L5b. a bot seat in the opponent's pass casts it on the activating wounded Muq'Tovor", function()
        card_unit("m", "player1", { 0, 1, 0 }, MUQ, 10)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        bot_window("player2", "m")
        assert.is_true(EffectRegistry.abilities_lost("m"), chat())
        assert.are.equal(10, State.units.m.health, "no Regeneration")
        assert.are.equal(0, count(State.players.player2.hand, LOBO))
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("L5b'. control: no cast on a Truestone Exemplar merely activating", function()
        card_unit("x", "player1", { 0, 1, 0 }, EXEMPLAR)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        bot_window("player2", "x")
        assert.is_false(EffectRegistry.abilities_lost("x"))
        assert.are.equal(1, count(State.players.player2.hand, LOBO))
    end)

    it("L5f. holding Speak no Evil and Lobotomy for an AP-skill enemy: Speak no Evil (rank 0) is cast", function()
        card_unit("sh", "player1", { 0, 1, 0 }, SHAMAN)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO, "Speak no Evil" }
        bot_window("player2", "sh")
        assert.are.same({ LOBO }, State.players.player2.hand)
        assert.is_false(EffectRegistry.abilities_lost("sh"))
        assert.are.equal("sh", (Spells.spell_ban() or {}).unit_id)
    end)

    it("L5g. its own pass with two enemies in reach: the one with the most defence (the Exemplar)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT) -- Protection 2 + Shield Wall 2
        card_unit("x", "player2", { 1.5, 1, 0 }, EXEMPLAR) -- + Ironclad 2
        State.players.player1.hand = { LOBO }
        bot_window("player1", "a")
        assert.is_true(EffectRegistry.abilities_lost("x"), chat())
        assert.is_false(EffectRegistry.abilities_lost("k"))
    end)

    it(
        "L5h. control: its own pass with only a Raider (Nimble 1) in reach: below LOBOTOMY_MIN_GUARD, no cast",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("r", "player2", { 0, 1, 1.5 }, RAIDER)
            State.players.player1.hand = { LOBO }
            bot_window("player1", "a")
            assert.is_false(EffectRegistry.abilities_lost("r"))
            assert.are.equal(1, count(State.players.player1.hand, LOBO))
        end
    )

    it("L5i. Easy: no Lobotomy in either pass", function()
        card_unit("m", "player1", { 0, 1, 0 }, MUQ, 10)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        local real = Bot.set_level
        Bot.set_level = function(pk)
            real(pk, "easy")
        end
        local ok, err = pcall(bot_window, "player2", "m")
        Bot.set_level = real
        assert(ok, tostring(err))
        assert.is_false(EffectRegistry.abilities_lost("m"))
        assert.are.equal(1, count(State.players.player2.hand, LOBO))
    end)

    it("L5c. a bot seat in its own pass casts it on the enemy its active unit can attack (the Knight)", function()
        board()
        State.players.player1.hand = { LOBO }
        bot_window("player1", "a")
        assert.is_true(EffectRegistry.abilities_lost("k"), chat())
        assert.is_false(EffectRegistry.abilities_lost("a"))
        assert.are.equal(0, count(State.players.player1.hand, LOBO))
    end)

    it("L5e. control: a bot seat keeps it for a Raider (Dash and Nimble)", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        bot_window("player2", "x")
        assert.is_false(EffectRegistry.abilities_lost("x"))
        assert.are.equal(1, count(State.players.player2.hand, LOBO))
    end)

    it("L5d. the agent view lists no ability for a lobotomized unit", function()
        dofile("lua/agent_view.lua")
        board()
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        assert.is_truthy(AgentView.skills_line("k"):find("Lobotomy", 1, true))
        assert.is_truthy(AgentView.skills_line("a"):find("Dash", 1, true))
    end)

    local MASK = "Spelleater Mask" -- a relic: Spell Immunity 1

    it(
        "L5j (D2). the opponent's pass: no cast on an activating enemy that may ignore it (a Spelleater Mask)",
        function()
            card_unit("m", "player2", { 0, 1, 0 }, MUQ, 10)
            Bot._levels = { player1 = "normal" }
            assert.are.equal("m", Bot.lobotomy_plan("player1", "m").target, "control: worth 6, no mask")
            assert.is_true(EffectRegistry.equip_attachment("m", MASK))
            assert.is_nil(Bot.lobotomy_plan("player1", "m"))
        end
    )

    it(
        "L5k (D2). Spell Immunity adds no defensive worth (a Gateway Guardian is worth its Protection, Resistance)",
        function()
            card_unit("g", "player2", { 0, 1, 1.5 }, GUARDIAN)
            assert.are.equal(4, Bot.lobotomy_worth("g"))
        end
    )

    ---Red's own pass with Lobotomy in hand: its Raider activates beside `units` (card names by id, Blue's).
    local function own_pass(units, masked)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        local spots = { { 0, 1, 1.5 }, { 1.5, 1, 0 } }
        local i = 0
        for _, pair in ipairs(units) do
            i = i + 1
            card_unit(pair[1], "player2", spots[i], pair[2])
        end
        if masked then
            assert.is_true(EffectRegistry.equip_attachment(masked, MASK))
        end
        State.players.player1.hand = { LOBO }
        bot_window("player1", "a")
    end

    it("L5l (D2). its own pass: a Gateway Guardian in reach is not a target", function()
        own_pass({ { "g", GUARDIAN } })
        assert.is_false(EffectRegistry.abilities_lost("g"))
        assert.are.equal(1, count(State.players.player1.hand, LOBO))
    end)

    it("L5m (D2). its own pass: a Knight wearing a Spelleater Mask is not a target", function()
        own_pass({ { "g", GUARDIAN }, { "k", KNIGHT } }, "k")
        assert.is_false(EffectRegistry.abilities_lost("k"))
        assert.is_false(EffectRegistry.abilities_lost("g"))
        assert.are.equal(1, count(State.players.player1.hand, LOBO))
    end)

    it("L5n (D2). control: the same pass with the Knight unmasked casts on the Knight", function()
        own_pass({ { "g", GUARDIAN }, { "k", KNIGHT } })
        assert.is_true(EffectRegistry.abilities_lost("k"), chat())
        assert.is_false(EffectRegistry.abilities_lost("g"))
    end)

    it(
        "L5o. LOBOTOMY_MIN_GUARD's boundary: worth 2 (Dead-at-Arms' Persist) casts nothing; worth == bar casts",
        function()
            own_pass({ { "d", "Dead-at-Arms" } })
            assert.are.equal(2, Bot.lobotomy_worth("d"))
            assert.is_false(EffectRegistry.abilities_lost("d"), "2 < 3")
        end
    )

    it("L5o'. a bar equal to the Knight's worth (4) still casts on it", function()
        local real = Bot.LOBOTOMY_MIN_GUARD
        Bot.LOBOTOMY_MIN_GUARD = 4
        local ok, err = pcall(own_pass, { { "k", KNIGHT } })
        Bot.LOBOTOMY_MIN_GUARD = real
        assert(ok, tostring(err))
        assert.is_true(EffectRegistry.abilities_lost("k"), chat())
    end)

    it("L5p. a tie between two Knights in reach goes to the lower id, whatever order the reach lists them", function()
        own_pass({ { "k2", KNIGHT }, { "k1", KNIGHT } })
        assert.is_true(EffectRegistry.abilities_lost("k1"), chat())
        assert.is_false(EffectRegistry.abilities_lost("k2"))
    end)

    it("L5q. Frenzied is a drawback (-2) in both worths: a Paxos Gorehorn is worth losing nothing", function()
        card_unit("g", "player2", { 0, 1, 0 }, "Paxos Gorehorn")
        assert.are.equal(-2, Bot.lobotomy_threat("g"))
        assert.are.equal(-2, Bot.lobotomy_worth("g"))
    end)
end)

-- =========================================================================
describe("S222 L6 -- auras", function()
    local IRYNIA = "Irynia and Aratan" -- Aura of Swarm: other allies within 6 inches gain Swarm 1

    it("L6a. an aura that GRANTS an ability (Aura of Swarm's Swarm) grants none to a lobotomized ally", function()
        card_unit("P", "player1", { 3, 1, 0 }, RAIDER)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("I", "player1", { 6.2, 1, 0 }, IRYNIA)
        Engagement.update()
        local function pow()
            return Combat.effective_stat("P", "pow_mod", { attacker_id = "P", defender_id = "A" })
        end
        local full = pow()
        EffectRegistry.lose_abilities("P")
        local lost = pow()
        EffectRegistry.restore_abilities("P")
        assert.are.equal(full, pow(), "back after")
        EffectRegistry.lose_abilities("I")
        local no_aura = pow()
        assert.are.equal(no_aura + 1, full, "control: the aura's Swarm 1")
        assert.are.equal(no_aura, lost, "the lobotomized ally gains no Swarm")
    end)

    it("L6b. the aura's BEARER under Lobotomy grants nothing (its ability is lost)", function()
        card_unit("P", "player1", { 3, 1, 0 }, RAIDER)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("I", "player1", { 6.2, 1, 0 }, IRYNIA)
        Engagement.update()
        local before = Combat.effective_stat("P", "pow_mod", { attacker_id = "P", defender_id = "A" })
        EffectRegistry.lose_abilities("I")
        assert.are.equal(before - 1, Combat.effective_stat("P", "pow_mod", { attacker_id = "P", defender_id = "A" }))
    end)
end)

-- =========================================================================
describe("S222 L7 -- the other readers of the one predicate", function()
    it("L7a. a second Lobotomy on a unit that already lost its abilities does nothing (no second record)", function()
        board()
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        local n = #(State.activation_spell_effects or {})
        assert.is_false(JonruSpells.lobotomize("player1", "k"))
        assert.are.equal(n, #(State.activation_spell_effects or {}))
        assert.is_truthy(chat():find("has already lost all its abilities", 1, true), chat())
    end)

    it("L7b. the bot's own read of a unit's abilities (PP.skill_levels) is empty for a lobotomized unit", function()
        board()
        assert.is_truthy(Bot._PP.skill_levels("k")["Shield Wall"], "control")
        EffectRegistry.lose_abilities("k")
        assert.are.same({}, Bot._PP.skill_levels("k"))
    end)

    it("L7c. a lobotomized Clumsy unit is no longer Clumsy: it may be equipped", function()
        card_unit("t", "player2", { 0, 1, 0 }, "Tarok Beast") -- Clumsy 1, Swarm 1
        local function offered()
            for _, t in ipairs(Phases._get_equip_targets("player2", SHIELD)) do
                if t.unit_id == "t" then
                    return true
                end
            end
            return false
        end
        assert.is_false(offered(), "control: Clumsy holds nothing")
        EffectRegistry.lose_abilities("t")
        assert.is_true(offered())
    end)

    it("L7d. the bot never plans it on a Seeker, whatever the bar", function()
        card_unit("x", "player2", { 0, 1, 0 }, EXEMPLAR)
        card_unit("s", "player2", { 10, 1, 10 }, LONDRIEL)
        Bot._levels = { player1 = "normal" }
        local saved = Bot.LOBOTOMY_MIN
        Bot.LOBOTOMY_MIN = -100
        local ok, err = pcall(function()
            assert.are.equal("x", Bot.lobotomy_plan("player1", "x").target)
            assert.is_nil(Bot.lobotomy_plan("player1", "s"))
        end)
        Bot.LOBOTOMY_MIN = saved
        assert(ok, tostring(err))
    end)
end)

-- =========================================================================
describe("S222 L8 -- fix round", function()
    local BATTLEMASTER = "Astaris Battlemaster" -- Man-at-Arms 1 (two item slots), Onslaught 1
    local DEAD = "Dead-at-Arms" -- Fallen; Persist 1 printed, Swarm 1
    local CORPSE = "Stitched Corpse" -- Fallen; no Persist
    local BOAR = "Cursehost Boar" -- Dire 1
    local TOTEM = "Primal Totem" -- Inspire 1 (a stat aura on other allies, 6")

    ---Red casts Lobotomy on `target` as `activating` is activated (whichever seat's).
    local function lobotomy_on(target, activating)
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, target)
        activate(activating)
        State._decision_auto_resolver = nil
        assert.is_true(EffectRegistry.abilities_lost(target), chat())
    end

    it("L8a (R1). the loss ends FIRST: Soul Mimicry's restore sees Man-at-Arms and sheds no item", function()
        card_unit("u", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("bm", "player2", { 2, 1, 0 }, BATTLEMASTER)
        card_unit("r", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 20, 1, 20 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("bm", "Scout's Boots"))
        assert.is_true(EffectRegistry.equip_attachment("bm", "Reinforced Plate"))
        State.initiative = "player2"
        lobotomy_on("bm", "u")
        local ok, why = SoulMimicry.apply("bm", "r", "player2")
        assert.is_true(ok, tostring(why))
        assert.is_truthy(chat():find("has lost all its abilities until the end of the activation (Lobotomy)", 1, true))
        assert.is_false(lv("bm", "Dash"), "the copies do not apply during the loss")
        Actions.end_activation()
        assert.are.equal(2, #State.units.bm.attachments, chat())
        assert.are.equal(1, lv("bm", "Man-at-Arms"))
        assert.is_false(lv("bm", "Dash"), "the copy ended with the activation")
        assert.are.equal(1, lv("bm", "Onslaught"))
    end)

    it(
        "L8a' (N1). the restore does not register the Soul Mimicry copies that end with it (no register/ungrant pair)",
        function()
            card_unit("u", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("bm", "player2", { 2, 1, 0 }, BATTLEMASTER)
            card_unit("r", "player2", { 3, 1, 0 }, RAIDER)
            card_unit("a", "player1", { 20, 1, 20 }, RAIDER)
            State.initiative = "player2"
            lobotomy_on("bm", "u")
            assert.is_true((SoulMimicry.apply("bm", "r", "player2")))
            local copies = {}
            local real = EffectRegistry.register
            EffectRegistry.register = function(opts)
                if type(opts) == "table" and tostring(opts.source_id):find(SoulMimicry.MARK, 1, true) then
                    copies[#copies + 1] = opts.source_id
                end
                return real(opts)
            end
            local ok, err = pcall(Actions.end_activation)
            EffectRegistry.register = real
            assert(ok, tostring(err))
            assert.are.same({}, copies)
            assert.is_false(lv("bm", "Dash"))
            assert.are.equal(1, lv("bm", "Onslaught"), "the printed abilities are back")
        end
    )

    it("L8b (R1). the restore is a priority-1 handler (before every owned priority-3 one)", function()
        board()
        lobotomy_on("k", "a")
        local found = nil
        for _, h in ipairs(Events._handlers["on_activation_end"] or {}) do
            if h.source_id == "spell:lobotomy:k" then
                found = h
            end
        end
        assert.is_table(found)
        assert.are.equal(1, found.priority)
    end)

    it("L8c (R3). a LENT skill (Arcane Mirroring, Graft) is refused to a lobotomized unit, on both doors", function()
        card_unit("sh", "player2", { 0, 1, 0 }, SHAMAN)
        card_unit("a", "player1", { 0, 1, 3 }, RAIDER)
        card_unit("al", "player2", { 1, 1, 0 }, RAIDER)
        State.units.al.health = 5
        lobotomy_on("sh", "a")
        local entry = { unit_id = "sh", action = "ap_action", ap_budget = 1, lent_skill = { name = "Heal", level = 1 } }
        local got
        APSkills.use_skill_from_grant("sh", "Heal", { "al" }, entry, function(r)
            got = r
        end)
        assert.are.equal(EffectRegistry.LOBOTOMY_REASON, got and got.reason)
        assert.are.equal(5, State.units.al.health)
        State.current_activation.granted_actions = { entry }
        got = nil
        Actions.execute_granted_ap_action("sh", "skill", { skill_name = "Heal", targets = { "al" } }, function(r)
            got = r
        end)
        -- the action door refuses first (before the grant is spent), in its own words
        assert.are.equal("Heal: " .. EffectRegistry.LOBOTOMY_REASON, got and got.reason)
        assert.is_not_true(entry.consumed, "the grant stays open")
        assert.are.equal(5, State.units.al.health)
    end)

    it("L8d (R3). Arcane Mirroring and Graft do not pick a lobotomized ally for an ability; a stat is fine", function()
        card_unit("sh", "player2", { 0, 1, 0 }, SHAMAN)
        card_unit("al", "player2", { 1, 1, 0 }, RAIDER)
        card_unit("g", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 0, 1, 3 }, RAIDER)
        State.units.al.health = 5
        local ctx = { action_type = "skill", skill_name = "Heal" }
        local passive = { kind = "passive", skill = "Nimble" }
        local spd = { kind = "stat", stat = "spd" }
        local ability = { kind = "ability", skill = "Heal", level = 1 }
        answers({})
        activate("a")
        assert.is_true(Spells.mirror_candidate_ok("sh", ctx), "control")
        assert.is_true(APSkills.graft_ally_ok("g", "sh", passive), "control")
        assert.is_true(APSkills.graft_ally_ok("g", "sh", ability), "control: Graft's Heal (an AP ability)")
        EffectRegistry.lose_abilities("sh")
        assert.is_false(Spells.mirror_candidate_ok("sh", ctx))
        assert.is_false(APSkills.graft_ally_ok("g", "sh", passive))
        assert.is_false(APSkills.graft_ally_ok("g", "sh", ability))
        assert.is_true(APSkills.graft_ally_ok("g", "sh", spd), "a stat is no ability")
    end)

    it("L8e (R5). the activating unit defeated by its lost Max Health: no 'regains' line, nothing restored", function()
        card_unit("a", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("a", AMULET))
        State.units.a.health = 2
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "a")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        Actions.begin_activation("a", function() end)
        assert.is_nil(State.units.a, chat())
        assert.is_nil(chat():find("regains its abilities", 1, true), chat())
        assert.is_nil(EffectRegistry._by_unit.a)
    end)

    it("L8f (R8). Undying Will's catch-up grant writes no second Persist on a lobotomized Fallen unit", function()
        card_unit("d", "player2", { 0, 1, 0 }, DEAD)
        card_unit("c", "player2", { 3, 1, 0 }, CORPSE)
        EffectRegistry.lose_abilities("d")
        EffectRegistry.lose_abilities("c")
        EffectRegistry._register_undying_will("player2")
        local function persists(uid)
            local n = 0
            for _, s in ipairs(State.units[uid].skills) do
                if (type(s) == "table" and s.name or s) == "Persist" then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(1, persists("d"), "its printed Persist only")
        assert.are.equal(1, persists("c"), "the grant is written on the record (it applies after the restore)")
        assert.is_false(lv("c", "Persist"))
        EffectRegistry.restore_abilities("c")
        assert.are.equal(1, lv("c", "Persist"))
    end)

    it("L8f' (R8). the Umberland Lantern equipped during the loss writes no second Flying or Phasing", function()
        local SHADE = "Umberland Shade" -- basic; Flying and Phasing printed
        card_unit("sd", "player2", { 0, 1, 0 }, SHADE)
        card_unit("r", "player2", { 3, 1, 0 }, "Stitched Corpse") -- basic; neither printed
        EffectRegistry.lose_abilities("sd")
        EffectRegistry.lose_abilities("r")
        assert.is_true(EffectRegistry.equip_attachment("sd", "Umberland Lantern"))
        assert.is_true(EffectRegistry.equip_attachment("r", "Umberland Lantern"))
        local function n(uid, name)
            local c = 0
            for _, sk in ipairs(State.units[uid].skills) do
                if (type(sk) == "table" and sk.name or sk) == name then
                    c = c + 1
                end
            end
            return c
        end
        assert.are.equal(1, n("sd", "Flying"), "its printed Flying only")
        assert.are.equal(1, n("sd", "Phasing"), "its printed Phasing only")
        assert.are.equal(1, n("r", "Flying"), "the Lantern's, on the record")
        assert.are.equal(1, n("r", "Phasing"))
        EffectRegistry.restore_abilities("r")
        assert.are.equal(1, lv("r", "Flying"))
        assert.are.equal(1, lv("r", "Phasing"))
    end)

    -- (PP.activation_damage reads a lobotomized enemy's Dire as 0 through _live_level and the emptied registry: no
    -- guard of its own -- the second fix pass removed R9's, which no mutation could tell apart)
    it("L8g. the bot's readers: no Dire damage and no aura range from a lobotomized enemy", function()
        card_unit("b", "player2", { 0, 1, 0 }, BOAR)
        card_unit("a", "player1", { 0, 1, 1.5 }, RAIDER)
        card_unit("i", "player2", { 8, 1, 8 }, TOTEM)
        Engagement.update()
        assert.are.equal(1, Bot._PP.activation_damage("a"), "control: Dire 1")
        assert.are.equal(6, Bot._PP.aura_range("i"), "control")
        EffectRegistry.lose_abilities("b")
        EffectRegistry.lose_abilities("i")
        assert.are.equal(0, Bot._PP.activation_damage("a"))
        assert.is_nil(Bot._PP.aura_range("i"))
    end)

    it("L8h (R4). the agent: the seat's OWN activating unit is no threat; the window says whose unit it is", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("s", "player2", { 0, 1, 1.5 }, LONDRIEL)
        card_unit("c", "player2", { 1.5, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("c", "Everlasting Heart")) -- a relic carrier in reach
        Engagement.update()
        local ctx = { window_type = "enemy_activation_start", trigger_context = { unit_id = "a" } }
        local own = AB.activation_stakes({ player_key = "player1" }, ctx, ctx.trigger_context)
        assert.is_true(own.activation.own)
        assert.is_nil(own.activation.can_attack_seeker)
        assert.is_nil(own.activation.can_attack_carrier)
        assert.is_truthy(own.activation.text:find("^YOUR OWN unit"), own.activation.text)
        local enemy = AB.activation_stakes({ player_key = "player2" }, ctx, ctx.trigger_context)
        assert.is_nil(enemy.activation.own)
        assert.is_true(enemy.activation.can_attack_seeker, "control: the enemy's view of the same activation")
        assert.is_true(enemy.activation.can_attack_carrier, "control")
        local w = AB.swift_window({ pk = "player1" }, ctx)
        assert.is_true(w.own)
        assert.is_false(w.mine)
        assert.is_truthy(w.text:find("YOUR OWN unit", 1, true))
        assert.is_nil(AB.swift_window({ pk = "player2" }, ctx).own)
        assert.are.equal("your unit's activation start", AB.OWN_ACTIVATION_WINDOW)
    end)

    it("L8h' (R4). the decision payload core.py reads: activating.own, swift_window.own, the window name", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT)
        State.players.player1.hand = { LOBO }
        State.players.player2.hand = { LOBO }
        local got = {}
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                local saved = State.pending_decision
                State.pending_decision = d
                AB.C.me = d.player_key
                got[d.player_key] = AB._l.describe({ pk = d.player_key, kind = "decision", decision = d })
                State.pending_decision = saved
                return "decline"
            end
            return nil
        end
        activate("a")
        -- the exact field names test_s222_jonru.py's window() fixture carries (scripts/agent_bridge/tests)
        local own, opp = got.player1, got.player2
        assert.is_table(own, "the own pass was asked")
        assert.is_true(own.activating.own)
        assert.is_true(own.swift_window.own)
        assert.are.equal("activation", own.swift_window.kind)
        assert.is_nil(own.swift_window.mine)
        assert.is_truthy(own.info:find("window: " .. AB.OWN_ACTIVATION_WINDOW, 1, true), own.info)
        assert.is_nil(opp.activating.own, "control: Blue's pass on Red's unit")
        assert.is_nil(opp.swift_window.own)
        assert.is_nil(opp.info:find(AB.OWN_ACTIVATION_WINDOW, 1, true), opp.info)
    end)

    it("L8h''. the Whispers steps ride the payload as `whispers` (core.py's prompt_key)", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        local d = {
            type = "ability_choice",
            player_key = "player1",
            context = {
                source = "Whispers from the Epitaph",
                options = { { key = "Corpseleech" }, { key = "Preserved Atrocity" } },
                data = { step = "keep", caster = "player1", window = { "Corpseleech", "Preserved Atrocity" } },
            },
        }
        State.pending_decision = d
        AB.C.me = "player1"
        local res = AB._l.describe({ pk = "player1", kind = "decision", decision = d })
        assert.are.equal("keep", res.whispers)
        d.context.source = "Stance"
        AB.cur.full_item = nil
        res = AB._l.describe({ pk = "player1", kind = "decision", decision = d })
        assert.is_nil(res.whispers, "control: another ability_choice")
    end)

    it("L8i (D1). Lobotomy's target picker reads the generic line in BOTH passes; a cancel leaves nothing", function()
        board()
        State.players.player1.hand = { LOBO }
        State.players.player2.hand = { LOBO }
        local lines = {}
        -- the auto-resolver answers before State.pending_decision is set: the line is read as the HUD would read it
        local function line(d)
            local saved = State.pending_decision
            State.pending_decision = d
            local t = UI_Decision.waiting_text(d.player_key)
            State.pending_decision = saved
            return tostring(t)
        end
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                lines[#lines + 1] = d.player_key .. " offer: " .. line(d)
                return { card_name = LOBO }
            end
            if d.type == "action_select_spell_target" then
                lines[#lines + 1] = d.player_key .. " picker: " .. line(d)
                -- Blue (the opponent's pass) cancels; Red (the activating seat) casts on the Knight
                return (d.player_key == "player2") and "cancel" or { target_id = "k" }
            end
            return nil
        end
        activate("a")
        local g = UI_Decision.WAITING_GENERIC_TEXT
        assert.are.same({
            "player2 offer: " .. g,
            "player2 picker: " .. g,
            "player1 offer: " .. g,
            "player1 picker: " .. g,
        }, lines)
        -- Blue's cancel: the card stays in hand, no echo spent
        assert.are.equal(1, count(State.players.player2.hand, LOBO))
        assert.are.equal(10, State.players.player2.echo)
        assert.is_true(EffectRegistry.abilities_lost("k"), chat())
    end)

    it(
        "L8i'. control: a non-swift spell's slot prompt (Whispers' mode) reads 'is activating', never the card",
        function()
            board()
            State.current_activation = { unit_id = "a" }
            State.pending_decision = {
                type = "action_select_spell_slot_mode",
                player_key = "player1",
                context = { card_name = "Whispers from the Epitaph" },
            }
            assert.are.equal("Red is activating Boneclaw Raider", UI_Decision.waiting_text("player1"))
            assert.is_false(UI_Decision._is_swift_slot_prompt(State.pending_decision))
        end
    )
end)

-- =========================================================================
describe("S222 L9 -- a lobotomized activating unit leaving play (D3)", function()
    local HEART = "Everlasting Heart"

    ---Blue casts Lobotomy on Red's activating `id` (card `card`, `hp`); the loss is on.
    local function lobotomized(card, hp)
        card_unit("a", "player1", { 0, 1, 0 }, card, hp)
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "a")
        activate("a")
        State._decision_auto_resolver = nil
        assert.is_true(EffectRegistry.abilities_lost("a"), chat())
        said = {}
    end

    ---Nothing came back on the unit that left: no line, no registry entry.
    local function nothing_restored()
        assert.is_nil(State.units.a, "the unit left play")
        assert.is_nil(chat():find("regains its abilities", 1, true), chat())
        local left = EffectRegistry._by_unit and EffectRegistry._by_unit.a
        assert.is_true(left == nil or next(left) == nil, "registry entries re-registered on the leaving unit")
        assert.is_nil(State.current_activation)
    end

    it("L9a. Gift of Flesh's removal", function()
        lobotomized(RAIDER)
        Spells._gift_of_flesh_finish("a", State.units.a)
        nothing_restored()
    end)

    it("L9b. Decree of Valcaris (returned to hand, a replacement deployed)", function()
        lobotomized(RAIDER)
        State.players.player1.hand = { RAIDER }
        local def = Spells.DEFINITIONS["Decree of Valcaris"]
        Spells._resolvers["decree_of_valcaris"](def, { "a", RAIDER }, "player1", function() end)
        nothing_restored()
    end)

    it("L9c. Deadly Bargain (banished)", function()
        lobotomized(RAIDER)
        local def = Spells.DEFINITIONS["Deadly Bargain"]
        Spells._resolvers["deadly_bargain"](def, { "a", "" }, "player1", function() end)
        nothing_restored()
    end)

    it("L9d. returned to hand (Spells._return_unit_to_hand)", function()
        lobotomized(RAIDER)
        Spells._return_unit_to_hand("a")
        nothing_restored()
    end)

    it("L9e. an Everlasting Heart carrier's defeat (the card returns to hand)", function()
        card_unit("a", "player1", { 0, 1, 0 }, KNIGHT)
        assert.is_true(EffectRegistry.equip_attachment("a", HEART, "heart_guid", { reason = "play" }))
        State.units.a.relic_card_guid = "heart_guid"
        State.relic_deck = {}
        card_unit("e", "player2", { 20, 1, 20 }, RAIDER)
        State.players.player2.hand = { LOBO }
        answers({ player2 = { LOBO } }, "a")
        activate("a")
        State._decision_auto_resolver = nil
        assert.is_true(EffectRegistry.abilities_lost("a"), chat())
        said = {}
        -- the Heart no longer removes the unit itself: the ordinary defeat runs and the card goes to the hand
        Combat.apply_damage("a", 50, { source = "attack" }, function() end)
        Combat.process_defeat("a", nil, function() end)
        nothing_restored()
        assert.are.equal(1, count(State.players.player1.hand, KNIGHT), "the Heart returned the card")
    end)

    it("L9f. control: the activation ending with the unit on the table restores it, with the line", function()
        lobotomized(RAIDER)
        Actions.end_activation()
        assert.is_false(EffectRegistry.abilities_lost("a"))
        assert.is_truthy(chat():find("regains its abilities", 1, true), chat())
        assert.are.equal(1, lv("a", "Dash"))
    end)

    it("L9g. control: a NON-active lobotomized unit is restored when the ACTIVE unit leaves play", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT)
        State.players.player1.hand = { LOBO }
        answers({ player1 = { LOBO } }, "k")
        activate("a")
        State._decision_auto_resolver = nil
        assert.is_true(EffectRegistry.abilities_lost("k"))
        Spells._return_unit_to_hand("a")
        assert.is_false(EffectRegistry.abilities_lost("k"))
        assert.are.equal(1, lv("k", "Protection"))
    end)
end)

-- =========================================================================
-- S224 second fix pass (F-C): the bot's own Lobotomy reaction row is valid for the agent seat, in both passes; free
-- text in the why is still refused.
describe("S222 FC -- the bot's Lobotomy row for the agent seat", function()
    ---Open the window for `uid` with `pk` a Normal seat whose prompts stay open (as the agent seat's do); at its
    ---swift_reaction, rebuild the bot's first answer as the agent bridge does (its recipe as a tag) through
    ---AgentView.row_from_data, then play it. Returns { ok, err, why }.
    local function agent_row(pk, uid)
        dofile("lua/agent_view.lua")
        dofile("lua/agent_snapshot.lua")
        Bot.set_level(pk, "normal")
        State.activation_order = {
            last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        State.active_player = State.units[uid].owner
        Engagement.update()
        Actions.begin_activation(uid, function() end)
        local d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type, chat())
        assert.are.equal(pk, d.player_key)
        local a = (Bot.decision_answers(d) or {})[1]
        assert.is_table(a, "the bot answers")
        local r = Bot.recipe_of(a.before)
        assert.is_table(r, "the answer is a recipe")
        local got = { why = type(r.args[3]) == "table" and r.args[3].seeker_plan and r.args[3].seeker_plan.why }
        local tag = setmetatable({ name = r.name, args = r.args }, AgentSnapshot.RECIPE_MT)
        got.ok, got.err = pcall(AgentView.row_from_data, { pk = pk, kind = "decision", decision = d }, {
            o = { label = "react " .. LOBO, i = 1 },
            a = { label = "react " .. LOBO, value = a.value, before = tag },
        }, pk)
        return got
    end

    it("FC1. the opponent's pass: 'the activating <card> loses what it would use (worth N)'", function()
        card_unit("m", "player1", { 0, 1, 0 }, MUQ, 10)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        local got = agent_row("player2", "m")
        assert.is_table(got, chat())
        assert.are.equal("lobotomy: the activating " .. MUQ .. " loses what it would use (worth 6)", got.why)
        assert.is_true(got.ok, tostring(got.err))
    end)

    it("FC2. its own pass: '<uid> loses its defences (worth N)'", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT)
        card_unit("x", "player2", { 1.5, 1, 0 }, EXEMPLAR)
        State.players.player1.hand = { LOBO }
        local got = agent_row("player1", "a")
        assert.is_table(got, chat())
        assert.is_truthy(tostring(got.why):match("^lobotomy: x loses its defences %(worth %d+%)$"), tostring(got.why))
        assert.is_true(got.ok, tostring(got.err))
    end)

    it("FC3. free text in a Lobotomy why is refused, each part checked", function()
        card_unit("k", "player2", { 0, 1, 1.5 }, KNIGHT)
        assert.is_true(Bot.deck_plan_why("lobotomy: the activating " .. KNIGHT .. " loses what it would use (worth 4)"))
        assert.is_true(Bot.deck_plan_why("lobotomy: k loses its defences (worth 3)"))
        assert.is_false(Bot.deck_plan_why("lobotomy: the activating hello loses what it would use (worth 4)"))
        assert.is_false(
            Bot.deck_plan_why("lobotomy: the activating " .. KNIGHT .. " loses what it would use (worth x)")
        )
        assert.is_false(Bot.deck_plan_why("lobotomy: hello loses its defences (worth 3)"))
        assert.is_false(Bot.deck_plan_why("lobotomy: k loses its defences (worth lots)"))
        assert.is_false(Bot.deck_plan_why("lobotomy: anything at all"))
    end)
end)
