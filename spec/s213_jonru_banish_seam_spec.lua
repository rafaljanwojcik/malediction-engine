-- S213 (Mad Jonru stage 3): the banish seam and Echoing, with Jonru's Collector (docs/dev/jonru_deck_plan.md,
-- row 3).
--
--   Jonru's Collector (Unit, Basic, 3 echo): "Undertaker 2. Echoing 2: During the action phase, whenever this unit is
--   defeated or banished, you gain 2 echo."
--
-- The seam: Spells.note_banished(by, cards, opts) -- every production banish of a card goes through it and fires
-- `on_cards_banished { by, owner, cards, from, source, phase, defeated, settle, unit_id }` (docs/dev/adding_cards.md,
-- "Banishing a card"). Bids are exempt (never in the action phase; Bidding._banish_card keeps its own per-card
-- `on_card_banished`).
--
-- Rulings (the plan's table): 6. Graft's and Necrophage's banishes trigger Echoing. 14. A banish from any zone in the
-- action phase counts, for the card's owner; a defeat that also banishes (Reaper's Edge) gives 2 once.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local COLLECTOR = "Jonru's Collector"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel, basic, 2: an ally recovers 5
local KNIGHT = "Boneclaw Raider"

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
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 5
    end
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

---Every on_cards_banished event, in order.
local function watch()
    local seen = {}
    Events.on("on_cards_banished", function(ev)
        seen[#seen + 1] = ev
    end, { source_id = "s213_watch" })
    return seen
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

---Defeat `uid` through the async arm (the production shape: continuations drain).
local function defeat(uid, killer)
    State.units[uid].health = 0
    local done = false
    Combat.process_defeat(uid, killer, function()
        done = true
    end)
    assert.is_true(done, "the defeat finished: " .. chat())
end

-- =========================================================================
describe("S213 C0 -- the card", function()
    it("C0a. Jonru's Collector is supported with its printed stats and skills; Echoing is in SKILL_DB", function()
        local c = CARD_DB[COLLECTOR]
        assert.truthy(c, "Jonru's Collector is in CARD_DB")
        assert.are.equal("basic", c.rank)
        assert.are.equal(3, c.echo_cost)
        assert.are.same({ { name = "Undertaker", level = 2 }, { name = "Echoing", level = 2 } }, c.skills)
        assert.are.same({ 2, 3, 1, 0, 6, 11, 12 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
        assert.truthy(SKILL_DB["Echoing"], "Echoing is in SKILL_DB")
        assert.are.equal("on_defeat", Templates.DEFINITIONS["Echoing"].type)
    end)
end)

-- =========================================================================
describe("S213 BS -- every banish site reports through the seam, once, with who / what / from", function()
    it("BS1. Reaper's Edge: the killer's seat banishes the victim from the table, flagged as a defeat", function()
        local seen = watch()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        State.units.k.attachments = { "Reaper's Edge" }
        card_unit("v", "player2", { 1.6, 1, 0 }, RAIDER)
        defeat("v", "k")
        assert.are.equal(1, #seen, chat())
        local ev = seen[1]
        assert.are.equal("player1", ev.by)
        assert.are.equal("player2", ev.owner)
        assert.are.same({ RAIDER }, ev.cards)
        assert.are.equal("table", ev.from)
        assert.are.equal("Reaper's Edge", ev.source)
        assert.is_true(ev.defeated)
        assert.are.equal("action", ev.phase)
        assert.are.equal(1, count(State.players.player2.banish, RAIDER))
    end)

    it("BS1b. an ordinary defeat banishes nothing and reports nothing", function()
        local seen = watch()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 1.6, 1, 0 }, RAIDER)
        defeat("v", "k")
        assert.are.equal(0, #seen)
    end)

    it("BS2. Necrophage: the Defiler's seat banishes a card from a discard", function()
        local seen = watch()
        State.players.player2.discard = { KNIGHT }
        assert.is_true(Necrophage._banish_from_discard("player2", KNIGHT, "player1"))
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Necrophage", seen[1].source)
    end)

    it("BS2b. Necrophage through a real activation: the Defiler's controller is `by`", function()
        local seen = watch()
        State._decision_auto_resolver = function(d)
            if d.type == "necrophage" then
                return { card_name = Necrophage.key("player2", COLLECTOR) }
            end
            return nil
        end
        State.players.player2.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        activate("d")
        assert.are.equal(1, #seen, chat())
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.same({ COLLECTOR }, seen[1].cards)
    end)

    it("BS3. Consume Carcass: the caster banishes a unit card from a discard", function()
        local seen = watch()
        State.add_test_unit({ unit_id = "ally", owner = "player1", health = 10, max_health = 20 })
        State.players.player2.discard = { KNIGHT }
        Spells._resolvers.consume_carcass(nil, { "player2", KNIGHT, "ally" }, "player1")
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Consume Carcass", seen[1].source)
    end)

    it("BS4. Choice of Brutality: the caster banishes a card from the top of their own deck", function()
        local seen = watch()
        State.players.player1.deck = { "Keep Me", "Ban Me" }
        local finished = false
        Spells._choice_of_brutality_apply("player1", { "Keep Me", "Ban Me" }, "Keep Me", nil, true, function()
            finished = true
        end)
        assert.is_true(finished)
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.same({ "Ban Me" }, seen[1].cards)
        assert.are.equal("deck", seen[1].from)
    end)

    it("BS4b. Choice of Brutality: a banish the mirror could not make reports nothing", function()
        local seen = watch()
        State.players.player1.deck = { "Keep Me", "Ban Me" }
        local real = Phases.mirror_deck_keep_and_banish
        Phases.mirror_deck_keep_and_banish = function(_, _, _, _, on_done)
            on_done({ keep = true, banish = false })
        end
        local ok, err = pcall(
            Spells._choice_of_brutality_apply,
            "player1",
            { "Keep Me", "Ban Me" },
            "Keep Me",
            nil,
            true,
            function() end
        )
        Phases.mirror_deck_keep_and_banish = real
        assert.is_true(ok, tostring(err))
        assert.are.equal(0, #seen)
    end)

    it("BS5. Deadly Bargain: the caster banishes its own ally from the table (no defeat)", function()
        local seen = watch()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "A" }, "player1")
        assert.are.equal(1, #seen, chat())
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.equal("table", seen[1].from)
        assert.is_falsy(seen[1].defeated)
        assert.are.equal("A", seen[1].unit_id)
    end)

    it("BS6. Spell Recall: the recaller banishes the spell into its owner's banish pile", function()
        local seen = watch()
        local stats = Bridge._map_card_stats(CARD_DB[RAIDER])
        State.add_test_unit({
            unit_id = "a",
            owner = "player1",
            card_name = RAIDER,
            position = { 0, 1, 0 },
            stats = stats,
            skills = { { name = "Spell Recall", level = 1 } },
            max_health = stats.hp,
            health = stats.hp,
        })
        EffectRegistry.register_unit_skills("a")
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.discard = { HEAL }
        activate("a")
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function() end)
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Spell Recall", seen[1].source)
    end)

    it("BS7. Spell Plunder: the plunderer banishes the opponent's spell", function()
        local seen = watch()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.discard = { HEAL }
        activate("a")
        Spells._resolvers["spell_plunder"](
            Spells.DEFINITIONS["Spell Plunder"],
            { HEAL, "b" },
            "player1",
            function() end
        )
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("Spell Plunder", seen[1].source)
    end)

    it("BS8. Runefold Acquisition: the caster banishes its own spell after it resolves", function()
        local seen = watch()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player1.discard = { HEAL }
        activate("a")
        State.current_activation._runefold_available = true
        Legacies.play_runefold_spell("player1", HEAL, { "b" }, function() end)
        assert.are.equal(1, count(State.players.player1.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Runefold Acquisition", seen[1].source)
    end)

    it("BS9. a reload settle that banishes reports it, flagged `settle`", function()
        local seen = watch()
        State.players.player1.hand = { HEAL }
        Spells.settle_cast_tails({
            { kind = "nested", player_key = "player1", plunder_card = HEAL, plunder_opponent = "player2", keys = {} },
        })
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #seen)
        assert.is_true(seen[1].settle)
        assert.are.equal("player2", seen[1].owner)
        -- a recall's card tail (pile = banish)
        Spells.settle_cast_tails({
            { player_key = "player1", card_name = HEAL, from_hand = false, pile = "banish", pile_owner = "player2" },
        })
        assert.are.equal(2, #seen)
        assert.is_true(seen[2].settle)
        -- Runefold's own banish (banish_own) once its card is in the discard
        State.players.player1.discard = { HEAL }
        -- (settled innermost first: the list's last entry, the nested cast's own card tail, then the door's record)
        Spells.settle_cast_tails({
            { kind = "nested", player_key = "player1", plunder_card = HEAL, banish_own = true, keys = {} },
            { player_key = "player1", card_name = HEAL, from_hand = true, held = true, pile = "discard" },
        })
        assert.are.equal(3, #seen)
        assert.are.equal("player1", seen[3].owner)
    end)

    it("BS9b. a reload settle that banishes a Collector pays no Echoing (the live terminal may have paid)", function()
        State.current_phase = "action"
        State.players.player1.hand = { COLLECTOR }
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                plunder_card = COLLECTOR,
                plunder_opponent = "player2",
                keys = {},
            },
        })
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR))
        assert.are.equal(5, State.players.player2.echo, chat())
        assert.are.equal(5, State.players.player1.echo)
        -- control: the same banish, live, pays its owner
        Spells.note_banished("player1", COLLECTOR, { owner = "player2", from = "discard", source = "test" })
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("BS10. bids do not count: a bid's banish fires no on_cards_banished", function()
        local seen = watch()
        State.current_phase = "refresh"
        State.players.player1.hand = { COLLECTOR }
        assert.is_true(Bidding._banish_card("player1", COLLECTOR))
        assert.are.equal(0, #seen)
        assert.are.equal(5, State.players.player1.echo, "a banished bid gives no Echoing echo")
    end)

    it("BS11. census: every logical banish insert in lua/ reports through the seam in the same function", function()
        -- The scan: each `table.insert(<...banish...>, ...)` and each `_take_plundered_back(...banish...)` call; its
        -- enclosing top-level function (from the last column-0 `function` / `local function` / `<x> = function`
        -- line before it to the first column-0 `end` after it) must call `note_banished`. Exempt: the bid (never in
        -- the action phase; plan) and the in-TTS test harness.
        local EXEMPT = { ["lua/test_harness.lua"] = true, ["lua/bidding.lua"] = true }
        local files = {}
        local bo = io.open("lua/_build_order.txt", "r")
        for rel in bo:read("*a"):gmatch("[^\r\n]+") do
            rel = rel:match("^%s*(.-)%s*$")
            if rel ~= "" and rel:sub(1, 1) ~= "#" then
                files[#files + 1] = "lua/" .. rel
            end
        end
        bo:close()
        local found, missing = 0, {}
        for _, f in ipairs(files) do
            local fh = io.open(f, "r")
            local src = fh and fh:read("*a") or ""
            if fh then
                fh:close()
            end
            if not EXEMPT[f] then
                local lines = {}
                for line in (src .. "\n"):gmatch("([^\n]*)\n") do
                    lines[#lines + 1] = line
                end
                for i, line in ipairs(lines) do
                    local code = line:gsub("%-%-.*$", "")
                    local hit = code:match("table%.insert%(([^,]*),")
                        and code:match("table%.insert%(([^,]*),"):find("banish")
                    hit = hit
                        or (
                            code:find("_take_plundered_back(", 1, true)
                            and code:find("banish", 1, true)
                            and not code:find("function", 1, true)
                        )
                    if hit then
                        found = found + 1
                        local s = i
                        while
                            s > 1
                            and not (
                                lines[s]:match("^function ")
                                or lines[s]:match("^local function ")
                                or lines[s]:match('^[%w_%.%[%]"]+%s*=%s*function')
                            )
                        do
                            s = s - 1
                        end
                        local e = i
                        while e < #lines and not lines[e]:match("^end") do
                            e = e + 1
                        end
                        local body = table.concat(lines, "\n", s, e)
                        if not body:find("note_banished", 1, true) then
                            missing[#missing + 1] = f .. ":" .. i
                        end
                    end
                end
            end
        end
        assert.is_true(found >= 10, "banish sites found: " .. found)
        assert.are.same({}, missing)
    end)
end)

-- =========================================================================
describe("S213 EC -- Echoing", function()
    it("EC1. a Collector defeated in the action phase: its owner gains 2 echo", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        defeat("c", "k")
        assert.are.equal(7, State.players.player2.echo, chat())
        assert.are.equal(5, State.players.player1.echo)
        assert.truthy(chat():find("Echoing", 1, true), chat())
    end)

    it("EC1b. the sync arm (no completion) pays too", function()
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        State.units.c.health = 0
        Combat.process_defeat("c", nil)
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("EC2. a Collector card banished from a discard: +2 to its owner, whoever banished it", function()
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        assert.are.equal(7, State.players.player2.echo)
        assert.are.equal(5, State.players.player1.echo)
        State.players.player1.discard = { COLLECTOR }
        State.add_test_unit({ unit_id = "ally", owner = "player1", health = 10, max_health = 20 })
        Spells._resolvers.consume_carcass(nil, { "player1", COLLECTOR, "ally" }, "player1")
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("EC2b. Echoing 2 pays its level; a card without Echoing pays nothing", function()
        State.players.player2.discard = { KNIGHT, COLLECTOR }
        Necrophage._banish_from_discard("player2", KNIGHT, "player1")
        assert.are.equal(5, State.players.player2.echo)
        local real = CARD_DB[COLLECTOR].skills
        CARD_DB[COLLECTOR].skills = { { name = "Undertaker", level = 2 }, { name = "Echoing", level = 3 } }
        local ok, err = pcall(Necrophage._banish_from_discard, "player2", COLLECTOR, "player1")
        CARD_DB[COLLECTOR].skills = real
        assert.is_true(ok, tostring(err))
        assert.are.equal(8, State.players.player2.echo)
    end)

    it("EC3. Reaper's Edge defeats and banishes a Collector: +2 once", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        State.units.k.attachments = { "Reaper's Edge" }
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        defeat("c", "k")
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR))
        assert.are.equal(7, State.players.player2.echo, chat())
    end)

    it("EC4. outside the action phase: a defeat and a banish give nothing", function()
        State.current_phase = "refresh"
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        State.units.c.health = 0
        Combat.process_defeat("c", nil, function() end)
        assert.are.equal(5, State.players.player2.echo)
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("EC5. Deadly Bargain banishes the seat's own Collector from the table: +2 (a banish, not a defeat)", function()
        card_unit("A", "player1", { 0, 1, 0 }, COLLECTOR)
        Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "A" }, "player1")
        assert.are.equal(1, count(State.players.player1.banish, COLLECTOR))
        assert.are.equal(7, State.players.player1.echo, chat())
    end)

    it("EC6. banished from the deck (Choice of Brutality): +2", function()
        State.players.player1.deck = { RAIDER, COLLECTOR }
        Spells._choice_of_brutality_apply("player1", { RAIDER, COLLECTOR }, RAIDER, nil, true, function() end)
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("EC7. a Necrophage copy of Echoing on the Defiler pays when the Defiler is defeated that activation", function()
        State._decision_auto_resolver = function(d)
            if d.type == "necrophage" then
                return { card_name = Necrophage.key("player1", COLLECTOR) }
            end
            return nil
        end
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        activate("d")
        assert.are.equal(7, State.players.player1.echo, "the banish paid: " .. chat())
        defeat("d", nil)
        assert.are.equal(9, State.players.player1.echo, "the copied Echoing paid on the defeat: " .. chat())
    end)
end)

-- =========================================================================
describe("S213 USE -- the harness counts banishes and Echoing", function()
    it(
        "U1. banished:<source> per card for the seat whose effect banished; echoing:<how> for the gaining seat",
        function()
            local U = dofile("scripts/bot_match/usage.lua")
            U.res = { player1 = {}, player2 = {} }
            U.install()
            local ok, err = pcall(function()
                State.players.player2.discard = { COLLECTOR }
                Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
                card_unit("c", "player1", { 1.6, 1, 0 }, COLLECTOR)
                defeat("c", nil)
            end)
            U.uninstall()
            local res = U.res
            U.res = nil
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, res.player1["banished:Necrophage"])
            assert.are.equal(1, res.player2["echoing:banished"])
            assert.are.equal(1, res.player1["echoing:defeated"])
        end
    )
end)

-- =========================================================================
describe("S213 BOT -- the bot's tables and its Necrophage pick", function()
    it("B1. Echoing has a PP.SKILL_TAGS row", function()
        assert.is_not_nil(Bot._PP.SKILL_TAGS["Echoing"])
    end)

    it("B2. Necrophage: the bot banishes its own Collector (2 echo) rather than leave the pick", function()
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "d", entries = Necrophage.entries("player1") },
        }
        local list = Bot.SPECIFIC.necrophage(d)
        assert.is_true(#list >= 1)
        assert.are.same({ card_name = Necrophage.key("player1", COLLECTOR) }, list[1].value or list[1][1] or list[1])
    end)

    it("B3. Necrophage: never the opponent's Collector when another card is worth as much", function()
        State.players.player2.discard = { COLLECTOR }
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "d", entries = Necrophage.entries("player1") },
        }
        local list = Bot.SPECIFIC.necrophage(d)
        local first = list[1].value or list[1][1] or list[1]
        assert.are.equal(Necrophage.key("player1", COLLECTOR), first.card_name)
    end)
end)
