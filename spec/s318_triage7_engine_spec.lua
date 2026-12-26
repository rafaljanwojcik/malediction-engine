-- S318: step-7 triage, the rules-engine items (triage7.md, owner "Lua engine"), spec-first.
--
--  M26  Reversion: "As a spell is played, cancel it before resolving its effects. Instead of placing that spell in the
--       discard pile, return it to its owner's hand at the end of the activation." The cancelled card was put in the
--       discard and pulled out (by name) only at activation end, so Runefold, Resonant Guard's X and any other reader
--       of the discard saw it meanwhile.
--  M29  ECHO lines: a price cut by Arcane terrain / Spell Focus had no note on the cast line (only Disruptor's rise
--       did), and Pray's echo gain had no line.
--  A5f  Graft's passive label did not say the action may be an attack.
--  A14  Liastrum Transmuter listed a spell with no legal target (castability only).
--  D9   Trial of Stone's draw had no line.
--  D15  The roll line's "damage=N" did not say how N differs from the printed POW.
--  B18  "Move clamped to SPD limit" gave no amount.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    Legacies.reset()
    Legacies._last_wail_active = false
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_terrain_skill

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_terrain_skill = Terrain.get_terrain_with_skill
end)

after_each(function()
    Terrain.get_terrain_with_skill = real_terrain_skill
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, " | ")
end

local function line_with(pat)
    for _, s in ipairs(said) do
        if s:find(pat) then
            return s
        end
    end
    return nil
end

---A unit built from its REAL card (stats, skills), its base radius cached.
local function real_unit(id, owner, card, pos, hp)
    local cd = CARD_DB[card]
    assert(cd, "spec: no card " .. card)
    local stats = Bridge._map_card_stats(cd)
    local skills = {}
    for _, s in ipairs(cd.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level or 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = hp or stats.hp,
        guid = "g_" .. id,
    })
    Bridge._base_radius_cache["g_" .. id] = 0.75
    EffectRegistry.register_unit_skills(id)
    return id
end

local function give_skill(id, name, level)
    table.insert(State.units[id].skills, { name = name, level = level or 1 })
    EffectRegistry.register_unit_skills(id)
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Actions.begin_activation(uid)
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

local HEAL = "Healing Light" -- channel, basic, cost 2: an ally recovers 5

-- ===========================================================================
describe("S318 M26 -- a Reversion-cancelled spell is never in the discard pile", function()
    local function board()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        activate("a")
        State.players.player1.hand = { HEAL }
        State.players.player1.echo = 10
        State.players.player2.hand = { "Reversion" }
        State.players.player2.echo = 10
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = "Reversion" }
            end
            return nil
        end
    end

    it("RV1. a hand cast cancelled by Reversion: out of the discard at once, in the hand at activation end", function()
        board()
        -- an older copy already in the discard: it stays there
        State.players.player1.discard = { HEAL }
        local got = nil
        Spells.play_spell("player1", HEAL, { "b" }, function(r)
            got = r
        end)
        assert.is_truthy(got and got.cancelled, "cancelled: " .. chat())
        assert.are.equal(4, State.units.b.health, "the heal did not resolve")
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "only the older copy is in the discard")
        assert.are.equal(0, count(State.players.player1.hand, HEAL), "not back yet")
        Actions.end_activation()
        assert.are.equal(1, count(State.players.player1.hand, HEAL), "returned at the end of the activation")
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "the older copy did not move")
    end)

    it("RV2. an activation that ends without on_activation_end still returns the held card", function()
        board()
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        assert.are.equal(0, count(State.players.player1.discard, HEAL), chat())
        State.end_activation_if_active("a")
        assert.are.equal(1, count(State.players.player1.hand, HEAL))
        assert.are.equal(0, count(State.players.player1.discard, HEAL))
    end)

    it("RV3. Resonant Guard's X does not count the held card", function()
        board()
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        local spells = 0
        for _, c in ipairs(State.players.player1.discard) do
            local cd = CARD_DB[c]
            if cd and (cd.card_type == "channel" or cd.card_type == "swift") then
                spells = spells + 1
            end
        end
        assert.are.equal(0, spells, "no spell card of player1 is in its discard: " .. chat())
    end)

    it("RV4. a recalled spell cancelled by Reversion is not back in the pile before the activation ends", function()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        give_skill("a", "Spell Recall")
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        State.players.player2.discard = { HEAL }
        activate("a")
        State.players.player2.hand = { "Reversion" }
        State.players.player2.echo = 10
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = "Reversion" }
            end
            return nil
        end
        local got = nil
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got = r
        end)
        assert.is_truthy(got and got.cancelled, "cancelled: " .. chat())
        assert.are.equal(0, count(State.players.player2.discard, HEAL), "held, not in its owner's discard")
        Actions.end_activation()
        assert.are.equal(1, count(State.players.player2.hand, HEAL))
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
    end)
end)

-- ===========================================================================
describe("S318 M29 -- the price a cut brings is on the cast line; Pray says its echo", function()
    local function caster()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        activate("a")
        State.players.player1.hand = { HEAL }
        State.players.player1.echo = 10
        State.players.player2.hand = {}
    end

    it("EC1. Arcane terrain: 'price 1: 2 - 1 Arcane terrain' on the cast line", function()
        caster()
        Terrain.get_terrain_with_skill = function(uid, skill)
            if uid == "a" and skill == "Arcane" then
                return { name = "Arcane ground" }
            end
            return nil
        end
        assert.are.equal(1, Spells.get_echo_cost("player1", HEAL), "fixture: Arcane cuts 1")
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        assert.are.equal(9, State.players.player1.echo)
        local line = line_with("casts " .. HEAL)
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find("price 1: 2 - 1 Arcane terrain", 1, true), line)
    end)

    it("EC2. Spell Focus: 'price 1: 2 - 1 Spell Focus'; the next cast has no note", function()
        caster()
        give_skill("a", "Spell Focus")
        State.players.player1.hand = { HEAL, HEAL }
        APSkills.use_skill("a", "Spell Focus", {}, function() end)
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        local line = line_with("casts " .. HEAL)
        assert.is_truthy(line and line:find("price 1: 2 - 1 Spell Focus", 1, true), chat())
        assert.are.equal(9, State.players.player1.echo)
        said = {}
        State.current_activation.channel_played = false
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        local line2 = line_with("casts " .. HEAL)
        assert.is_truthy(line2, chat())
        assert.is_nil(line2:find("price", 1, true), line2)
    end)

    it("EC3. no cut, no note (unchanged)", function()
        caster()
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        local line = line_with("casts " .. HEAL)
        assert.is_truthy(line, chat())
        assert.is_nil(line:find("price", 1, true), line)
    end)

    it("PR1. Pray's echo gain has a line in the echo-gain shape", function()
        real_unit("p", "player1", "Boneclaw Raider", { 0, 1, 0 })
        give_skill("p", "Pray", 2)
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 })
        real_unit("c", "player1", "Boneclaw Raider", { -3, 1, 0 })
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        activate("p")
        State.players.player1.echo = 0
        APSkills.use_skill("p", "Pray", {}, function() end)
        assert.are.equal(2, State.players.player1.echo, chat())
        local line = line_with("^Pray: ")
        assert.is_truthy(line, chat())
        local seat = State.players.player1.color or "player1"
        assert.is_truthy(line:find(seat .. " gains 2 echo", 1, true), line)
    end)
end)

-- ===========================================================================
describe("S318 A5f -- Graft's passive label says the action may be an attack", function()
    it("GF1. every passive use names an attack", function()
        local seen = 0
        for name, cd in pairs(CARD_DB) do
            if cd.card_type == "unit" then
                for _, use in ipairs(APSkills.graft_uses(name)) do
                    if use.kind == "passive" then
                        seen = seen + 1
                        assert.is_truthy(use.label:find("an attack", 1, true), name .. ": " .. use.label)
                    end
                end
            end
        end
        assert.is_true(seen > 0, "fixture: some unit card has a passive Graft use")
    end)
end)

-- ===========================================================================
describe("S318 A14 -- Liastrum Transmuter lists only spells with a legal target", function()
    it("LT1. a spell aimed at an enemy is left out when no enemy is on the table", function()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        activate("a")
        State.players.player1.hand = { "Writhing Pain", HEAL }
        State.players.player1.echo = 10
        assert.is_false(Spells.spell_target_live("player1", "Writhing Pain"), "fixture: no enemy to aim at")
        local _, find_playable = Legacies._liastrum_build("player1", State.current_activation)
        assert.are.same({ HEAL }, find_playable())
    end)
end)

-- ===========================================================================
describe("S318 D9 -- Trial of Stone's draw has a line", function()
    it("TS1. the higher damage dealer's owner draws, and the line says so", function()
        real_unit("x", "player1", "Nar'Tak Bluebane", { 0, 1, 0 }) -- POW 6/2
        real_unit("t", "player2", "Boneclaw Raider", { 1.6, 1, 0 }) -- POW 4/2
        activate("x")
        State.players.player1.echo = 10
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.deck = { "Valorous Command", "Valorous Command" }
        State.players.player2.deck = { "Valorous Command", "Valorous Command" }
        Combat._die_override = 19
        Combat._die_override_persist = true
        Spells.play_spell("player1", "Trial of Stone", { "x", "t" }, function() end)
        assert.are.equal(1, #State.players.player1.hand, "player1 drew: " .. chat())
        local line = line_with("^Trial of Stone: ")
        assert.is_truthy(line, chat())
        local seat = State.players.player1.color or "player1"
        assert.is_truthy(line:find(seat .. " draws a card", 1, true), line)
    end)
end)

-- ===========================================================================
describe("S318 D15 -- the roll line says how the damage differs from the printed POW", function()
    local function duel()
        real_unit("A", "player1", "Boneclaw Raider", { 0, 1, 0 }) -- POW 4/2
        real_unit("D", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("A")
    end

    it("RL1. a +2 POW modifier: 'damage=6 (POW 4 + 2 from modifiers)'", function()
        duel()
        Events.on("on_compute_stat", function(p)
            if p.unit_id == "A" and p.stat_name == "pow_mod" then
                p.value = p.value + 2
            end
        end, { source_id = "spec_s318_pow" })
        Combat._die_override = 19
        Actions.perform_attack("A", "D", "melee", function() end)
        local line = line_with("damage=")
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find("damage=6 (POW 4 + 2 from modifiers)", 1, true), line)
    end)

    it("RL2. printed POW, no note (unchanged)", function()
        duel()
        Combat._die_override = 19
        Actions.perform_attack("A", "D", "melee", function() end)
        local line = line_with("damage=")
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find("damage=4$"), line)
    end)
end)

-- ===========================================================================
describe("S318 B18 -- the SPD clamp says by how much", function()
    it("MC1. a few hundredths over: the amount is in the line", function()
        real_unit("A", "player1", "Boneclaw Raider", { 0, 1, 0 })
        local spd = Combat.effective_stat("A", "spd")
        local dest = Phases._apply_move_clamps("A", { spd + 0.05, 1, 0 }, nil, {})
        assert.is_table(dest)
        local line = line_with("^Move clamped to SPD limit")
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find('0.05"', 1, true), line)
    end)
end)
