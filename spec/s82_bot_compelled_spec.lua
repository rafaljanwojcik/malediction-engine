-- S82 (Stage 3 milestone 2), BOT2-f: the compelled slot another seat's spell
-- routes to the bot.
--
-- Delegated ruling, as built: a slot with `answered_by = "opponent"` that is
-- `mandatory` (Dilemma of Fate's mode slot, Mind Harvest's deploy point) is
-- answered by the BOT with a legal option, never a decline: the mode / item /
-- card_name slots with the first offered option (BOT2-c), a compelled
-- position with the engine's own compelled default, the battlefield centre.
--
-- THE FINDING (reproduced through the real door -- a player1 cast routed to a
-- bot player2; measured against the M1 bot before the fix):
--   * Dilemma of Fate -- REPRODUCED. M1's GENERIC answered the mode prompt
--     "decline"; the watchdog re-sent it as a repeatable decline (REPEAT_CAP
--     4) while Phases._prompt_spell_slot_choice re-raised the compelled slot
--     MAX_UNRECOGNISED_REPROMPTS (3) times and then took on_cancel -> the
--     walk's abort: the HUMAN's cast was annulled (no echo spent, card back in
--     hand, the human's menu raised again) -- the exact free annulment the
--     def's "THE OPPONENT MAY NOT DECLINE" ruling forbids.
--   * Mind Harvest -- NOT an annulment: the free compelled position slot's
--     give-up path is forfeit_to_default (deploy at the centre), so the
--     human's cast resolved, but only after the bot's cancels burned three
--     re-prompts and a red "still declined" line. Fixed by answering the
--     centre first.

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

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local DILEMMA = "Dilemma of Fate"
local HARVEST = "Mind Harvest"
local BOAR = "Cursehost Boar"

local said
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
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

local function has(list, name)
    for _, c in ipairs(list or {}) do
        if c == name then
            return true
        end
    end
    return false
end

---Tick the bot until it owes nothing (the human's prompt is up) or `n` ticks.
local function run_bot(n)
    local word
    for _ = 1, n or 30 do
        word = Bot.tick()
        if word == "idle" or word == "stuck" then
            return word
        end
    end
    return word
end

---The human (player1, active) casts through the seat's door: the menu answer a
---card drag resolves.
local function human_casts(name)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    assert(Actions.begin_activation("caster").valid)
    Phases._prompt_action()
    assert.are.equal("action_choose_action", State.pending_decision.type)
    assert.are.equal("player1", State.pending_decision.player_key)
    State.resolve_decision({ action = "spell", card_name = name })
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
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    card_unit("caster", "player1", { -10, 1, -10 }, RAIDER)
    card_unit("ally", "player1", { -8, 1, -10 }, RAIDER, 3)
    card_unit("botunit", "player2", { 12, 1, 12 }, RAIDER)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.set_level("player2", nil)
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S82 BOT2-f -- a compelled slot routed to the bot gets a legal option", function()
    it("Dilemma of Fate: the bot CHOOSES a mode, and the human's cast goes on", function()
        -- S276: an Easy seat answers with the first offered option (Normal and Hard weigh the two since the owner's
        -- ruling of 2026-12-21: spec/s276_bot_dilemma_answer_spec.lua).
        Bot.set_level("player2", "easy")
        State.players.player1.hand = { DILEMMA }
        human_casts(DILEMMA)
        local mode = State.pending_decision
        assert.are.equal("action_select_spell_slot_mode", mode.type)
        assert.are.equal("player2", mode.player_key, "the opponent (the bot) is asked")
        assert.is_true(mode.context.mandatory)
        assert.are.same({ card_name = "heal" }, Bot.choose(mode), "the first offered option")
        assert.are.equal("idle", run_bot())
        -- The walk went on to the CASTER's own slot: not annulled.
        local slot2 = State.pending_decision
        assert.are.equal("action_select_spell_target", slot2.type)
        assert.are.equal("player1", slot2.player_key)
        assert.are.equal(0, #lines_with("still declined"))
        State.resolve_decision({ target_id = "ally" })
        assert.are.equal(7, State.players.player1.echo, "the human's 3 echo was spent")
        assert.is_false(has(State.players.player1.hand, DILEMMA))
        assert.are.equal(11, State.units.ally.health, "the heal mode: 8 recovered")
    end)

    it("the M1 answer (a repeatable decline) no longer annuls the human's cast -- the reproduction", function()
        -- Put M1's answer back for this prompt only: GENERIC's "decline" first.
        stub(Bot.SPECIFIC, "action_select_spell_slot_mode", function()
            return {}
        end)
        State.players.player1.hand = { DILEMMA }
        human_casts(DILEMMA)
        assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
        run_bot()
        assert.are.equal(1, #lines_with("still declined"), "the engine gave up on the compelled slot")
        -- S273 fix round (F1, developer's ruling under delegation): the human
        -- paid BEFORE the bot was asked (rules 7.3), so the give-up may not end
        -- the paid cast with nothing. The FIRST printed option is taken for the
        -- opponent ("heal"), said in plain words, and the caster's own slot is next.
        assert.are.equal(1, #lines_with("so the first option was taken by default"), "said in plain words")
        assert.are.equal("action_select_spell_target", State.pending_decision.type, "the caster picks the ally")
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal(7, State.players.player1.echo, "the cast was paid before the opponent was asked")
        State.resolve_decision({ target_id = "ally" })
        assert.are.equal(11, State.units.ally.health, "the default (heal) resolved: 8 recovered")
        assert.is_false(has(State.players.player1.hand, DILEMMA))
        assert.is_true(has(State.players.player1.discard, DILEMMA))
    end)

    it("Mind Harvest: the bot answers the compelled deploy point at once (no re-prompts)", function()
        State.players.player1.hand = { HARVEST }
        State.players.player2.hand = { BOAR }
        -- S321 (owner ruling 2026-12-26): the taken unit deploys by the normal deploy rules, in the bot's zone
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        human_casts(HARVEST)
        local take = State.pending_decision
        assert.are.equal("action_select_spell_slot_card_name", take.type)
        assert.are.equal("player1", take.player_key)
        State.resolve_decision({ card_name = BOAR })
        local where = State.pending_decision
        assert.are.equal("action_select_spell_slot_position", where.type)
        assert.are.equal("player2", where.player_key)
        assert.is_true(where.context.mandatory)
        -- S321: the centre is no deploy point now; the bot's first answer is a legal one of its own zone
        local pick = Bot.choose(where)
        assert.is_table(pick and pick.destination)
        assert.is_true((Spells.mind_harvest_point_ok("player1", BOAR, pick.destination)), "a legal deploy point")
        assert.are.equal("acted", Bot.tick())
        assert.are_not.equal(where, State.pending_decision, "answered once, not re-raised")
        assert.are.equal(0, #lines_with("still declined"))
        assert.are.equal(0, #lines_with("gave up placement"))
        -- 2 paid, then the taken unit's cost (2) gained: the cast resolved.
        assert.are.equal(10, State.players.player1.echo)
        assert.is_false(has(State.players.player1.hand, HARVEST), "the human's card was played")
        assert.is_false(has(State.players.player2.hand, BOAR), "the taken unit left the bot's hand")
        local deployed = nil
        for _, u in pairs(State.units) do
            if u.owner == "player2" and u.card_name == BOAR then
                deployed = u
            end
        end
        assert.is_not_nil(deployed, "deployed for the bot")
        assert.is_true(deployed.exhausted == true, "exhausted, as printed")
    end)
end)
