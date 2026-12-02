-- S85 (Stage 3 milestone 3, stage 3): the bot reacts with swift spells.
--
-- Delegated rulings, as built and as revised by fix round 1 (the report
-- carries them in full):
--   BOT3-r  damage_about_to_be_dealt: a ward (Ward of Valcaris, Shield of
--           Andravos, Diehard, Resonant Guard) only when the hit, PROJECTED
--           through the pipeline (armed Frailty after prevention, the floor,
--           a possible Caldera's Fist +2), would defeat the bot's OWN unit and
--           the ward would save it; never on a target with a ward already
--           armed (a Diehard floor lasts the activation) -- a countered ward
--           armed nothing, so the chain re-check may try another.
--   BOT3-s  spell_play: a counter against an ENEMY spell costing >= 4 (the
--           printed cost, or the frame's charged cost -- an X spell). A plain
--           counter beats Reversion, then cheapest.
--   BOT3-t  Every other window declines.
--   BOT3-u  echo >= cost and Spells.can_play_spell valid; counters and
--           quiet-point casts also keep the M2 reserve.
--   BOT3-ctl-7  a lethal ward ignores the deploy reserve.
--   BOT3-ctl-8  a bot responder is never PROMPTED: the window asks
--           SpellsSwift.bot_reaction_chooser (Bot.reaction_choice) in the same
--           frame; nil / a fault / the driver off -> "not responded" at once.
--   BOT3-ctl-9  the Reactions toggle and its "could have played" notice are
--           for human seats only.
--   BOT3-v  The answer is `{ card_name }`; no physical capture; the cast plan
--           only for a card that walks slots.
--   BOT3-w  The quiet point, decided silently via
--           SpellsSwift.bot_proactive_chooser (Bot._proactive_hook): a kill
--           of a TRUE enemy (not the bot's own Entrapped unit) or a heal; the
--           plan is armed by the hook and dropped by its fin.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")
require("effects.pack_spells_a")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- unit, 12 HP
local CHEAP_UNIT = "Cursehost Boar" -- unit, 2 echo
local WARD = "Ward of Valcaris" -- 3 echo, prevent 5
local SHIELD = "Shield of Andravos" -- 4 echo, prevent 10
local DIEHARD = "Diehard" -- 3 echo, floor 1
local RESONANT = "Resonant Guard" -- 3 echo, prevent X (spells in discard), gain X
local RETRIBUTION = "Retribution"
local NEUTRALIZE = "Neutralizing Ward" -- 3 echo, counters a channel
local RUNEFOLD = "Runefold Ward" -- 4 echo, counters any spell
local REVERSION = "Reversion" -- 3 echo, counters, the card returns to its owner
local UNMAKE = "Unmake" -- channel, 5 echo, any_unit, 10 damage
local DISCHARGE = "Liastrum Discharge" -- channel, 3 echo, enemies
local OUTBURST = "Brutal Outburst" -- proactive swift, 2 echo, any_unit, 2 damage
local DROWN = "Drown in Oblivion" -- proactive swift (any_time)
local CARCASS = "Consume Carcass" -- quickened channel, heal 3

local said
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

---Activate a player1 (HUMAN) unit -- the bot reacts on the other seat's turn.
local function activate_human(uid)
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function has(list, name)
    for _, c in ipairs(list or {}) do
        if c == name then
            return true
        end
    end
    return false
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

---A synthetic swift_reaction has no OPEN window, so the engine's cast check
---refuses every reaction-only card; these policy examples stub it valid so the
---decline they assert is the POLICY's.
local function cast_check_valid()
    stub(Spells, "can_play_spell", function()
        return { valid = true }
    end)
end

local function ptype()
    return State.pending_decision and State.pending_decision.type
end

---A board: the human's actor far away, the bot's unit `mine`.
local function board(mine_hp)
    card_unit("actor", "player1", { 20, 1, 20 }, RAIDER)
    card_unit("mine", "player2", { -20, 1, -20 }, RAIDER, mine_hp)
    activate_human("actor")
end

---Damage the bot's unit through the async pipeline (the window prompts).
local function hit(target, amount)
    local done = { n = 0 }
    Combat.apply_damage(target, amount, { source = "attack", source_unit_id = "actor" }, function()
        done.n = done.n + 1
    end)
    return done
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
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

---S85 fix round 1 (BOT3-ctl-8): every silent ask the window makes of the bot,
---in order, as { window, name } ("<nil>" for a decline).
local asked

local function watch()
    asked = {}
    stub(SpellsSwift, "bot_reaction_chooser", function(pk, ctx)
        local name = Bot.reaction_choice(pk, ctx)
        table.insert(asked, { window = ctx.window_type, name = name or "<nil>" })
        return name
    end)
end

---The bot's verdict for a synthetic window (policy only). A synthetic window
---is not OPEN, so the engine's cast check (which refuses a reaction-only card
---outside its window) is answered valid for the duration of the call; the
---real-window examples cover the check itself.
local function verdict(window, tctx, avail)
    local real = Spells.can_play_spell
    Spells.can_play_spell = function()
        return { valid = true }
    end
    local ok, a = pcall(function()
        return Bot.reaction_answers({
            type = "swift_reaction",
            player_key = "player2",
            context = { window_type = window, trigger_context = tctx, available_swifts = avail },
        })[1]
    end)
    Spells.can_play_spell = real
    assert(ok, a)
    return a and a.value.card_name or "<nil>"
end

local function names()
    local out = {}
    for _, a in ipairs(asked) do
        table.insert(out, a.name)
    end
    return out
end

-- =========================================================================
describe("S85 BOT3-r -- the damage window: a ward only against a lethal hit it saves (silent)", function()
    before_each(function()
        Bot._running = true
        watch()
    end)

    it("Ward of Valcaris: a lethal hit plays it (6 into 4 -> 1 lands); no prompt; caller released once", function()
        board(4)
        State.players.player2.hand = { WARD }
        local done = hit("mine", 6)
        assert.is_nil(ptype(), "no bot prompt, no thinking paint")
        assert.are.equal(1, done.n, "delivered in the same frame")
        assert.are.same({ WARD }, names())
        assert.are.equal(3, State.units.mine.health)
        assert.are.equal(17, State.players.player2.echo)
        assert.is_false(has(State.players.player2.hand, WARD))
        assert.is_true(has(State.players.player2.discard, WARD))
    end)

    it("Ward of Valcaris: a NON-lethal hit declines silently (6 into 12); nothing spent", function()
        board(12)
        State.players.player2.hand = { WARD }
        local done = hit("mine", 6)
        assert.is_nil(ptype())
        assert.are.equal(1, done.n)
        assert.are.same({ "<nil>" }, names())
        assert.are.equal(6, State.units.mine.health)
        assert.are.equal(20, State.players.player2.echo)
        assert.is_true(has(State.players.player2.hand, WARD))
    end)

    it("lethal boundary: 5 into 6 declines, 6 into 6 wards", function()
        board(6)
        State.players.player2.hand = { WARD, WARD }
        hit("mine", 5)
        assert.are.equal(1, State.units.mine.health)
        State.units.mine.health = 6
        hit("mine", 6)
        -- (the chain re-check after the Ward sees it armed: the last nil)
        assert.are.same({ "<nil>", WARD, "<nil>" }, names())
        assert.are.equal(5, State.units.mine.health)
    end)

    it("the save boundary: Ward (5) against 9 into 4 cannot save (4 lands) -> declines; 8 into 4 wards", function()
        board(4)
        State.players.player2.hand = { WARD }
        assert.are.equal(
            "<nil>",
            verdict("damage_about_to_be_dealt", { target_id = "mine", amount = 9, source = "attack" }, { WARD })
        )
        hit("mine", 8)
        assert.are.same({ WARD }, names())
        assert.are.equal(1, State.units.mine.health)
    end)

    it("Shield of Andravos: lethal 12 into 8 -> 2 lands; non-lethal 3 into 8 declines", function()
        board(8)
        State.players.player2.hand = { SHIELD, SHIELD }
        hit("mine", 12)
        assert.are.equal(6, State.units.mine.health)
        assert.are.equal(16, State.players.player2.echo)
        hit("mine", 3)
        assert.are.same({ SHIELD, "<nil>", "<nil>" }, names())
        assert.are.equal(3, State.units.mine.health)
    end)

    it("Diehard: lethal 20 into 4 -> the unit stays at 1; non-lethal 4 into 10 declines", function()
        board(4)
        State.players.player2.hand = { DIEHARD }
        hit("mine", 20)
        assert.are.equal(1, State.units.mine.health)
        State.units.mine.health = 10
        State.activation_spell_effects = {}
        assert.are.equal(
            "<nil>",
            verdict("damage_about_to_be_dealt", { target_id = "mine", amount = 4, source = "attack" }, { DIEHARD })
        )
    end)

    it("Resonant Guard: 3 spells in the discard save 6 into 4 (3 land) and gain 3 echo; 0 spells declines", function()
        board(4)
        State.players.player2.hand = { RESONANT }
        State.players.player2.discard = {}
        assert.are.equal(
            "<nil>",
            verdict("damage_about_to_be_dealt", { target_id = "mine", amount = 6, source = "attack" }, { RESONANT })
        )
        State.players.player2.discard = { DISCHARGE, UNMAKE, WARD }
        hit("mine", 6)
        assert.are.same({ RESONANT }, names())
        assert.are.equal(1, State.units.mine.health)
        assert.are.equal(20 - 3 + 3, State.players.player2.echo)
    end)

    it("a ward that cannot save the unit is not played (10 into 2, Ward prevents 5)", function()
        board(2)
        State.players.player2.hand = { WARD }
        hit("mine", 10)
        assert.are.same({ "<nil>" }, names())
        assert.is_true(has(State.players.player2.hand, WARD))
    end)

    it("the cheapest SAVING ward: Diehard over a Ward that cannot save; Ward over Shield when both save", function()
        board(2)
        State.players.player2.hand = { WARD, SHIELD, DIEHARD }
        local tctx = { target_id = "mine", amount = 10, source = "attack" }
        assert.are.equal(DIEHARD, verdict("damage_about_to_be_dealt", tctx, { WARD, SHIELD, DIEHARD }))
        State.units.mine.health = 4
        tctx.amount = 6
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { SHIELD, WARD }))
    end)

    it("one ward per hit: the chain re-check sees the armed Ward and declines", function()
        board(4)
        State.players.player2.hand = { WARD, WARD }
        local done = hit("mine", 6)
        assert.are.same({ WARD, "<nil>" }, names())
        assert.are.equal(17, State.players.player2.echo, "ONE ward paid for")
        assert.are.equal(1, count(State.players.player2.hand, WARD))
        assert.are.equal(3, State.units.mine.health)
        assert.are.equal(1, done.n)
        assert.is_nil(ptype())
    end)

    it("a SPENT ward is not 'armed': the next lethal hit is warded again", function()
        board(4)
        State.players.player2.hand = { WARD, WARD }
        hit("mine", 6) -- 1 lands: 3 left, the Ward's record is spent
        hit("mine", 5) -- lethal again
        assert.are.same({ WARD, "<nil>", WARD }, names())
        assert.are.equal(3, State.units.mine.health)
        assert.are.equal(14, State.players.player2.echo)
    end)

    it("P1: Diehard holds all activation -- a 2nd hit on the floored unit plays nothing", function()
        board(4)
        State.players.player2.hand = { DIEHARD, WARD }
        hit("mine", 20)
        assert.are.equal(1, State.units.mine.health)
        local echo = State.players.player2.echo
        hit("mine", 3)
        assert.are.equal("<nil>", asked[#asked].name)
        assert.are.equal(1, State.units.mine.health, "the floor held")
        assert.are.equal(echo, State.players.player2.echo)
        assert.is_true(has(State.players.player2.hand, WARD))
    end)

    it("P3: the human counters the bot's Diehard -> the re-check plays the Ward (nothing was armed)", function()
        board(4)
        State.players.player2.hand = { WARD, DIEHARD }
        State.players.player1.hand = { RUNEFOLD }
        local done = hit("mine", 6)
        -- Diehard (3, by name) was played; the human is asked to counter it.
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RUNEFOLD })
        assert.are.same({ DIEHARD, WARD }, { asked[1].name, asked[2].name })
        assert.are.equal(3, State.units.mine.health, "the Ward saved it")
        assert.are.equal(1, done.n)
    end)

    it("Frailty (Writhing Pain +2) makes 4 into 5 lethal -> the Ward is played", function()
        board(5)
        State.players.player2.hand = { WARD }
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 2 })
        hit("mine", 4)
        assert.are.same({ WARD }, names())
        assert.are.equal(5, State.units.mine.health, "prevented to 0: Frailty adds nothing")
    end)

    it("Frailty in the save test: 8 into 4 with +2 -- Ward leaves 3+2=5 -> cannot save; Shield can", function()
        board(4)
        State.players.player2.hand = { WARD, SHIELD }
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 2 })
        local tctx = { target_id = "mine", amount = 8, source = "attack" }
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }))
        assert.are.equal(SHIELD, verdict("damage_about_to_be_dealt", tctx, { WARD, SHIELD }))
    end)

    it("Frailty adds nothing to a hit prevented to 0: Ward saves 4 into 2 with +2 armed", function()
        board(2)
        State.players.player2.hand = { WARD }
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 2 })
        local tctx = { target_id = "mine", amount = 4, source = "attack" }
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
    end)

    it("Caldera's Fist (+2 on attack): 3 into 4 is lethal when the attacker can pay an item", function()
        board(4)
        State.players.player2.hand = { WARD }
        local tctx = { target_id = "mine", amount = 3, source = "attack", source_unit_id = "actor" }
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }), "no legacy: not lethal")
        Legacies._register_calderas_fist("player1")
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }), "no item to destroy")
        State.units.actor.attachments = { "Amulet of Vigor" }
        assert.are.equal("attachment", CARD_DB["Amulet of Vigor"].card_type, "fixture drift")
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
        tctx.source = "spell"
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }), "only on attack")
    end)

    it("an opponent's unit flipped under the bot's Entrap is never warded", function()
        board(12)
        State.units.actor.health = 4
        State.units.actor.owner = "player2"
        State.units.actor._entrapped_true_owner = "player1"
        cast_check_valid()
        State.players.player2.hand = { WARD }
        local tctx = { target_id = "actor", amount = 6, source = "attack" }
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", tctx, { WARD }))
        State.units.mine.health = 4
        tctx.target_id = "mine"
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", tctx, { WARD }))
    end)
end)

-- =========================================================================
describe("S85 BOT3-s -- spell_play: a counter only against a spell costing 4 or more (silent)", function()
    before_each(function()
        Bot._running = true
        watch()
    end)

    it("the human's Unmake (5) on the bot's unit is countered by Neutralizing Ward", function()
        board(12)
        State.players.player2.hand = { NEUTRALIZE }
        State.players.player1.hand = { UNMAKE }
        local result = nil
        Spells.play_spell("player1", UNMAKE, { "mine" }, function(r)
            result = r
        end)
        assert.are.same({ NEUTRALIZE }, names())
        assert.are.equal("spell_play", asked[1].window)
        assert.are.equal(12, State.units.mine.health, "the 10 damage never landed")
        assert.are.equal(17, State.players.player2.echo)
        assert.is_false(has(State.players.player2.hand, NEUTRALIZE))
        assert.is_not_nil(result)
    end)

    it("cost exactly 4 (Unstoppable Rush) is countered", function()
        board(12)
        assert.are.equal(4, CARD_DB["Unstoppable Rush"].echo_cost, "fixture drift")
        State.players.player2.hand = { NEUTRALIZE }
        State.players.player1.hand = { "Unstoppable Rush" }
        Spells.play_spell("player1", "Unstoppable Rush", { "actor" }, function() end)
        assert.are.same({ NEUTRALIZE }, names())
        assert.are.equal(17, State.players.player2.echo)
    end)

    it("cost 3 (Liastrum Discharge) is NOT countered; its damage lands", function()
        board(12)
        State.players.player2.hand = { NEUTRALIZE }
        State.players.player1.hand = { DISCHARGE }
        Spells.play_spell("player1", DISCHARGE, { "mine" }, function() end)
        assert.are.same({ "<nil>" }, names())
        assert.is_true(State.units.mine.health < 12, "the 3-cost spell resolved")
        assert.is_true(has(State.players.player2.hand, NEUTRALIZE))
    end)

    local function decimation(x)
        local def = Spells.DEFINITIONS["Liastrum Decimation"]
        assert.is_truthy(def, "effects.pack_spells_a loaded")
        assert.are.equal(0, Spells.printed_cost("Liastrum Decimation"), "the printed X reads 0")
        State.players.player1.hand = { "Liastrum Decimation" }
        local targets = {}
        targets[def.x_index or 1] = x
        if (def.x_index or 1) ~= 1 then
            targets[1] = "mine"
        else
            targets[2] = "mine"
        end
        Spells.play_spell("player1", "Liastrum Decimation", targets, function() end)
    end

    it("an X spell is priced from its frame: Liastrum Decimation X=6 is countered", function()
        board(12)
        State.players.player2.hand = { NEUTRALIZE }
        decimation(6)
        assert.are.same({ NEUTRALIZE }, names())
    end)

    it("an X spell is priced from its frame: Liastrum Decimation X=2 is not", function()
        board(12)
        State.players.player2.hand = { NEUTRALIZE }
        decimation(2)
        assert.are.same({ "<nil>" }, names())
    end)

    it("a nested counter-counter: the human counters the bot's Runefold, the bot answers with Reversion", function()
        board(12)
        State.players.player2.hand = { RUNEFOLD, REVERSION }
        State.players.player1.hand = { UNMAKE, RUNEFOLD }
        Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
        -- The bot countered with Runefold (a plain counter beats Reversion);
        -- the HUMAN is now asked about the bot's Runefold.
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RUNEFOLD })
        assert.are.same({ RUNEFOLD, REVERSION }, { asked[1].name, asked[2].name })
        assert.are.equal(12, State.units.mine.health, "Unmake stayed countered")
        assert.are.equal(20 - 4 - 3, State.players.player2.echo)
    end)

    it("a copy already IN FLIGHT (its frame on the stack, still listed in hand) is not offered again", function()
        board(12)
        State.players.player2.hand = { RUNEFOLD }
        local tctx = { player_key = "player1", card_name = RUNEFOLD, card_type = "swift" }
        assert.are.equal(RUNEFOLD, verdict("spell_play", tctx, { RUNEFOLD }))
        ResolutionStack.push({ type = "swift", source_id = RUNEFOLD, context = { player_key = "player2", cost = 4 } })
        assert.are.equal("<nil>", verdict("spell_play", tctx, { RUNEFOLD }))
        State.players.player2.hand = { RUNEFOLD, RUNEFOLD }
        assert.are.equal(RUNEFOLD, verdict("spell_play", tctx, { RUNEFOLD }), "a second copy is free")
        ResolutionStack.pop()
    end)

    it("ranking: a plain counter beats Reversion; Runefold when it is the only plain counter", function()
        board(12)
        cast_check_valid()
        State.players.player2.hand = { REVERSION, NEUTRALIZE, RUNEFOLD }
        local tctx = { player_key = "player1", card_name = UNMAKE, card_type = "channel" }
        assert.are.equal(NEUTRALIZE, verdict("spell_play", tctx, { REVERSION, NEUTRALIZE, RUNEFOLD }))
        assert.are.equal(RUNEFOLD, verdict("spell_play", tctx, { REVERSION, RUNEFOLD }))
        assert.are.equal(REVERSION, verdict("spell_play", tctx, { REVERSION }))
        tctx.card_name = DISCHARGE
        assert.are.equal("<nil>", verdict("spell_play", tctx, { REVERSION }))
    end)

    it("the bot's OWN spell is never countered", function()
        board(12)
        cast_check_valid()
        State.players.player2.hand = { NEUTRALIZE }
        local tctx = { player_key = "player2", card_name = UNMAKE, card_type = "channel" }
        assert.are.equal("<nil>", verdict("spell_play", tctx, { NEUTRALIZE }))
        tctx.player_key = "player1"
        assert.are.equal(NEUTRALIZE, verdict("spell_play", tctx, { NEUTRALIZE }))
    end)

    it("counters keep the echo reserve (BOT3-ctl-7 exempts only lethal wards)", function()
        board(12)
        cast_check_valid()
        State.players.player2.hand = { NEUTRALIZE, CHEAP_UNIT }
        State.players.player2.echo = 4
        local tctx = { player_key = "player1", card_name = UNMAKE, card_type = "channel" }
        assert.are.equal("<nil>", verdict("spell_play", tctx, { NEUTRALIZE }))
        State.players.player2.echo = 5
        assert.are.equal(NEUTRALIZE, verdict("spell_play", tctx, { NEUTRALIZE }))
    end)
end)

-- =========================================================================
describe("S85 BOT3-t / BOT3-u / BOT3-ctl-7 -- other windows decline; affordability", function()
    before_each(function()
        Bot._running = true
        watch()
    end)

    it("routing: a counter offered outside spell_play, with a real enemy context, is declined", function()
        board(4)
        cast_check_valid()
        State.players.player2.hand = { NEUTRALIZE, RETRIBUTION, WARD }
        local enemy = { player_key = "player1", card_name = UNMAKE, target_id = "mine", amount = 6, actor_id = "actor" }
        for _, w in ipairs({ "attack_declared", "action_resolved", "enemy_activation_start", "hit_scored" }) do
            assert.are.equal("<nil>", verdict(w, enemy, { NEUTRALIZE, WARD }), w)
        end
        -- Retribution in a lethal damage window is not a ward.
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", enemy, { RETRIBUTION }))
        -- Positive controls: the same context routed to its own windows.
        assert.are.equal(NEUTRALIZE, verdict("spell_play", enemy, { NEUTRALIZE }))
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", enemy, { WARD }))
    end)

    it("BOT3-ctl-7: a lethal ward ignores the deploy reserve (3 echo, Ward 3, a 2-cost unit in hand)", function()
        board(4)
        State.players.player2.hand = { WARD, CHEAP_UNIT }
        State.players.player2.echo = 3
        hit("mine", 6)
        assert.are.same({ WARD }, names())
        assert.are.equal(0, State.players.player2.echo)
        assert.are.equal(3, State.units.mine.health)
    end)

    it("the ward still needs the echo itself (2 echo, Ward 3): declined", function()
        board(4)
        State.players.player2.hand = { WARD }
        State.players.player2.echo = 2
        hit("mine", 6)
        -- Not even offered by the engine's scan (echo < cost), or declined.
        assert.is_true(#asked == 0 or asked[1].name == "<nil>")
        assert.is_true(State.units.mine == nil or State.units.mine.health <= 0, "the unit fell")
    end)

    it("a card Spells.can_play_spell refuses is not answered (outside the action phase)", function()
        board(4)
        State.players.player2.hand = { WARD }
        local seen = nil
        stub(SpellsSwift, "bot_reaction_chooser", function(pk, ctx)
            State.current_phase = "end"
            local off = Bot.reaction_choice(pk, ctx)
            State.current_phase = "action"
            seen = { off = off or "<nil>", on = verdict(ctx.window_type, ctx.trigger_context, ctx.available_swifts) }
            return nil
        end)
        hit("mine", 6)
        assert.are.same({ off = "<nil>", on = WARD }, seen)
    end)
end)

-- =========================================================================
describe("S85 BOT3-ctl-8 -- the silent reaction branch of the one shared raise", function()
    it("a human seat is unchanged: damage and spell_play windows still PROMPT, the hook is never asked", function()
        State.bot_players = {}
        local hooked = 0
        stub(SpellsSwift, "bot_reaction_chooser", function()
            hooked = hooked + 1
            return WARD
        end)
        board(4)
        State.players.player2.hand = { WARD, NEUTRALIZE }
        local done = hit("mine", 6)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal("damage_about_to_be_dealt", State.pending_decision.context.window_type)
        assert.are.equal(0, done.n)
        State.resolve_decision({ card_name = WARD })
        assert.are.equal(1, done.n)
        assert.are.equal(3, State.units.mine.health)
        State.players.player1.hand = { UNMAKE }
        Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("spell_play", State.pending_decision.context.window_type)
        State.resolve_decision(nil)
        assert.are.equal(0, hooked)
    end)

    it("a hook that throws is a silent decline: no prompt, the caller released once, no line", function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", function()
            error("boom")
        end)
        board(4)
        State.players.player2.hand = { WARD }
        local before = #said
        local done = hit("mine", 6)
        assert.is_nil(ptype())
        assert.are.equal(1, done.n)
        assert.are.equal(before, #said)
        assert.is_true(State.units.mine == nil or State.units.mine.health <= 0, "no ward: the hit landed")
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("an unoffered name from the hook is refused by the window's own screen", function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", function()
            return SHIELD
        end)
        board(4)
        State.players.player2.hand = { WARD }
        local done = hit("mine", 6)
        assert.are.equal(1, done.n)
        assert.are.equal(20, State.players.player2.echo)
        assert.is_true(has(State.players.player2.hand, WARD))
    end)

    it("a throw inside the answer releases the caller (responded) exactly once", function()
        Bot._running = true
        watch()
        stub(SpellsSwift, "_swift_resolvers", SpellsSwift._swift_resolvers)
        local orig = SpellsSwift._swift_resolvers["prevent_damage"]
        SpellsSwift._swift_resolvers["prevent_damage"] = function()
            error("resolver boom")
        end
        board(4)
        State.players.player2.hand = { WARD }
        local ok, done = pcall(hit, "mine", 6)
        SpellsSwift._swift_resolvers["prevent_damage"] = orig
        assert.is_true(ok)
        assert.are.equal(1, done.n)
        assert.is_nil(ptype())
    end)

    it("a throw OUTSIDE the answer's own pcall still releases the caller once (the outer recovery)", function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", function()
            return SHIELD -- not offered: the screen's chat line ...
        end)
        stub(_G, "printToAll", function()
            error("chat boom") -- ... throws, above the answer's inner pcall
        end)
        board(4)
        State.players.player2.hand = { WARD }
        local ok, done = pcall(hit, "mine", 6)
        assert.is_true(ok, "nothing escaped the window")
        assert.are.equal(1, done.n)
        assert.is_nil(ptype())
    end)

    it("the driver off: the bot seat declines silently (no prompt nobody would answer)", function()
        Bot._running = false
        board(4)
        State.players.player2.hand = { WARD }
        local done = hit("mine", 6)
        assert.is_nil(ptype())
        assert.are.equal(1, done.n)
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("no hook (partial load): the prompt is raised as before and Bot.SPECIFIC answers it", function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", nil)
        board(4)
        State.players.player2.hand = { WARD }
        local done = hit("mine", 6)
        local d = State.pending_decision
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player2", d.player_key)
        assert.are.same({ card_name = WARD }, Bot.choose(d))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(3, State.units.mine.health)
        assert.are.equal(1, done.n)
    end)

    it("the hooks are registered by bot.lua", function()
        assert.is_function(Bot.reaction_choice)
        assert.are.equal(Bot.reaction_choice, SpellsSwift.bot_reaction_chooser)
        assert.are.equal(Bot._proactive_hook, SpellsSwift.bot_proactive_chooser)
    end)
end)

-- =========================================================================
describe("S85 BOT3-ctl-9 -- the Reactions toggle is a human preference", function()
    it("hot seat, toggled OFF from Red: the bot still wards and no line names Blue's hand", function()
        Bot._running = true
        watch()
        State.hot_seat = true
        board(4)
        State.players.player2.hand = { WARD }
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        local whispers = {}
        stub(Bridge, "whisper", function(pk, msg)
            table.insert(whispers, pk .. ": " .. tostring(msg))
        end)
        stub(UI, "setAttribute", function() end)
        onSwiftPromptsToggle({ color = "Red" })
        assert.is_false(State.swift_prompts_on("player2"), "the hot-seat toggle carried Blue")
        whispers = {}
        hit("mine", 6)
        assert.are.same({ WARD }, names())
        assert.are.equal(3, State.units.mine.health)
        for _, w in ipairs(whispers) do
            assert.is_nil(w:find(WARD, 1, true), "leaked: " .. w)
        end
        for _, s in ipairs(said) do
            assert.is_nil(s:find(WARD, 1, true), "leaked: " .. s)
        end
    end)

    it("a bot seat's 'could have played' notice is never sent, even when it declines", function()
        Bot._running = true
        board(12)
        State.players.player2.hand = { WARD }
        State.players.player2.swift_prompts = false
        local whispers = {}
        stub(Bridge, "whisper", function(pk, msg)
            table.insert(whispers, pk .. ": " .. tostring(msg))
        end)
        hit("mine", 6)
        assert.are.same({}, whispers)
    end)

    it("a HUMAN seat with prompts off still gets its notice (unchanged)", function()
        State.bot_players = {}
        board(4)
        State.players.player2.hand = { WARD }
        State.players.player2.swift_prompts = false
        local whispers = {}
        stub(Bridge, "whisper", function(pk, msg)
            table.insert(whispers, pk .. ": " .. tostring(msg))
        end)
        hit("mine", 6)
        assert.are.equal(1, #whispers)
        assert.is_truthy(whispers[1]:find("player2: Reaction prompts are OFF", 1, true))
    end)

    it("the quiet point: a bot seat with prompts off still casts its kill", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        State.players.player2.swift_prompts = false
        Phases._prompt_action()
        assert.are.equal("action_select_spell_target", ptype())
        assert.are.equal("player2", State.pending_decision.player_key)
    end)
end)

-- =========================================================================
describe("S85 BOT3-v -- the answer shape, the physical card and the F-7 plan", function()
    it("the ward answer captures no physical drop and leaves an own cast's plan alone", function()
        Bot._running = true
        board(4)
        State.players.player2.hand = { WARD }
        local captured = 0
        stub(Bridge, "capture_spell_drop", function()
            captured = captured + 1
        end)
        Bridge._pending_spell_drop = { guid = "human-card", player_key = "player1", card_name = UNMAKE }
        local plan = { pk = "player2", card_name = DISCHARGE }
        Bot._cast_plan = plan
        hit("mine", 6)
        assert.are.equal(3, State.units.mine.health, "the ward resolved")
        assert.are.equal(0, captured)
        assert.are.equal("human-card", Bridge._pending_spell_drop.guid, "the interrupted caster's drop is intact")
        assert.are.equal(plan, Bot._cast_plan)
        Bridge._pending_spell_drop = nil
    end)

    it("a reaction that WILL walk slots arms the cast plan, so F-7 lets its slots through", function()
        board(4)
        local d = {
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "enemy_defeated",
                trigger_context = { owner = "player1" },
                available_swifts = { "Back for More" },
            },
        }
        Bot._reaction_answer(d, "Back for More").before()
        assert.are.equal("Back for More", Bot._cast_plan.card_name)
        assert.are.equal("player2", Bot._cast_plan.pk)
        local slot = {
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { card_name = "Back for More", options = { { value = "X", label = "X" } } },
        }
        assert.are.same({ card_name = "X" }, Bot.choose(slot))
    end)
end)

-- =========================================================================
describe("S85 BOT3-w -- the quiet-point window, decided silently", function()
    local function prompt_quiet_point()
        Phases._prompt_action()
    end

    local function choose(avail)
        return (Bot.proactive_swift_choice("player2", { available_swifts = avail }))
    end

    it("nil: no decision is raised for the bot, nothing is printed, the human's menu follows", function()
        Bot._running = true
        board(12)
        State.players.player2.hand = { DROWN }
        local before_said = #said
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal(before_said, #said, "no line at a declined quiet point")
        assert.is_nil(State.current_activation._quiet_pass_fp, "no state written")
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("a kill: Brutal Outburst at an enemy on 2 HP is cast at the bot's seat, no window prompt", function()
        Bot._running = true
        board(12)
        card_unit("weak", "player1", { 10, 1, 10 }, RAIDER, 2)
        card_unit("tough", "player1", { 12, 1, 10 }, RAIDER, 3)
        State.players.player2.hand = { OUTBURST }
        prompt_quiet_point()
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", ptype())
        assert.are.equal("player2", d.player_key)
        -- Only the killable enemy is answered: 3 HP (dmg + 1) is a survivor.
        local values = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            table.insert(values, a.value)
        end
        assert.are.same({ target_id = "weak" }, values[1])
        for _, v in ipairs(values) do
            assert.is_false(type(v) == "table" and v.target_id == "tough", "never the survivor")
            assert.is_false(type(v) == "table" and v.target_id == "mine", "never its own unit")
        end
        assert.are.equal("acted", Bot.tick())
        assert.is_nil(State.units.weak, "the enemy was defeated")
        assert.are.equal(18, State.players.player2.echo)
        assert.is_false(has(State.players.player2.hand, OUTBURST))
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.is_nil(Bot._cast_plan, "NIT-2: the plan is dropped once the cast settles")
    end)

    it("the kill threshold: an enemy on dmg (2) is a kill, on dmg + 1 (3) is not", function()
        Bot._running = true
        board(12)
        State.players.player2.hand = { OUTBURST }
        State.units.actor.health = 3
        assert.is_nil(choose({ OUTBURST }))
        State.units.actor.health = 2
        assert.are.equal(OUTBURST, choose({ OUTBURST }))
    end)

    it("P4: the bot's OWN unit under the human's Entrap is not a kill -- nothing cast, it lives", function()
        Bot._running = true
        board(12)
        card_unit("myweak", "player2", { 10, 1, 10 }, RAIDER, 2)
        State.units.myweak.owner = "player1"
        State.units.myweak._entrapped_true_owner = "player2"
        State.players.player2.hand = { OUTBURST }
        assert.is_nil(choose({ OUTBURST }))
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(2, State.units.myweak.health)
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("the kill_only slot filter drops a survivor and the bot's own Entrapped unit", function()
        Bot._running = true
        board(12)
        card_unit("weak", "player1", { 10, 1, 10 }, RAIDER, 2)
        card_unit("three", "player1", { 12, 1, 10 }, RAIDER, 3)
        card_unit("myweak", "player2", { 14, 1, 10 }, RAIDER, 1)
        State.units.myweak.owner = "player1"
        State.units.myweak._entrapped_true_owner = "player2"
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = OUTBURST, harmful = true, kill_only = 2 }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = {
                card_name = OUTBURST,
                valid_targets = { { unit_id = "myweak" }, { unit_id = "three" }, { unit_id = "weak" } },
            },
        }
        local ids = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.target_id then
                table.insert(ids, a.value.target_id)
            end
        end
        assert.are.same({ "weak" }, ids)
    end)

    it("no kill available (the enemy has 5 HP): nil, the menu follows, nothing spent", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 5
        State.players.player2.hand = { OUTBURST }
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("a heal: a quickened Consume Carcass heals the bot's damaged unit", function()
        Bot._running = true
        board(5)
        State.current_activation.unit_discarded_this_activation = true
        State.players.player1.discard = { RAIDER }
        State.players.player2.hand = { CARCASS }
        assert.are.equal(CARCASS, choose({ CARCASS }))
        State.units.mine.health = 12
        assert.is_nil(choose({ CARCASS }))
        State.units.mine.health = 5
        prompt_quiet_point()
        for _ = 1, 6 do
            if ptype() == "action_choose_action" then
                break
            end
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal("acted", Bot.tick())
        end
        assert.are.equal(8, State.units.mine.health)
        assert.are.equal(18, State.players.player2.echo)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("a kill beats a heal, even when the heal is cheaper", function()
        Bot._running = true
        board(5)
        State.units.actor.health = 2
        State.current_activation.unit_discarded_this_activation = true
        State.players.player1.discard = { RAIDER }
        State.players.player2.hand = { CARCASS, OUTBURST }
        stub(Spells, "get_echo_cost", function(_, name)
            return name == OUTBURST and 3 or 1
        end)
        assert.are.equal(OUTBURST, choose({ CARCASS, OUTBURST }))
        State.units.actor.health = 12
        assert.are.equal(CARCASS, choose({ CARCASS, OUTBURST }))
    end)

    it("the chooser keeps the echo reserve", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST, CHEAP_UNIT }
        State.players.player2.echo = 3
        assert.is_nil(choose({ OUTBURST }))
        State.players.player2.echo = 4
        assert.are.equal(OUTBURST, choose({ OUTBURST }))
    end)

    it("NIT-2: the policy is pure; the hook arms the plan and its fin drops it", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        Bot._cast_plan = nil
        local name, plan = Bot.proactive_swift_choice("player2", { available_swifts = { OUTBURST } })
        assert.are.equal(OUTBURST, name)
        assert.are.equal(2, plan.kill_only)
        assert.is_nil(Bot._cast_plan, "the query arms nothing")
        local hname, fin = Bot._proactive_hook("player2", { available_swifts = { OUTBURST } })
        assert.are.equal(OUTBURST, hname)
        assert.are.equal(OUTBURST, Bot._cast_plan.card_name)
        fin(false)
        assert.is_nil(Bot._cast_plan)
    end)

    it("a refused cast drops the plan (a cancelled pick): the menu follows once", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        prompt_quiet_point()
        assert.are.equal("action_select_spell_target", ptype())
        State.resolve_decision("cancel")
        assert.is_nil(Bot._cast_plan)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("the driver off: the bot seat is skipped exactly as before", function()
        Bot._running = false
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(20, State.players.player2.echo)
    end)

    it("no chooser registered: false for a bot seat (module boundary, nil-safe)", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        stub(SpellsSwift, "bot_proactive_chooser", nil)
        local raised = SpellsSwift.offer_proactive_window("player1", "actor", {
            on_pass = function() end,
            on_cast = function() end,
        })
        assert.is_false(raised)
        assert.is_nil(ptype())
    end)

    it("a human seat is unaffected: the window is raised for it exactly as before", function()
        State.bot_players = {}
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        local asked_n = 0
        stub(SpellsSwift, "bot_proactive_chooser", function()
            asked_n = asked_n + 1
            return OUTBURST
        end)
        prompt_quiet_point()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal(0, asked_n, "the chooser is never consulted for a human seat")
    end)

    it("a faulting chooser is a silent decline", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        stub(SpellsSwift, "bot_proactive_chooser", function()
            error("boom")
        end)
        local before_said = #said
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(before_said, #said)
    end)

    it("a name the window did not offer is ignored (false, nothing cast), and its fin is called", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        local fins = {}
        stub(SpellsSwift, "bot_proactive_chooser", function()
            return UNMAKE, function(cast)
                table.insert(fins, cast)
            end
        end)
        prompt_quiet_point()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(20, State.players.player2.echo)
        assert.are.same({ false }, fins)
    end)

    it("MINOR-5: a cast that throws AFTER on_pass raised the menu leaves exactly one menu", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        local menus = 0
        local orig_prompt = Phases._prompt_action
        stub(Phases, "_prompt_spell_target", function(_pk, _name, _def, opts)
            opts.on_cancel() -- the cast refuses: on_pass raises the menu ...
            error("late boom") -- ... and then the cast path throws
        end)
        stub(Phases, "_prompt_action", function(opts)
            if opts and opts.quiet_point_done then
                menus = menus + 1
            end
            return orig_prompt(opts)
        end)
        local ok, raised = pcall(SpellsSwift.offer_proactive_window, "player1", "actor", {
            on_pass = function()
                Phases._prompt_action({ quiet_point_done = true })
            end,
            on_cast = function() end,
        })
        assert.is_true(ok)
        assert.is_true(raised, "the hook ran: Phases must not raise a second menu")
        assert.are.equal(1, menus)
    end)

    it("MINOR-5: a cast that throws BEFORE any hook reports false (Phases raises the one menu)", function()
        Bot._running = true
        board(12)
        State.units.actor.health = 2
        State.players.player2.hand = { OUTBURST }
        stub(Phases, "_prompt_spell_target", function()
            error("early boom")
        end)
        local hooks_run = 0
        local raised = SpellsSwift.offer_proactive_window("player1", "actor", {
            on_pass = function()
                hooks_run = hooks_run + 1
            end,
            on_cast = function()
                hooks_run = hooks_run + 1
            end,
        })
        assert.is_false(raised)
        assert.are.equal(0, hooks_run)
        assert.is_nil(Bot._cast_plan)
    end)
end)

-- =========================================================================
describe("S85 BOT3-ctl-10 -- a card in flight is not offered again (engine, every seat)", function()
    ---Human vs human: player1 casts Unmake; player2 counters with Runefold;
    ---player1 counter-counters with Runefold. Returns the pending decision
    ---after player1's counter-counter is answered.
    local function chain(p2_hand)
        State.bot_players = {}
        board(12)
        State.players.player1.hand = { UNMAKE, RUNEFOLD }
        State.players.player2.hand = p2_hand
        Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RUNEFOLD })
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = RUNEFOLD })
        return State.pending_decision
    end

    it("a human's single Runefold, in flight, is NOT offered to it again in the nested window", function()
        local d = chain({ RUNEFOLD })
        assert.is_true(d == nil or d.player_key ~= "player2", "player2's one copy is already cast")
        -- Normal flow: player1's counter-counter voided player2's Runefold, so
        -- Unmake resolved; the card has left player2's hand.
        assert.is_false(has(State.players.player2.hand, RUNEFOLD))
        assert.is_true(State.units.mine == nil or State.units.mine.health < 12)
    end)

    it("a human holding TWO copies is offered the second one", function()
        local d = chain({ RUNEFOLD, RUNEFOLD })
        assert.are.equal("swift_reaction", d and d.type)
        assert.are.equal("player2", d.player_key)
        -- (the scan lists one entry per hand copy -- pre-existing, unchanged)
        assert.is_true(has(d.context.available_swifts, RUNEFOLD))
        State.resolve_decision(nil)
        assert.are.equal(1, count(State.players.player2.hand, RUNEFOLD), "the cast copy left, the free one stays")
    end)

    it("the bot: one Runefold is not cast twice; two are", function()
        local function run(hand)
            Bot._running = true
            watch()
            board(12)
            State.players.player2.hand = hand
            State.players.player1.hand = { UNMAKE, RUNEFOLD }
            Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
            assert.are.equal("player1", State.pending_decision.player_key)
            State.resolve_decision({ card_name = RUNEFOLD })
            return names()
        end
        assert.are.same({ RUNEFOLD }, run({ RUNEFOLD }))
        assert.are.equal(16, State.players.player2.echo, "one cast, paid once")
        State.pending_decision = nil
        Spells.reset()
        SpellsSwift.reset()
        ResolutionStack.reset()
        State.units = {}
        State.current_activation = nil
        State.players.player2.echo = 20
        State.players.player1.echo = 20
        assert.are.same({ RUNEFOLD, RUNEFOLD }, run({ RUNEFOLD, RUNEFOLD }))
    end)

    it("SpellsSwift.free_copies: hand copies minus this seat's frames of the card", function()
        State.players.player2.hand = { RUNEFOLD, RUNEFOLD, WARD }
        assert.are.equal(2, SpellsSwift.free_copies("player2", RUNEFOLD))
        ResolutionStack.push({ type = "swift", source_id = RUNEFOLD, context = { player_key = "player2" } })
        ResolutionStack.push({ type = "swift", source_id = RUNEFOLD, context = { player_key = "player1" } })
        assert.are.equal(1, SpellsSwift.free_copies("player2", RUNEFOLD), "the other seat's frame is not ours")
        assert.are.equal(1, SpellsSwift.free_copies("player2", WARD))
        ResolutionStack.push({
            type = "spell_replay",
            source_id = WARD,
            from_hand = false,
            context = { player_key = "player2" },
        })
        assert.are.equal(1, SpellsSwift.free_copies("player2", WARD), "a from_hand = false frame spends no copy")
        ResolutionStack.push({ type = "spell", source_id = WARD, context = { player_key = "player2" } })
        assert.are.equal(0, SpellsSwift.free_copies("player2", WARD), "an UNMARKED frame is from hand (default)")
        ResolutionStack.reset()
    end)

    it("the quiet-point list too: a proactive swift in flight is not listed; a second copy is", function()
        State.bot_players = {}
        board(12)
        State.players.player2.hand = { DROWN }
        assert.is_true(has(SpellsSwift.proactive_window_swifts("player2"), DROWN))
        ResolutionStack.push({ type = "swift", source_id = DROWN, context = { player_key = "player2" } })
        assert.is_false(has(SpellsSwift.proactive_window_swifts("player2"), DROWN))
        State.players.player2.hand = { DROWN, DROWN }
        assert.is_true(has(SpellsSwift.proactive_window_swifts("player2"), DROWN))
        ResolutionStack.reset()
    end)
end)

-- =========================================================================
describe("S85 fix round 3 -- frames that hold no card from hand are marked from_hand = false", function()
    ---Run `start`, and read SpellsSwift.free_copies(pk, name) at the moment the
    ---spell's damage is about to land (its frame is on the stack then).
    local function free_during(pk, name, start)
        local seen = nil
        Events.on("on_damage_about_to_be_dealt", function()
            if seen == nil then
                local top = ResolutionStack.peek()
                seen = {
                    free = SpellsSwift.free_copies(pk, name),
                    top = top and top.source_id,
                    depth = ResolutionStack.depth(),
                }
            end
        end, { source_id = "s85_fr3_probe", priority = 1 })
        start()
        Events.off("s85_fr3_probe")
        return seen
    end

    it("Spell Recall in flight: the same-named card in the caster's HAND stays free", function()
        State.bot_players = {}
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER)
        State.add_test_unit({
            unit_id = "recaller",
            owner = "player1",
            card_name = RAIDER,
            position = { 20, 1, 20 },
            stats = Bridge._map_card_stats(CARD_DB[RAIDER]),
            skills = { { name = "Spell Recall", level = 1 } },
            max_health = 12,
            health = 12,
        })
        activate_human("recaller")
        State.players.player1.discard = { DISCHARGE }
        State.players.player1.hand = { DISCHARGE }
        local seen = free_during("player1", DISCHARGE, function()
            APSkills.use_skill("recaller", "Spell Recall", { DISCHARGE, "player1", { "mine" } }, function() end)
        end)
        assert.is_table(seen, "the recalled spell dealt its damage")
        assert.are.equal(DISCHARGE, seen.top, "the recall frame was on top")
        assert.are.equal(1, seen.free, "the hand copy was not spent by the recall")
    end)

    it("a normal from-hand cast still spends its own copy while in flight", function()
        State.bot_players = {}
        board(12)
        State.players.player1.hand = { DISCHARGE }
        local seen = free_during("player1", DISCHARGE, function()
            Spells.play_spell("player1", DISCHARGE, { "mine" }, function() end)
        end)
        assert.is_table(seen)
        assert.are.equal(0, seen.free, "the cast copy is in flight")
    end)

    it("Mystic Reverberation's replay frame spends no hand copy", function()
        State.bot_players = {}
        board(12)
        State.players.player1.hand = { DISCHARGE }
        local seen = free_during("player1", DISCHARGE, function()
            Spells.replay_effect({
                card_name = DISCHARGE,
                player_key = "player1",
                targets = { "mine" },
                done = function() end,
            })
        end)
        assert.is_table(seen, "the replay dealt its damage")
        assert.are.equal(DISCHARGE, seen.top)
        assert.are.equal(1, seen.free)
    end)
end)

-- =========================================================================
describe("S85 fix round 4 -- the verifier's uncovered mutations (V4-1..5)", function()
    local function dmg(tctx_amount, extra)
        local t = { target_id = "mine", amount = tctx_amount, source = "attack", source_unit_id = "actor" }
        for k, v in pairs(extra or {}) do
            t[k] = v
        end
        return t
    end

    it(
        "V4-1 (E14): a refused bot quiet-point cast is not retried at the same state, and prints nothing more",
        function()
            Bot._running = true
            board(12)
            State.units.actor.health = 2
            State.players.player2.hand = { OUTBURST }
            local asked_n = 0
            local real = SpellsSwift.bot_proactive_chooser
            stub(SpellsSwift, "bot_proactive_chooser", function(pk, ctx)
                asked_n = asked_n + 1
                return real(pk, ctx)
            end)
            Phases._prompt_action()
            assert.are.equal("action_select_spell_target", ptype())
            State.resolve_decision("cancel") -- the walk is refused: nothing spent
            assert.are.equal("action_choose_action", ptype())
            local lines = #said
            Phases._prompt_action() -- the next quiet point, nothing changed
            assert.are.equal("action_choose_action", ptype())
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, asked_n, "the bot is not asked again at the same state")
            assert.are.equal(lines, #said, "no further public line")
            assert.are.equal(20, State.players.player2.echo)
        end
    )

    it("V4-2 (X2): a ward armed on ANOTHER unit does not block the save for this one", function()
        board(4)
        card_unit("other", "player2", { -15, 1, -20 }, RAIDER)
        State.players.player2.hand = { WARD }
        Spells.arm_activation_effect("floor_health", { target_id = "other", floor = 1 })
        Spells.arm_activation_effect("prevent_damage", { target_id = "other", prevention = 5 })
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(6), { WARD }))
        Spells.arm_activation_effect("floor_health", { target_id = "mine", floor = 1 })
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(6), { WARD }), "armed on THIS unit")
    end)

    it("V4-3 (B6): Frailty's magnitude -- +2 makes 3 into 5 lethal (a +1 would not)", function()
        board(5)
        State.players.player2.hand = { WARD }
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(3), { WARD }))
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 2 })
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(3), { WARD }))
    end)

    it("V4-3 (B15): two Frailty records stack (+1 +1 makes 3 into 5 lethal; one alone does not)", function()
        board(5)
        State.players.player2.hand = { WARD }
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 1 })
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(3), { WARD }))
        Spells.arm_activation_effect("apply_frailty", { target_id = "mine", frailty_level = 1 })
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(3), { WARD }))
    end)

    it("V4-3 (B9 / B10 / B11): Caldera's +2 exact (2 into 4), attack only, an ATTACHMENT only", function()
        board(4)
        State.players.player2.hand = { WARD }
        Legacies._register_calderas_fist("player1")
        assert.are.equal("relic", CARD_DB["Boots of Celerity"].card_type, "fixture drift")
        State.units.actor.attachments = { "Boots of Celerity" }
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(2), { WARD }), "a relic is not an item")
        State.units.actor.attachments = { "Amulet of Vigor" }
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(2), { WARD }), "2 + 2 = 4: lethal")
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(1), { WARD }), "1 + 2 = 3: not")
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(2, { source = "skill" }), { WARD }))
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(2, { source = "spell" }), { WARD }))
    end)

    it("V4-3 (B12): Caldera adds nothing to a hit the ward prevents to 0 (Ward saves 4 into 2)", function()
        board(2)
        State.players.player2.hand = { WARD }
        Legacies._register_calderas_fist("player1")
        State.units.actor.attachments = { "Amulet of Vigor" }
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(4), { WARD }))
    end)

    it("V4-4 (B19): the ward needs echo >= cost even when the cast check would accept another payment", function()
        board(4)
        State.players.player2.hand = { WARD }
        -- verdict() answers Spells.can_play_spell valid, as a Catalyst / Soul
        -- Sacrifice payment would; the bot's own echo test must still refuse.
        State.players.player2.echo = 2
        assert.are.equal("<nil>", verdict("damage_about_to_be_dealt", dmg(6), { WARD }))
        State.players.player2.echo = 3
        assert.are.equal(WARD, verdict("damage_about_to_be_dealt", dmg(6), { WARD }))
    end)

    it("V4-5: available_swifts lists one entry per FREE copy (two in hand, one in flight -> one)", function()
        State.bot_players = {}
        board(12)
        State.players.player2.hand = { RUNEFOLD, RUNEFOLD }
        State.players.player1.hand = { UNMAKE }
        Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
        local d = State.pending_decision
        assert.are.equal("player2", d.player_key)
        assert.are.same({ RUNEFOLD, RUNEFOLD }, d.context.available_swifts, "none in flight: one per copy")
        ResolutionStack.push({ type = "swift", source_id = RUNEFOLD, context = { player_key = "player2" } })
        State.pending_decision = nil
        State.players.player1.hand = { UNMAKE }
        State.current_activation.channel_played = false
        State.current_activation.spell_played = false
        Spells.play_spell("player1", UNMAKE, { "mine" }, function() end)
        d = State.pending_decision
        assert.are.equal("swift_reaction", d and d.type)
        assert.are.same({ RUNEFOLD }, d.context.available_swifts)
        -- The human panel paints from this list: one slot for the one free copy.
        local painted = nil
        stub(UI_Decision, "_show_swift_reaction_panel", function(swifts)
            painted = swifts
        end)
        stub(UI, "setAttribute", function() end)
        UI_Decision._show_swift_reaction(d)
        assert.are.same({ RUNEFOLD }, painted)
        ResolutionStack.reset()
    end)
end)
