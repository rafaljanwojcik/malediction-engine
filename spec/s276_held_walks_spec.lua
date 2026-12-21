-- S276 fix round: held walks (Phases._deferred_walks) of one seat coexist, and every door drops its record.
--
-- A-B1 (review blocker): records were keyed by the SEAT. Blue casts Hunter's Sense (held in front of its look,
-- paid); Red's Spellbreaker shot at Blue's active unit opens the after-roll window, Blue plays Fortune's Favor, whose
-- walk is held in front of its roll under the same key and REPLACED the first record: Hunter's Sense then finished
-- paid with no look. Same with Dilemma of Fate (paid, the opponent never asked). Records are keyed by the cast's
-- answers table now, and a paid record never reads as a cast still being paid for.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local HUNTER = "Striga Hunter"
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local SENSE = "Hunter's Sense"
local FAVOR = "Fortune's Favor"
local DILEMMA = "Dilemma of Fate"
local RFWARD = "Runefold Ward" -- swift 4, spell_play: counter any spell

local said
local real_print
local raises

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
    Phases._deferred_walks = {}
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
    raises = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    State._on_pending_decision = function(d)
        raises[#raises + 1] = { type = d.type, player_key = d.player_key }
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
    Phases._deferred_walks = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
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

local function has(list, name)
    for _, c in ipairs(list or {}) do
        if c == name then
            return true
        end
    end
    return false
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function nrec()
    local n = 0
    for _ in pairs(Phases._deferred_walks) do
        n = n + 1
    end
    return n
end

local function ptype()
    return State.pending_decision and State.pending_decision.type
end

local function raised(ty, pk)
    for _, r in ipairs(raises) do
        if r.type == ty and (pk == nil or r.player_key == pk) then
            return true
        end
    end
    return false
end

---Red's Striga Hunter `h` at the origin; Blue's active Raider `a` 6" ahead (within its RNG 8); Blue's wounded Raider
---`b` far behind. Blue holds `hand`, 10 echo, a 4-card deck.
local function board(hand, a_skills)
    card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
    card_unit("a", "player2", { 0, 1, 6 }, RAIDER, nil, a_skills)
    card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player2.hand = hand
    State.players.player2.deck = { "Shatter", "Twin Flames", "Unmake", "Gift of Flesh" }
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    assert(Actions.begin_activation("a").valid)
    -- d20 = 2: the Spellbreaker shot GRAZES (no cancel), and Fortune's Favor's extra die is a 2 too
    Combat._die_override = 2
    Combat._die_override_persist = true
end

---Red takes the Spellbreaker shot; Blue answers its after-roll window with Fortune's Favor (keep the roll).
local function shot_with_favor()
    assert.are.equal("ability_choice", ptype(), "the Spellbreaker offer: " .. table.concat(said, " | "))
    State.resolve_decision("h")
    assert.are.equal("swift_reaction", ptype(), "Blue's after-roll window: " .. table.concat(said, " | "))
    assert.are.equal("player2", State.pending_decision.player_key)
    State.resolve_decision({ card_name = FAVOR })
    assert.are.equal("action_select_spell_slot_mode", ptype(), "Fortune's Favor's choice, after its roll")
    State.resolve_decision({ card_name = "original" })
    assert.is_true(has(State.players.player2.discard, FAVOR), "Fortune's Favor resolved")
end

describe("S276 fix round A-B1: two held casts of one seat coexist", function()
    it("Hunter's Sense held, then the same seat's Fortune's Favor in the shot's window: both resolve", function()
        board({ SENSE, FAVOR })
        Phases._action_spell("player2", SENSE)
        assert.are.equal(8, State.players.player2.echo, "Hunter's Sense paid")
        assert.are.equal(1, nrec(), "held in front of its look")
        shot_with_favor()
        assert.are.equal(6, State.players.player2.echo)
        -- Red holds no counter: Hunter's Sense's counter window closes and its look comes now
        assert.are.equal("action_select_spell_slot_card_name", ptype(), "the look: " .. table.concat(said, " | "))
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.is_true(has(State.players.player2.hand, "Twin Flames"), "the kept card reached the hand")
        assert.is_true(has(State.players.player2.discard, SENSE))
        assert.are.equal(0, nrec(), "no record left")
    end)

    it("Dilemma of Fate held, then Fortune's Favor in the shot's window: the opponent is still asked", function()
        board({ DILEMMA, FAVOR })
        Phases._action_spell("player2", DILEMMA)
        assert.are.equal(7, State.players.player2.echo, "Dilemma paid")
        shot_with_favor()
        assert.are.equal(
            "action_select_spell_slot_mode",
            ptype(),
            "the opponent's choice: " .. table.concat(said, " | ")
        )
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "heal" })
        assert.are.equal("action_select_spell_target", ptype())
        State.resolve_decision({ target_id = "b" })
        assert.are.equal(12, State.units.b.health, "4 + 8, capped at 12")
        assert.are.equal(0, nrec())
    end)
end)

describe("S276 fix round 2: Spell Recall's held walk (mark_deferred_paid, the targets event)", function()
    it("Spell Recall of Hunter's Sense held, then Fortune's Favor in the shot's window: both resolve", function()
        board({ FAVOR }, { { name = "Spell Recall", level = 1 } })
        State.players.player2.discard = { SENSE }
        Phases._prompt_recall_spell_target("a", "Spell Recall", SENSE, "player2")
        assert.are.equal(1, nrec(), "held")
        shot_with_favor()
        assert.are.equal("action_select_spell_slot_card_name", ptype(), "the look: " .. table.concat(said, " | "))
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.is_true(has(State.players.player2.hand, "Twin Flames"))
        assert.are.equal(0, nrec())
    end)
end)

describe("S276 fix round: every door drops a held record it will never resume", function()
    it("M4: a deck of exactly ONE card is a look -- held and paid before it", function()
        board({ SENSE })
        State.players.player2.deck = { "Shatter" }
        Combat._die_override = 20 -- the Spellbreaker shot is not taken below; keep the board simple
        Phases._action_spell("player2", SENSE)
        assert.are.equal(8, State.players.player2.echo, "paid before the look at the one card")
        assert.is_false(raised("action_select_spell_slot_card_name"), "not looked at before the payment")
    end)

    it("M8: the reactive door -- Fortune's Favor countered in its nested window: no roll, record dropped", function()
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("def", "player2", { 1.6, 1, 0 }, RAIDER)
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        assert(Actions.begin_activation("att").valid)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { RFWARD }
        State.players.player2.hand = { FAVOR }
        Combat._die_override = 10
        Combat._die_override_persist = true
        local rolls = 0
        local real_roll = Combat.roll_die
        Combat.roll_die = function(...)
            rolls = rolls + 1
            return real_roll(...)
        end
        Actions.perform_attack("att", "def", "melee", function() end)
        assert.are.equal("swift_reaction", ptype())
        local before = rolls
        State.resolve_decision({ card_name = FAVOR })
        assert.are.equal("swift_reaction", ptype(), "Red's nested counter window")
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RFWARD })
        Combat.roll_die = real_roll
        assert.are.equal(before, rolls, "the extra die is never rolled")
        assert.are.equal(8, State.players.player2.echo, "the cost stays spent")
        assert.are.equal(0, nrec(), "the countered swift's record is dropped")
    end)

    it("M14: the reactive door -- a payment that fails drops the record", function()
        card_unit("def", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { FAVOR }
        State.players.player2.echo = 0
        local answers = {}
        Phases._deferred_walks[answers] =
            { pk = "player2", card_name = FAVOR, answers = answers, resume = function() end }
        local got
        SpellsSwift._play_reactive_swift("player2", FAVOR, answers, { target_id = "def" }, function(r)
            got = r
        end)
        assert.is_table(got)
        assert.is_false(got.cancelled == true)
        assert.are.equal(0, nrec(), "the unpaid cast's record is dropped")
    end)

    it("M11: Spell Recall cancelled by Spellbreaker before its held slot: the record is dropped", function()
        board({}, { { name = "Spell Recall", level = 1 } })
        State.players.player2.discard = { SENSE }
        Combat._die_override = 20 -- the shot hits: the recalled spell is cancelled
        Phases._prompt_recall_spell_target("a", "Spell Recall", SENSE, "player2")
        assert.are.equal("ability_choice", ptype(), "the Spellbreaker offer: " .. table.concat(said, " | "))
        State.resolve_decision("h")
        assert.is_false(raised("action_select_spell_slot_card_name"), "nothing is looked at")
        assert.are.equal(0, nrec(), "the cancelled recall's record is dropped")
    end)
end)

describe("S276 fix round 2: an unpaid held cast stays live across its payment prompts", function()
    local function plain_board(hand, skills)
        card_unit("a", "player2", { 0, 1, 6 }, RAIDER, nil, skills)
        card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
        card_unit("e", "player1", { 0, 1, -20 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player2.hand = hand
        State.players.player2.deck = { "Shatter", "Twin Flames", "Unmake", "Gift of Flesh" }
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Engagement.update()
        assert(Actions.begin_activation("a").valid)
    end

    it("X6b: a payment with TWO prompts (an offer, then Soul Sacrifice): a second cast is refused at either", function()
        -- The verifier's reproduction: the first prompt (a Catalyst-style offer) is answered, the second (Soul
        -- Sacrifice) is up, and the seat casts again. The unpaid record must stay live, or the second cast purged
        -- it and the first Dilemma resolved with no opponent's choice.
        plain_board({ DILEMMA, DILEMMA }, { { name = "Soul Sacrifice", level = 1 } })
        State.players.player2.echo = 1
        local real_offer = Spells.offer_catalyst
        local first_offer = true
        Spells.offer_catalyst = function(pk, name, cost, async_ok, reserve, cb, o)
            if first_offer then
                first_offer = false
                State.set_pending_decision({
                    type = "catalyst",
                    player_key = pk,
                    context = {},
                    callback = function()
                        real_offer(pk, name, cost, async_ok, reserve, cb, o)
                    end,
                })
                return
            end
            return real_offer(pk, name, cost, async_ok, reserve, cb, o)
        end
        Phases._action_spell("player2", DILEMMA)
        assert.are.equal("catalyst", ptype(), "the first payment prompt")
        Phases._action_spell("player2", DILEMMA)
        assert.is_true(
            table.concat(said, " | "):find("is still being paid for", 1, true) ~= nil,
            "refused at the first"
        )
        State.resolve_decision({ exhaust = false })
        assert.are.equal("soul_sacrifice", ptype(), "the second payment prompt")
        State.players.player2.echo = 10
        said = {}
        Phases._action_spell("player2", DILEMMA)
        Spells.offer_catalyst = real_offer
        assert.is_true(
            table.concat(said, " | "):find("is still being paid for", 1, true) ~= nil,
            "refused at the second"
        )
        assert.are.equal("soul_sacrifice", ptype(), "the payment prompt is left alone")
        assert.are.equal(1, nrec(), "the first cast's record is kept")
        State.resolve_decision({ sacrifice = true })
        assert.are.equal("action_select_spell_slot_mode", ptype(), "the first Dilemma reaches the opponent")
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "heal" })
        State.resolve_decision({ target_id = "b" })
        assert.are.equal(12, State.units.b.health, "4 + 8, capped at 12")
        assert.are.equal(10, State.players.player2.echo, "the second cast spent nothing")
        assert.are.equal(1, count_in(State.players.player2.hand, DILEMMA), "one Dilemma played, one kept")
        assert.are.equal(0, nrec())
    end)

    it("a stale unpaid record of the seat (no payment prompt up) is purged when the seat holds a new cast", function()
        plain_board({ SENSE })
        State.players.player2.echo = 10
        local stale = {}
        Phases._deferred_walks[stale] =
            { pk = "player2", card_name = DILEMMA, answers = stale, resume = function() end }
        Phases._action_spell("player2", SENSE)
        assert.is_nil(Phases._deferred_walks[stale], "the stale record is purged")
        assert.are.equal(
            "action_select_spell_slot_card_name",
            ptype(),
            "the new cast goes on to its look: "
                .. table.concat(said, " | ")
                .. " / pending "
                .. tostring(ptype())
                .. " echo "
                .. tostring(State.players.player2.echo)
                .. " raises "
                .. #raises
        )
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.are.equal(0, nrec())
    end)

    it("a door that refuses without paying and leaves no payment prompt drops its record at once", function()
        -- Spell Recall refused by Speak no Evil's ban: the walk held the look, the recall refused before its AP;
        -- nothing pays for it and no prompt waits on it, so the record is stale from the start.
        plain_board({}, { { name = "Spell Recall", level = 1 } })
        State.players.player2.discard = { SENSE }
        local real_ban = Spells.spell_ban
        Spells.spell_ban = function()
            return { unit_id = "nobody" }
        end
        Phases._prompt_recall_spell_target("a", "Spell Recall", SENSE, "player2")
        Spells.spell_ban = real_ban
        assert.is_false(raised("action_select_spell_slot_card_name"), "fixture: the recall was refused")
        assert.are.equal(0, nrec(), "an unpaid record no prompt keeps alive is dropped")
    end)
end)
