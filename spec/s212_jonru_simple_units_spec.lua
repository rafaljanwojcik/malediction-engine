-- S212 (Mad Jonru stage 2): the simple units Corpseleech, Abyssal Hybrid and Preserved Atrocity
-- (docs/dev/jonru_deck_plan.md, row 2).
--
--   Corpseleech (Unit, Basic, 2 echo, Legion): "Mind Drain 2: Whenever an enemy engaged with this unit activates, its
--   owner discards the top two cards of their deck. If a spell was discarded this way, they lose 2 echo."
--   Abyssal Hybrid (Unit, Basic, 4 echo, Conclave): "Invigorated 1: While this unit's health is greater than half its
--   HP, it gets +1 POW. Energy Drain 2."
--   Preserved Atrocity (Unit, Elite, 6 echo, Legion): "Drained: This unit is deployed exhausted."
--
-- Rulings (the plan's table): 9. Invigorated holds while health > floor(HP / 2), the complement of Berserk's
-- condition. 10. Drained: every deploy, a spell's or an ability's included. 11. Mind Drain: each Corpseleech
-- triggers; a short deck discards what it has; one or more spells discarded lose 2 echo once (the FAQ's Dire and
-- Noxious Fumes answers: each emitter is its own trigger). Builder's: a "spell" is a channel or swift card (Arcane
-- Precision's reading); the echo loss is floored at 0; the activating unit's controller (unit.owner) discards.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local LEECH = "Corpseleech"
local HYBRID = "Abyssal Hybrid"
local ATROCITY = "Preserved Atrocity"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local CHANNEL = "Unmake"
local SWIFT = "Endless Rage"
local FILLER = "Boneclaw Raider" -- a unit card: not a spell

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
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
    State.players.player1.discard = {}
    State.players.player2.discard = {}
    State.players.player1.echo = 5
    State.players.player2.echo = 5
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

---Order prompts answered with their first option; everything else refused.
local function answer_orders()
    State._decision_auto_resolver = function(d)
        if d.type == "concurrent_trigger_order" then
            return d.context.options[1].value
        end
        if d.type == "concurrent_trigger_side" then
            return d.context.initiative_player
        end
        return nil
    end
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

local function watch_discards()
    local seen = {}
    Events.on("on_card_discarded", function(d)
        seen[#seen + 1] = d
    end, { source_id = "s212_watch" })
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
describe("S212 C0 -- the cards", function()
    it("C0a. the three units are supported with their printed stats and skills", function()
        local l = CARD_DB[LEECH]
        assert.truthy(l, "Corpseleech is in CARD_DB")
        assert.are.equal("basic", l.rank)
        assert.are.equal(2, l.echo_cost)
        assert.are.same({ { name = "Mind Drain", level = 2 } }, l.skills)
        assert.are.same({ 1, 3, 1, 0, 6, 10, 7 }, {
            l.stats.accuracy,
            l.stats.power_hit,
            l.stats.power_graze,
            l.stats.range,
            l.stats.speed,
            l.stats.defense,
            l.stats.health,
        })
        local h = CARD_DB[HYBRID]
        assert.truthy(h, "Abyssal Hybrid is in CARD_DB")
        assert.are.equal("basic", h.rank)
        assert.are.equal(4, h.echo_cost)
        assert.are.same({ { name = "Invigorated", level = 1 }, { name = "Energy Drain", level = 2 } }, h.skills)
        assert.are.equal(12, h.stats.health)
        local a = CARD_DB[ATROCITY]
        assert.truthy(a, "Preserved Atrocity is in CARD_DB")
        assert.are.equal("elite", a.rank)
        assert.are.equal(6, a.echo_cost)
        assert.are.same({ { name = "Drained", level = 1 } }, a.skills)
        for _, n in ipairs({ "Mind Drain", "Invigorated", "Drained" }) do
            assert.truthy(SKILL_DB[n], n .. " is in SKILL_DB")
        end
    end)
end)

-- =========================================================================
describe("S212 MD -- Mind Drain", function()
    it("MD1. an enemy engaged with a Corpseleech activates: its owner discards two cards", function()
        local seen = watch_discards()
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.equal(1, #State.players.player1.deck)
        assert.are.same({ FILLER, FILLER }, State.players.player1.discard)
        assert.are.equal(2, count_source(seen, "Mind Drain"))
        assert.are.equal(5, State.players.player1.echo, "no spell discarded: no echo lost")
        assert.are.equal(3, #State.players.player2.deck, "the Corpseleech's seat keeps its deck")
    end)

    it("MD2. a spell among the discarded cards: 2 echo lost once, even with two spells", function()
        State.players.player1.deck = { CHANNEL, SWIFT, FILLER }
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.same({ CHANNEL, SWIFT }, State.players.player1.discard)
        assert.are.equal(3, State.players.player1.echo)
        assert.truthy(chat():find("Mind Drain", 1, true), chat())
    end)

    -- S219 (L2): the game log had no line for a mill (public: the cards go to the discard face up).
    it("MD2b. the game log names the seat, the cards milled and the echo lost", function()
        State.players.player1.deck = { CHANNEL, SWIFT, FILLER }
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        local log = table.concat(GameLog.lines(40), "\n")
        local mill = "Mind Drain: Red discards the top 2 cards of their deck (" .. CHANNEL .. ", " .. SWIFT .. ")"
        assert.truthy(log:find(mill, 1, true), log)
        assert.truthy(log:find("Mind Drain: Red loses 2 echo", 1, true), log)
        assert.falsy(log:find("player1", 1, true), "the seat's name, never its key: " .. log)
        assert.falsy(chat():find("player1", 1, true), "nor in the chat lines: " .. chat())
    end)

    it("MD3. the echo loss stops at 0", function()
        State.players.player1.deck = { CHANNEL, FILLER }
        State.players.player1.echo = 1
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.equal(0, State.players.player1.echo)
    end)

    it("MD3b. at 0 echo a milled spell costs nothing and nothing is said about echo; the mill line stays", function()
        State.players.player1.deck = { CHANNEL, FILLER }
        State.players.player1.echo = 0
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.equal(0, State.players.player1.echo)
        assert.falsy(chat():find("loses", 1, true), chat())
        local log = table.concat(GameLog.lines(40), " | ")
        assert.falsy(log:find("loses", 1, true), log)
        assert.truthy(log:find("Mind Drain: Red discards the top 2 cards", 1, true), log)
    end)

    it("MD4. a one-card deck discards its card; an empty deck nothing (no echo lost)", function()
        State.players.player1.deck = { CHANNEL }
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.same({ CHANNEL }, State.players.player1.discard)
        assert.are.equal(3, State.players.player1.echo)
        reset_all()
        State.players.player1.deck = {}
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("MD5. two Corpseleeches engaged: each triggers (four cards, two echo losses)", function()
        answer_orders()
        State.players.player1.deck = { CHANNEL, FILLER, CHANNEL, FILLER, FILLER }
        card_unit("cl1", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("cl2", "player2", { -1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.equal(4, #State.players.player1.discard)
        assert.are.equal(1, State.players.player1.echo)
    end)

    it("MD2b. a milled swift alone is a spell: 2 echo lost", function()
        State.players.player1.deck = { SWIFT, FILLER, FILLER }
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.same({ SWIFT, FILLER }, State.players.player1.discard)
        assert.are.equal(3, State.players.player1.echo)
    end)

    it("MD2c. a card with no CARD_DB row (unsupported, imported) is not a spell: no echo lost", function()
        local UNKNOWN = "S212 Unknown Spell"
        assert.is_nil(CARD_DB[UNKNOWN], "fixture: no row")
        State.players.player1.deck = { UNKNOWN, FILLER, FILLER }
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.same({ UNKNOWN, FILLER }, State.players.player1.discard, "it is still discarded")
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("MD5b. two Corpseleeches: each queues its own trigger, ordered before any card moves", function()
        local orders, deck_at_order = 0, nil
        State._decision_auto_resolver = function(d)
            if d.type == "concurrent_trigger_order" then
                orders = orders + 1
                deck_at_order = #State.players.player1.deck
                return d.context.options[1].value
            end
            if d.type == "concurrent_trigger_side" then
                return d.context.initiative_player
            end
            return nil
        end
        State.players.player1.deck = { CHANNEL, FILLER, FILLER, FILLER, FILLER }
        card_unit("cl1", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("cl2", "player2", { -1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        -- the async arm (a completion callback): the activation-start fire seeds continuations
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        local done = 0
        Actions.begin_activation("x", function()
            done = done + 1
        end)
        assert.are.equal(1, done, "the activation start finished")
        assert.are.equal(1, orders, "one 14.4 order prompt for the two Mind Drains")
        assert.are.equal(5, deck_at_order, "no card had moved when the order was asked")
        assert.are.equal(4, #State.players.player1.discard)
        assert.are.equal(3, State.players.player1.echo, "only the first trigger milled a spell")
    end)

    it("MD6. not engaged, or an ally of the Corpseleech activating: nothing", function()
        card_unit("cl", "player2", { 6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("x")
        assert.are.equal(3, #State.players.player1.deck)
        reset_all()
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("y", "player2", { 0, 1, 0 }, RAIDER)
        activate("y")
        assert.are.equal(3, #State.players.player2.deck)
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("MD7. the Corpseleech's own activation discards nothing", function()
        card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        activate("cl")
        assert.are.equal(3, #State.players.player1.deck)
        assert.are.equal(3, #State.players.player2.deck)
    end)
end)

-- =========================================================================
describe("S212 IV -- Invigorated", function()
    it("IV1. +1 POW above half HP (7 of 12), none at half (6 of 12)", function()
        card_unit("h", "player1", { 0, 1, 0 }, HYBRID, 7)
        assert.are.equal(1, Combat.effective_stat("h", "pow_mod"))
        State.units.h.health = 6
        assert.are.equal(0, Combat.effective_stat("h", "pow_mod"))
        State.units.h.health = 12
        assert.are.equal(1, Combat.effective_stat("h", "pow_mod"))
    end)

    it("IV2. the +1 reaches a hit's damage", function()
        card_unit("h", "player1", { 0, 1, 0 }, HYBRID)
        card_unit("e", "player2", { 1.6, 1, 0 }, RAIDER)
        local r = Combat.resolve_attack("h", "e", "melee", 19)
        assert.are.equal("hit", r.result_type)
        assert.are.equal(3 + 1, r.damage)
    end)

    -- decisions.md (builder's rulings 2026-12-08): under Spirit Master, Invigorated reads the Spirit that attacks, as
    -- Berserk does (July 2026 FAQ p32, SPIRIT MASTER + BERSERK).
    local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, POW 5/3, HP 14 (a Spirit)
    local REVENANT = "Armored Revenant" -- a Spirit, HP 12
    local function spirit_board(master_hp, spirit_hp)
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA, master_hp)
        table.insert(State.units.M.skills, { name = "Invigorated", level = 1 })
        EffectRegistry.register_unit_skills("M")
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT, spirit_hp)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        Combat._die_override = 15 -- 15 + 4 vs DEF 12: a hit, POW 5
        Combat._die_override_persist = true
    end

    it("IV3. Spirit Master: master below half, Spirit above half -- +1 (6 damage)", function()
        spirit_board(5, 12)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 6, State.units.A.health, chat())
    end)

    it("IV4. Spirit Master: master above half, Spirit below half -- no +1 (5 damage)", function()
        spirit_board(14, 5)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 5, State.units.A.health, chat())
    end)
end)

-- =========================================================================
describe("S212 DR -- Drained", function()
    it("DR1. Bridge.deploys_exhausted reads the card's skills", function()
        assert.is_true(Bridge.deploys_exhausted(ATROCITY))
        assert.is_false(Bridge.deploys_exhausted(RAIDER))
        assert.is_false(Bridge.deploys_exhausted("Not A Card"))
    end)

    it("DR2. the deploy phase's place_unit lands an Atrocity exhausted, with the model marked", function()
        local marks = {}
        local real = HudCompat.set_activated
        HudCompat.set_activated = function(obj, on)
            marks[#marks + 1] = { obj = obj, on = on }
        end
        local standee = _tts_mock.make_object({ guid = "std_a" })
        State.deploy_state = { staged = { player1 = { { card_name = ATROCITY } }, player2 = {} } }
        local real_vp = Bridge.validate_placement
        Bridge.validate_placement = function()
            return true
        end
        local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, standee)
        Bridge.validate_placement = real_vp
        HudCompat.set_activated = real
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.units[r.unit_id].exhausted)
        local marked = false
        for _, m in ipairs(marks) do
            if m.obj == standee and m.on == true then
                marked = true
            end
        end
        assert.is_true(marked, "the standee wears the exhausted mark")
    end)

    it("DR3. a Raider placed the same way is refreshed (control)", function()
        State.deploy_state = { staged = { player1 = { { card_name = RAIDER } }, player2 = {} } }
        local real_vp = Bridge.validate_placement
        Bridge.validate_placement = function()
            return true
        end
        local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)
        Bridge.validate_placement = real_vp
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_false(State.units[r.unit_id].exhausted)
    end)

    it("DR4. the atomic Bridge.deploy_unit lands it exhausted", function()
        State.players.player1.hand = { ATROCITY }
        State.players.player1.echo = 10
        local r = Bridge.deploy_unit("player1", ATROCITY, { 3, 1, 3 })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.units[r.unit_id].exhausted)
    end)

    it("DR5. a spell's or ability's deploy (Spells._deploy_unit) lands it exhausted, whatever opts say", function()
        local uid = Spells._deploy_unit("player1", ATROCITY, { 3, 1, 3 }, {})
        assert.is_true(State.units[uid].exhausted)
        local uid2 = Spells._deploy_unit("player1", ATROCITY, { 5, 1, 3 }, { exhausted = false })
        assert.is_true(State.units[uid2].exhausted)
        local uid3 = Spells._deploy_unit("player1", RAIDER, { 7, 1, 3 }, {})
        assert.is_false(State.units[uid3].exhausted)
    end)

    it("DR6. census: every unit constructor in lua/ consults Bridge.deploys_exhausted", function()
        -- A constructor is a table literal with `deployed_this_round = true` (every deploy path writes it).
        -- Exempt: the agent's snapshot of a hypothetical unit and the in-TTS test harness's fixtures.
        local EXEMPT = { ["lua/agent_snapshot.lua"] = true, ["lua/test_harness.lua"] = true }
        -- the recursive listing of s205's F1 (the build order as the fallback)
        local files, seen_f = {}, {}
        local function add(rel)
            rel = rel:gsub("\\", "/")
            local at = rel:find("/lua/", 1, true)
            if at then
                rel = rel:sub(at + 1)
            end
            if rel:match("^lua/.+%.lua$") and not seen_f[rel] then
                seen_f[rel], files[#files + 1] = true, rel
            end
        end
        if type(io.popen) == "function" then
            local cmd = (package.config:sub(1, 1) == "\\") and [[dir /b /s lua\*.lua]] or [[find lua -name "*.lua"]]
            local ok, ph = pcall(io.popen, cmd)
            if ok and ph then
                for line in (ph:read("*a") or ""):gmatch("[^\r\n]+") do
                    add(line)
                end
                ph:close()
            end
        end
        if #files == 0 then
            local bo = io.open("lua/_build_order.txt", "r")
            for rel in bo:read("*a"):gmatch("[^\r\n]+") do
                rel = rel:match("^%s*(.-)%s*$")
                if rel ~= "" and rel:sub(1, 1) ~= "#" then
                    add("lua/" .. rel)
                end
            end
            bo:close()
        end
        assert.is_true(#files > 20, "lua/ listed")
        local found, missing = 0, {}
        for _, f in ipairs(files) do
            local fh = io.open(f, "r")
            local src = fh:read("*a")
            fh:close()
            local norm = f
            if not EXEMPT[norm] then
                local init = 1
                while true do
                    local s, e = src:find("deployed_this_round = true", init, true)
                    if not s then
                        break
                    end
                    found = found + 1
                    -- the literal's text: back to its opening brace (the last `{` ending a line) and on a little
                    local open = src:sub(1, s):match(".*(){[ \t]*\r?\n") or 1
                    local chunk = src:sub(open, e + 200)
                    if not chunk:find("deploys_exhausted", 1, true) then
                        missing[#missing + 1] = norm .. ":" .. select(2, src:sub(1, s):gsub("\n", "")) + 1
                    end
                    init = e + 1
                end
            end
        end
        assert.are.equal(4, found, "constructors found")
        assert.are.same({}, missing)
    end)
end)

-- =========================================================================
describe("S212 USE -- the harness counts mills", function()
    it("U1. milled:<source> counts each card for the seat whose deck it was", function()
        local U = dofile("scripts/bot_match/usage.lua")
        U.res = { player1 = {}, player2 = {} }
        U.install()
        local ok, err = pcall(function()
            card_unit("cl", "player2", { 1.6, 1, 0 }, LEECH)
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
            activate("x")
        end)
        U.uninstall()
        local res = U.res
        U.res = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(2, res.player1["milled:Mind Drain"])
        assert.is_nil(res.player2["milled:Mind Drain"])
    end)

    it("U2. it counts the cards that reached the discard: a short deck its one card, a failed take none", function()
        local U = dofile("scripts/bot_match/usage.lua")
        U.res = { player1 = {}, player2 = {} }
        U.install()
        local real = Phases.mirror_deck_takes_no_shuffle
        local ok, err = pcall(function()
            State.players.player1.deck = { FILLER }
            Templates.mill("player1", 2, "Short", nil)
            State.players.player2.deck = { FILLER, FILLER }
            Phases.mirror_deck_takes_no_shuffle = function(_, _, on_done)
                on_done({ { ok = true }, { ok = false } })
            end
            Templates.mill("player2", 2, "Failed", function() end)
        end)
        Phases.mirror_deck_takes_no_shuffle = real
        U.uninstall()
        local res = U.res
        U.res = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, res.player1["milled:Short"])
        assert.are.equal(1, res.player2["milled:Failed"], "the failed take did not reach the discard")
    end)
end)

-- =========================================================================
describe("S212 BOT -- the bot's tables", function()
    it("B1. every new skill has a PP.SKILL_TAGS row", function()
        for _, n in ipairs({ "Mind Drain", "Invigorated", "Drained" }) do
            assert.is_not_nil(Bot._PP.SKILL_TAGS[n], n)
        end
    end)

    it("B2. the tags are the ones decisions.md names (judgment calls, pinned)", function()
        assert.are.equal("tarpit", Bot._PP.SKILL_TAGS["Mind Drain"])
        assert.are.equal("brawler", Bot._PP.SKILL_TAGS["Invigorated"])
        assert.are.equal("none", Bot._PP.SKILL_TAGS["Drained"])
    end)
end)
