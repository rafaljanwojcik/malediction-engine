-- S206 (Nar'Tak stage 9): Striga Hunter's Spellbreaker.
--
--   Striga Hunter (elite, 6 echo; ACC 4, POW 4/2, RNG 8, SPD 5, DEF 13, HP 12 as printed): "Deadly Shot 1: This unit
--   gets +1 POW on ranged attacks within half RNG. Spellbreaker 1: Whenever an opponent plays a spell during the
--   activation of an enemy nearby or within RNG, you may exhaust this unit. If you do, it performs an attack with
--   +1 POW against that enemy. On a hit, cancel that spell."
--
-- Builder's rulings (docs/decisions.md, Nar'Tak stage 9): "that enemy" is the ACTIVE unit, an enemy of the Hunter
-- nearby or within its RNG (Overwatch's band); an opponent's spell only; the Hunter refreshed, alive, with a
-- legal attack on it (melee if it validates, else ranged: Overwatch's order) -- no legal attack, no offer and no
-- exhaust; the offer is the generic `ability_choice` (source "Spellbreaker", one option per eligible Hunter and a
-- decline); the attack is declared (AMENDED S257, owner 2026-12-16; was undeclared), +N POW (the level), Deadly
-- Shot stacks; a hit
-- or a critical hit cancels, a graze does not; a ranged shot by an engaged Hunter gives free hits first; the cancel
-- is the engine's (echo spent, card to the discard), before the counter window, which is then skipped.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local HUNTER = "Striga Hunter"
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local HEAL = "Healing Light" -- channel 2: an ally recovers 5
local DROWN = "Drown in Oblivion" -- swift 2, any time
local RFWARD = "Runefold Ward" -- swift 4, spell_play: counter any spell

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
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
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

local function chat_has(needle)
    return chat():find(needle, 1, true) ~= nil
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

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    return got, ret
end

local function recorder()
    local seen = {}
    State._on_pending_decision = function(d)
        seen[#seen + 1] = d
    end
    return seen
end

local function count_type(seen, ty, src)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty and (src == nil or (d.context and d.context.source == src)) then
            n = n + 1
        end
    end
    return n
end

local function pending()
    return State.pending_decision
end

local function is_offer(d)
    return d and d.type == "ability_choice" and d.context and d.context.source == "Spellbreaker"
end

local function option_keys(d)
    local keys = {}
    for _, o in ipairs((d and d.context and d.context.options) or {}) do
        keys[#keys + 1] = o.key
    end
    return keys
end

---Red's Hunter `h` at the origin; Blue's active Raider `a` at `apos` (default 6" ahead: within RNG 8, beyond half
---RNG); Blue's damaged Raider `b` far behind it (the heal's target). Blue holds Healing Light and 10 echo.
local function board(opts)
    opts = opts or {}
    card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
    card_unit("a", "player2", opts.apos or { 0, 1, 6 }, RAIDER, opts.a_health)
    if opts.recall then
        -- Spell Recall (Ring of Time's skill; the item is not the subject here)
        table.insert(State.units.a.skills, { name = "Spell Recall", level = 1 })
        EffectRegistry.register_unit_skills("a")
    end
    card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    table.insert(State.players.player2.hand, HEAL)
    if not opts.no_activate then
        activate(opts.active or "a")
    end
end

-- =========================================================================
describe("S206 SB0 -- the card and the skill", function()
    it("SB0a. the real row: Striga Hunter, elite 6 echo, Deadly Shot 1 and Spellbreaker 1", function()
        local cd = CARD_DB[HUNTER]
        assert.is_table(cd)
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("elite", cd.rank)
        assert.are.equal(6, cd.echo_cost)
        local lv = {}
        for _, s in ipairs(cd.skills) do
            lv[s.name] = s.level
        end
        assert.are.equal(1, lv["Deadly Shot"])
        assert.are.equal(1, lv["Spellbreaker"])
        assert.are.same({ 4, 4, 2, 8, 5, 13, 12 }, {
            cd.stats.accuracy,
            cd.stats.power_hit,
            cd.stats.power_graze,
            cd.stats.range,
            cd.stats.speed,
            cd.stats.defense,
            cd.stats.health,
        })
        assert.is_truthy(SKILL_DB["Deadly Shot"].levels[1]:find("+1 POW on ranged attacks within half RNG", 1, true))
        assert.is_truthy(SKILL_DB["Spellbreaker"].levels[1]:find("On a hit, cancel that spell", 1, true))
    end)

    it("SB0b. Spellbreaker is a template that installs nothing and reads implemented", function()
        assert.are.equal("spellbreaker", Templates.DEFINITIONS["Spellbreaker"].type)
        assert.is_true(EffectRegistry.is_skill_implemented("Spellbreaker"))
    end)
end)

-- =========================================================================
describe("S206 SB1 -- the trigger", function()
    it(
        "SB1a. an opponent's channel during the activation of an enemy within RNG: the Hunter's owner is asked",
        function()
            board()
            local got = cast("player2", HEAL, { "b" })
            local d = pending()
            assert.is_true(is_offer(d), "the Spellbreaker offer: " .. chat())
            assert.are.equal("player1", d.player_key, "the Hunter's owner")
            assert.are.same({ "h", "decline" }, option_keys(d))
            assert.are.equal(4, State.units.b.health, "before the spell resolves")
            assert.are.equal(8, State.players.player2.echo, "after the payment")
            assert.are.equal(0, #got, "the cast waits")
            local data = d.context.data
            assert.are.equal(HEAL, data.spell)
            assert.are.equal("player2", data.caster)
            assert.are.equal(2, data.cost)
            assert.are.equal("a", data.target_id)
            assert.is_false(State.units.h.exhausted)
        end
    )

    it("SB1b. control: the caster's own unit active but OUT of band (14 away): no offer, the spell resolves", function()
        board({ apos = { 0, 1, 14 } })
        assert.is_false(Movement.is_within("h", "a", 8), "fixture: beyond RNG")
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.b.health)
        assert.is_false(got[1].cancelled)
    end)

    it("SB1c. a spell played by the Hunter's OWN side: no offer", function()
        card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
        card_unit("r", "player1", { 2, 1, 0 }, RAIDER, 4)
        card_unit("a", "player2", { 0, 1, 6 }, RAIDER)
        State.players.player1.echo = 10
        State.active_player = "player1"
        table.insert(State.players.player1.hand, HEAL)
        activate("r")
        local seen = recorder()
        cast("player1", HEAL, { "r" })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.r.health)
    end)

    it(
        "SB1d. the opponent's swift during the Hunter's SIDE's activation: no offer (the active unit is an ally)",
        function()
            card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
            card_unit("r", "player1", { 2, 1, 0 }, RAIDER)
            card_unit("a", "player2", { 0, 1, 6 }, RAIDER)
            State.players.player2.echo = 10
            State.players.player1.hand = { RAIDER, RAIDER }
            activate("r")
            local seen = recorder()
            local got = {}
            Spells.spell_played_reactions({
                player_key = "player2",
                card_name = DROWN,
                card_type = "swift",
                door = "proactive",
                cost = 2,
                async = true,
            }, function(r)
                got[#got + 1] = r
            end)
            assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
            assert.are.equal(1, #got)
            assert.is_false(got[1].cancelled)
        end
    )

    it(
        "SB1j. the Hunter's own side plays a swift during the ENEMY's activation: no offer (not an opponent's)",
        function()
            board()
            local seen = recorder()
            local got = {}
            Spells.spell_played_reactions({
                player_key = "player1",
                card_name = DROWN,
                card_type = "swift",
                door = "proactive",
                cost = 2,
                async = true,
            }, function(r)
                got[#got + 1] = r
            end)
            assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
            assert.are.equal(1, #got)
            assert.is_false(got[1].cancelled)
            -- control: the same call for Blue's spell is answered
            Spells.spell_played_reactions(
                { player_key = "player2", card_name = DROWN, card_type = "swift", door = "proactive", async = true },
                function() end
            )
            assert.are.equal(1, count_type(seen, "ability_choice", "Spellbreaker"))
        end
    )

    it("SB1k. a unit without Spellbreaker is not asked (a Red Raider in band)", function()
        board()
        -- nearby the active Raider: it could melee it (the band and the attack both pass)
        card_unit("r2", "player1", { 1.6, 1, 6 }, RAIDER)
        Engagement.update()
        assert.are.equal("melee", Templates.spellbreaker_attack_type("r2", "a"), "fixture: r2 could attack a")
        cast("player2", HEAL, { "b" })
        assert.are.same({ "h", "decline" }, option_keys(pending()))
    end)

    it("SB1e. outside any activation: no offer", function()
        board({ no_activate = true })
        State.current_activation = nil
        local seen = recorder()
        local got = {}
        Spells.spell_played_reactions(
            { player_key = "player2", card_name = HEAL, card_type = "channel", door = "channel", async = true },
            function(r)
                got[#got + 1] = r
            end
        )
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.is_false(got[1].cancelled)
        assert.is_false(chat_has("failed"), "no provider error: " .. chat())
    end)

    it("SB1l. a Hunter being defeated (its defeat still resolving) is not asked", function()
        board()
        State.units.h._defeating = true
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.b.health)
    end)

    it("SB1m. an offer queued behind another prompt is dropped if the activation ended meanwhile", function()
        board()
        local other = {}
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player1",
            context = {},
            callback = function(c)
                other[#other + 1] = c
            end,
        })
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, #got, "the offer waits in the queue")
        State.current_activation = nil
        local seen = recorder()
        State.resolve_decision(5)
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"), "not raised: " .. chat())
        assert.are.equal(1, #got, "the cast went on")
        assert.is_false(State.units.h.exhausted)
    end)

    it(
        "SB1n. the answer is re-checked: a Hunter exhausted since the offer is not spent again and does not shoot",
        function()
            board()
            local got = cast("player2", HEAL, { "b" })
            State.units.h.exhausted = true
            die(19)
            State.resolve_decision("h")
            assert.are.equal(12, State.units.a.health, "no shot: " .. chat())
            assert.are.equal(1, #got)
            assert.is_false(got[1].cancelled)
            assert.are.equal(9, State.units.b.health)
        end
    )

    it("SB1f. an exhausted Hunter is not asked", function()
        board()
        State.units.h.exhausted = true
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.b.health)
    end)

    it("SB1g. in band but no legal attack: no offer, and the Hunter is not exhausted", function()
        board()
        local real_r = Combat.validate_ranged_attack
        Combat.validate_ranged_attack = function(aid, tid)
            if aid == "h" then
                return { valid = false, reason = "no line of sight" }
            end
            return real_r(aid, tid)
        end
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        Combat.validate_ranged_attack = real_r
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.is_false(State.units.h.exhausted)
        assert.are.equal(9, State.units.b.health)
    end)

    it("SB1h. nearby (engaged): the attack is melee", function()
        board({ apos = { 1.6, 1, 0 } })
        Engagement.update()
        assert.is_truthy(Movement.is_within("h", "a", 1), "fixture: nearby")
        cast("player2", HEAL, { "b" })
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("melee", d.context.data.hunters[1].attack_type)
    end)

    it("SB1i. within RNG, not nearby: the attack is ranged", function()
        board()
        cast("player2", HEAL, { "b" })
        local d = pending()
        assert.are.equal("ranged", d.context.data.hunters[1].attack_type)
        assert.are.equal(1, d.context.data.hunters[1].level)
    end)
end)

-- =========================================================================
describe("S206 SB2 -- the answer and the cancel", function()
    it(
        "SB2a. accept, a hit: the Hunter exhausts, deals 4+1, and the spell is cancelled (echo spent, discarded)",
        function()
            board()
            table.insert(State.players.player1.hand, RFWARD)
            local seen = recorder()
            local resolved = {}
            Events.on("on_spell_resolved", function(p)
                resolved[#resolved + 1] = p
            end, { source_id = "s206_spy_resolved" })
            local got = cast("player2", HEAL, { "b" })
            die(19)
            State.resolve_decision("h")
            assert.is_true(State.units.h.exhausted, "the cost is paid")
            assert.are.equal(12 - 5, State.units.a.health, "POW 4 +1: " .. chat())
            assert.are.equal(4, State.units.b.health, "cancelled: no heal")
            assert.are.equal(8, State.players.player2.echo, "the echo stays spent")
            assert.are.equal(1, count(State.players.player2.discard, HEAL))
            assert.are.equal(0, count_type(seen, "swift_reaction"), "the counter window is skipped")
            assert.are.equal(1, #got)
            assert.is_true(got[1].cancelled)
            assert.is_true(resolved[1] and resolved[1].cancelled)
            assert.is_true(chat_has("Spellbreaker"), chat())
            assert.is_nil(pending(), "nothing left open")
        end
    )

    it("SB2b. a critical hit cancels too", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        die(20)
        State.resolve_decision("h")
        assert.are.equal(12 - (4 + 2 + 1), State.units.a.health)
        assert.is_true(got[1].cancelled)
        assert.are.equal(4, State.units.b.health)
    end)

    it("SB2c. a graze does not cancel: the spell resolves and the counter window still opens", function()
        board()
        table.insert(State.players.player1.hand, RFWARD)
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        die(2)
        State.resolve_decision("h")
        assert.is_true(State.units.h.exhausted, "spent anyway")
        assert.are.equal(12 - 3, State.units.a.health, "graze POW 2 +1")
        assert.are.equal(1, count_type(seen, "swift_reaction"), "the counter window opens: " .. chat())
        State.resolve_decision(nil)
        assert.are.equal(9, State.units.b.health, "the heal resolved")
        assert.is_false(got[1].cancelled)
    end)

    it("SB2d. a critical graze does not cancel", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        die(1)
        State.resolve_decision("h")
        assert.are.equal(12 - 1, State.units.a.health)
        assert.is_false(got[1].cancelled)
        assert.are.equal(9, State.units.b.health)
    end)

    it("SB2e. decline: not exhausted, no attack, the counter window opens, the spell resolves", function()
        board()
        table.insert(State.players.player1.hand, RFWARD)
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        State.resolve_decision("decline")
        assert.is_false(State.units.h.exhausted)
        assert.are.equal(12, State.units.a.health)
        assert.are.equal(1, count_type(seen, "swift_reaction"))
        State.resolve_decision(nil)
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, #got)
    end)

    -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack regardless if its granted" -- the shot is
    -- declared (was: no attack_declared window). Rush / Shifting Winds against it: s257_rulings_followup_spec F1.
    it("SB2f. the shot is declared: the attack_declared window opens once", function()
        board()
        local windows = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, cb)
            windows[#windows + 1] = w
            return real(w, ctx, cb)
        end
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        SpellsSwift.check_timing_window = real
        assert.are.equal(1, count(windows, "attack_declared"))
        local rolled = false
        for _, w in ipairs(windows) do
            rolled = rolled or (w == "after_attack_roll")
        end
        assert.is_true(rolled, "the roll window still opens")
    end)

    it("SB2g. Deadly Shot stacks within half RNG: a hit deals 4 +1 +1", function()
        board({ apos = { 0, 1, 3.5 } })
        assert.is_truthy(Movement.is_within("h", "a", 4), "fixture: within half RNG")
        assert.is_falsy(Movement.is_within("h", "a", 1), "fixture: not nearby")
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        assert.are.equal(12 - 6, State.units.a.health, chat())
    end)

    it("SB2h. the +N POW lifts after the shot", function()
        board()
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        assert.are.equal(0, Combat.effective_stat("h", "pow_mod", { attack_type = "ranged", defender_id = "a" }))
    end)

    it("SB2i. the answer is re-checked: the attack no longer legal -- not spent, the spell resolves", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        local real_r = Combat.validate_ranged_attack
        Combat.validate_ranged_attack = function(aid, tid)
            if aid == "h" then
                return { valid = false, reason = "no line of sight" }
            end
            return real_r(aid, tid)
        end
        State.resolve_decision("h")
        Combat.validate_ranged_attack = real_r
        assert.is_false(State.units.h.exhausted)
        assert.is_true(chat_has("not spent"), chat())
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, #got)
        assert.is_false(got[1].cancelled)
    end)

    it("SB2k. the roll is labelled a Spellbreaker attack (the HUD names the kind)", function()
        board()
        local kinds = {}
        local real = Actions._free_attack_roll
        Actions._free_attack_roll = function(u, t, at, o, cb, k)
            kinds[#kinds + 1] = k and k.roll_kind
            return real(u, t, at, o, cb, k)
        end
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        Actions._free_attack_roll = real
        assert.are.same({ "Spellbreaker attack" }, kinds)
    end)

    it("SB2j. a ranged shot by an engaged Hunter: the engaged enemy's free hit first", function()
        board()
        card_unit("eng", "player2", { -1.6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_truthy(Engagement.is_engaged("h"), "fixture: engaged")
        local log = {}
        local real = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind, o)
            log[#log + 1] = { rid = rid, tid = tid, kind = kind }
            return real(rid, tid, cb, kind, o)
        end
        cast("player2", HEAL, { "b" })
        local d = pending()
        assert.are.same({ "eng" }, d.context.data.hunters[1].free_hits_first)
        die(19)
        State.resolve_decision("h")
        Combat.resolve_retaliation = real
        assert.are.equal(1, #log, chat())
        assert.are.equal("eng", log[1].rid)
        assert.are.equal("free_hit", log[1].kind)
        assert.are.equal(12 - 5, State.units.a.health, "then the shot")
    end)
end)

-- =========================================================================
describe("S206 SB3 -- several Hunters", function()
    it("SB3a. both listed; the first grazes, the second is offered and its hit cancels; then no more offers", function()
        board()
        card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.same({ "h", "h2", "decline" }, option_keys(pending()))
        die(2)
        State.resolve_decision("h2")
        assert.is_true(State.units.h2.exhausted)
        assert.are.same({ "h", "decline" }, option_keys(pending()), "the other Hunter may still try: " .. chat())
        die(19)
        State.resolve_decision("h")
        assert.is_true(got[1].cancelled)
        assert.are.equal(2, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.is_nil(pending())
    end)

    it("SB3b. a decline ends the offers for this spell", function()
        board()
        card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        State.resolve_decision("decline")
        assert.are.equal(1, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.b.health)
    end)
end)

-- =========================================================================
describe("S206 SB4 -- the active unit defeated by the shot", function()
    it(
        "SB4a. a hit that defeats the active unit cancels; the activation is over and the cast completes once",
        function()
            board({ a_health = 3 })
            local got = cast("player2", HEAL, { "b" })
            die(19)
            State.resolve_decision("h")
            assert.is_nil(State.units.a, "defeated: " .. chat())
            assert.is_nil(State.current_activation, "the activation ended with its unit")
            assert.are.equal(1, #got)
            assert.is_true(got[1].cancelled)
            assert.are.equal(4, State.units.b.health)
            assert.are.equal(1, count(State.players.player2.discard, HEAL))
            assert.are.equal(0, ResolutionStack.depth())
        end
    )

    it("SB4b. a graze that defeats the active unit does not cancel: the spell resolves", function()
        board({ a_health = 2 })
        local got = cast("player2", HEAL, { "b" })
        die(2)
        State.resolve_decision("h")
        assert.is_nil(State.units.a)
        assert.are.equal(1, #got)
        assert.is_false(got[1].cancelled)
        assert.are.equal(9, State.units.b.health, "the heal still resolves")
    end)

    it("SB4c. the shot defeats the spell's own target (a graze): the spell finds no target and is spent", function()
        board({ a_health = 2 })
        local got = cast("player2", HEAL, { "a" })
        die(2)
        State.resolve_decision("h")
        assert.is_nil(State.units.a)
        assert.are.equal(1, #got, chat())
        assert.is_true(got[1].valid)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
    end)
end)

-- =========================================================================
describe("S206 SB5 -- the other doors", function()
    it("SB5a. the proactive swift door: an opponent's swift during its own activation is answered", function()
        board()
        State.players.player2.hand = { DROWN }
        State.players.player1.hand = { RAIDER, RAIDER }
        local got = cast("player2", DROWN, {})
        assert.is_true(is_offer(pending()), chat())
        die(19)
        State.resolve_decision("h")
        assert.is_true(got[1].cancelled)
        assert.are.equal(2, #State.players.player1.hand, "cancelled: nothing discarded")
    end)

    it(
        "SB5b. the reactive door: Blue's counter to Red's counter is answered and cancelled; Red's counter stands",
        function()
            board()
            card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
            table.insert(State.players.player1.hand, RFWARD)
            table.insert(State.players.player2.hand, RFWARD)
            local got = cast("player2", HEAL, { "b" })
            -- Blue's heal: Red declines the Spellbreaker offer and counters instead
            assert.is_true(is_offer(pending()))
            State.resolve_decision("decline")
            assert.are.equal("swift_reaction", pending() and pending().type, chat())
            assert.are.equal("player1", pending().player_key)
            State.resolve_decision({ card_name = RFWARD })
            -- Red's counter is Red's spell: no Spellbreaker offer; Blue may counter it
            assert.are.equal("swift_reaction", pending() and pending().type, chat())
            assert.are.equal("player2", pending().player_key)
            State.resolve_decision({ card_name = RFWARD })
            -- Blue's counter-counter, played during Blue's activation: Red's Hunters are asked
            assert.is_true(is_offer(pending()), chat())
            assert.are.equal(RFWARD, pending().context.data.spell)
            die(19)
            State.resolve_decision("h")
            -- Blue's counter is cancelled, so Red's counter stands and the heal is cancelled
            assert.are.equal(4, State.units.b.health, chat())
            assert.is_true(got[1] and got[1].cancelled)
            assert.are.equal(1, count(State.players.player2.discard, RFWARD))
            assert.are.equal(1, count(State.players.player1.discard, RFWARD))
        end
    )
end)

-- =========================================================================
describe("S206 SB6 -- exactly once on every path", function()
    it("SB6a. a refused (unrenderable) offer is the decline: the cast continues once", function()
        board()
        State._on_pending_decision = function(d)
            if d.type == "ability_choice" then
                error("render failed")
            end
        end
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(1, #got, chat())
        assert.is_false(State.units.h.exhausted)
        assert.are.equal(9, State.units.b.health)
    end)

    it("SB6b. a clobbered offer is the decline: the cast continues once", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()))
        local other = {}
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player1",
            context = {},
            callback = function(c)
                other[#other + 1] = c
            end,
        })
        assert.are.equal(1, #got, chat())
        assert.are.equal(9, State.units.b.health)
        assert.is_false(State.units.h.exhausted)
    end)

    it("SB6c. an answer naming no option is refused and asked again; the cast waits", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        State.resolve_decision("nonsense")
        assert.is_true(is_offer(pending()), chat())
        assert.are.equal(0, #got)
        State.resolve_decision("decline")
        assert.are.equal(1, #got)
    end)

    ---The heal's resolver throws; `answer` is given to the Spellbreaker offer (nil: no Hunter on the board). What the
    ---caster's seat ends with, and whether a Spellbreaker guard swallowed the throw.
    local function throw_after(answer, face)
        reset_all()
        said = {}
        board()
        if answer == nil then
            State.units.h.exhausted = true
        end
        local real = Spells._resolvers.heal
        Spells._resolvers.heal = function()
            error("boom")
        end
        local okc, got = pcall(cast, "player2", HEAL, { "b" })
        local threw = not okc
        if answer ~= nil then
            die(face)
            local okr = pcall(State.resolve_decision, answer)
            threw = not okr
        end
        Spells._resolvers.heal = real
        local swallowed = chat_has("[Spellbreaker] failed") or chat_has("(spell played) failed")
        return {
            hand = count(State.players.player2.hand, HEAL),
            discard = count(State.players.player2.discard, HEAL),
            echo = State.players.player2.echo,
            completed = okc and #got or 0,
            threw = threw,
            tails = #(Spells._open_tails or {}),
        },
            swallowed
    end

    it("SB6d. a throw in the spell's resolution is never swallowed by the seam or the shot (S138's returns)", function()
        -- control (no offer): the throw reaches the caller of the cast
        local control, sw0 = throw_after(nil)
        assert.is_false(sw0, "control: " .. chat())
        assert.is_true(control.threw)
        -- answered paths: the throw reaches the decision layer's own catch, as at the counter window
        local graze, sw1 = throw_after("h", 2)
        assert.is_false(sw1, "the graze path: " .. chat())
        assert.is_true(chat_has("[decision callback failed]") and chat_has("boom"), chat())
        local decl, sw2 = throw_after("decline")
        assert.is_false(sw2, "the decline path: " .. chat())
        assert.is_true(chat_has("[decision callback failed]") and chat_has("boom"), chat())
        assert.are.same(decl, graze)
        -- the card and the echo end the same way in all three (the held card is the S138 machinery's)
        control.threw, graze.threw = nil, nil
        assert.are.same(control, graze)
    end)
end)

-- =========================================================================
describe("S206 SB7 -- reload at the offer (class B)", function()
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

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S206SBJSON#" .. n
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
    end)

    it(
        "SB7a. the offer is abandoned with a notice; the cast in flight is lost: card in the discard, echo spent",
        function()
            board()
            cast("player2", HEAL, { "b" })
            assert.is_true(is_offer(pending()))
            local saved = onSave()
            Spells._activation_effects = {}
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State.init()
            onLoad(saved)
            assert.is_falsy(is_offer(pending()), "not raised again")
            assert.is_falsy(State.units.h.exhausted, "the Hunter is not spent")
            assert.are.equal(1, count(State.players.player2.discard, HEAL), chat())
            assert.are.equal(0, count(State.players.player2.hand, HEAL))
            assert.are.equal(8, State.players.player2.echo)
            assert.are.equal(4, State.units.b.health, "the spell did not resolve")
            assert.is_true(chat_has("Spellbreaker"), chat())
            assert.is_true(chat_has(HEAL), "the notice names the spell: " .. chat())
            assert.is_true(chat_has("no unit was exhausted"), "no Hunter had been spent: " .. chat())
        end
    )

    local function reload()
        local saved = onSave()
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
    end

    it(
        "SB7b. re-raised after a first Hunter's graze: the notice says that Hunter is exhausted and its damage "
            .. "stands, and that the Hunters still offered are not",
        function()
            board()
            card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
            cast("player2", HEAL, { "b" })
            die(2)
            State.resolve_decision("h2")
            assert.is_true(is_offer(pending()), "re-raised for h: " .. chat())
            Combat._die_override = nil
            Combat._die_override_persist = false
            reload()
            assert.is_true(State.units.h2.exhausted, "the Hunter that shot stays spent")
            assert.is_falsy(State.units.h.exhausted)
            assert.are.equal(12 - 3, State.units.a.health, "its graze stands")
            assert.is_false(chat_has("no unit was exhausted"), "false after a shot: " .. chat())
            assert.is_true(chat_has("Striga Hunter already attacked and stays exhausted"), chat())
            assert.is_true(chat_has("the Hunters still offered are not exhausted"), chat())
        end
    )

    it("SB7c. a reload at an offer on a RECALLED spell: the notice says the card is banished", function()
        board({ recall = true })
        State.players.player2.discard = { HEAL }
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function() end)
        assert.is_true(is_offer(pending()), chat())
        reload()
        assert.are.equal(1, count(State.players.player2.banish, HEAL), "the recall's reload record: " .. chat())
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
        assert.are.equal(4, State.units.b.health)
        assert.is_true(chat_has("the card is banished"), chat())
        assert.is_false(chat_has("the card is in the discard"), chat())
    end)

    -- S207 review fix F7: a reload at the Hunter's own die roll says what is lost
    -- and what stands (the generic "die roll was abandoned" said neither).
    it("SB7d. a reload at the shot's die roll: the Hunter stays exhausted, the attack and the cast are lost", function()
        board()
        cast("player2", HEAL, { "b" })
        State.resolve_decision("h")
        local d = pending()
        assert.are.equal("die_roll", d and d.type, chat())
        assert.are.equal("spellbreaker", d.context.reason)
        reload()
        assert.is_true(State.units.h.exhausted, "the price stays paid")
        assert.are.equal(12, State.units.a.health, "no attack")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), chat())
        assert.are.equal(4, State.units.b.health, "the spell did not resolve")
        assert.is_true(chat_has("Reloaded: Red's Spellbreaker attack was abandoned"), chat())
        assert.is_true(chat_has("Striga Hunter stays exhausted and does not attack Boneclaw Raider"), chat())
        assert.is_true(chat_has(HEAL .. " was caught mid-cast by the reload and does not resolve"), chat())
        assert.is_true(chat_has("the card is in the discard, its echo stays spent"), chat())
        assert.is_false(chat_has("die roll was abandoned"), "not the generic line: " .. chat())
    end)

    it("SB7e. a reload at a second Hunter's die roll also names the Hunter that already attacked", function()
        board()
        card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
        cast("player2", HEAL, { "b" })
        die(2)
        State.resolve_decision("h2")
        assert.is_true(is_offer(pending()), "re-raised for h: " .. chat())
        Combat._die_override = nil
        Combat._die_override_persist = false
        State.resolve_decision("h")
        assert.are.equal("die_roll", pending() and pending().type, chat())
        reload()
        assert.is_true(State.units.h.exhausted and State.units.h2.exhausted, "both stay spent")
        assert.is_true(
            chat_has(
                "Striga Hunter stays exhausted and does not attack Boneclaw Raider (Striga Hunter already attacked"
            ),
            chat()
        )
    end)
end)

-- =========================================================================
describe("S206 SB9 -- a bot seat owns the Hunter", function()
    after_each(function()
        State.set_bot_driving(false)
    end)

    it("SB9a. an UNDRIVEN bot seat is never asked: the automatic decline, the cast goes on", function()
        board()
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"), chat())
        assert.is_falsy(is_offer(pending()))
        assert.are.equal(1, #got, "the cast completed")
        assert.is_false(got[1].cancelled)
        assert.are.equal(9, State.units.b.health)
        assert.is_false(State.units.h.exhausted)
    end)

    it("SB9b. control: a DRIVEN bot seat is asked and answers through Bot.tick; the cast completes once", function()
        board({ a_health = 3 })
        State.bot_players = { player1 = true }
        State.set_bot_driving(true)
        local got = cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()), chat())
        assert.is_true(Bot.owns(pending()))
        die(19)
        for _ = 1, 10 do
            if not (pending() and Bot.owns(pending())) then
                break
            end
            Bot.tick()
        end
        assert.is_true(State.units.h.exhausted, "the bot took the shot: " .. chat())
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled)
    end)
end)

-- =========================================================================
describe("S206 SB10 -- Spell Recall plays a spell (builder's ruling, S206 F3)", function()
    it("SB10a. an opponent's recalled spell is answered; a hit cancels it (AP spent, not banished)", function()
        board({ recall = true })
        State.players.player2.discard = { HEAL }
        local ap0 = State.current_activation.ap
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got[#got + 1] = r
        end)
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("recall", d.context.data.door)
        assert.are.equal(0, d.context.data.cost)
        die(19)
        State.resolve_decision("h")
        assert.is_true(State.units.h.exhausted)
        assert.are.equal(12 - 5, State.units.a.health)
        assert.are.equal(4, State.units.b.health, "cancelled: no heal")
        assert.are.equal(ap0 - 2, State.current_activation.ap)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled)
        assert.is_nil(pending())
    end)

    it("SB10b. a graze: the recalled spell resolves and is banished as before", function()
        board({ recall = true })
        State.players.player2.discard = { HEAL }
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got[#got + 1] = r
        end)
        die(2)
        State.resolve_decision("h")
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #got)
        assert.is_falsy(got[1].cancelled)
    end)

    it("SB10c. control: no Hunter in band -- the recall is exactly as before (no offer)", function()
        board({ recall = true, apos = { 0, 1, 14 } })
        State.players.player2.discard = { HEAL }
        local seen = recorder()
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got[#got + 1] = r
        end)
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"))
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #got)
    end)

    it("SB10d. Mystic Reverberation's copy resolves, it is not played: no offer (unchanged)", function()
        board()
        local seen = recorder()
        local done = {}
        Spells.replay_effect({
            card_name = HEAL,
            player_key = "player2",
            targets = { "b" },
            done = function(r)
                done[#done + 1] = r
            end,
        })
        assert.are.equal(0, count_type(seen, "ability_choice", "Spellbreaker"), chat())
        assert.are.equal(1, #done, chat())
        assert.is_true(done[1].replayed)
        assert.are.equal(9, State.units.b.health, "the copy resolved")
    end)
end)

-- =========================================================================
describe("S206 SB8 -- hidden information and the HUD", function()
    it("SB8a. the offer carries no card of either hand; the decision is public", function()
        board()
        State.players.player1.hand = { RFWARD }
        State.players.player2.hand = { HEAL, DROWN }
        cast("player2", HEAL, { "b" })
        local d = pending()
        assert.is_true(is_offer(d))
        local function walk(v, seen)
            if type(v) == "string" then
                assert.is_nil(v:find(RFWARD, 1, true), "Red's hand leaks: " .. v)
                assert.is_nil(v:find(DROWN, 1, true), "Blue's hand leaks: " .. v)
            elseif type(v) == "table" and not seen[v] then
                seen[v] = true
                for _, x in pairs(v) do
                    walk(x, seen)
                end
            end
        end
        walk(d.context, {})
    end)

    it("SB8b. the caster's seat sees a waiting line naming the spell and Spellbreaker", function()
        board()
        cast("player2", HEAL, { "b" })
        local line = UI_Decision.waiting_text("player1") or ""
        assert.is_truthy(line:find("Spellbreaker", 1, true), line)
        assert.is_truthy(line:find(HEAL, 1, true), line)
    end)

    it("SB8c. the HUD renders the offer: one slot per Hunter and the decline", function()
        board()
        cast("player2", HEAL, { "b" })
        local texts = {}
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
        local ok = UI_Decision.show(pending())
        _G.UI.setAttribute = saved_set
        assert.is_true(ok)
        assert.is_truthy((texts.enginePromptText or ""):find("SPELLBREAKER", 1, true), texts.enginePromptText)
        assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find("Exhaust", 1, true), texts.engineSwiftReactionBtn1)
        assert.are.equal("Decline", texts.engineSwiftReactionBtn2)
    end)
end)
