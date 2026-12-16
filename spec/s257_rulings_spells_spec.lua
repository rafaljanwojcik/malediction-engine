-- S257: two owner rulings on spells (2026-12-16).
--
--   1. Brewing Fate and Fortune's Favor are offered to the ATTACKER's seat too. The texts say "a player", not "an
--      opponent":
--        Brewing Fate: "After a player makes an attack roll, choose one: - That attack has +3 ACC - That attack has
--          -3 ACC"
--        Fortune's Favor: "After a player makes an attack roll, roll an extra die. Use either of the die results to
--          resolve the attack."
--      Not included: Brutal Outburst ("Deal 2 damage to a unit. During this activation, it gets +3 ACC") is no
--      after_attack_roll reaction; the attacker's seat already gets it at the after-roll step (S141, FAQ p17).
--      These two are the only cards in the window. Order: the window's printed responder (the defender's seat) first,
--      then the attacker's seat, once per seat (the any-seat rule of Landshift and Lobotomy, S78 / S222).
--   2. Warana ("During this activation, an ally's next attack deals 2 extra damage. ...") and Break the Striga
--      ("During this activation, an ally's next attack deals X extra damage, where X is the number of spells in the
--      discard pile of the defender's owner.") ask a Spell Immune defender, as Rites of Might ("During this
--      activation, an ally's next attack deals X extra damage, where X is the number of engaged allies you own.")
--      does. Spell Immunity: "Whenever a spell would affect this unit, it may ignore that spell."
--
-- Every unit is a REAL CARD_DB row: Boneclaw Raider (ACC 2, POW 4/2, DEF 12, HP 12), Londriel, Spellwarden (Spell
-- Immunity; ACC 4, RNG 8, POW 5/3, DEF 14, HP 16), Gateway Guardian (Protection 2, Resistance 1, Spell Immunity;
-- HP 16), Spirit Shaman (ACC 1, RNG 6, POW 3/1).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_CHOOSER = SpellsSwift.bot_reaction_chooser

local RAIDER = "Boneclaw Raider"
local LONDRIEL = "Londriel, Spellwarden"
local GUARDIAN = "Gateway Guardian"
local SHAMAN = "Spirit Shaman"
local BREW = "Brewing Fate"
local FAVOR = "Fortune's Favor"
local RITES = "Rites of Might"
local WARANA = "Warana"
local STRIGA = "Break the Striga"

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
    APSkills.reset()
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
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
    Combat._die_override = nil
    Combat._die_override_persist = false
    SpellsSwift.bot_reaction_chooser = PRISTINE_CHOOSER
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
    SpellsSwift.bot_reaction_chooser = PRISTINE_CHOOSER
    if Bot then
        Bot._running = false
    end
    Terrain.reset()
    Flow._record = nil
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---The auto-resolver: every swift_reaction is recorded ("player1:after_attack_roll") and answered by `react(d)`;
---every spell_immunity is recorded ("unit:spell") and answered from `ignore` (a boolean, or a table by spell name);
---anything else goes to `other(d)`.
local function resolver(react, ignore, other)
    local log = { reactions = {}, asked = {}, order = {} }
    State._decision_auto_resolver = function(d)
        if d.type == "swift_reaction" then
            local ctx = d.context or {}
            table.insert(log.reactions, tostring(d.player_key) .. ":" .. tostring(ctx.window_type))
            table.insert(log.order, "react:" .. tostring(d.player_key))
            return react and react(d) or nil
        end
        if d.type == "spell_immunity" then
            local name = d.context and d.context.spell_name
            table.insert(log.asked, d.unit_id .. ":" .. tostring(name))
            table.insert(log.order, "immunity:" .. tostring(name))
            local v = ignore
            if type(ignore) == "table" then
                v = ignore[name]
            end
            return { ignore = v == true }
        end
        table.insert(log.order, tostring(d.type))
        if other then
            return other(d)
        end
        return nil
    end
    return log
end

---Only the after_attack_roll reactions of `log`.
local function roll_reactions(log)
    local out = {}
    for _, r in ipairs(log.reactions) do
        if r:find(":after_attack_roll", 1, true) then
            out[#out + 1] = r
        end
    end
    return out
end

---A sorted copy.
local function sorted(list)
    local out = {}
    for _, v in ipairs(list) do
        out[#out + 1] = v
    end
    table.sort(out)
    return out
end

---A scripted answer per seat: `by_seat[pk]` is a list of answers given in turn (nil = pass).
local function per_seat(by_seat)
    local n = {}
    return function(d)
        local pk = d.player_key
        if (d.context or {}).window_type ~= "after_attack_roll" then
            return nil
        end
        n[pk] = (n[pk] or 0) + 1
        local list = by_seat[pk] or {}
        return list[n[pk]]
    end
end

---Red's Raider `a` (active) against Blue's Raider `d`, in melee.
local function melee_board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    activate("a")
    assert.is_true(Combat.validate_melee_attack("a", "d").valid, "fixture: a can melee d")
end

-- =========================================================================
describe("S257 ruling 1: Brewing Fate and Fortune's Favor at the attacker's seat", function()
    it("D1. the two cards, and only they, are any-seat in the after_attack_roll window", function()
        local any = {}
        for name, def in pairs(Spells.DEFINITIONS) do
            if type(def.timing) == "table" and def.timing.window == "after_attack_roll" then
                any[#any + 1] = name .. "=" .. tostring(def.timing.any_seat == true)
            end
        end
        table.sort(any)
        assert.are.same({ BREW .. "=true", FAVOR .. "=true" }, any)
    end)

    it("A1. the attacker's seat is offered Brewing Fate on its own roll; +3 turns the graze into a hit", function()
        melee_board()
        State.players.player1.hand = { BREW }
        local log = resolver(per_seat({ player1 = { { card_name = BREW, targets = { "plus" } } } }))
        die(9) -- 9 + 2 = 11 vs DEF 12: a graze (2); with +3, 14: a hit (4)
        Actions.perform_attack("a", "d", "melee", function() end)
        -- catches: the window asking the defender's seat only
        assert.are.same({ "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(0, #State.players.player1.hand, "Brewing Fate was cast")
        assert.are.equal(12 - 4, State.units.d.health, chat())
        assert.is_nil(State.pending_decision)
    end)

    it("A2. the attacker's seat is offered Fortune's Favor; the extra die is used", function()
        melee_board()
        State.players.player1.hand = { FAVOR }
        local log = resolver(per_seat({ player1 = { { card_name = FAVOR, targets = { 15, "new" } } } }))
        die(9) -- a graze (2); the extra 15: a hit (4)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.same({ "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it("O1. both seats hold Brewing Fate: the defender's seat first, then the attacker's; both apply", function()
        melee_board()
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local log = resolver(per_seat({
            player2 = { { card_name = BREW, targets = { "minus" } } },
            player1 = { { card_name = BREW, targets = { "plus" } } },
        }))
        die(10) -- 10 + 2 = 12: a hit (4); -3 alone: a graze (2); -3 +3: a hit
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.same({ "player2:after_attack_roll", "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it("O2. once per seat: the defender's seat that passed is not asked again after the attacker's cast", function()
        melee_board()
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local log = resolver(per_seat({
            player2 = {}, -- passes
            player1 = { { card_name = BREW, targets = { "plus" } } },
        }))
        die(9)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.same({ "player2:after_attack_roll", "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.same({ BREW }, State.players.player2.hand, "the defender's copy stays in hand")
        assert.are.equal(12 - 4, State.units.d.health)
    end)

    it("O3. the attacker's chain re-check stays at the attacker's seat: a second copy, then no more", function()
        melee_board()
        State.players.player1.hand = { BREW, BREW }
        local log = resolver(per_seat({
            player1 = { { card_name = BREW, targets = { "plus" } }, { card_name = BREW, targets = { "plus" } } },
        }))
        die(5) -- 5 + 2 + 3 = 10: a graze; + 6 = 13: a hit (4)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.same({ "player1:after_attack_roll", "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(0, #State.players.player1.hand)
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it("O4. Fortune's Favor at both seats: the attacker's extra die replaces the defender's", function()
        melee_board()
        State.players.player1.hand = { FAVOR }
        State.players.player2.hand = { FAVOR }
        local log = resolver(per_seat({
            player2 = { { card_name = FAVOR, targets = { 3, "new" } } },
            player1 = { { card_name = FAVOR, targets = { 18, "new" } } },
        }))
        die(10) -- a hit; the defender's 3: a graze; the attacker's 18 then: a hit (4)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.are.same({ "player2:after_attack_roll", "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it("G1. an attack outside perform_attack (retaliation, free hit, granted): the attacker's seat is asked", function()
        melee_board()
        State.players.player1.hand = { BREW }
        local log = resolver(per_seat({ player1 = { { card_name = BREW, targets = { "plus" } } } }))
        local got = nil
        Actions.after_attack_roll_then("a", "d", "melee", 9, function(die_value, acc_bonus)
            got = { die_value, acc_bonus }
        end)
        assert.are.same({ "player1:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.same({ 9, 3 }, got)
    end)

    it("G2. a retaliation's attacker is the retaliating unit: its seat (not the active one) is asked second", function()
        melee_board()
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local log = resolver(per_seat({ player2 = { { card_name = BREW, targets = { "plus" } } } }))
        local got = nil
        -- d (Blue) attacks a (Red): Red's seat is the printed responder, Blue's is the attacker's
        Actions.after_attack_roll_then("d", "a", "melee", 9, function(die_value, acc_bonus)
            got = { die_value, acc_bonus }
        end)
        assert.are.same({ "player1:after_attack_roll", "player2:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.same({ 9, 3 }, got)
    end)

    it("S1. a same-owner attack (both Red): Red's seat, then Blue's; each seat once", function()
        melee_board()
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER)
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local log = resolver(per_seat({ player2 = { { card_name = BREW, targets = { "plus" } } } }))
        local got = nil
        Actions.after_attack_roll_then("a", "b", "melee", 9, function(die_value, acc_bonus)
            got = { die_value, acc_bonus }
        end)
        -- catches: the same-owner skip (Blue never asked) and a second pass at Red's seat again
        assert.are.same({ "player1:after_attack_roll", "player2:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.same({ 9, 3 }, got)
        assert.are.same({ BREW }, State.players.player1.hand)
        assert.are.equal(0, #State.players.player2.hand)
    end)

    it("S2. Shifting Winds redirects Red's shot onto Red's own unit: Red's seat, then Blue's Brewing Fate", function()
        card_unit("s", "player1", { 0, 1, 0 }, SHAMAN)
        card_unit("x", "player2", { 5, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 5, 1, 2 }, RAIDER)
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        activate("s")
        assert.is_true(Combat.validate_ranged_attack("s", "x").valid, "fixture: s can shoot x")
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { "Shifting Winds", BREW }
        local log = resolver(function(d)
            local w = (d.context or {}).window_type
            if w == "attack_declared" then
                return { card_name = "Shifting Winds", targets = { "b" } }
            end
            if w == "after_attack_roll" and d.player_key == "player2" then
                return { card_name = BREW, targets = { "plus" } }
            end
            return nil
        end)
        die(9) -- 9 + 1 = 10 vs DEF 12: a graze (1); with +3, 13: a hit (3)
        local done = 0
        Actions.perform_attack("s", "x", "ranged", function()
            done = done + 1
        end)
        assert.are.equal(12, State.units.x.health, "the shot went to b: " .. chat())
        assert.are.same({ "player1:after_attack_roll", "player2:after_attack_roll" }, roll_reactions(log), chat())
        assert.are.equal(0, #State.players.player2.hand, "Blue cast Brewing Fate")
        assert.are.equal(12 - 3, State.units.b.health, chat())
        assert.are.equal(1, done)
        assert.is_nil(State.pending_decision)
    end)

    it("S3. the sync arm (no continuation) asks both seats on a same-owner attack, each once", function()
        melee_board()
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER)
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local log = resolver(nil)
        local ctx = { attacker_id = "a", target_id = "b", attack_type = "melee", die_value = 9 }
        local r = SpellsSwift.check_timing_window("after_attack_roll", ctx)
        assert.is_table(r)
        assert.are.same({ "player1:after_attack_roll", "player2:after_attack_roll" }, roll_reactions(log), chat())
        assert.is_nil(ctx._aar_pass)
    end)

    it("S4. the sync arm: a printed pass still resolving (its mode question open) opens no second pass", function()
        melee_board()
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER)
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local asked = {}
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                asked[#asked + 1] = tostring(d.player_key)
                if d.player_key == "player1" then
                    -- no mode: the walk asks for it, on screen (the resolver steps aside)
                    State._decision_auto_resolver = nil
                    return { card_name = BREW }
                end
                return nil
            end
            return nil
        end
        local ctx = { attacker_id = "a", target_id = "b", attack_type = "melee", die_value = 9 }
        local r = SpellsSwift.check_timing_window("after_attack_roll", ctx)
        assert.is_nil(r, "the printed pass is suspended on the mode question")
        assert.is_table(State.pending_decision, "a question is on screen")
        assert.are.same({ "player1" }, asked, "Blue is not asked while Red's cast is unresolved")
        assert.is_nil(ctx._aar_pass)
    end)

    it("R1. the second pass throws after the defender's prompt: logged, the attack finishes once", function()
        melee_board()
        State.players.player2.hand = { BREW }
        die(9)
        local done = 0
        Actions.perform_attack("a", "d", "melee", function()
            done = done + 1
        end)
        assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        local real_ban = Spells.spell_ban
        local thrown = false
        Spells.spell_ban = function(...)
            if not thrown then
                thrown = true -- the second pass's first read: one throw
                error("boom")
            end
            return real_ban(...)
        end
        local ok, err = pcall(State.resolve_decision, nil)
        Spells.spell_ban = real_ban
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, done, chat())
        assert.is_nil(State.pending_decision)
        assert.are.equal(12 - 2, State.units.d.health, "the graze landed")
        assert.is_truthy(chat():find("boom", 1, true), chat())
    end)

    it("I1. the attacker's own seat casts Brewing Fate on its immune attacker: it is still asked", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL)
            card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
            assert.is_true(Combat.validate_ranged_attack("L", "D").valid, "fixture: L can shoot D")
            State.players.player1.echo = 20
            activate("L")
            State.players.player1.hand = { BREW }
            local log = resolver(per_seat({ player1 = { { card_name = BREW, targets = { "plus" } } } }), ignore)
            die(6) -- 6 + 4 = 10 vs DEF 12: a graze (3); with +3, 13: a hit (5)
            Actions.perform_attack("L", "D", "ranged", function() end)
            assert.are.same({ "player1:after_attack_roll" }, roll_reactions(log), chat())
            -- Spell Immunity reads "a spell", not "an enemy spell" (the S235 Disembody ruling: own units are asked)
            assert.are.same({ "L:" .. BREW }, log.asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(12 - (ignore and 3 or 5), State.units.D.health, "ignore = " .. tostring(ignore))
        end
    end)

    it("B1. a bot attacker is asked through the silent chooser; a pass lets the attack finish", function()
        melee_board()
        State.players.player1.hand = { BREW }
        State.bot_players = { player1 = true }
        local calls = {}
        SpellsSwift.bot_reaction_chooser = function(pk, ctx)
            calls[#calls + 1] = pk .. ":" .. tostring(ctx.window_type)
            return nil
        end
        local log = resolver(nil)
        die(9)
        local done = false
        Actions.perform_attack("a", "d", "melee", function()
            done = true
        end)
        assert.are.same({ "player1:after_attack_roll" }, calls)
        assert.are.same({}, roll_reactions(log), "a bot seat is never prompted")
        assert.is_true(done, chat())
        assert.is_nil(State.pending_decision)
        assert.are.equal(12 - 2, State.units.d.health)
    end)

    it("B2. the real bot chooser passes on its own roll and nothing freezes", function()
        assert.is_function(Bot and Bot.reaction_choice, "Bot is loaded")
        melee_board()
        State.players.player1.hand = { BREW, FAVOR }
        State.bot_players = { player1 = true }
        Bot._running = true
        SpellsSwift.bot_reaction_chooser = Bot.reaction_choice
        resolver(nil)
        die(9)
        local done = false
        Actions.perform_attack("a", "d", "melee", function()
            done = true
        end)
        assert.is_true(done, chat())
        assert.is_nil(State.pending_decision)
        assert.are.equal(2, #State.players.player1.hand)
    end)
end)

-- =========================================================================
describe("S257 ruling 2: Warana and Break the Striga ask a Spell Immune defender", function()
    ---Red's Raider `a` (active) and `b` engaged with Blue's Londriel `e`; Red holds 20 echo.
    local function board()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 2, 1, 1.5 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.5 }, LONDRIEL)
        State.units.e.max_health = 40
        State.units.e.health = 40
        State.players.player1.echo = 20
        activate("a")
        assert.is_true(Combat.validate_melee_attack("a", "e").valid, "fixture: a can melee e")
    end

    it("W1. Warana: the defender is asked by name; ignored, the 2 extra damage is not dealt", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            cast("player1", WARANA, { "a" })
            local log = resolver(nil, ignore)
            die(20) -- a critical hit: 4 + 2 = 6, + 2 extra = 8
            Actions.perform_attack("a", "e", "melee", function() end)
            assert.are.same({ "e:" .. WARANA }, log.asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(40 - (ignore and 6 or 8), State.units.e.health, "ignore = " .. tostring(ignore))
            if ignore then
                assert.truthy(chat():find("ignores " .. WARANA, 1, true), chat())
            end
        end
    end)

    it("S1. Break the Striga: the defender is asked by name; ignored, the X extra damage is not dealt", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            State.players.player2.discard = { BREW, FAVOR, RITES } -- X = 3
            cast("player1", STRIGA, { "a" })
            local log = resolver(nil, ignore)
            die(20) -- 6, + 3 extra = 9
            Actions.perform_attack("a", "e", "melee", function() end)
            assert.are.same({ "e:" .. STRIGA }, log.asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(40 - (ignore and 6 or 9), State.units.e.health, "ignore = " .. tostring(ignore))
            if ignore then
                assert.truthy(chat():find("ignores " .. STRIGA, 1, true), chat())
            end
        end
    end)

    it("T1. two spells on one attack: asked once per spell; an ignore removes only that spell's bonus", function()
        local cases = {
            { ign = { [WARANA] = true }, dealt = 6 + 3 },
            { ign = { [STRIGA] = true }, dealt = 6 + 2 },
            { ign = { [WARANA] = true, [STRIGA] = true }, dealt = 6 },
            { ign = {}, dealt = 6 + 2 + 3 },
        }
        for i, c in ipairs(cases) do
            reset_all()
            board()
            State.players.player2.discard = { BREW, FAVOR, RITES }
            cast("player1", WARANA, { "a" })
            -- one channel per activation (a Raider has no Dual Spell): the second resolution is the one a Dual Spell
            -- caster reaches (s208's precedent)
            Spells._resolvers["break_the_striga"](Spells.DEFINITIONS[STRIGA], { "a" }, "player1")
            local log = resolver(nil, c.ign)
            die(20)
            Actions.perform_attack("a", "e", "melee", function() end)
            local asked = sorted(log.asked)
            assert.are.same({ "e:" .. STRIGA, "e:" .. WARANA }, asked, "case " .. i .. ": " .. chat())
            assert.are.equal(40 - c.dealt, State.units.e.health, "case " .. i .. ": " .. chat())
        end
    end)

    it("T2. Rites of Might and Warana: ignoring Rites keeps Warana's 2", function()
        board()
        cast("player1", RITES, { "a" }) -- X = 2
        Spells._resolvers["warana"](Spells.DEFINITIONS[WARANA], { "a" }, "player1")
        local log = resolver(nil, { [RITES] = true })
        die(20) -- 6 + 2 + 2
        Actions.perform_attack("a", "e", "melee", function() end)
        local asked = sorted(log.asked)
        assert.are.same({ "e:" .. RITES, "e:" .. WARANA }, asked, chat())
        assert.are.equal(40 - 8, State.units.e.health, chat())
    end)

    it("N1. a defender without Spell Immunity is never asked", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.5 }, RAIDER)
        State.units.e.max_health = 40
        State.units.e.health = 40
        State.players.player1.echo = 20
        activate("a")
        cast("player1", WARANA, { "a" })
        local log = resolver(nil, true)
        die(20)
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.same({}, log.asked)
        assert.are.equal(40 - 8, State.units.e.health)
    end)

    it("P1. the question comes before Protection's absorb, so the protector does not take the ignored bonus", function()
        for _, spell in ipairs({ WARANA, RITES }) do
            reset_all()
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("e", "player2", { 0, 1, 1.5 }, LONDRIEL)
            card_unit("g", "player2", { -1.6, 1, 1.5 }, GUARDIAN)
            State.units.e.max_health = 40
            State.units.e.health = 40
            State.players.player1.echo = 20
            activate("a")
            assert.is_true(Movement.is_within("g", "e", 1), "fixture: g protects e")
            cast("player1", spell, { "a" }) -- Warana 2; Rites of Might X = 1 (a itself is engaged)
            local log = resolver(nil, true, function(d)
                if d.type == "damage_absorb" then
                    return { absorb = true }
                end
                return nil
            end)
            die(20) -- a critical hit: 6, + the extra damage
            Actions.perform_attack("a", "e", "melee", function() end)
            assert.are.same({ "e:" .. spell }, log.asked, chat())
            local first_immunity, first_absorb = nil, nil
            for k, o in ipairs(log.order) do
                if o == "immunity:" .. spell and not first_immunity then
                    first_immunity = k
                end
                if o == "damage_absorb" and not first_absorb then
                    first_absorb = k
                end
            end
            assert.truthy(first_absorb, "fixture: Protection offered: " .. table.concat(log.order, ","))
            -- catches: the question asked after the absorb (the protector took the extra damage)
            assert.is_true(first_immunity < first_absorb, spell .. ": " .. table.concat(log.order, ","))
            -- the guardian absorbs 6, less its own Resistance 1
            assert.are.equal(16 - 5, State.units.g.health, spell .. ": " .. chat())
            assert.are.equal(40, State.units.e.health)
        end
    end)

    it("R1. Resistance on an immune defender: an ignore leaves exactly what Resistance leaves of the base", function()
        -- a critical graze: 1, + 2 extra = 3, Resistance 1: 2; ignored: 1 - 1 = 0 (never below 0)
        -- a critical hit: 6, + 2 = 8, Resistance 1: 7; ignored: 6 - 1 = 5
        for _, c in ipairs({ { roll = 1, dealt = 0 }, { roll = 20, dealt = 5 } }) do
            reset_all()
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("g", "player2", { 0, 1, 1.5 }, GUARDIAN)
            State.players.player1.echo = 20
            activate("a")
            cast("player1", WARANA, { "a" })
            local log = resolver(nil, true)
            die(c.roll)
            Actions.perform_attack("a", "g", "melee", function() end)
            assert.are.same({ "g:" .. WARANA }, log.asked, chat())
            assert.are.equal(16 - c.dealt, State.units.g.health, "roll " .. c.roll .. ": " .. chat())
        end
    end)

    it("SW1. a ranged attack redirected by Shifting Winds onto an immune unit asks the new target", function()
        -- measured: this already held for Rites of Might before S257 (the redirect happens at the declaration, so
        -- the attack roll's bonus read names the new defender); pinned for all three spells
        for _, spell in ipairs({ WARANA, RITES }) do
            reset_all()
            card_unit("s", "player1", { 0, 1, 0 }, SHAMAN)
            card_unit("x", "player2", { 5, 1, 0 }, RAIDER)
            card_unit("b", "player1", { 5, 1, -1.6 }, RAIDER) -- engaged with x: Rites of Might's X = 1
            card_unit("e", "player2", { 5, 1, 2 }, LONDRIEL)
            State.units.e.max_health = 40
            State.units.e.health = 40
            State.players.player1.echo = 20
            State.players.player2.echo = 20
            activate("s")
            assert.is_true(Combat.validate_ranged_attack("s", "x").valid, "fixture: s can shoot x")
            cast("player1", spell, { "s" })
            State.players.player2.hand = { "Shifting Winds" }
            local log = resolver(function(d)
                if (d.context or {}).window_type == "attack_declared" then
                    return { card_name = "Shifting Winds", targets = { "e" } }
                end
                return nil
            end, { [spell] = true })
            die(20) -- a critical hit: 3 + 1 = 4, + the extra damage
            Actions.perform_attack("s", "x", "ranged", function() end)
            assert.are.equal(0, #State.players.player2.hand, "Shifting Winds was cast: " .. chat())
            assert.are.equal(12, State.units.x.health, "the attack went to e")
            -- e is asked about Shifting Winds too (it is that card's target), then about the extra damage
            assert.are.same({ "e:Shifting Winds", "e:" .. spell }, log.asked, chat())
            assert.are.equal(40 - 4, State.units.e.health, spell .. ": " .. chat())
        end
    end)
end)
