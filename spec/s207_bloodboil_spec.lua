-- S207 (Nar'Tak stage 10): Guise of the Videre's Bloodboil.
--
--   "Bloodboil: Once per enemy activation, whenever an opponent plays a spell, you may discard a card. If you do, an
--   ally you own performs a melee attack against the active enemy."
--
-- Builder's rulings (docs/decisions.md, Nar'Tak stage 10): the trigger is the spell-played seam and its doors
-- (Spellbreaker's, Spell Recall included); enemy activation only; once per enemy activation, used up only by an
-- actual discard; the discard is the generic `optional_discard` (source "Bloodboil"); no offer with an empty hand or
-- when no ally can legally melee the active enemy; an exhausted ally may attack; no move; the owner picks the ally
-- (`ability_choice`, no prompt for one); the attack is free, declared (AMENDED S257, owner 2026-12-16; was
-- undeclared), with no POW bonus; it does not cancel the
-- spell and does not exhaust the ally; Spellbreaker is asked first; a cancelled spell still offers Bloodboil; a dead
-- active enemy offers nothing; the spell still resolves after its caster's active unit falls (the fizzle rules).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local GUISE = "Guise of the Videre"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local HUNTER = "Striga Hunter" -- Spellbreaker 1, RNG 8
local HEAL = "Healing Light" -- channel 2: an ally recovers 5
local DROWN = "Drown in Oblivion" -- swift 2, any time
local FILLER = "Valorous Command"
local FILLER2 = "Mend the Dead"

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

local function guise(pk)
    State.players[pk].legacy_card = GUISE
    EffectRegistry.register_legacy(pk, GUISE)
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
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    return got
end

local function recorder()
    local seen = {}
    State._on_pending_decision = function(d)
        seen[#seen + 1] = d
    end
    return seen
end

local function count_src(seen, ty, src)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == ty and d.context and d.context.source == src then
            n = n + 1
        end
    end
    return n
end

local function pending()
    return State.pending_decision
end

local function is_offer(d)
    return d ~= nil and d.type == "optional_discard" and d.context and d.context.source == "Bloodboil"
end

local function is_pick(d)
    return d ~= nil and d.type == "ability_choice" and d.context and d.context.source == "Bloodboil"
end

---Red's Raider `x` engaged with Blue's active Raider `a`; Blue's damaged Raider `b` far away (the heal's target).
---Red holds Guise of the Videre and one card; Blue holds Healing Light and 10 echo.
local function board(opts)
    opts = opts or {}
    card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER, opts.a_health)
    card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
    if opts.recall then
        table.insert(State.units.a.skills, { name = "Spell Recall", level = 1 })
        EffectRegistry.register_unit_skills("a")
    end
    if not opts.no_guise then
        guise("player1")
    end
    State.players.player1.hand = opts.hand or { FILLER }
    State.players.player2.echo = 10
    State.players.player2.hand = { HEAL }
    if not opts.no_activate then
        activate(opts.active or "a")
    end
end

local function seam(pk, door, card)
    local got = {}
    Spells.spell_played_reactions(
        { player_key = pk, card_name = card or DROWN, card_type = "swift", door = door or "proactive", async = true },
        function(r)
            got[#got + 1] = r
        end
    )
    return got
end

-- =========================================================================
describe("S207 BB1 -- the trigger", function()
    it("BB1a. an opponent's channel during its activation: Red is offered the discard; the cast waits", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("player1", d.player_key)
        assert.is_true(d.context.bloodboil)
        assert.are.same({ FILLER }, d.context.candidates)
        assert.are.equal(HEAL, d.context.spell)
        assert.are.equal("a", d.context.active_id)
        assert.are.equal("channel", d.context.door)
        assert.are.equal(0, #got)
        assert.are.equal(4, State.units.b.health, "before the spell resolves")
    end)

    it("BB1b. control: no Guise -- no offer, the spell resolves", function()
        board({ no_guise = true })
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
        assert.are.equal(9, State.units.b.health)
    end)

    it("BB1c. Red's own spell during Blue's activation: no offer (not an opponent's)", function()
        board()
        local seen = recorder()
        local got = seam("player1")
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
        -- control: the same call for Blue's spell is answered
        seam("player2")
        assert.is_true(is_offer(pending()), chat())
    end)

    it("BB1d. Blue's swift during RED's activation: no offer (not an enemy activation)", function()
        board({ active = "x" })
        local seen = recorder()
        local got = seam("player2")
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
    end)

    it("BB1e. no activation at all: no offer", function()
        board({ no_activate = true })
        local seen = recorder()
        local got = seam("player2")
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
    end)

    it("BB1f. an empty hand: no offer", function()
        board({ hand = {} })
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
    end)

    it("BB1g. no ally can melee the active enemy (the ally 6 away): no offer", function()
        board({ no_activate = true })
        State.units.x.position = { 0, 1, 6 }
        activate("a")
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
    end)

    it("BB1j. the gates read directly: the caster's own seat, a dying active unit", function()
        board()
        assert.are.equal("a", (Legacies.bloodboil_open("player1", "player2")), "control: open")
        assert.is_nil(Legacies.bloodboil_open("player1", "player1"), "Red's own spell during Blue's activation")
        State.units.a._defeating = true
        assert.is_nil(Legacies.bloodboil_open("player1", "player2"), "the active unit is being defeated")
    end)

    it("BB1k. an Entrapped enemy Red controls is not an ally Red owns: no offer", function()
        board()
        State.units.x._entrapped_true_owner = "player2"
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"), chat())
        assert.are.equal(1, #got)
    end)

    it("BB1h. an exhausted ally may attack: offered, and it attacks", function()
        board()
        State.units.x.exhausted = true
        cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()), chat())
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 4, State.units.a.health, chat())
        assert.is_true(State.units.x.exhausted)
    end)

    it("BB1i. mirror match: only the caster's opponent is asked; the caster's own Guise is not", function()
        board()
        guise("player2")
        State.players.player2.hand = { HEAL, FILLER2 }
        cast("player2", HEAL, { "b" })
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("player1", d.player_key)
    end)
end)

-- =========================================================================
describe("S207 BB2 -- the discard and the attack", function()
    it("BB2a. a discard: the card goes, the ally makes a melee hit (4, no POW bonus); the spell resolves", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(0, #State.players.player1.hand)
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
        assert.are.equal(12 - 4, State.units.a.health, chat())
        assert.are.equal(1, #got)
        assert.is_false(got[1].cancelled, "Bloodboil never cancels")
        assert.are.equal(9, State.units.b.health, "the heal resolves")
        assert.is_false(State.units.x.exhausted, "the ally is not exhausted")
        assert.is_true(chat_has("Bloodboil"), chat())
    end)

    -- AMENDED S257 (owner, 2026-12-16): "any attack is an attack regardless if its granted" -- the attack is
    -- declared (was: no attack_declared window). Rush against it: s257_rulings_followup_spec F2.
    it("BB2b. the attack is free (the active unit's AP untouched) and declared (attack_declared opens once)", function()
        board()
        local ap0 = State.current_activation.ap
        local windows = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, cb)
            windows[#windows + 1] = w
            return real(w, ctx, cb)
        end
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        SpellsSwift.check_timing_window = real
        assert.are.equal(ap0, State.current_activation.ap)
        local rolled = false
        local declared = 0
        for _, w in ipairs(windows) do
            declared = declared + ((w == "attack_declared") and 1 or 0)
            rolled = rolled or (w == "after_attack_roll")
        end
        assert.are.equal(1, declared)
        assert.is_true(rolled, "the roll window still opens")
    end)

    it("BB2c. the roll is labelled a Bloodboil attack, melee", function()
        board()
        local kinds = {}
        local real = Actions._free_attack_roll
        Actions._free_attack_roll = function(u, t, at, o, cb, k)
            kinds[#kinds + 1] = { k and k.roll_kind, at }
            return real(u, t, at, o, cb, k)
        end
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        Actions._free_attack_roll = real
        assert.are.same({ { "Bloodboil attack", "melee" } }, kinds)
    end)

    it("BB2d. a decline: no discard, no attack, the spell resolves; the use is not spent", function()
        board()
        State.players.player2.hand = { HEAL, DROWN }
        local got = cast("player2", HEAL, { "b" })
        State.resolve_decision("decline")
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(12, State.units.a.health)
        assert.are.equal(1, #got)
        assert.are.equal(9, State.units.b.health)
        seam("player2")
        assert.is_true(is_offer(pending()), "offered again in the same activation: " .. chat())
    end)

    it("BB2e. once per enemy activation: after a discard no second offer; the next enemy activation offers", function()
        board({ hand = { FILLER, FILLER2 } })
        cast("player2", HEAL, { "b" })
        die(2)
        State.resolve_decision({ card_name = FILLER })
        local seen = recorder()
        seam("player2")
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"), chat())
        Actions.end_activation()
        State._on_pending_decision = nil
        card_unit("c", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("c")
        seam("player2")
        assert.is_true(is_offer(pending()), "a new enemy activation: " .. chat())
    end)

    it("BB2f. two allies: the owner picks which attacks; one ally: no pick prompt", function()
        board()
        card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        local d = pending()
        assert.is_true(is_pick(d), chat())
        assert.are.equal("player1", d.player_key)
        local keys = {}
        for _, o in ipairs(d.context.options) do
            keys[#keys + 1] = o.key
        end
        assert.are.same({ "x", "y" }, keys)
        local swung = {}
        local real = Actions._resolve_free_attack
        Actions._resolve_free_attack = function(u, t, at, o, cb)
            swung[#swung + 1] = u .. ">" .. t
            return real(u, t, at, o, cb)
        end
        State.resolve_decision("y")
        Actions._resolve_free_attack = real
        assert.are.same({ "y>a" }, swung)
        assert.are.equal(12 - 4, State.units.a.health)
    end)

    it("BB2g. control: one ally -- no pick prompt", function()
        board()
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(0, count_src(seen, "ability_choice", "Bloodboil"))
    end)

    it("BB2h. an answer naming a card not in the hand is the decline: not spent", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(12, State.units.a.health)
        assert.are.equal(1, #got)
        assert.is_falsy(State.current_activation.bloodboil_used)
    end)
end)

-- =========================================================================
describe("S207 BB3 -- with Spellbreaker", function()
    local function with_hunter(opts)
        board(opts)
        card_unit("h", "player1", { 0, 1, -6 }, HUNTER)
        assert.is_truthy(Movement.is_within("h", "a", 8), "fixture: the Hunter's band")
    end

    it("BB3a. Spellbreaker is asked first, then Bloodboil", function()
        with_hunter()
        local seen = recorder()
        cast("player2", HEAL, { "b" })
        assert.are.equal("Spellbreaker", pending() and pending().context.source, chat())
        State.resolve_decision("decline")
        assert.is_true(is_offer(pending()), chat())
        assert.are.equal("Spellbreaker", seen[1].context.source)
    end)

    it("BB3b. a cancelled spell still offers Bloodboil; the result stays cancelled", function()
        with_hunter()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        local d = pending()
        assert.is_true(is_offer(d), "offered after the cancel: " .. chat())
        assert.is_true(d.context.cancelled)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 5 - 4, State.units.a.health, chat())
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled)
        assert.are.equal(4, State.units.b.health, "cancelled: no heal")
    end)

    it("BB3c. Spellbreaker's shot defeats the active enemy: no Bloodboil offer", function()
        with_hunter({ a_health = 3 })
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        assert.is_nil(State.units.a)
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"), chat())
        assert.are.equal(1, #got)
        assert.are.equal(1, #State.players.player1.hand)
    end)
end)

-- =========================================================================
describe("S207 BB4 -- the active unit defeated by the attack", function()
    it("BB4a. the active enemy falls: its activation ends and the spell still resolves", function()
        board({ a_health = 3 })
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.is_nil(State.units.a, chat())
        assert.is_nil(State.current_activation)
        assert.are.equal(1, #got)
        assert.is_false(got[1].cancelled)
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(0, ResolutionStack.depth())
    end)
end)

-- =========================================================================
describe("S207 BB5 -- the doors", function()
    it("BB5a. the proactive swift door", function()
        board()
        State.players.player2.hand = { DROWN }
        State.players.player1.hand = { FILLER, FILLER2 }
        local got = cast("player2", DROWN, {})
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("proactive", d.context.door)
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 4, State.units.a.health, chat())
        assert.are.equal(1, #got)
    end)

    it("BB5b. the reactive door (through the seam)", function()
        board()
        seam("player2", "reactive")
        assert.is_true(is_offer(pending()), chat())
        assert.are.equal("reactive", pending().context.door)
    end)

    it("BB5c. Spell Recall: a recalled spell is played; offered, and the recall goes on", function()
        board({ recall = true })
        State.players.player2.discard = { HEAL }
        local got = {}
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function(r)
            got[#got + 1] = r
        end)
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("recall", d.context.door)
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(12 - 4, State.units.a.health, chat())
        assert.are.equal(9, State.units.b.health)
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
    end)
end)

-- =========================================================================
describe("S207 BB6 -- exactly once on every path", function()
    it("BB6a. a refused (unrenderable) offer is the decline: the cast continues once", function()
        board()
        State._on_pending_decision = function(d)
            if d.type == "optional_discard" then
                error("render failed")
            end
        end
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(1, #got, chat())
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(9, State.units.b.health)
    end)

    it("BB6b. a clobbered offer is the decline: the cast continues once", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()))
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        assert.are.equal(1, #got, chat())
        assert.are.equal(1, #State.players.player1.hand)
    end)

    it("BB6c. answered: the cast continues once; declined: once", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal(1, #got)
        reset_all()
        said = {}
        board()
        local got2 = cast("player2", HEAL, { "b" })
        State.resolve_decision("decline")
        assert.are.equal(1, #got2)
    end)

    it("BB6d. the ally pick clobbered: the default ally attacks, the cast continues once", function()
        board()
        card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
        local got = cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(is_pick(pending()))
        State._on_pending_decision = function(d)
            if d.type == "ability_choice" then
                error("render failed")
            end
        end
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        assert.are.equal(1, #got, chat())
    end)

    it("BB6e. an UNDRIVEN bot seat is not asked: no discard, the cast goes on", function()
        board()
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        local seen = recorder()
        local got = cast("player2", HEAL, { "b" })
        assert.are.equal(0, count_src(seen, "optional_discard", "Bloodboil"))
        assert.are.equal(1, #got)
        assert.are.equal(1, #State.players.player1.hand)
    end)

    it("BB6f. a throw in the spell's resolution is not swallowed by Bloodboil", function()
        board()
        local real = Spells._resolvers.heal
        Spells._resolvers.heal = function()
            error("boom")
        end
        cast("player2", HEAL, { "b" })
        die(19)
        pcall(State.resolve_decision, { card_name = FILLER })
        Spells._resolvers.heal = real
        assert.is_false(chat_has("[Bloodboil] failed"), chat())
        assert.is_true(chat_has("boom"), chat())
    end)
end)

-- =========================================================================
describe("S207 BB9 -- review fixes", function()
    it("BB9a (F6a). mirror of BB1i with RED casting in its own activation: Blue is asked, not the caster", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("c", "player1", { 10, 1, 25 }, RAIDER, 4)
        guise("player1")
        guise("player2")
        State.players.player1.echo = 10
        State.players.player1.hand = { HEAL, FILLER2 }
        State.players.player2.hand = { FILLER }
        activate("x")
        cast("player1", HEAL, { "c" })
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal("player2", d.player_key)
        assert.are.equal("x", d.context.active_id)
    end)

    it("BB9b (F5). no ally can attack any more when the discard is answered: no discard, not spent, a line", function()
        board()
        local got = cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()))
        State.units.x.position = { 0, 1, 12 }
        Engagement.update()
        State.resolve_decision({ card_name = FILLER })
        assert.are.same({ FILLER }, State.players.player1.hand, "the card is not discarded")
        assert.are.equal(0, count(State.players.player1.discard, FILLER))
        assert.is_falsy(State.current_activation.bloodboil_used, "the use is not spent")
        assert.is_true(chat_has("Bloodboil: no ally can attack Boneclaw Raider -- no card discarded."), chat())
        assert.are.equal(1, #got, "the cast goes on")
        assert.are.equal(9, State.units.b.health)
    end)

    it(
        "BB9c (F4). the ally pick waiting when the enemy activation ends: no attack, said; the discard stands",
        function()
            board()
            card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
            cast("player2", HEAL, { "b" })
            State.resolve_decision({ card_name = FILLER })
            assert.is_true(is_pick(pending()), chat())
            -- the enemy activation ends while the pick waits (a retaliation killed
            -- the active unit while the pick sat behind another prompt)
            Actions.end_activation()
            assert.is_nil(State.current_activation)
            local swung = {}
            local real = Actions._resolve_free_attack
            Actions._resolve_free_attack = function(u, t, at, o, cb)
                swung[#swung + 1] = u
                return real(u, t, at, o, cb)
            end
            if is_pick(pending()) then
                State.resolve_decision("y")
            end
            Actions._resolve_free_attack = real
            assert.are.same({}, swung, "no attack: the active enemy's activation is over")
            assert.are.equal(12, State.units.a.health)
            assert.are.equal(1, count(State.players.player1.discard, FILLER), "the discard stands")
            assert.is_true(chat_has("Bloodboil: the moment passed -- no attack."), chat())
        end
    )
end)

-- =========================================================================
describe("S207 BB7 -- reload", function()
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
            local key = "S207BBJSON#" .. n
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

    local function reload()
        local saved = onSave()
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
    end

    it("BB7a. at the offer: abandoned with a notice -- no card discarded, no attack made, the spell lost", function()
        board()
        cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()))
        reload()
        assert.is_falsy(is_offer(pending()))
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(12, State.units.a.health)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.is_true(chat_has("Bloodboil offer was abandoned"), chat())
        assert.is_true(chat_has("no card was discarded and no attack was made"), chat())
        assert.is_true(chat_has(HEAL), chat())
    end)

    it("BB7b. at the ally pick: the notice says the card was discarded but no attack was made", function()
        board()
        card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
        cast("player2", HEAL, { "b" })
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(is_pick(pending()))
        reload()
        assert.are.equal(1, count(State.players.player1.discard, FILLER))
        assert.are.equal(12, State.units.a.health)
        assert.is_true(chat_has("a card was discarded, but no attack was made"), chat())
        assert.is_true(State.current_activation.bloodboil_used.player1, "the use stays spent")
    end)

    it("BB7c. a reload at a recalled spell's offer says the card is banished", function()
        board({ recall = true })
        State.players.player2.discard = { HEAL }
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function() end)
        assert.is_true(is_offer(pending()), chat())
        reload()
        assert.is_true(chat_has("the card is banished"), chat())
    end)

    -- Review fix F7: a reload at the attack's own die roll (one ally: no pick)
    -- says what is lost and what stands.
    it("BB7d. at the attack's die roll: the card stays discarded; the attack and the spell are lost", function()
        board()
        cast("player2", HEAL, { "b" })
        State.resolve_decision({ card_name = FILLER })
        local d = pending()
        assert.are.equal("die_roll", d and d.type, chat())
        assert.are.equal("bloodboil", d.context.reason)
        reload()
        assert.are.equal(1, count(State.players.player1.discard, FILLER), "the discard stands")
        assert.are.equal(12, State.units.a.health, "no attack")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), chat())
        assert.are.equal(4, State.units.b.health, "the spell did not resolve")
        assert.is_true(chat_has("Reloaded: Red's Bloodboil attack was abandoned"), chat())
        assert.is_true(chat_has("a card was discarded, but Boneclaw Raider does not attack Boneclaw Raider"), chat())
        assert.is_true(chat_has(HEAL .. " was caught mid-cast by the reload and does not resolve"), chat())
        assert.is_false(chat_has("die roll was abandoned"), "not the generic line: " .. chat())
    end)

    it("BB7e. at the attack's die roll after Spellbreaker cancelled the spell: the notice says so", function()
        board()
        card_unit("h", "player1", { 0, 1, -6 }, HUNTER)
        cast("player2", HEAL, { "b" })
        die(19)
        State.resolve_decision("h")
        assert.is_true(is_offer(pending()), chat())
        Combat._die_override = nil
        Combat._die_override_persist = false
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("die_roll", pending() and pending().type, chat())
        reload()
        assert.is_true(chat_has("Reloaded: Red's Bloodboil attack was abandoned"), chat())
        assert.is_true(chat_has(HEAL .. " was already cancelled"), chat())
    end)
end)

-- =========================================================================
describe("S207 BB8 -- hidden information and the HUD", function()
    it("BB8a. the caster's seat waits on a generic line: Red's hand is never named", function()
        board({ hand = { DROWN } })
        cast("player2", HEAL, { "b" })
        assert.is_true(is_offer(pending()))
        local line = UI_Decision.waiting_text("player1") or ""
        assert.is_nil(line:find(DROWN, 1, true), line)
    end)

    it("BB8b. the HUD shows the offer: the spell, the active enemy and the hand to pick from", function()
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
        assert.is_true(ok ~= false)
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("BLOODBOIL", 1, true), t)
        assert.is_truthy(t:find(HEAL, 1, true), t)
        assert.is_truthy(t:find("melee attack", 1, true), t)
        assert.is_truthy(t:find(RAIDER, 1, true), t)
    end)

    it("BB8c. the ally pick's waiting line names Bloodboil", function()
        board()
        card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
        cast("player2", HEAL, { "b" })
        State.resolve_decision({ card_name = FILLER })
        assert.is_true(is_pick(pending()))
        local line = UI_Decision.waiting_text("player1") or ""
        assert.is_truthy(line:find("Bloodboil", 1, true), line)
    end)
end)
