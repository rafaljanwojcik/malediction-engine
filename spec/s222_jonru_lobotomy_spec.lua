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
    it("L5a. the opponent's pass: the activating enemy worth it; never a Seeker; nothing below the bar", function()
        card_unit("x", "player2", { 0, 1, 0 }, EXEMPLAR)
        card_unit("r", "player2", { 5, 1, 5 }, RAIDER)
        card_unit("s", "player2", { 10, 1, 10 }, LONDRIEL)
        Bot._levels = { player1 = "normal" }
        assert.are.equal("x", Bot.lobotomy_plan("player1", "x").target)
        assert.is_nil(Bot.lobotomy_plan("player1", "s"), "a Seeker")
        assert.is_nil(Bot.lobotomy_plan("player1", "r"), "Dash and Nimble are not worth 3 echo")
        Bot._levels = { player1 = "easy" }
        assert.is_nil(Bot.lobotomy_plan("player1", "x"), "Easy keeps its generic answer")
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

    it("L5b. a bot seat in the opponent's pass casts it on the activating enemy worth it", function()
        card_unit("x", "player1", { 0, 1, 0 }, EXEMPLAR)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        State.players.player2.hand = { LOBO }
        bot_window("player2", "x")
        assert.is_true(EffectRegistry.abilities_lost("x"), chat())
        assert.are.equal(0, count(State.players.player2.hand, LOBO))
        assert.are.equal(7, State.players.player2.echo)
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
