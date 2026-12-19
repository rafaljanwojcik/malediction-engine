-- S268 fix round (item 9): Echo of Sarstan in the caster's OWN activation.
--
-- Card text: "If an ally would suffer damage from an attack, search your deck
-- for a basic or elite spell and reveal it. Add it to your hand. Shuffle your
-- deck. Play the revealed spell without spending echo."
-- OWNER DECISION: a revealed channel is played even when the caster already
-- played its channel this activation, and does not count toward the limit --
-- July 2026 rulebook p14 "Extra Channels": "... disregarding the restrictions
-- of when you could normally play a Channel spell. In this case, the spell does
-- not count toward the limit of one Channel per activation." (S266 implements
-- it through the one-cast extra-channel grant; this pins it in the caster's own
-- activation: a retaliation on the active unit.) Every unit and card is its
-- REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite melee, RNG 0
local REVENANT = "Armored Revenant" -- basic, Counterattack
local DISCHARGE = "Liastrum Discharge" -- basic channel: 2 damage to an enemy
local FILLER = "Healing Light"
local BIG = 40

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
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
    end
    Combat._die_override = 19
    Combat._die_override_persist = true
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
    State.remote_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function count(list, name)
    local k = 0
    for _, v in ipairs(list or {}) do
        if v == name then
            k = k + 1
        end
    end
    return k
end

---Answer every prompt with `answer(pd)` until nothing (or the action menu) is pending.
local function drive(answer)
    local seen = {}
    for _ = 1, 60 do
        local pd = State.pending_decision
        if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        State.resolve_decision(answer(pd))
    end
    return seen
end

describe("S268 -- Echo of Sarstan in the caster's own activation (a retaliation window)", function()
    it(
        "E9. a channel already played: Echo's revealed channel is played anyway, and the limit state is unchanged",
        function()
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER, BIG)
            card_unit("d", "player2", { 1.6, 1, 0 }, REVENANT, BIG)
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Engagement.update()
            local r = Actions.begin_activation("x")
            assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))

            -- Red's channel for this activation, played first.
            State.players.player1.hand = { DISCHARGE }
            local first = Spells.play_spell("player1", DISCHARGE, { "d" })
            assert.is_true(first == nil or first.valid ~= false, "fixture: the first channel is played")
            local act = State.current_activation
            assert.is_true(act.channel_played == true, "fixture: the limit is reached")
            local from_hand = act.channels_played_from_hand
            State.players.player1.hand = { "Echo of Sarstan", DISCHARGE }
            assert.is_false(Spells.can_play_spell("player1", DISCHARGE).valid, "fixture: a second channel is refused")
            State.players.player1.deck = { DISCHARGE, FILLER }
            local echo_before = State.players.player1.echo

            local log = { offered = 0, target_asked = 0 }
            local resolved = 0
            Events.on("on_spell_resolved", function(p)
                if p and p.card_name == DISCHARGE then
                    resolved = resolved + 1
                end
            end, { source_id = "spec:s268_echo" })
            local calls = 0
            Actions.perform_attack("x", "d", "melee", function()
                calls = calls + 1
            end)
            local seen = drive(function(pd)
                if pd.type == "retaliation_offer" then
                    return { retaliate = true }
                end
                if pd.type == "swift_reaction" and pd.player_key == "player1" then
                    local w = pd.context and pd.context.window_type
                    if w == "damage_about_to_be_dealt" then
                        log.offered = log.offered + 1
                        return { card_name = "Echo of Sarstan" }
                    end
                    return nil
                end
                if pd.type == "echo_of_sarstan" then
                    return { card_name = DISCHARGE }
                end
                if pd.type == "action_select_spell_target" and pd.player_key == "player1" then
                    log.target_asked = log.target_asked + 1
                    local vt = pd.context and pd.context.valid_targets or {}
                    return { target_id = vt[1] and vt[1].unit_id }
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. table.concat(said, "\n")
            assert.are.equal(1, log.offered, "Echo was offered on the retaliation: " .. s)
            assert.are.equal(1, resolved, "the revealed channel resolved: " .. s)
            assert.are.equal(2, count(State.players.player1.discard, DISCHARGE), "both copies played: " .. s)
            assert.are.equal(1, count(State.players.player1.hand, DISCHARGE), "the one in hand is untouched: " .. s)
            assert.are.equal(echo_before - 3, State.players.player1.echo, "only Echo's 3 echo: the channel is free")
            assert.are.equal(1, calls, s)
            assert.are.equal("x", State.current_activation and State.current_activation.unit_id, "x's activation")
            act = State.current_activation
            assert.is_true(act.channel_played == true, "the limit stands as it was")
            assert.are.equal(from_hand, act.channels_played_from_hand, "the extra channel did not count")
            assert.is_nil(act._extra_channel_for, "the one-cast grant is gone")
            assert.is_nil(act._free_next_spell, "the free flag is handed back")
            assert.is_false(Spells.can_play_spell("player1", DISCHARGE).valid, "still no second channel of Red's own")
        end
    )
end)
