-- S257 follow-up: the owner's ruling of 2026-12-16 ("any attack is an attack regardless if its granted") applied to
-- the last two attacks that still skipped the "declares an attack" window, and one HUD fix.
--
--   F  Spellbreaker's attack (Striga Hunter) and Bloodboil's attack (Guise of the Videre) open `attack_declared`
--      (Rush of Salvation, Shifting Winds) as any attack does. Spellbreaker's ranged shot is declared BEFORE the
--      engaged enemies' free hits (rules 6.3, Overwatch's order). The `undeclared` option is gone.
--   P  The attacker's after-roll prompt names the die that stands: after the defender's Fortune's Favor, the new die.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local HUNTER = "Striga Hunter" -- Spellbreaker 1, RNG 8
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local GUISE = "Guise of the Videre"
local HEAL = "Healing Light" -- channel 2: an ally recovers 5
local RUSH = "Rush of Salvation"
local WINDS = "Shifting Winds"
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
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function cast(pk, name, targets)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    return got
end

---Spy on every window SpellsSwift is asked to open (the call goes through). Returns a counter and the log.
local function window_spy()
    local calls = {}
    local real = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(w, ctx, ...)
        calls[#calls + 1] = { window = w, attacker_id = ctx and ctx.attacker_id }
        return real(w, ctx, ...)
    end
    local function n(w, aid)
        local k = 0
        for _, c in ipairs(calls) do
            if c.window == w and (aid == nil or c.attacker_id == aid) then
                k = k + 1
            end
        end
        return k
    end
    local function restore()
        SpellsSwift.check_timing_window = real
    end
    return n, restore, calls
end

---Answer every prompt with `answer(pd)` (nil = pass) until nothing is pending. Returns the prompts seen.
local function drive(answer, limit)
    local seen = {}
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        State.resolve_decision(answer(pd))
    end
    return seen
end

local function is_declared(pd)
    return pd.type == "swift_reaction" and pd.context and pd.context.window_type == "attack_declared"
end

-- =========================================================================
-- F1. Spellbreaker
-- =========================================================================

describe("S257 F1 -- Spellbreaker's attack opens the declared window", function()
    ---Red's Hunter h at the origin; Blue's active Raider a 6" ahead (within RNG 8, not nearby: a ranged shot);
    ---Blue's damaged Raider b far away (the heal's target). Blue casts Healing Light; Red answers with h.
    local function board(blue_hand)
        card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
        card_unit("a", "player2", { 0, 1, 6 }, RAIDER)
        card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player2.hand = { HEAL }
        for _, c in ipairs(blue_hand or {}) do
            table.insert(State.players.player2.hand, c)
        end
        activate("a")
    end

    it("F1a. the shot opens attack_declared once (and still the roll and hit windows)", function()
        board()
        local n, restore = window_spy()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        restore()
        assert.are.equal(1, n("attack_declared", "h"))
        assert.is_true(n("after_attack_roll", "h") >= 1)
        assert.are.equal(1, n("hit_scored", "h"))
        assert.is_true(got[1].cancelled, "the hit still cancels")
    end)

    it(
        "F1b. Rush of Salvation answers the shot: the absorber takes it; the hit still cancels the spell, once",
        function()
            board({ RUSH })
            card_unit("ab", "player2", { 5, 1, 6 }, RAIDER)
            local got = cast("player2", HEAL, { "b" })
            die(19)
            State.resolve_decision("h")
            local rushed = 0
            local seen = drive(function(pd)
                if is_declared(pd) then
                    rushed = rushed + 1
                    return { card_name = RUSH, targets = { "ab", { 1.6, 1, 6 } } }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, rushed, s)
            assert.are.equal(12, State.units.a.health, "the active unit is untouched: " .. s)
            assert.are.equal(12 - 5, State.units.ab.health, "the absorber took 4 +1: " .. s)
            assert.are.equal(1, #got, s)
            assert.is_true(got[1].cancelled, "a hit, absorbed, is still a hit: " .. s)
            assert.are.equal(4, State.units.b.health, "the heal did not resolve")
            assert.is_true(State.units.h.exhausted)
        end
    )

    it("F1c. Shifting Winds redirects the shot to another unit out of the Hunter's range; it goes on, once", function()
        board({ WINDS })
        -- t2 is 4" behind a: within 6" of a, beyond the Hunter's RNG 8 (the FAQ: the redirect need not be in range)
        card_unit("t2", "player2", { 0, 1, 10 }, RAIDER)
        assert.is_false(Combat.validate_ranged_attack("h", "t2").valid, "PRECONDITION: t2 is out of the Hunter's reach")
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        local winds = 0
        local seen = drive(function(pd)
            if is_declared(pd) then
                winds = winds + 1
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, winds, s)
        assert.are.equal(12, State.units.a.health, "the active unit is not hit: " .. s)
        assert.are.equal(12 - 5, State.units.t2.health, "the redirected shot hit t2: " .. s)
        assert.are.equal(1, #got, s)
        assert.are.equal(0, Combat.effective_stat("h", "pow_mod", { attack_type = "ranged", defender_id = "t2" }))
    end)

    it("F1d. a ranged shot by an engaged Hunter: declared first, then the engaged enemy's free hit", function()
        board()
        card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local order = {}
        local real_w = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(wt, ctx, ...)
            if wt == "attack_declared" then
                order[#order + 1] = "declared:" .. tostring(ctx and ctx.attacker_id)
            end
            return real_w(wt, ctx, ...)
        end
        local real_r = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
            order[#order + 1] = tostring(kind) .. ":" .. tostring(rid)
            return real_r(rid, tid, cb, kind, opts)
        end
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        SpellsSwift.check_timing_window = real_w
        Combat.resolve_retaliation = real_r
        local s = table.concat(order, ", ")
        assert.are.equal("declared:h", order[1], s)
        assert.are.equal("free_hit:eng", order[2], s)
    end)

    it("F1e. the redirect target is gone when the free hits end: no shot, the spell goes on, once", function()
        board({ WINDS })
        -- eng engages h; Winds sends the shot to t2; t2 leaves the table during eng's free hit (removed by hand:
        -- the real causes, a Death Throes splash or a reaction, need more fixture than the point needs).
        card_unit("t2", "player2", { 0, 1, 10 }, RAIDER)
        card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local real_r = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
            State.units.t2 = nil
            return real_r(rid, tid, cb, kind, opts)
        end
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        local seen = drive(function(pd)
            if is_declared(pd) then
                return { card_name = WINDS, targets = { "t2" } }
            end
            return nil
        end)
        Combat.resolve_retaliation = real_r
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, #got, s)
        assert.is_false(got[1].cancelled, "no hit: the spell goes on: " .. s)
        assert.are.equal(9, State.units.b.health, "the heal resolved: " .. s)
        assert.are.equal(12, State.units.a.health, s)
        assert.are.equal(0, Combat.effective_stat("h", "pow_mod", { attack_type = "ranged", defender_id = "a" }))
    end)
end)

-- =========================================================================
-- F2. Bloodboil
-- =========================================================================

describe("S257 F2 -- Bloodboil's attack opens the declared window", function()
    ---Red's Raider x engaged with Blue's active Raider a; Red holds Guise of the Videre and one card to discard.
    local function board(blue_hand)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
        State.players.player1.legacy_card = GUISE
        EffectRegistry.register_legacy("player1", GUISE)
        State.players.player1.hand = { FILLER }
        State.players.player2.echo = 10
        State.players.player2.hand = { HEAL }
        for _, c in ipairs(blue_hand or {}) do
            table.insert(State.players.player2.hand, c)
        end
        activate("a")
    end

    it("F2a. the attack opens attack_declared once", function()
        board()
        local n, restore = window_spy()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        restore()
        assert.are.equal(1, n("attack_declared", "x"))
        assert.are.equal(12 - 4, State.units.a.health, chat())
        assert.are.equal(1, #got)
    end)

    it("F2b. Rush of Salvation answers it: the absorber takes the attack; the spell resolves once", function()
        board({ RUSH })
        card_unit("ab", "player2", { 6, 1, 0 }, RAIDER)
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        local rushed = 0
        local seen = drive(function(pd)
            if is_declared(pd) then
                rushed = rushed + 1
                return { card_name = RUSH, targets = { "ab", { 1.6, 1, 1.6 } } }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, rushed, s)
        assert.are.equal(12, State.units.a.health, s)
        assert.are.equal(12 - 4, State.units.ab.health, s)
        assert.are.equal(1, #got, s)
        assert.is_false(got[1].cancelled, s)
        assert.are.equal(9, State.units.b.health, "the heal resolved: " .. s)
    end)
end)

-- =========================================================================
-- F3. The option is gone
-- =========================================================================

describe("S257 F3 -- no attack skips the declared window", function()
    it("F3a. a free attack asked for `undeclared` still opens it (the option is removed)", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("x")
        die(19)
        local n, restore = window_spy()
        local res = nil
        Actions._resolve_free_attack("x", "a", "melee", { undeclared = true }, function(r)
            res = r
        end)
        restore()
        assert.are.equal(1, n("attack_declared", "x"))
        assert.is_true(res and res.valid)
    end)
end)

-- =========================================================================
-- P. The after-roll prompt names the die that stands
-- =========================================================================

describe("S257 P -- the attacker's after-roll prompt reads the standing die", function()
    local function prompt_text(trigger)
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER)
        local text = nil
        local real = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val, ...)
            if id == "enginePromptText" and attr == "text" then
                text = val
            end
            return real(id, attr, val, ...)
        end
        local ok, err = pcall(UI_Decision._show_swift_reaction, {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "after_attack_roll",
                trigger_context = trigger,
                available_swifts = { "Brewing Fate" },
            },
        })
        _G.UI.setAttribute = real
        assert(ok, tostring(err))
        return tostring(text)
    end

    it("P1. after the defender's Fortune's Favor the prompt names the new die, not the rolled one", function()
        local text = prompt_text({
            attacker_id = "x",
            target_id = "a",
            attack_type = "melee",
            die_value = 4,
            new_die_value = 17,
        })
        assert.truthy(text:find("rolled 17", 1, true), text)
        assert.falsy(text:find("rolled 4", 1, true), text)
    end)

    it("P2. control: no replacement, the rolled die", function()
        local text = prompt_text({ attacker_id = "x", target_id = "a", attack_type = "melee", die_value = 4 })
        assert.truthy(text:find("rolled 4", 1, true), text)
    end)
end)
