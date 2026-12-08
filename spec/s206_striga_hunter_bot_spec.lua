-- S206 -- the bot and the agent view with the Striga Hunter's Spellbreaker (Nar'Tak stage 9).
--
--   HB1  the tables: PP.SKILL_TAGS (Spellbreaker "hold", as Overwatch); the Hunter is classified with a job tag.
--   HB2  the bot as the Hunter's owner (Bot.SPECIFIC.ability_choice, source "Spellbreaker"): take the shot when it is
--        a likely kill (Overwatch's rule), when the Hunter's own activation would do nothing (Overwatch's rule), or
--        when the chance to hit times the spell's echo cost reaches Bot.SPELLBREAKER_DENY_ECHO; else decline (the
--        generic answer: the decline option). The Hunter with the best chance to hit is offered first.
--   HB3  the agent view: the offer's info (the spell, its cost paid, each Hunter's odds, what a hit cancels), the
--        decision body's `spellbreaker` mark (core.py keys the prompt by it), and the warnings for the caster -- a
--        cast option at the action menu and a swift window name the enemy Hunters that may answer.
--
-- Every unit is a REAL CARD_DB row; the geometry is real (no stubbed validators).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local HUNTER = "Striga Hunter"
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local HEAL = "Healing Light" -- channel 2
local UNMAKE = "Unmake" -- channel 5: 10 damage
local DROWN = "Drown in Oblivion" -- swift 2

local PRISTINE_EVENTS = Events.snapshot()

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

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    ResolutionStack.reset()
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player2"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
    Phases._prompt_action = function() end
    Bot._skill_plan = nil
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Bot._skill_plan = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

---Red's Hunter `h` at the origin, Blue's active Raider `a` 6" ahead (in RNG, not half RNG) with `a_health`; a
---far Blue Raider `b` (4 health). Blue holds `hand` and 10 echo.
local function board(opts)
    opts = opts or {}
    card_unit("h", "player1", { 0, 1, 0 }, HUNTER)
    card_unit("a", "player2", { 0, 1, 6 }, RAIDER, opts.a_health)
    card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
    if opts.red_far then
        -- a Red target the Hunter can reach on its own turn: it is not idle
        card_unit("x", "player2", { -6, 1, 0 }, RAIDER)
    end
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player2.hand = opts.hand or { HEAL }
    if not opts.no_activate then
        activate("a")
    end
end

---Red is a bot seat the loop drives (an undriven bot seat is never asked: the automatic decline, S206 fix round).
local function bot_red()
    State.bot_players = { player1 = true }
    State.set_bot_driving(true)
end

local function offer(spell, targets)
    Spells.play_spell("player2", spell, targets, function() end)
    local d = State.pending_decision
    assert(
        d and d.type == "ability_choice" and d.context.source == "Spellbreaker",
        "no Spellbreaker offer: " .. tostring(d and d.type)
    )
    return d
end

-- ===========================================================================
describe("S206 HB1 -- the bot's tables", function()
    it("PP.SKILL_TAGS: Spellbreaker is a hold skill (Overwatch's tag); the Hunter has a job", function()
        local PP = Bot._PP
        assert.are.equal("hold", PP.SKILL_TAGS["Spellbreaker"])
        assert.are.same({}, PP.unclassified(HUNTER))
        assert.is_true(PP.has_job(PP.card_roles(HUNTER)))
        assert.are.equal(3, Bot.SPELLBREAKER_DENY_ECHO)
    end)
end)

-- ===========================================================================
describe("S206 HB2 -- the bot as the Hunter's owner", function()
    it("control: a 2-echo heal, no kill, the Hunter has its own work: decline", function()
        board()
        bot_red()
        local d = offer(HEAL, { "b" })
        assert.is_false(Bot._M5.idle("h"), "fixture: the Hunter can attack on its own turn")
        assert.are.same({}, Bot.SPECIFIC.ability_choice(d))
        -- the generic answer: the engine's own fallback, the option flagged `decline`
        assert.are.same({ auto = true }, Bot.choose(d))
        assert.are.equal("decline", Templates.ability_choice_fallback(d.context.options, d.context.default))
    end)

    it("a 5-echo spell: 65% to hit x 5 echo >= 3 -- take the shot", function()
        board({ hand = { UNMAKE } })
        bot_red()
        local d = offer(UNMAKE, { "h" })
        local a = Bot.SPECIFIC.ability_choice(d)
        assert.are.equal("h", a[1] and a[1].value)
        assert.are.equal("h", Bot.choose(d))
    end)

    it("a likely kill on the active unit: take the shot even against a cheap spell", function()
        board({ a_health = 3 })
        bot_red()
        local d = offer(HEAL, { "b" })
        assert.are.equal("h", Bot.choose(d))
    end)

    it("a kill ONLY with the +1 POW (5 health, POW 4 hit): take the shot against a cheap spell", function()
        board({ a_health = 5 })
        bot_red()
        local d = offer(HEAL, { "b" })
        local M5 = Bot._M5
        assert.is_false(M5.idle("h"), "fixture: not idle")
        assert.is_true(M5.hit_p("h", "a", "ranged") * 2 < Bot.SPELLBREAKER_DENY_ECHO, "fixture: not worth the denial")
        assert.is_true(M5.kill_p("h", "a", "ranged") < Bot.MAY_KILL_P, "fixture: no kill without the +1")
        assert.is_true(M5.kill_p("h", "a", "ranged", { pow = 1 }) >= Bot.MAY_KILL_P, "fixture: a kill with it")
        assert.are.equal("h", Bot.choose(d))
    end)

    it("the Hunter's own activation would do nothing (already spent its use): take the shot", function()
        board()
        bot_red()
        local d = offer(HEAL, { "b" })
        local real = Bot._M5.idle
        Bot._M5.idle = function(uid)
            return uid == "h"
        end
        local ok, pick = pcall(Bot.choose, d)
        Bot._M5.idle = real
        assert.is_true(ok, tostring(pick))
        assert.are.equal("h", pick)
    end)

    it("two Hunters both worth it: the one with the better chance to hit first", function()
        board({ hand = { UNMAKE }, no_activate = true })
        card_unit("h2", "player1", { 3, 1, 0 }, HUNTER)
        -- h hits on 8+ (65%), "h2" on 7+ (70%): both clear 3 echo on a 5-echo spell; "h2" sorts after "h" by id
        State.units.h2.stats.acc = 5
        activate("a")
        bot_red()
        local d = offer(UNMAKE, { "b" })
        local M5 = Bot._M5
        assert.is_true(M5.hit_p("h2", "a", "ranged") > M5.hit_p("h", "a", "ranged"), "fixture: h2 hits more often")
        local a = Bot.SPECIFIC.ability_choice(d)
        assert.are.equal(2, #a, "both are worth the shot")
        assert.are.equal("h2", a[1].value)
        assert.are.equal("h", a[2].value)
    end)

    it("an Easy seat may forget the 'may' (M5.easy wraps it)", function()
        board({ hand = { UNMAKE } })
        bot_red()
        local d = offer(UNMAKE, { "h" })
        local saw = nil
        local real = Bot._M5.easy
        Bot._M5.easy = function(dd, tag, list)
            saw = tag
            return real(dd, tag, list)
        end
        Bot.SPECIFIC.ability_choice(d)
        Bot._M5.easy = real
        assert.are.equal("spellbreaker", saw)
    end)
end)

-- ===========================================================================
describe("S206 HB3 -- the agent view", function()
    local function view(seat)
        dofile("lua/agent_view.lua")
        AgentView.C.me = seat
    end

    it("the offer's info: the spell, the echo paid, the Hunter's odds and what a hit cancels", function()
        board()
        local d = offer(HEAL, { "b" })
        view("player1")
        local item = { pk = "player1", kind = "decision", decision = d }
        AgentView.options(item)
        local res = AgentView._l.describe(item)
        local info = tostring(res.info)
        assert.is_truthy(info:find("SPELLBREAKER", 1, true), info)
        assert.is_truthy(info:find(HEAL, 1, true), info)
        assert.is_truthy(info:find("2 echo", 1, true), info)
        assert.is_truthy(info:find("hit 6", 1, true), "the odds (65% to hit): " .. info)
        assert.is_truthy(info:find("cancel", 1, true), info)
        assert.is_true(res.spellbreaker, "core.py's mark")
        -- no attack misses in this game: a shot that does not hit is a graze
        assert.is_nil(info:find("miss", 1, true), info)
        assert.is_truthy(info:find("does not hit (a graze", 1, true), info)
        assert.is_truthy(info:find("another listed Hunter may try", 1, true), info)
    end)

    it("the warning says a Hunter is spent only when it attacks (not when the answer finds no legal attack)", function()
        board()
        view("player2")
        local w = AgentView.spellbreaker_warning("player2")
        assert.is_nil(w:find("either way", 1, true), w)
        assert.is_truthy(w:find("exhausted when it attacks, hit or not", 1, true), w)
        assert.is_truthy(w:find("no legal attack", 1, true), w)
    end)

    it("control: another ability_choice (Stance) is not marked", function()
        view("player1")
        local plain = {
            type = "ability_choice",
            player_key = "player1",
            context = { source = "Stance", options = { { key = "acc", label = "+1 ACC" } } },
        }
        local item = { pk = "player1", kind = "decision", decision = plain }
        AgentView.options(item)
        assert.is_nil(AgentView._l.describe(item).spellbreaker)
    end)

    it("the caster's cast warning names the Hunter and its odds; none once the Hunter is exhausted", function()
        board()
        view("player2")
        local w = AgentView.spellbreaker_warning("player2")
        assert.is_truthy(w and w:find("Spellbreaker", 1, true), tostring(w))
        assert.is_truthy(w:find(AgentView.code("h"), 1, true), w)
        assert.is_truthy(w:find("cancel", 1, true), w)
        State.units.h.exhausted = true
        assert.is_nil(AgentView.spellbreaker_warning("player2"))
    end)

    it("control: the Hunter's own side casting draws no warning", function()
        board()
        view("player1")
        assert.is_nil(AgentView.spellbreaker_warning("player1"))
    end)

    it("the action menu puts it on every spell row (core.py stops a cast step on it)", function()
        board({ hand = { HEAL, DROWN } })
        view("player2")
        local item = {
            pk = "player2",
            decision = { type = "action_choose_action", player_key = "player2", context = { unit_id = "a" } },
        }
        local real = Bot.answers
        Bot.answers = function()
            return {
                { value = { action = "spell", card_name = HEAL }, label = "cast " .. HEAL },
                { value = "end", label = "end activation" },
            }
        end
        local ok, out = pcall(AgentView.options, item)
        Bot.answers = real
        assert(ok, tostring(out))
        local cast = false
        for _, o in ipairs(out) do
            cast = cast or (o.kind == "spell" and o.card == HEAL)
        end
        assert.is_true(cast, Game.json(out))
        local cw = (AgentView.cur.cast_warning or {})[HEAL]
        assert.is_truthy(cw and cw:find("Spellbreaker", 1, true), tostring(cw))
    end)

    it("a swift window during the seat's own activation names the Hunter", function()
        board({ hand = { DROWN } })
        view("player2")
        local d = {
            type = "proactive_swift_window",
            player_key = "player2",
            context = { unit_id = "a", cards = { DROWN } },
        }
        local item = { pk = "player2", kind = "decision", decision = d }
        AgentView.options(item)
        local info = tostring(AgentView._l.describe(item).info)
        assert.is_truthy(info:find("Spellbreaker", 1, true), info)
    end)
end)
