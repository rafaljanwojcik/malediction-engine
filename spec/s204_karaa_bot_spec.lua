-- S204 -- the bot with Ka'Raa, Eyes of Avakra (Nar'Tak stage 7).
--
--   KB1  the tables: Bot.SKILL_KINDS (Discharge Spell is an attack), Bot.SKILL_MODEL (+level on every class),
--        PP.SKILL_TAGS (Syphon, Discharge Spell); Ka'Raa is classified with a job tag.
--   KB2  Bot.discharge_fodder: the spell it would give up -- only one it cannot use now (dead, or unaffordable even
--        at the lowest price the seam would offer: Ka'Raa's own Syphon counts -- S204 fix round F5).
--   KB3  the menu: Discharge Spell is among the bot's answers only with such a spell; its spell pick is that card.
--   KB4  Syphon at a DRIVEN bot seat: its own channel cast is offered, and the bot discards when the discount is
--        needed (a No would cancel); an undriven seat is never offered.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local KARAA = "Ka'Raa, Eyes of Avakra"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel 2
local UNMAKE = "Unmake" -- channel 5
local FILLER = "Tarok Beast" -- a unit card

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

local function order_for(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
end

local function activate(uid)
    order_for(uid)
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function activate_door_driven(uid)
    order_for(uid)
    State.bot_players = { [State.units[uid].owner] = true }
    State.set_bot_driving(true)
    Phases._action_activate(State.units[uid].owner, uid)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    APSkills.reset()
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State._on_pending_decision = nil
    Bot._skill_plan = nil
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.bot_players = {}
    Bot._skill_plan = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

local function skill_answers(d, name)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" and v.skill_name == name then
            table.insert(out, a)
        end
    end
    return out
end

-- ===========================================================================
describe("S204 KB1 -- the bot's tables", function()
    it("Discharge Spell is an attack skill modelled at +level on every class", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        assert.are.equal("attack", Bot.SKILL_KINDS["Discharge Spell"])
        local m = Bot.SKILL_MODEL["Discharge Spell"]
        assert.is_table(m)
        assert.are.equal("any", m.kind)
        assert.are.equal(2, m.extra_for("kr"))
        assert.is_nil(Bot.SKILL_KINDS["Syphon"], "Syphon is no AP skill")
    end)

    it("the attack profile adds the 2 on a hit and a graze", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER)
        local plain = Bot.attack_profile("kr", "en", "melee")
        Bot.eval_reset()
        local with = Bot.attack_profile("kr", "en", "melee", "Discharge Spell")
        assert.are.equal(plain.dmg.hit + 2, with.dmg.hit)
        assert.are.equal(plain.dmg.graze + 2, with.dmg.graze)
    end)

    it("PP.SKILL_TAGS rows; Ka'Raa is classified with a job tag", function()
        local PP = Bot._PP
        assert.are.equal("caster", PP.SKILL_TAGS["Syphon"])
        assert.are.equal("none", PP.SKILL_TAGS["Discharge Spell"])
        assert.are.same({}, PP.unclassified(KARAA))
        local roles = PP.card_roles(KARAA)
        assert.is_true(PP.has_job(roles))
        assert.is_truthy(roles.caster)
    end)
end)

-- ===========================================================================
describe("S204 KB2 -- Bot.discharge_fodder", function()
    it(
        "(no Syphon unit active) an unaffordable spell is fodder; a live affordable one is not; no spell, none",
        function()
            State.players.player2.echo = 3
            State.players.player2.hand = { UNMAKE, FILLER }
            assert.are.equal(UNMAKE, Bot.discharge_fodder("player2"), "5 > 3 echo, nothing reduces it")
            State.players.player2.hand = { HEAL, FILLER }
            assert.is_nil(Bot.discharge_fodder("player2"), "Healing Light is affordable")
            State.players.player2.hand = { FILLER }
            assert.is_nil(Bot.discharge_fodder("player2"))
        end
    )

    it("S204 fix F5: during Ka'Raa's activation a spell her own Syphon brings within reach is NOT fodder", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        activate("kr")
        State.bot_players = { player2 = true }
        State.set_bot_driving(true)
        State.players.player2.echo = 3
        State.players.player2.hand = { UNMAKE, FILLER }
        assert.is_nil(Bot.discharge_fodder("player2"), "Unmake 5 - 2 (Syphon on the filler) = 3 <= 3")
        -- control: no other card to discard, so Syphon cannot help -- fodder
        State.players.player2.hand = { UNMAKE }
        assert.are.equal(UNMAKE, Bot.discharge_fodder("player2"))
        -- control: 2 echo, 5 - 2 = 3 > 2 -- fodder even with the filler
        State.players.player2.echo = 2
        State.players.player2.hand = { UNMAKE, FILLER }
        assert.are.equal(UNMAKE, Bot.discharge_fodder("player2"))
    end)

    it("a spell dead to the bot is fodder even when affordable", function()
        State.players.player2.echo = 10
        State.players.player2.hand = { HEAL }
        local saved = Bot.dead_for
        Bot.dead_for = function(_, name)
            return name == HEAL
        end
        local got = Bot.discharge_fodder("player2")
        Bot.dead_for = saved
        assert.are.equal(HEAL, got)
    end)
end)

-- ===========================================================================
describe("S204 KB3 -- the menu", function()
    it("with an unaffordable spell in hand: Discharge Spell is offered among the bot's answers", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER)
        State.players.player2.echo = 0
        State.players.player2.hand = { UNMAKE, FILLER }
        activate_door_driven("kr")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.is_true(#skill_answers(State.pending_decision, "Discharge Spell") > 0)
    end)

    it("control: with only an affordable live spell, it is not", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER)
        State.players.player2.echo = 10
        State.players.player2.hand = { HEAL, FILLER }
        activate_door_driven("kr")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, #skill_answers(State.pending_decision, "Discharge Spell"))
    end)

    it("the spell pick of its walk is the least valuable spell", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER)
        State.players.player2.echo = 2
        State.players.player2.hand = { HEAL, UNMAKE }
        activate("kr")
        Bot.choose({
            type = "action_select_spell_slot_mode",
            player_key = "player2",
            context = { card_name = "(sync)", options = { { value = "a" }, { value = "b" } } },
        })
        Bot._skill_plan = { pk = "player2", unit_id = "kr", skill_name = "Discharge Spell" }
        local d = {
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { card_name = "Discharge Spell", options = { { value = HEAL }, { value = UNMAKE } } },
        }
        assert.are.same({ card_name = UNMAKE }, Bot.choose(d), "Unmake (5) is unaffordable at 2 echo")
    end)
end)

-- ===========================================================================
describe("S204 KB4 -- Syphon at a bot seat", function()
    it("a DRIVEN bot's own channel cast is offered; a needed discount is taken (the least valuable card)", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("ally", "player2", { 0, 1, 3 }, RAIDER, 4)
        card_unit("far", "player1", { -20, 1, -20 }, RAIDER)
        activate("kr")
        State.players.player2.echo = 0
        State.players.player2.hand = { HEAL, FILLER }
        State.bot_players = { player2 = true }
        State.set_bot_driving(true)
        assert.is_true(Spells.can_play_spell("player2", HEAL).valid, "affordable through Syphon")
        local got = {}
        Spells.play_spell("player2", HEAL, { "ally" }, function(r)
            got[#got + 1] = r
        end)
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.is_true(d.context.cancel_on_no == true)
        Bot._resolve(Bot.choose(d))
        assert.is_true(got[1] and got[1].valid)
        assert.are.same({}, State.players.player2.hand)
        assert.are.equal(9, State.units.ally.health)
    end)

    it("the bot's pay route counts Syphon for the named spell", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        activate("kr")
        State.players.player2.echo = 0
        State.players.player2.hand = { HEAL, FILLER }
        State.bot_players = { player2 = true }
        State.set_bot_driving(true)
        assert.are.equal("catalyst", Bot._cast_route("player2", "kr", 2, 0, 0, HEAL))
        assert.is_nil(Bot._cast_route("player2", "kr", 2, 0, 0), "without the name, Catalyst only")
    end)

    it("an UNDRIVEN bot seat is never offered, and its affordability is not widened", function()
        card_unit("kr", "player2", { 0, 1, 0 }, KARAA)
        card_unit("ally", "player2", { 0, 1, 3 }, RAIDER, 4)
        activate("kr")
        State.players.player2.echo = 0
        State.players.player2.hand = { HEAL, FILLER }
        State.bot_players = { player2 = true }
        State.set_bot_driving(false)
        assert.is_false(Spells.can_play_spell("player2", HEAL).valid)
        assert.are.equal(2, Spells.catalyst_min_cost("player2", 2, HEAL))
    end)
end)
