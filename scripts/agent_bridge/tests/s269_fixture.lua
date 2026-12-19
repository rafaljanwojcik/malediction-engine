-- luacheck: ignore
-- Test fixture for tests/test_s269_mirror.py (S269): headless engine states captured as the mod captures them
-- (AgentSnapshot.capture), for the mirror to load and read:
--   hit   -- Red's relic carrier (a Brighthold Custodian with Fang of the Damned) hit once by a spell, the view's
--            damage record armed (AV.attack_watch_ensure) as AV.install arms it in TTS;
--   gift  -- Red's Tragedy of Greed defeated standing by Red's own Gift of Flesh, captured at its Last Wail question
--            (Red has the Legacy), with a Blue unit under Red's control by Entrap the Mind's shape beside it.
-- Returns { hit = text, gift = text, stamp = stamp }.
local root, stamp = ...
local Game = dofile(root .. "/scripts/bot_match/game.lua")
if _VERSION == "Lua 5.2" then
    Game.Branch = {}
end
Game.load_engine(root)
require("agent_view")
dofile(root .. "/lua/agent_snapshot.lua")
AgentSnapshot.CODE = stamp
local AV = AgentView
local PRISTINE = Events.snapshot()

local function unit(id, owner, pos, card_name, health)
    local card = assert(CARD_DB[card_name], card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        skills[#skills + 1] = { name = s.name, level = s.level }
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
end

local function fresh()
    State.init()
    Events.restore(PRISTINE)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.bot_players = {}
    State.remote_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    printToAll = function() end
    broadcastToAll = function() end
    Bridge.show_spell_target_buttons = function() end
    Bridge.show_attack_target_buttons = function() end
    Bridge.clear_unit_buttons = function() end
    Bridge.move_card_to_discard = function() end
    Bridge.move_card_to_banish = function() end
    Bridge.return_standee_to_origin = function() end
    Bridge.move_attachment_card_to_discard = function()
        return true
    end
    EffectRegistry.reflow_attachment_cards = function()
        return 0
    end
    AgentSnapshot.baseline()
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    assert(Actions.begin_activation(uid).valid ~= false)
end

local out = { stamp = stamp }

-- hit
fresh()
unit("k", "player1", { 0, 1, 0 }, "Brighthold Custodian")
assert(EffectRegistry.equip_attachment("k", "Fang of the Damned", nil, { reason = "transfer" }))
unit("e", "player2", { 8, 1, 0 }, "Boneclaw Raider")
AV.C.me = "player1"
AV.attack_watch_ensure()
Combat.apply_damage("k", 2, { source = "spell" })
out.hit_code = AV.code("k")
out.hit = AgentSnapshot.capture({ seat = "player1" })

-- gift
fresh()
Legacies.register("player1", "Last Wail")
State._legacy_effects.player1 = { "Ihreniv" }
State.players.player1.legacy_card = "Ihreniv"
unit("rc", "player1", { -14, 1, 0 }, "Mashr")
unit("sp", "player1", { 0, 1, 0 }, "Tragedy of Greed")
unit("en", "player2", { 1.6, 1, 0 }, "Mashr", 1)
unit("tk", "player2", { 6, 1, 0 }, "Tragedy of Greed")
State.units.tk.owner = "player1"
State.units.tk._entrapped_true_owner = "player2"
State.players.player2.mastery = 10
activate("rc")
State._decision_auto_resolver = function(d)
    if d.type == "last_wail" then
        State.pending_decision = d
        out.gift_opp_mastery = AV.race("player1", { "en", "rc", "tk" }, {}).opp.mastery
        out.gift = AgentSnapshot.capture({ seat = "player1" })
        out.gift_unruled = 0
        for _ in pairs(AgentSnapshot.unruled) do
            out.gift_unruled = out.gift_unruled + 1
        end
        State.pending_decision = nil
        return { last_wail = false }
    end
    return nil
end
State.players.player1.hand = { "Gift of Flesh" }
Phases._action_spell("player1", "Gift of Flesh", { "sp" })
State._decision_auto_resolver = nil
return out
