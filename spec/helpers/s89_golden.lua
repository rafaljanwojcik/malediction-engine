-- S89 fix round 1 (M3): the Normal-identity GOLDEN scenarios. Shared by
-- spec/s89_bot_hard_policy_spec.lua and the generator that produced the
-- golden values from the ORIGINAL (pre-S89) lua/bot.lua -- see the spec's
-- header for how. Each scenario rebuilds the board from scratch, asks the
-- bot one or more Normal questions, and returns "name=answers" strings.
-- Pure of the Hard level: every seat is Normal here.

local G = {}

local function reset()
    State.init()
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
    State.round = 2
    State.initiative = "player2"
    State.active_player = "player2"
    State.bot_players = {}
    State.husks = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    State.deployment_zone = { player1 = 1, player2 = 4 }
    Bot._tried = nil
    Bot._cast_plan = nil
    Bot._skill_plan = nil
    Bot._charge_plan = nil
    Combat._die_override = nil
end

local function unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "golden fixture drift: no CARD_DB row for " .. card_name)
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
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "golden activation refused: " .. tostring(r and r.reason))
end

---The labels of every answer, joined; a move's destination rounded.
local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        local l = tostring(a.label)
        local v = type(a.value) == "table" and a.value or nil
        local p = v and (v.destination or v.position)
        if type(p) == "table" then
            l = l .. string.format("@%.2f,%.2f", p[1] or p.x or 0, p[3] or p.z or 0)
        end
        if v and type(v.targets) == "table" then
            l = l .. "[" .. table.concat(v.targets, "+") .. "]"
        end
        table.insert(out, l)
    end
    return table.concat(out, "|")
end

local function menu(uid)
    return Bot.decision_answers({
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    })
end

local function goal(uid)
    local g = Bot.move_goal(uid)
    return g and (tostring(g.kind) .. ":" .. tostring(g.id)) or "nil"
end

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local KNIGHT = "Knight of Astaris"
local SHIELDMAGE = "Akhenzan Shieldmage"
local BOAR = "Cursehost Boar"
local CROSSBOW = "Citadel Crossbowman"
local KINSHIP = "Disgraced Kinship"

---Every scenario: name -> function returning a fingerprint string.
G.SCENARIOS = {
    -- s81: the likely kill, then the lowest health; attack over move.
    {
        "s81_menu_kill_first",
        function()
            unit("sm", "player2", { 0, 1, 0 }, RAIDER)
            unit("big", "player1", { 1.6, 1, 0 }, SHIELDMAGE, 10)
            unit("low", "player1", { -1.6, 1, 0 }, SHIELDMAGE, 3)
            activate("sm")
            return labels(menu("sm"))
        end,
    },
    -- s81: a charge at full AP when nothing is in reach.
    {
        "s81_menu_charge",
        function()
            unit("sm", "player2", { 0, 1, 0 }, RAIDER)
            unit("rd", "player1", { 0, 1, 8 }, SHIELDMAGE)
            activate("sm")
            return labels(menu("sm"))
        end,
    },
    -- s81: a move toward the enemy (destinations rounded).
    {
        "s81_menu_move",
        function()
            unit("sm", "player2", { -10, 1, -10 }, RAIDER)
            unit("rd", "player1", { 12, 1, 12 }, SHIELDMAGE)
            activate("sm")
            return labels(menu("sm"))
        end,
    },
    -- s82: an attack skill above the plain attack on its target.
    {
        "s82_menu_skill",
        function()
            unit("me", "player2", { 0, 1, 0 }, MAULER)
            unit("a", "player1", { 1.6, 1, 0 }, MAULER, 6)
            unit("b", "player1", { -1.6, 1, 0 }, KNIGHT, 7)
            activate("me")
            return labels(menu("me"))
        end,
    },
    -- s82: a damage spell first (Unmake in hand).
    {
        "s82_menu_spell",
        function()
            unit("me", "player2", { 0, 1, 0 }, RAIDER)
            unit("a", "player1", { 1.6, 1, 0 }, MAULER, 4)
            State.players.player2.hand = { "Unmake" }
            activate("me")
            return labels(menu("me"))
        end,
    },
    -- s81: the unit order (attacker, charger, nearest).
    {
        "s81_unit_order",
        function()
            unit("far", "player2", { -12, 1, -12 }, RAIDER)
            unit("near", "player2", { 0, 1, 0 }, RAIDER)
            unit("mid", "player2", { 0, 1, 9 }, RAIDER)
            unit("rd", "player1", { 1.6, 1, 0 }, SHIELDMAGE)
            unit("rd2", "player1", { 0, 1, 18 }, SHIELDMAGE)
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Engagement.update()
            return table.concat(Bot.unit_order("player2"), ",")
        end,
    },
    -- s81: the move goal (nearest enemy, a nearer husk).
    {
        "s81_move_goal",
        function()
            unit("a", "player2", { 0, 1, 0 }, RAIDER)
            unit("b", "player2", { 0, 1, 10 }, RAIDER)
            unit("e", "player1", { 0, 1, -8 }, MAULER)
            State.husks.h = { guid = "g_h", position = { 0, 1, 14 }, active = true }
            return goal("a") .. ";" .. goal("b")
        end,
    },
    -- s81: deploy staging and placement (round 1, the zone).
    {
        "s81_deploy",
        function()
            State.round = 1
            State.players.player2.seeker_card = KNIGHT
            local sel = Bot.decision_answers({
                type = "deploy_select",
                player_key = "player2",
                context = {
                    deployable = {
                        { card_name = RAIDER, echo_cost = 6 },
                        { card_name = KNIGHT, echo_cost = 5 },
                        { card_name = BOAR, echo_cost = 2 },
                    },
                },
            })
            State.deploy_state = {
                staged = { player2 = { { card_name = MAULER, echo_paid = 4, drop_position = { 0, 1, 0 } } } },
            }
            local place = Bot.decision_answers({ type = "deploy_place", player_key = "player2", context = {} })
            return labels(sel) .. " // " .. labels(place)
        end,
    },
    -- s82: a damage spell's targets.
    {
        "s82_spell_targets",
        function()
            unit("me", "player2", { 0, 1, 0 }, RAIDER)
            unit("boar", "player1", { 0, 1, 6 }, BOAR, 6)
            unit("knight", "player1", { 6, 1, 0 }, KNIGHT, 9)
            unit("tank", "player1", { -6, 1, 0 }, KNIGHT, 12)
            activate("me")
            menu("me")
            Bot._cast_plan = { pk = "player2", card_name = "Unmake", harmful = true }
            return labels(Bot.decision_answers({
                type = "action_select_spell_target",
                player_key = "player2",
                context = { card_name = "Unmake", valid_targets = { "boar", "knight", "tank" }, max_targets = 1 },
            }))
        end,
    },
    -- s82: skill targets (single pick; Onslaught repeats).
    {
        "s82_skill_targets",
        function()
            unit("me", "player2", { 0, 1, 0 }, KINSHIP)
            unit("a", "player1", { 1.6, 1, 0 }, RAIDER, 10)
            unit("b", "player1", { -1.6, 1, 0 }, RAIDER, 2)
            activate("me")
            menu("me")
            Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Onslaught" }
            local ons = Bot.decision_answers({
                type = "action_select_skill_target",
                player_key = "player2",
                context = {
                    unit_id = "me",
                    skill_name = "Onslaught",
                    valid_targets = { { unit_id = "a" }, { unit_id = "b" } },
                    max_targets = 3,
                    min_targets = 1,
                    distinct = false,
                },
            })
            return labels(ons)
        end,
    },
    -- s85: a granted attack and a granted AP action.
    {
        "s85_granted",
        function()
            unit("me", "player2", { 0, 1, 0 }, RAIDER)
            unit("a", "player1", { 1.6, 1, 0 }, MAULER, 6)
            unit("b", "player1", { -1.6, 1, 0 }, KNIGHT, 7)
            local targets = { { unit_id = "a", attack_type = "melee" }, { unit_id = "b", attack_type = "melee" } }
            local ga = Bot.decision_answers({
                type = "action_granted_attack_target",
                player_key = "player2",
                context = { unit_id = "me", targets = targets },
            })
            local gp = Bot.decision_answers({
                type = "action_granted_ap_choose",
                player_key = "player2",
                context = { unit_id = "me", ap_budget = 1, targets = targets },
            })
            return labels(ga) .. " // " .. labels(gp)
        end,
    },
    -- s81: a multi-enemy charge landing answered with the declared target.
    {
        "s81_charge_pick",
        function()
            unit("me", "player2", { 0, 1, 0 }, RAIDER)
            unit("t", "player1", { 0, 1, 9 }, MAULER)
            unit("o", "player1", { 1.5, 1, 9 }, MAULER)
            Bot._charge_plan = { unit_id = "me", target_id = "t" }
            return labels(Bot.decision_answers({
                type = "action_charge_pick_target",
                player_key = "player2",
                context = { unit_id = "me", destination = { 0, 1, 7 }, candidates = { "o", "t" } },
            }))
        end,
    },
    -- s85: terrain candidates (the first 12 of the coarse lattice, and its size).
    {
        "s85_terrain",
        function()
            local fp = Geometry.obb_footprint({ x = 0, y = 1, z = 0 }, { x = 6, y = 1, z = 4 }, 0)
            local real = Bot.piece_footprint
            Bot.piece_footprint = function()
                return fp
            end
            State.terrain_pieces = {
                {
                    guid = "RED",
                    footprint = Geometry.obb_footprint({ x = -8, y = 1, z = 0 }, { x = 6, y = 1, z = 4 }, 0),
                },
            }
            local fine = Bot.TERRAIN_FINE_STEP
            Bot.TERRAIN_FINE_STEP = nil -- the S89 fine pass, accounted for explicitly
            local st = Bot.terrain_search_new("P", 3)
            Bot.TERRAIN_FINE_STEP = fine
            Bot.piece_footprint = real
            local out = { "n=" .. #st.cands }
            for i = 1, 12 do
                local c = st.cands[i]
                table.insert(out, c.x .. "," .. c.z .. "," .. c.yaw)
            end
            return table.concat(out, ";")
        end,
    },
    -- s82: the echo reserve (cheapest unit card in hand).
    {
        "s82_echo_reserve",
        function()
            State.players.player2.hand = { RAIDER, BOAR, "Unmake" }
            return tostring(Bot.echo_reserve("player2"))
        end,
    },
    -- S89 fix (Reload): the second ranged shot. GOLDEN differs by design.
    {
        "fix_reload",
        function()
            unit("me", "player2", { 0, 1, 0 }, CROSSBOW)
            unit("foe", "player1", { 0, 1, 5 }, MAULER)
            activate("me")
            State.current_activation.ranged_attacks = 1
            return labels(menu("me"))
        end,
    },
}

---Run every scenario; returns { name = fingerprint }.
function G.run_all()
    local out = {}
    local print_real = _G.printToAll
    _G.printToAll = function() end -- luacheck: ignore 122
    for _, sc in ipairs(G.SCENARIOS) do
        reset()
        local ok, v = pcall(sc[2])
        out[sc[1]] = ok and v or ("ERROR " .. tostring(v))
    end
    _G.printToAll = print_real -- luacheck: ignore 122
    reset()
    return out
end

return G
