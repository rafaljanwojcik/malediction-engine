-- S205 -- the bot and the agent view with Helena, Bane of the Striga (Nar'Tak stage 8).
--
--   HB1  the tables: Bot.SKILL_KINDS (Demand Spell is an attack), Bot.SKILL_MODEL (melee; +level when the defender's
--        hand is empty, else half of it -- the defender may discard), PP.SKILL_TAGS (Demand Spell, Heavy).
--   HB2  the bot DEFENDING against Demand Spell (Bot.SPECIFIC.optional_discard): it discards its least valuable
--        spell when the 2 matter more -- they would defeat the unit, or the spell is dead or unaffordable -- else
--        declines; nothing to discard, declines.
--   HB3  Heavy in the bot's and the agent's predictions: an enemy Heavy unit is not pushed or pulled
--        (S3.forced_choice), not a Telekinesis deny target (P.plan_telekinesis), not shown pushed by Heartstab Blast
--        (AgentView area facts).
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local HELENA = "Helena, Bane of the Striga"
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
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
    State.bot_players = {}
    Bot._skill_plan = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S205 HB1 -- the bot's tables", function()
    it("Demand Spell is a melee attack skill: +2 against an empty hand, +1 against a hand", function()
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER)
        assert.are.equal("attack", Bot.SKILL_KINDS["Demand Spell"])
        local m = Bot.SKILL_MODEL["Demand Spell"]
        assert.is_table(m)
        assert.are.equal("melee", m.kind)
        State.players.player1.hand = {}
        assert.are.equal(2, m.extra_for("he", "en"))
        State.players.player1.hand = { FILLER }
        assert.are.equal(1, m.extra_for("he", "en"), "a hand (a spell or not: it is hidden) halves it")
        assert.is_nil(Bot.SKILL_KINDS["Heavy"], "Heavy is no AP skill")
    end)

    it("the attack profile reads the defender's hand", function()
        card_unit("he", "player2", { 0, 1, 0 }, HELENA)
        card_unit("en", "player1", { 2, 1, 0 }, RAIDER, 40)
        State.players.player1.hand = {}
        local plain = Bot.attack_profile("he", "en", "melee")
        Bot.eval_reset()
        local with = Bot.attack_profile("he", "en", "melee", "Demand Spell")
        assert.are.equal(plain.dmg.hit + 2, with.dmg.hit)
        assert.are.equal(plain.dmg.graze + 2, with.dmg.graze)
        Bot.eval_reset()
        State.players.player1.hand = { HEAL, FILLER }
        local half = Bot.attack_profile("he", "en", "melee", "Demand Spell")
        assert.are.equal(plain.dmg.hit + 1, half.dmg.hit)
    end)

    it("PP.SKILL_TAGS rows; Helena is classified with a job tag", function()
        local PP = Bot._PP
        assert.are.equal("brawler", PP.SKILL_TAGS["Demand Spell"])
        assert.are.equal("none", PP.SKILL_TAGS["Heavy"])
        assert.are.same({}, PP.unclassified(HELENA))
        assert.is_true(PP.has_job(PP.card_roles(HELENA)))
    end)
end)

-- ===========================================================================
describe("S205 HB2 -- the bot defending against Demand Spell", function()
    ---Red's Helena attacks Blue's Raider (`hp`), Blue holding `hand` with `echo`; the prompt as the engine raises it.
    local function demand(hand, echo, hp, damage)
        card_unit("he", "player1", { 0, 1, 0 }, HELENA)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER, hp)
        State.players.player2.hand = hand
        State.players.player2.echo = echo
        State.bot_players = { player2 = true }
        local got
        APSkills.demand_spell_ask(
            "he",
            "en",
            2,
            { result_type = "hit", die_value = 15, damage = damage or 5 },
            function(x)
                got = x
            end
        )
        return State.pending_decision, function()
            return got
        end
    end

    it("the 2 would defeat the unit: discard the least valuable spell", function()
        State.set_bot_driving(true)
        local d = demand({ HEAL, UNMAKE, FILLER }, 10, 6)
        assert.are.equal("optional_discard", d and d.type)
        local a = Bot.SPECIFIC.optional_discard(d)
        assert.are.same({ card_name = HEAL }, a[1] and a[1].value, "the cheaper live spell goes")
    end)

    it("control: survivable either way, live affordable spells: decline", function()
        State.set_bot_driving(true)
        local d = demand({ HEAL, UNMAKE, FILLER }, 10, 40)
        assert.are.same({}, Bot.SPECIFIC.optional_discard(d))
        assert.are.equal("decline", Bot.choose(d))
    end)

    it("control: the hit alone defeats the unit -- the 2 change nothing, decline", function()
        State.set_bot_driving(true)
        local d = demand({ HEAL }, 10, 4)
        assert.are.same({}, Bot.SPECIFIC.optional_discard(d))
    end)

    it("an unaffordable spell is worth less than 2 damage: discard it", function()
        State.set_bot_driving(true)
        local d = demand({ UNMAKE, FILLER }, 2, 40)
        local a = Bot.SPECIFIC.optional_discard(d)
        assert.are.same({ card_name = UNMAKE }, a[1] and a[1].value)
    end)

    it("a spell dead to the bot: discard it", function()
        State.set_bot_driving(true)
        local d = demand({ HEAL }, 10, 40)
        local saved = Bot.dead_for
        Bot.dead_for = function(_, name)
            return name == HEAL
        end
        local a = Bot.SPECIFIC.optional_discard(d)
        Bot.dead_for = saved
        assert.are.same({ card_name = HEAL }, a[1] and a[1].value)
    end)

    it("no spell to discard: decline", function()
        State.set_bot_driving(true)
        local d = demand({ FILLER }, 10, 6)
        assert.are.same({}, Bot.SPECIFIC.optional_discard(d))
        assert.are.equal("decline", Bot.choose(d))
    end)

    it("end to end at a driven bot seat: the answer resolves, 5 damage instead of 7", function()
        State.set_bot_driving(true)
        local d, got = demand({ HEAL }, 10, 6)
        State.resolve_decision(Bot.choose(d))
        assert.are.equal(0, got())
        assert.are.same({}, State.players.player2.hand)
    end)
end)

-- ===========================================================================
describe("S205 HB3 -- Heavy in the predictions", function()
    it("S3.forced_choice: never a push of an enemy Heavy unit (control: the same push of a Raider is read)", function()
        card_unit("mm", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        local S3 = Bot._M6S3
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "mm", target_id = "he", max_inches = 4 },
        }
        local saved = S3.value_at
        local asked = 0
        S3.value_at = function(...)
            asked = asked + 1
            return saved(...)
        end
        local n = S3.forced_choice(d, "push")
        S3.value_at = saved
        assert.are.equal(0, n)
        assert.are.equal(0, asked, "no stop is scored at all")
        card_unit("rd", "player2", { 0, 1, 1.6 }, RAIDER)
        d.context.target_id = "rd"
        asked = 0
        S3.value_at = function(...)
            asked = asked + 1
            return saved(...)
        end
        S3.forced_choice(d, "push")
        S3.value_at = saved
        assert.is_true(asked > 0, "control: a Raider's stops are scored")
    end)

    it("P.plan_telekinesis: an exhausted enemy Heavy claimant is not a deny target (control: a Raider is)", function()
        card_unit("cs", "player1", { -15, 1, -15 }, RAIDER)
        State.husks = { h1 = { position = { 6, 1, 6 }, active = true } }
        local saved = Endgame.can_claim_relic
        Endgame.can_claim_relic = function(eid)
            return { valid = State.units[eid] ~= nil and State.units[eid].owner == "player2" }
        end
        card_unit("he", "player2", { 6, 1, 4.5 }, HELENA)
        State.units.he.exhausted = true
        activate("cs")
        Bot.eval_reset()
        local plan = Bot._P.plan_telekinesis("player1", "cs")
        local pick = plan and plan.unit_pick
        State.units.he = nil
        card_unit("rd", "player2", { 6, 1, 4.5 }, RAIDER)
        State.units.rd.exhausted = true
        Bot.eval_reset()
        local plan2 = Bot._P.plan_telekinesis("player1", "cs")
        Endgame.can_claim_relic = saved
        assert.are_not.equal("he", pick)
        assert.are.equal("rd", plan2 and plan2.unit_pick)
    end)

    it("PP.deny_options: a Knockback unit's 'push' answer is never offered against a Heavy claimer", function()
        local PP = Bot._PP
        card_unit("mm", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        card_unit("rd", "player2", { 0, 1, 1.6 }, RAIDER, 40)
        State.husks = { h1 = { position = { 0, 1, 8 }, active = true } }
        local saved = PP.enemy_claims
        PP.enemy_claims = function()
            return { { uid = "he", hid = "h1", stake = 10 }, { uid = "rd", hid = "h1", stake = 10 } }
        end
        Engagement.update()
        Bot.eval_reset()
        local got = Bot._H.scope(function()
            return PP.deny_options("player1")
        end)
        PP.enemy_claims = saved
        local how = {}
        for _, e in ipairs(got) do
            for _, o in ipairs(e.options) do
                if o.uid == "mm" then
                    how[e.uid] = o.how
                end
            end
        end
        assert.are_not.equal("push", how.he, "Helena: " .. tostring(how.he))
        assert.are.equal("push", how.rd, "control: the Raider is pushed off")
    end)

    it("PP.plan_menu's deny block: a Knockback unit's attack is not lifted for pushing a Heavy blocker", function()
        local PP, H = Bot._PP, Bot._H
        local function run(tid)
            State.init()
            State.current_phase = "action"
            EffectRegistry.reset()
            Events.restore(PRISTINE_EVENTS)
            Engagement.reset()
            card_unit("a", "player1", { 0, 1, 0 }, "Cabra Mauler")
            card_unit(tid, "player2", { 1.6, 1, 0 }, tid == "he" and HELENA or RAIDER, 40)
            Bot.set_level("player1", "hard")
            activate("a")
            Bot.TUNE_OFF.player1 = {
                claim_tempo = true,
                king_play = true,
                race = true,
                round_plan = true,
                opp_answers = true,
                group_attack = true,
            }
            local s_bl, s_pk, s_dm = PP.blockers, PP.answer_p_kill, PP.deny_moves
            PP.blockers = function()
                return { [tid] = { stake = 10, kind = "claimer" } }
            end
            PP.answer_p_kill = function()
                return 0
            end
            PP.deny_moves = function()
                return {}
            end
            H.reset()
            Engagement.update()
            local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "a", ap = 2 } }
            local list = {
                { value = { action = "move", destination = { -3, 1, 0 } }, label = "move" },
                { value = { action = "attack", target_id = tid, attack_type = "melee" }, label = "attack" },
            }
            local out = H.scope(function()
                return PP.plan_menu(d, "player1", list)
            end)
            PP.blockers, PP.answer_p_kill, PP.deny_moves = s_bl, s_pk, s_dm
            Bot.TUNE_OFF.player1 = nil
            Bot.set_level("player1", nil)
            return out[1].label
        end
        assert.are.equal("attack", run("rd"), "control: the push of a Raider blocker is worth half its stake")
        assert.are.equal("move", run("he"))
    end)

    it("the agent's Heartstab Blast facts: an enemy Heavy unit takes the 3 and is shown not pushed", function()
        dofile("lua/agent_view.lua")
        card_unit("ally", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("he", "player2", { 1.6, 1, 0 }, HELENA)
        card_unit("rd", "player2", { 0, 1, 1.6 }, RAIDER, 40)
        local f = AgentView.area_facts("player1", "Heartstab Blast", "ally")
        local text = type(f) == "table" and f.text or tostring(f)
        local he = AgentView.code("he")
        local rd = AgentView.code("rd")
        local he_part = text:match(he .. "[^;)]*[^)]*%)") or ""
        assert.is_truthy(text:find("Heavy: not pushed", 1, true), text)
        assert.is_nil(he_part:find("pushed %d"), text)
        assert.is_truthy(text:find(rd, 1, true), text)
        assert.is_truthy(text:find('pushed 2"', 1, true), "control: the Raider is pushed: " .. text)
    end)
end)
