-- S208 (Nar'Tak stages 11 and 12): the bot and the agent view with Warana, Break the Striga, Ritual of the
-- Bloodfruit and Speak no Evil.
--
--   NB1  the tables: the three buffs are in Bot.SPELL_EXCLUDED (their value is an attack this activation) and cast
--        on a plan (M7.CAST_PLANS, key "plan_gaps", Normal and Hard: M7.NORMAL_CASTS).
--   NB2  the plans: Warana and Break the Striga on the ACTIVE unit when it can attack an enemy now (Break only when
--        X >= 1 against one; the plan's value is X); Ritual when it can attack now, or when +2 SPD brings an enemy
--        into its move-and-attack reach. Easy never casts them.
--   NB3  Speak no Evil (the enemy_activation_start reaction, Normal and Hard): when the activating enemy has an AP
--        skill to deny, or its owner holds Bot.SPEAK_MIN_HAND cards and Bot.SPEAK_MIN_ECHO echo -- the hand's count,
--        never its cards (hidden information).
--   NB4  under the ban the bot casts nothing and offers no skill; Warana as Harvest fodder.
--   NB5  the agent view: Break's X per defender (the cast step's note), the ban's note and the hand rows' reason.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_PROMPT = Phases._prompt_action

local WARANA = "Warana"
local STRIGA = "Break the Striga"
local RITUAL = "Ritual of the Bloodfruit"
local SPEAK = "Speak no Evil"
local RAIDER = "Boneclaw Raider" -- SPD 6, RNG 0
local SHAMAN = "Spirit Shaman" -- Battle Cry, Heal
local HEAL = "Healing Light"
local UNMAKE = "Unmake"
local DROWN = "Drown in Oblivion"

local function card_unit(id, owner, pos, card_name)
    card_name = card_name or RAIDER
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
        health = stats.hp,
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
    State.active_player = "player1"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
    Phases._prompt_action = function() end
    Bot._levels = {}
    Bot._skill_plan = nil
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Bot._levels = {}
    Bot._skill_plan = nil
    Combat._die_override = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

local function seat(pk, level)
    State.bot_players = { [pk] = true }
    State.set_bot_driving(true)
    Bot.set_level(pk, level)
end

---Red's Raider `a` (active unless `no_activate`), Blue's Raider `e` at `e_pos` (engaged by default). Red holds `hand`
---and 10 echo.
local function board(opts)
    opts = opts or {}
    card_unit("a", "player1", { 0, 1, 0 }, opts.card)
    card_unit("e", "player2", opts.e_pos or { 0, 1, 1.5 })
    State.players.player1.echo = opts.echo or 10
    State.players.player2.echo = 10
    State.players.player1.hand = opts.hand or {}
    State.players.player2.discard = opts.blue_discard or {}
    if not opts.no_activate then
        activate("a")
    end
end

local function castable(pk, uid, name)
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        if s.card_name == name then
            return s
        end
    end
    return nil
end

-- =========================================================================
describe("S208 NB1 -- the bot's tables", function()
    it("the three buffs are excluded and cast on a plan, Normal and Hard", function()
        local M7 = Bot._M7
        for _, name in ipairs({ WARANA, STRIGA, RITUAL }) do
            assert.is_string(Bot.SPELL_EXCLUDED[name], name)
            assert.are.equal("plan_gaps", M7.KEYED_CASTS[name], name)
            assert.is_true(M7.NORMAL_CASTS[name], name)
            assert.is_function(M7.CAST_PLANS[name], name)
        end
        assert.is_nil(Bot.SPELL_EXCLUDED[SPEAK], "a reaction: chosen by the reaction policy")
    end)
end)

-- =========================================================================
describe("S208 NB2 -- the cast plans", function()
    it("Warana: on the active unit when it can attack now; control: nothing to attack, no cast", function()
        board({ hand = { WARANA } })
        seat("player1", "normal")
        local s = castable("player1", "a", WARANA)
        assert.is_table(s, "castable with an enemy in reach")
        assert.are.equal("a", s.seeker_plan.picks[0])
        State.current_activation.ap = 0
        assert.is_nil(castable("player1", "a", WARANA), "no AP left to attack")
        State.current_activation.ap = 2
        State.units.e.position = { 0, 1, 30 }
        Engagement.update()
        assert.is_nil(castable("player1", "a", WARANA), "no attack now: the bonus would expire unused")
    end)

    it("Warana at Hard too; never at Easy", function()
        board({ hand = { WARANA } })
        seat("player1", "hard")
        assert.is_table(castable("player1", "a", WARANA))
        seat("player1", "easy")
        assert.is_nil(castable("player1", "a", WARANA))
    end)

    it("Break the Striga: X >= 1 against the enemy it can attack; the plan's value is X; control X = 0", function()
        board({ hand = { STRIGA }, blue_discard = { HEAL, UNMAKE, RAIDER } })
        seat("player1", "normal")
        local s = castable("player1", "a", STRIGA)
        assert.is_table(s)
        assert.are.equal(2, s.seeker_plan.value)
        assert.are.equal("a", s.seeker_plan.picks[0])
        State.players.player2.discard = { RAIDER }
        assert.is_nil(castable("player1", "a", STRIGA), "X = 0: no cast")
        State.players.player1.discard = { HEAL, HEAL }
        assert.is_nil(castable("player1", "a", STRIGA), "the caster's own pile is not X")
    end)

    it("Ritual: an attack now, or an enemy +2 SPD brings into reach; control: an enemy far beyond it", function()
        board({ hand = { RITUAL } })
        seat("player1", "normal")
        assert.is_table(castable("player1", "a", RITUAL), "attack now")
        -- 6" SPD, RNG 0: an enemy whose rim is 7" away is out of reach without the +2 and within it with it
        local per = Movement.to_inches(1)
        local gap = 7 + Movement.base_radius_of("a") + Movement.base_radius_of("e")
        State.units.e.position = { 0, 1, gap / per }
        Engagement.update()
        local s = castable("player1", "a", RITUAL)
        assert.is_table(s, "the +2 SPD reaches it")
        assert.is_truthy(s.seeker_plan.why:find("SPD", 1, true))
        State.current_activation.ap = 1
        assert.is_nil(castable("player1", "a", RITUAL), "1 AP: no move and attack")
        State.current_activation.ap = 2
        State.units.e.position = { 0, 1, (gap + 1.5) / per }
        assert.is_nil(castable("player1", "a", RITUAL), "beyond even 8 inches")
    end)

    for _, name in ipairs({ WARANA, STRIGA, RITUAL }) do
        it("fix round F4: " .. name .. " is never planned on a unit that already holds its bonus", function()
            board({ hand = { name }, blue_discard = { HEAL } })
            seat("player1", "normal")
            assert.is_table(Bot._M7.cast_plan("player1", "a", name), "control: the first cast is planned")
            assert.is_false(NartakSpells.bonus_held(name, "a"), "control: nothing held yet")
            -- the first cast's record (armed directly: a second channel needs Dual Spell or a copy; Ritual is a swift)
            local def = Spells.DEFINITIONS[name]
            Spells._resolvers[def.effect](def, { "a" }, "player1")
            assert.is_true(NartakSpells.bonus_held(name, "a"))
            assert.is_nil(Bot._M7.cast_plan("player1", "a", name), "a second cast adds nothing: no plan")
            assert.is_nil(castable("player1", "a", name), "and no cast")
            if name ~= RITUAL then
                -- a spent latch is no longer held: a second cast then arms the next attack
                for _, r in ipairs(State.activation_spell_effects) do
                    r.data.used = true
                end
                assert.is_false(NartakSpells.bonus_held(name, "a"), "spent: not held")
                assert.is_table(Bot._M7.cast_plan("player1", "a", name), "spent: a second cast is planned again")
            end
        end)
    end
end)

-- =========================================================================
describe("S208 NB3 -- Speak no Evil (the reaction policy)", function()
    ---Red's `card` activates; Blue, a driven bot seat at `level`, holds Speak no Evil and 10 echo and answers the
    ---enemy_activation_start window silently (Bot.reaction_choice). Returns whether it cast it.
    local function window(card, level, red_hand, red_echo)
        card_unit("act", "player1", { 0, 1, 0 }, card)
        card_unit("b", "player2", { 0, 1, 12 })
        State.players.player2.hand = { SPEAK }
        State.players.player2.echo = 10
        State.players.player1.hand = red_hand or {}
        State.players.player1.echo = red_echo or 0
        seat("player2", level or "normal")
        Bot._running = true
        local saved = SpellsSwift.bot_reaction_chooser
        SpellsSwift.bot_reaction_chooser = Bot.reaction_choice
        -- the production arm: a continuation (the sync arm's legacy guard opens no window without a resolver)
        local ok, err = pcall(function()
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            Engagement.update()
            Actions.begin_activation("act", function() end)
        end)
        Bot._running = nil
        SpellsSwift.bot_reaction_chooser = saved
        assert(ok, tostring(err))
        return #State.players.player2.hand == 0
    end

    it("an activating enemy with an AP skill (Spirit Shaman): cast, and the ban names it", function()
        assert.is_true(window(SHAMAN))
        assert.are.same({ unit_id = "act", by = "player2" }, Spells.spell_ban())
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("control: a Raider (no AP skill) and an empty hand: declined, no ban", function()
        assert.is_false(window(RAIDER))
        assert.is_nil(Spells.spell_ban())
    end)

    it("a Raider whose owner holds two cards and 2 echo: cast", function()
        assert.is_true(window(RAIDER, "normal", { HEAL, DROWN }, 2))
    end)

    it("Hard casts it too; Easy never", function()
        assert.is_true(window(SHAMAN, "hard"))
        State.init()
        EffectRegistry.reset()
        State.current_phase = "action"
        assert.is_false(window(SHAMAN, "easy"))
    end)

    it("the opponent's hand COUNT and echo, never its cards (hidden information)", function()
        card_unit("act", "player1", { 0, 1, 0 }, RAIDER)
        State.players.player1.hand = { HEAL, DROWN }
        State.players.player1.echo = 2
        assert.is_truthy(Bot.speak_no_evil_worth("player2", "act"))
        -- the same count of other cards: the same answer (the hand's contents are never read)
        State.players.player1.hand = { RAIDER, RAIDER }
        assert.is_truthy(Bot.speak_no_evil_worth("player2", "act"))
        State.players.player1.hand = { HEAL }
        assert.is_nil(Bot.speak_no_evil_worth("player2", "act"))
        State.players.player1.hand = { HEAL, DROWN }
        State.players.player1.echo = 1
        assert.is_nil(Bot.speak_no_evil_worth("player2", "act"), "too little echo to play a spell")
        State.players.player1.echo = 2
        State.players.player2.hand = { HEAL, DROWN }
        State.players.player2.echo = 2
        assert.is_truthy(Bot.speak_no_evil_worth("player2", "act"), "control: worth it against Red's unit")
        assert.is_nil(Bot.speak_no_evil_worth("player1", "act"), "never on its own unit")
    end)
end)

-- =========================================================================
describe("S208 NB4 -- under the ban, and Warana as Harvest fodder", function()
    it("the bot's own activation under the ban: no spell (control before), no skill", function()
        card_unit("a", "player1", { 0, 1, 0 }, SHAMAN)
        card_unit("e", "player2", { 0, 1, 1.5 })
        State.players.player1.hand = { HEAL }
        State.players.player1.echo = 10
        State.units.e.health = 5
        activate("a")
        seat("player1", "normal")
        card_unit("hurt", "player1", { -2, 1, 0 })
        State.units.hurt.health = 3
        assert.is_true(#Bot.castable_spells("player1", "a") > 0, "control: Healing Light on the hurt ally")
        State.current_activation.speak_no_evil = { unit_id = "a", by = "player2" }
        assert.are.same({}, Bot.castable_spells("player1", "a"))
        assert.are.same({}, APSkills.get_available_skills("a"))
    end)

    it("Warana is Harvest fodder when its own plan is not live; kept when it is", function()
        -- an own activation with nothing to attack: Healing Light cast, the Harvest offer of Warana is taken
        board({ hand = { HEAL, WARANA }, e_pos = { 0, 1, 30 } })
        card_unit("hurt", "player1", { -2, 1, 0 })
        State.units.hurt.health = 3
        seat("player1", "normal")
        Spells.play_spell("player1", HEAL, { "hurt" }, function() end)
        local d = State.pending_decision
        assert.are.equal("Harvest", d and d.context.source)
        local out = Bot._M5.optional_discard(d)
        assert.are.equal(WARANA, out[1] and out[1].value.card_name, "discard Warana: 2 echo off the cast")
        State.pending_decision = nil
        State._decision_queue = {}
        -- an enemy in reach: Warana's plan would cast it this activation -- kept (no answer: the generic decline)
        State.units.e.position = { 0, 1, 1.5 }
        Engagement.update()
        assert.is_table(Bot._M7.cast_plan("player1", "a", WARANA), "fixture: the plan is live")
        Spells.play_spell("player1", HEAL, { "hurt" }, function() end)
        local d2 = State.pending_decision
        assert.are.equal("Harvest", d2 and d2.context.source)
        local out2 = Bot._M5.optional_discard(d2)
        assert.is_nil(out2[1] and out2[1].value.card_name == WARANA or nil, "kept for its own cast")
    end)

    it("fix round F3: a hypothetical defender's profile reads Break's X from the other seat's discard", function()
        board({ blue_discard = { HEAL, DROWN, RAIDER } })
        local PP = Bot._PP
        local base = PP.hyp_profile("a", "melee", nil, false, 12, 12)
        Spells._resolvers["break_the_striga"](Spells.DEFINITIONS[STRIGA], { "a" })
        local armed = PP.hyp_profile("a", "melee", nil, false, 12, 12)
        assert.are.equal(base.dmg.hit + 2, armed.dmg.hit, "X = 2 (Blue's two spells; the unit card is no spell)")
        assert.are.equal(base.dmg.graze + 2, armed.dmg.graze)
        local a2 = PP.hyp_profile("a", "melee", nil, false, 12, 12)
        assert.are.equal(armed.dmg.hit, a2.dmg.hit, "a preview: the latch is not spent")
        State.players.player2.discard = {}
        local none = PP.hyp_profile("a", "melee", nil, false, 12, 12)
        assert.are.equal(base.dmg.hit, none.dmg.hit, "control: an empty pile, X = 0")
        State.players.player1.discard = { HEAL, HEAL }
        assert.are.equal(base.dmg.hit, PP.hyp_profile("a", "melee", nil, false, 12, 12).dmg.hit, "own pile is not X")
    end)
end)

-- =========================================================================
describe("S208 NB5 -- the agent view", function()
    local function view(pk)
        dofile("lua/agent_view.lua")
        AgentView.C.me = pk
    end

    it("Break the Striga's X against each enemy the active unit can attack (the cast step's note)", function()
        board({ hand = { STRIGA }, blue_discard = { HEAL, DROWN } })
        view("player1")
        local note = AgentView.striga_note("player1", "a")
        assert.is_truthy(note and note:find(AgentView.code("e") .. " X=2", 1, true), tostring(note))
        State.players.player1.hand = {}
        assert.is_nil(AgentView.striga_note("player1", "a"), "no Striga in hand: no note")
    end)

    it("fix round F4: the cast step's note names a unit already holding the bonus; control before", function()
        board({ hand = { WARANA, RITUAL } })
        view("player1")
        assert.is_nil(AgentView.held_notes("player1"), "control: nothing held")
        Spells._resolvers["warana"](Spells.DEFINITIONS[WARANA], { "a" }, "player1")
        local notes = AgentView.held_notes("player1")
        assert.are.equal(
            AgentView.code("a") .. " already has Warana's bonus: a second cast adds nothing",
            notes[WARANA]
        )
        assert.is_nil(notes[RITUAL], "another spell's bonus is not held")
        State.players.player1.hand = {}
        assert.is_nil(AgentView.held_notes("player1"), "no such card in hand: no note")
    end)

    it("fix round F1/F4: the action menu's description carries the held note and the ban", function()
        board({ hand = { WARANA } })
        view("player1")
        local function menu()
            State.pending_decision = nil
            State._decision_queue = {}
            local d
            State._on_pending_decision = function(x)
                d = d or x
            end
            REAL_PROMPT({ quiet_point_done = true })
            State._on_pending_decision = nil
            assert.are.equal("action_choose_action", d and d.type)
            return AgentView._l.describe({ pk = "player1", kind = "decision", decision = d })
        end
        local r0 = menu()
        assert.is_nil((r0.grant_notes or {})[WARANA], "control: nothing held")
        assert.is_nil(r0.speak_no_evil, "control: no ban")
        Spells._resolvers["warana"](Spells.DEFINITIONS[WARANA], { "a" }, "player1")
        local r1 = menu()
        assert.is_truthy(
            ((r1.grant_notes or {})[WARANA] or ""):find("already has Warana's bonus", 1, true),
            tostring((r1.grant_notes or {})[WARANA])
        )
        State.current_activation.speak_no_evil = { unit_id = "a", by = "player2" }
        local r2 = menu()
        assert.is_truthy((r2.speak_no_evil or ""):find("Speak no Evil", 1, true), tostring(r2.speak_no_evil))
    end)

    it("the ban: a note at the menu, and every spell row of either seat says why", function()
        board({ hand = { HEAL } })
        view("player1")
        assert.is_nil(AgentView.speak_no_evil_note())
        local v0 = AgentView._view(true)
        assert.is_nil(v0.me.hand[1].why, "control")
        State.current_activation.speak_no_evil = { unit_id = "a", by = "player2" }
        local note = AgentView.speak_no_evil_note()
        assert.is_truthy(note:find("Speak no Evil: spells cannot be played this activation", 1, true), note)
        assert.is_truthy(note:find(AgentView.code("a") .. " cannot use action abilities", 1, true), note)
        local v = AgentView._view(true)
        assert.are.equal("Speak no Evil: spells cannot be played this activation", v.me.hand[1].why)
        State.players.player2.hand = { DROWN }
        view("player2")
        local vb = AgentView._view(true)
        assert.are.equal("Speak no Evil: spells cannot be played this activation", vb.me.hand[1].why, "Blue too")
        assert.is_nil(vb.opp.hand, "hidden information: the opponent's hand is never in the view")
    end)
end)
