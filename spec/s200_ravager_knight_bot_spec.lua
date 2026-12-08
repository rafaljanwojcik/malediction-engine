-- S200 -- the bot and the agent with Anga Ravager and Knight of the Takras (Nar'Tak stage 3).
--
--   K1  Fervor 1: the bot's model spends at most 1 (Bot.SKILL_MODEL.Fervor.extra_for), and its amount answer
--       picks inside the offered limit through the real slot walk.
--   K2  Stance: the bot answers the real prompt with the engine's default rule -- +Speed when no enemy is
--       attackable now but one comes into charge range with it, else +Accuracy.
--   K3  Relentless printed on a unit: the attack model does not reduce the Ravager's damage (Combat.is_relentless
--       -> has_skill), and Rend's bonus is modelled on the second hit.
--   K4  Bot.COPY_SKILLS["Relentless"] (a copier values it as a buff) and PP.SKILL_TAGS (Relentless, Stance).
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAVAGER = "Anga Ravager"
local KNIGHT = "Knight of the Takras"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6
local CORPSE = "Stitched Corpse" -- Resistance 1, DEF 8, HP 8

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

---The real door with the bot seat DRIVEN (so the prompt is raised for the bot to answer).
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

-- ===========================================================================
describe("S200 K1 -- Fervor 1 on the Knight", function()
    it("the model spends at most the level: 1 with plenty of echo (Siro's Fervor 2 still 2)", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("si", "player2", { 0, 1, 6 }, "Siro, Hand of Law")
        State.players.player2.echo = 10
        State.players.player2.hand = {}
        assert.are.equal(1, Bot.SKILL_MODEL.Fervor.extra_for("kn"))
        assert.are.equal(2, Bot.SKILL_MODEL.Fervor.extra_for("si"))
    end)

    it("the amount slot stops at 1, and the bot's amount answer is 1", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.echo = 10
        State.players.player2.hand = {}
        activate("kn")
        -- sync the bot's activation identity (S82 F-12) so the plan set next survives
        Bot.choose({
            type = "action_select_spell_slot_mode",
            player_key = "player2",
            context = { card_name = "(sync)", options = { { value = "a" }, { value = "b" } } },
        })
        Bot._skill_plan = { pk = "player2", unit_id = "kn", skill_name = "Fervor" }
        local slots = APSkills.skill_slots("kn", "Fervor")
        assert.is_table(slots, "Fervor walks slots")
        local amount = slots[2]
        assert.is_table(amount)
        local maxv = type(amount.max) == "function" and amount.max() or amount.max
        assert.are.equal(1, maxv, "the slot stops at the level")
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player2",
            context = { card_name = "Fervor", options = { { value = 1 } } },
        }
        assert.are.same({ card_name = 1 }, Bot.choose(d))
    end)
end)

-- ===========================================================================
describe("S200 K2 -- the bot answers Stance", function()
    it("an enemy it can attack now: +Accuracy", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player1", { 1.6, 1, 0 }, RAIDER)
        activate_door_driven("kn")
        assert.are.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        assert.are.equal("acc", Bot.choose(State.pending_decision))
    end)

    it("the nearest enemy just past charge range, inside it with +2 SPD: +Speed", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player1", { 14.5, 1, 0 }, RAIDER)
        activate_door_driven("kn")
        assert.are.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        assert.are.equal("spd", Bot.choose(State.pending_decision))
        -- and the answer applies through the real resolve
        Bot._resolve(Bot.choose(State.pending_decision))
        assert.are.equal(7, Combat.effective_stat("kn", "spd"))
    end)

    it("no enemy reachable even with +2 SPD: +Accuracy", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player1", { 40, 1, 0 }, RAIDER)
        activate_door_driven("kn")
        assert.are.equal("acc", Bot.choose(State.pending_decision))
    end)

    it("an UNDRIVEN bot seat is not asked: the same rule is applied without a prompt", function()
        card_unit("kn", "player2", { 0, 1, 0 }, KNIGHT)
        card_unit("en", "player1", { 14.5, 1, 0 }, RAIDER)
        order_for("kn")
        State.bot_players = { player2 = true }
        State.set_bot_driving(false)
        Phases._action_activate("player2", "kn")
        assert.are_not.equal("ability_choice", State.pending_decision and State.pending_decision.type)
        assert.are.equal(7, Combat.effective_stat("kn", "spd"))
    end)
end)

-- ===========================================================================
describe("S200 K3 -- the attack model with a printed Relentless and Rend 4", function()
    it("the Ravager's hit on a Resistance 1 Corpse is modelled at full POW (4, not 3)", function()
        card_unit("ra", "player2", { 0, 1, 0 }, RAVAGER)
        card_unit("co", "player1", { 1.6, 1, 0 }, CORPSE)
        assert.is_true(Combat.is_relentless("ra", "co"))
        local p = Bot.attack_profile("ra", "co", "melee")
        assert.is_table(p)
        assert.are.equal(4, p.dmg.hit)
        assert.are.equal(2, p.dmg.graze)
    end)

    -- S200 fix round (F1): Rend pays on the SECOND hit only, so the model adds it to the next swing only when
    -- exactly one melee hit on this enemy has been scored this activation.
    it("Rend 4 is modelled on the second hit only: after 0 hits no, after 1 yes, after 2 no", function()
        card_unit("ra", "player2", { 0, 1, 0 }, RAVAGER)
        card_unit("rd", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("ra")
        local hits = { [0] = 4, [1] = 8, [2] = 4 }
        for n = 0, 2 do
            State.current_activation.melee_hits.rd = n
            Bot.eval_reset()
            local p = Bot.attack_profile("ra", "rd", "melee")
            assert.are.equal(hits[n], p.dmg.hit, "after " .. n .. " hits")
        end
    end)

    it("control: a Raider (no Relentless) on the same Corpse is modelled at 3", function()
        card_unit("rd", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("co", "player1", { 1.6, 1, 0 }, CORPSE)
        local p = Bot.attack_profile("rd", "co", "melee")
        assert.are.equal(3, p.dmg.hit)
    end)
end)

-- ===========================================================================
describe("S200 K4 -- the copy value and the role tags", function()
    it("Relentless is worth a buff copy (3) to a unit without it, and 0 to the Ravager", function()
        card_unit("rd", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("ra", "player2", { 0, 1, 4 }, RAVAGER)
        assert.are.equal("buff", Bot.COPY_SKILLS["Relentless"])
        assert.are.equal(3, Bot._M5.copy_value("rd", "Relentless"))
        assert.are.equal(0, Bot._M5.copy_value("ra", "Relentless"), "it has it already")
    end)

    it("Stance is worth nothing to copy (a copy lands after the activation start)", function()
        card_unit("rd", "player2", { 0, 1, 0 }, RAIDER)
        assert.are.equal(0, Bot._M5.copy_value("rd", "Stance"))
    end)

    it("both units are classified, with a job tag; Ravager and Knight read brawler", function()
        local PP = Bot._PP
        assert.are.equal("none", PP.SKILL_TAGS["Relentless"])
        assert.are.equal("brawler", PP.SKILL_TAGS["Stance"])
        for _, name in ipairs({ RAVAGER, KNIGHT }) do
            assert.are.same({}, PP.unclassified(name), name)
            local roles = PP.card_roles(name)
            assert.is_true(PP.has_job(roles), name .. " has a job tag")
            assert.is_truthy(roles.brawler, name .. " is a brawler")
        end
    end)
end)
