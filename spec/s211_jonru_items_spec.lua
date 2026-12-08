-- S211 (Mad Jonru stage 1): the items Liastrum Mindcage and Tormented Head (docs/dev/jonru_deck_plan.md, row 1).
--
--   Liastrum Mindcage (Attachment / Item / Elite, 2 echo, Conclave): "This unit gains: Single Minded: During this
--   unit's activation, it can only perform either move or attack actions. It may perform a free action of that kind."
--   Tormented Head (Attachment / Item / Unique, 2 echo, Legion): "This unit gains: Aura of Fear 3: While enemies are
--   within 6", they get -3 Accuracy. Unnerve 2: Whenever a graze is scored against this unit, the attacker's owner
--   discards the top two cards from their deck."
--
-- Rulings (the plan's table): 12. Unnerve answers a graze only, not a hit and not a critical graze; a graze whose
-- damage is prevented (Phasing) still counts (the owner's Riposte ruling of 2026-11-17 reads "a graze is scored" as
-- the attack's result). 13. Aura of Fear 3 beside Vorendal's Aura of Fear 2: the same ability twice, the highest
-- applies once (-3). Builder's rulings of this stage (docs/decisions.md): every attack resolution that scores a
-- graze against the bearer counts (its own attack, a retaliation, the card attacks that fire on_attack_outcome); a
-- deck shorter than the level discards what it has (an empty deck discards nothing and is not a loss: a discard is
-- not a draw, Salvage's SV-a).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MINDCAGE = "Liastrum Mindcage"
local HEAD = "Tormented Head"
local VORENDAL = "Vorendal, the Dreadheart" -- Aura of Fear 2
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local SHAMAN = "Woe-Caster Shaman" -- RNG 4
local SHADE = "Umberland Shade" -- Phasing
local CHANNEL = "Unmake"
local FILLER = "Valorous Command"

local said
local real_print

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.deck = { CHANNEL, FILLER, FILLER }
    State.players.player2.deck = { CHANNEL, FILLER, FILLER }
    State.players.player1.discard = {}
    State.players.player2.discard = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item)
    assert(ok == true, "equip refused: " .. tostring(why))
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function attack(a, t, kind)
    local got = {}
    Actions.perform_attack(a, t, kind or "melee", function(r)
        got[#got + 1] = r
    end)
    return got
end

---Discard events seen (player_key, card_name, source).
local function watch_discards()
    local seen = {}
    Events.on("on_card_discarded", function(d)
        seen[#seen + 1] = d
    end, { source_id = "s211_watch" })
    return seen
end

local function count_source(seen, source)
    local n = 0
    for _, d in ipairs(seen) do
        if d.source == source then
            n = n + 1
        end
    end
    return n
end

-- =========================================================================
describe("S211 I0 -- the cards", function()
    it("I0a. both items are supported attachments with their printed skills", function()
        local m = CARD_DB[MINDCAGE]
        assert.truthy(m, "Liastrum Mindcage is in CARD_DB")
        assert.are.equal("attachment", m.card_type)
        assert.are.equal("elite", m.rank)
        assert.are.equal(2, m.echo_cost)
        assert.are.same({ { name = "Single Minded", level = 1 } }, m.skills)
        local h = CARD_DB[HEAD]
        assert.truthy(h, "Tormented Head is in CARD_DB")
        assert.are.equal("attachment", h.card_type)
        assert.are.equal("unique", h.rank)
        assert.are.equal(2, h.echo_cost)
        assert.are.same({ { name = "Aura of Fear", level = 3 }, { name = "Unnerve", level = 2 } }, h.skills)
    end)

    it("I0b. SKILL_DB carries Aura of Fear 2 and 3 and Unnerve 2", function()
        assert.truthy(SKILL_DB["Aura of Fear"].levels[2])
        assert.truthy(SKILL_DB["Aura of Fear"].levels[3]:find("-3 ACC", 1, true))
        assert.truthy(SKILL_DB["Unnerve"] and SKILL_DB["Unnerve"].levels[2])
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Unnerve"])
    end)
end)

-- =========================================================================
describe("S211 AF -- Aura of Fear reads its level", function()
    it("AF1. Vorendal's Aura of Fear 2 still gives an enemy within 6 inches -2 ACC", function()
        card_unit("v", "player1", { 0, 1, 0 }, VORENDAL)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        assert.are.equal(2 - 2, Combat.effective_stat("e", "acc"))
    end)

    it("AF2. the Head's bearer gives an enemy within 6 inches -3 ACC, not one past 6 or an ally", function()
        card_unit("b", "player1", { 0, 1, 0 }, RAIDER)
        equip("b", HEAD)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 9, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 0, 1, 3 }, RAIDER)
        assert.are.equal(2 - 3, Combat.effective_stat("e", "acc"))
        assert.are.equal(2, Combat.effective_stat("far", "acc"))
        assert.are.equal(2, Combat.effective_stat("a", "acc"))
        EffectRegistry.unequip_attachment("b", HEAD)
        assert.are.equal(2, Combat.effective_stat("e", "acc"))
    end)

    it("AF3. Vorendal's 2 and the Head's 3 on another unit: the enemy in both gets -3 once", function()
        card_unit("v", "player1", { 0, 1, 0 }, VORENDAL)
        card_unit("b", "player1", { 0, 1, 4 }, RAIDER)
        equip("b", HEAD)
        card_unit("e", "player2", { 3, 1, 2 }, RAIDER)
        assert.are.equal(2 - 3, Combat.effective_stat("e", "acc"))
    end)

    it("AF4. the Head on Vorendal himself: -3 once (the highest of the same ability)", function()
        card_unit("v", "player1", { 0, 1, 0 }, VORENDAL)
        equip("v", HEAD)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        assert.are.equal(2 - 3, Combat.effective_stat("e", "acc"))
    end)

    it("AF5. the agent's view names the aura at -3", function()
        card_unit("b", "player1", { 0, 1, 0 }, RAIDER)
        equip("b", HEAD)
        card_unit("e", "player2", { 4, 1, 0 }, RAIDER)
        dofile("lua/agent_view.lua")
        local au = AgentView.stat_auras("e")
        assert.truthy(au[1] and au[1]:find("acc -3: Aura of Fear", 1, true), table.concat(au, "; "))
    end)

    it("AF6. two Aura of Fear sources in range: the view shows the -3 that applies, the -2 as not stacking", function()
        card_unit("v", "player1", { 0, 1, 0 }, VORENDAL)
        card_unit("b", "player1", { 0, 1, 4 }, RAIDER)
        equip("b", HEAD)
        card_unit("e", "player2", { 3, 1, 2 }, RAIDER)
        assert.are.equal(2 - 3, Combat.effective_stat("e", "acc"), "fixture: the engine applies -3 once")
        dofile("lua/agent_view.lua")
        local au = AgentView.stat_auras("e")
        local all = table.concat(au, "; ")
        local fear = {}
        for _, l in ipairs(au) do
            if l:find("Aura of Fear", 1, true) then
                fear[#fear + 1] = l
            end
        end
        assert.are.equal(1, #fear, all)
        assert.truthy(fear[1]:find("^acc %-3: Aura of Fear"), all)
        assert.truthy(fear[1]:find("does not stack", 1, true), all)
        assert.is_nil(all:find("acc -2:", 1, true), "no line reads as a second -2 applied: " .. all)
    end)
end)

-- =========================================================================
describe("S211 UN -- Unnerve", function()
    ---Red's attacker `x` (card `card`) next to Blue's Head bearer `b` (card `bcard`); `x` is activated.
    local function duel(card, bcard, opts)
        opts = opts or {}
        card_unit("x", "player1", opts.xpos or { 0, 1, 0 }, card or RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, bcard or RAIDER)
        equip("b", HEAD)
        activate("x")
    end

    it("UN1. a melee graze against the bearer: Red discards the top two cards of its deck", function()
        local seen = watch_discards()
        duel()
        die(2)
        local r = attack("x", "b")
        assert.are.equal("graze", r[1] and r[1].result_type)
        assert.are.same({ FILLER }, State.players.player1.deck)
        assert.are.same({ CHANNEL, FILLER }, State.players.player1.discard)
        assert.are.same({ CHANNEL, FILLER, FILLER }, State.players.player2.deck, "the bearer's seat keeps its deck")
        assert.are.equal(2, count_source(seen, "Unnerve"))
        assert.are.equal("player1", seen[1].player_key)
        assert.truthy(chat():find("Unnerve", 1, true), chat())
    end)

    it("UN2. a ranged graze counts too", function()
        local seen = watch_discards()
        duel(SHAMAN, RAIDER, { xpos = { -2.5, 1, 0 } })
        die(2)
        local r = attack("x", "b", "ranged")
        assert.are.equal("graze", r[1] and r[1].result_type, tostring(r[1] and r[1].reason))
        assert.are.equal(1, #State.players.player1.deck)
        assert.are.equal(2, count_source(seen, "Unnerve"))
    end)

    it("UN3. a hit, a critical hit and a critical graze discard nothing", function()
        for _, face in ipairs({ 19, 20, 1 }) do
            reset_all()
            local seen = watch_discards()
            duel()
            die(face)
            local r = attack("x", "b")
            assert.are_not.equal("graze", r[1] and r[1].result_type, "face " .. face)
            assert.are.equal(3, #State.players.player1.deck, "face " .. face)
            assert.are.equal(0, count_source(seen, "Unnerve"), "face " .. face)
        end
    end)

    it("UN4. a graze whose damage Phasing prevents still discards", function()
        local seen = watch_discards()
        duel(RAIDER, SHADE)
        local hp = State.units.b.health
        die(2)
        local r = attack("x", "b")
        assert.are.equal("graze", r[1] and r[1].result_type)
        assert.are.equal(hp, State.units.b.health, "Phasing prevented the damage")
        assert.are.equal(2, count_source(seen, "Unnerve"))
    end)

    it("UN5. a one-card deck discards its one card; an empty deck discards nothing and loses nothing", function()
        State.players.player1.deck = { CHANNEL }
        local seen = watch_discards()
        duel()
        die(2)
        attack("x", "b")
        assert.are.same({}, State.players.player1.deck)
        assert.are.same({ CHANNEL }, State.players.player1.discard)
        assert.are.equal(1, count_source(seen, "Unnerve"))
        -- the same against an empty deck
        reset_all()
        State.players.player1.deck = {}
        seen = watch_discards()
        duel()
        die(2)
        attack("x", "b")
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(0, count_source(seen, "Unnerve"))
        assert.is_not_true(State.players.player1.deck_empty_loss)
    end)

    it("UN6. a graze a real retaliation scores against the bearer counts (Combat.resolve_retaliation)", function()
        local seen = watch_discards()
        -- Blue's bearer `b` is the one being retaliated against; Red's `x` retaliates
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        equip("b", HEAD)
        activate("b")
        die(2)
        local got = {}
        Combat.resolve_retaliation("x", "b", function(r)
            got[#got + 1] = r
        end, "retaliation")
        assert.are.equal(1, #got, "the retaliation finished once")
        assert.are.equal("graze", got[1] and got[1].result_type)
        assert.are.equal(2, count_source(seen, "Unnerve"))
        assert.are.equal(1, #State.players.player1.deck, "the retaliator's seat discards")
        assert.are.equal(3, #State.players.player2.deck)
    end)

    it("UN9. a lethal graze on an attack still discards (ruling 2026-12-08: no 'after the damage' clause)", function()
        local seen = watch_discards()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        equip("b", HEAD)
        activate("x")
        die(2)
        local r = attack("x", "b")
        assert.are.equal("graze", r[1] and r[1].result_type)
        assert.is_nil(State.units.b, "the graze defeated the bearer")
        assert.are.equal(2, count_source(seen, "Unnerve"), "exactly once")
        assert.are.same({ FILLER }, State.players.player1.deck)
        assert.are.equal(3, #State.players.player2.deck)
    end)

    it("UN10. a lethal graze on a real retaliation still discards, once", function()
        local seen = watch_discards()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        equip("b", HEAD)
        activate("b")
        die(2)
        local got = {}
        Combat.resolve_retaliation("x", "b", function(r)
            got[#got + 1] = r
        end, "retaliation")
        assert.are.equal("graze", got[1] and got[1].result_type)
        assert.is_nil(State.units.b, "the retaliation defeated the bearer")
        assert.are.equal(2, count_source(seen, "Unnerve"))
        assert.are.equal(1, #State.players.player1.deck)
    end)

    it("UN11. a lethal hit discards nothing", function()
        local seen = watch_discards()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        equip("b", HEAD)
        activate("x")
        die(19)
        local r = attack("x", "b")
        assert.are.equal("hit", r[1] and r[1].result_type)
        assert.is_nil(State.units.b)
        assert.are.equal(0, count_source(seen, "Unnerve"))
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("UN12. nothing lingers once the bearer is gone: a later graze on another unit discards nothing", function()
        local seen = watch_discards()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("o", "player2", { -1.6, 1, 0 }, RAIDER)
        equip("b", HEAD)
        activate("x")
        die(19)
        attack("x", "b")
        assert.is_nil(State.units.b)
        -- the bearer's old id on another unit's graze, and a plain graze on another unit
        Combat.fire_attack_outcome("x", "o", "melee", { result_type = "graze", damage = 2 }, false)
        Combat.fire_attack_outcome("x", "b", "melee", { result_type = "graze", damage = 2 }, false)
        Events.fire("on_unit_defeated", {
            unit_id = "b",
            killer_id = "x",
            owner = "player2",
            lethal_context = {
                source = "attack",
                source_unit_id = "x",
                source_context = { attack_result = "graze", attack = { result_type = "graze" } },
            },
        })
        assert.are.equal(0, count_source(seen, "Unnerve"))
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it(
        "UN14. one graze discards once: the bearer survives the graze, then a rider of the same attack kills it",
        function()
            local seen = watch_discards()
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 3)
            equip("b", HEAD)
            local graze = { result_type = "graze", damage = 2 }
            Combat.fire_attack_outcome("x", "b", "melee", graze, false)
            assert.are.equal(2, count_source(seen, "Unnerve"), "the outcome half discarded")
            -- a rider booked to the same attack (`dealt_for`, as Rend / Devastate's extra damage) finishes the bearer
            Combat.apply_damage("b", 5, { source = "skill", source_unit_id = "x", dealt_for = graze })
            assert.is_true(Combat.check_defeat("b"))
            Combat.process_defeat("b", "x", function() end)
            assert.is_nil(State.units.b)
            assert.are.equal(2, count_source(seen, "Unnerve"), "not a second time")
            assert.are.equal(1, #State.players.player1.deck)
        end
    )

    it("UN13. the bearer's own graze on an enemy discards nothing (the graze must be against the bearer)", function()
        local seen = watch_discards()
        card_unit("b", "player1", { 0, 1, 0 }, RAIDER)
        equip("b", HEAD)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("b")
        die(2)
        local r = attack("b", "e")
        assert.are.equal("graze", r[1] and r[1].result_type)
        assert.are.equal(0, count_source(seen, "Unnerve"))
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(3, #State.players.player2.deck)
    end)

    it("UN8. the agent's view of an attack on the bearer names Unnerve", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        dofile("lua/agent_view.lua")
        assert.is_nil(AgentView.attack_answers("x", "b", "melee"))
        equip("b", HEAD)
        local ans = AgentView.attack_answers("x", "b", "melee")
        assert.are.equal(2, ans and ans.unnerve)
        assert.truthy(ans.text:find("Unnerve 2 (a graze against it", 1, true), ans.text)
    end)

    it("UN8b. the agent's view names Unnerve only on an enemy target, never an allied one", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("ally", "player1", { 1.6, 1, 0 }, RAIDER)
        equip("ally", HEAD)
        dofile("lua/agent_view.lua")
        local ans = AgentView.attack_answers("x", "ally", "melee")
        assert.is_nil(ans and ans.unnerve)
        assert.is_falsy(ans and ans.text and ans.text:find("Unnerve", 1, true))
    end)

    it("UN7. without the Head no card moves (control)", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("x")
        die(2)
        attack("x", "b")
        assert.are.equal(3, #State.players.player1.deck)
    end)
end)

-- =========================================================================
describe("S211 MILL -- Templates.mill", function()
    it("M1. takes min(n, #deck) from the top to the discard, fires on_card_discarded per card, reports once", function()
        local seen = watch_discards()
        local calls, got = 0, nil
        Templates.mill("player2", 2, "Test", function(names)
            calls = calls + 1
            got = names
        end)
        assert.are.equal(1, calls)
        assert.are.same({ CHANNEL, FILLER }, got)
        assert.are.same({ FILLER }, State.players.player2.deck)
        assert.are.same({ CHANNEL, FILLER }, State.players.player2.discard)
        assert.are.equal(2, count_source(seen, "Test"))
    end)

    it("M2. an empty deck reports an empty list", function()
        State.players.player2.deck = {}
        local got
        Templates.mill("player2", 2, "Test", function(names)
            got = names
        end)
        assert.are.same({}, got)
    end)

    it("M2b. a deck shorter than n never calls table.remove on an empty deck (MoonSharp throws there)", function()
        State.players.player2.deck = { FILLER }
        local real_remove = table.remove
        table.remove = function(t, ...) -- luacheck: ignore 122
            if #t == 0 then
                error("table.remove on an empty table (MoonSharp throws)")
            end
            return real_remove(t, ...)
        end
        local ok, err = pcall(Templates.mill, "player2", 3, "Test")
        table.remove = real_remove -- luacheck: ignore 122
        assert.is_true(ok, tostring(err))
        assert.are.same({}, State.players.player2.deck)
        assert.are.same({ FILLER }, State.players.player2.discard)
    end)

    it("M3. the physical mirror is asked for each card, top first, to the discard", function()
        local asked
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function(pk, takes, on_done)
            asked = { pk = pk, takes = takes }
            on_done({ { ok = true }, { ok = true } })
        end
        Templates.mill("player2", 2, "Test")
        Phases.mirror_deck_takes_no_shuffle = real
        assert.are.equal("player2", asked.pk)
        assert.are.same({ { name = CHANNEL, dest = "discard" }, { name = FILLER, dest = "discard" } }, asked.takes)
    end)

    it("M4. on_done waits for the physical mirror and gets only the cards whose take succeeded", function()
        local pending
        local real = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function(_, _, on_done)
            pending = on_done
        end
        local calls, got = 0, nil
        local now = Templates.mill("player2", 2, "Test", function(names)
            calls = calls + 1
            got = names
        end)
        local ok, err = pcall(function()
            assert.are.same({ CHANNEL, FILLER }, now, "the logical take is at once")
            assert.are.equal(0, calls, "nothing is reported before the mirror answers")
            assert.is_function(pending)
            pending({ { ok = true }, { ok = false } })
        end)
        Phases.mirror_deck_takes_no_shuffle = real
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, calls)
        assert.are.same({ CHANNEL }, got)
    end)
end)

-- =========================================================================
describe("S211 SM -- Single Minded from Liastrum Mindcage", function()
    it("SM1. the bearer gains Single Minded: the flag at activation, no charge, a free move", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 6, 1, 0 }, RAIDER)
        equip("x", MINDCAGE)
        assert.are.equal(1, EffectRegistry.has_skill("x", "Single Minded"))
        activate("x")
        assert.is_true(State.current_activation.single_minded == true)
        assert.is_truthy(Actions.has_free_move())
        local why, kind = Phases.action_gate_refusal("x", "charge")
        assert.are.equal("sm_forbidden", kind, tostring(why))
        assert.is_nil(Phases.action_gate_refusal("x", "move"))
        assert.is_nil(Phases.action_gate_refusal("x", "attack"))
    end)

    it("SM2. unequipped, the unit is free again", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        equip("x", MINDCAGE)
        EffectRegistry.unequip_attachment("x", MINDCAGE)
        assert.is_falsy(EffectRegistry.has_skill("x", "Single Minded"))
        activate("x")
        assert.is_falsy(State.current_activation.single_minded)
    end)
end)

-- =========================================================================
describe("S211 BOT -- item roles", function()
    it("B1. the Mindcage is an attack item, the Head a guard item", function()
        assert.are.equal("attack", Bot._M6S1.item_role(MINDCAGE))
        assert.are.equal("guard", Bot._M6S1.item_role(HEAD))
    end)
end)
