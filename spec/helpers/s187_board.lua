-- luacheck: read globals _tts_mock
-- S187: load a board of spec/fixtures/s187_boards.lua into the headless harness world, and play one Red
-- activation by the bot's own answers. Shared by spec/s187_formup_spec.lua (and its probes).
local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local L = { Game = Game }
L.FX = dofile("spec/fixtures/s187_boards.lua")

local function footprint(rec, x, z, yaw)
    local polys = {}
    for _, poly in ipairs(rec.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = pp
    end
    local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
    return Geometry.transform_footprint(base, { x, z }, yaw)
end

local function engine_state(b, opts)
    local decks = { player1 = Game.resolve_deck("thundersteps"), player2 = Game.resolve_deck("sigrith") }
    local players = {}
    for pk, col in pairs({ player1 = "Red", player2 = "Blue" }) do
        local hand = {}
        local size = pk == "player1" and b.red_hand or b.blue_hand
        if opts.hand and opts.hand[pk] then
            size = opts.hand[pk]
        end
        for i = 1, size do
            hand[i] = pk == "player1" and "Tarok Beast" or "Citadel Crossbowman"
        end
        players[pk] = {
            color = col,
            mastery = (opts.mastery and opts.mastery[pk]) or b.mastery[pk],
            echo = pk == "player1" and b.red_echo or b.blue_echo,
            seeker_card = decks[pk].seeker,
            legacy_card = decks[pk].legacy,
            hand = hand,
            deck = {},
            discard = {},
            banish = {},
            seeker_zone = {},
        }
    end
    local units = {}
    for _, u in ipairs(b.units) do
        if not (opts.drop and opts.drop[u.id]) then
            local card = CARD_DB[u.card]
            assert(card, "no card " .. u.card)
            local stats = Bridge._map_card_stats(card)
            local skills = {}
            for _, sk in ipairs(card.skills or {}) do
                if type(sk) == "table" then
                    skills[#skills + 1] = { name = sk.name, level = sk.level or 1 }
                else
                    skills[#skills + 1] = { name = sk, level = 1 }
                end
            end
            local p = (opts.move and opts.move[u.id]) or { u.x, u.z }
            local ex = u.exhausted
            if opts.exhausted and opts.exhausted[u.id] ~= nil then
                ex = opts.exhausted[u.id]
            end
            units[u.id] = {
                guid = "guid_" .. u.id,
                card_name = u.card,
                owner = u.owner,
                position = { p[1], 1.1, p[2] },
                health = stats.hp,
                max_health = stats.hp,
                exhausted = ex,
                deployed_this_round = u.deployed,
                attachments = {},
                conditions = {},
                stats = stats,
                skills = skills,
            }
        end
    end
    return {
        current_phase = "action",
        round = opts.round or b.round,
        initiative = b.initiative,
        initiative_assigned = true,
        deployment_zone = { player1 = 2, player2 = 3 },
        _legacy_effects = { player1 = { decks.player1.legacy }, player2 = { decks.player2.legacy } },
        players = players,
        units = units,
        terrain_pieces = {},
        husks = {},
    }
end

---Load board `name`. opts: off = { key.. } player1 plays without; move = { [id] = {x, z} }; mastery =
---{ [pk] = n }; hand = { [pk] = size }; drop = { [id] = true }; exhausted = { [id] = bool }; round = n.
function L.board(name, opts)
    opts = opts or {}
    local b = assert(L.FX.boards[name], "no board " .. tostring(name))
    _tts_mock.snapshot()
    Game.World.install({ husks = false, base_radius_of = Game.base_radius_of })
    State.init()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    State.deserialize(engine_state(b, opts))
    EffectRegistry.rehydrate_after_load()
    for i, t in ipairs(L.FX.terrain) do
        local rec = Game.TERRAIN[t[1]][t[2]]
        Terrain.register_terrain({
            guid = "terr_" .. i,
            card_name = rec.card_name,
            texture_url = rec.image,
            position = { t[3], 1, t[4] },
            rotation_y = t[5],
            footprint = footprint(rec, t[3], t[4], t[5]),
        })
    end
    for _, u in ipairs(b.units) do
        local su = State.units[u.id]
        if su then
            for _, att in ipairs(u.carries) do
                EffectRegistry.equip_attachment(u.id, att, nil, { silent = true })
            end
            su.health = u.hp and math.min(u.hp, su.max_health or u.hp) or su.max_health
        end
    end
    State.current_activation = nil
    State.pending_decision = nil
    State.active_player = "player1"
    State.activation_order = {
        player1_done = false,
        player2_done = false,
        last_player = b.last_player,
        first_activator = b.initiative,
    }
    Engagement.update()
    Bot.set_level("player1", "hard")
    Bot.set_level("player2", "hard")
    Bot.TUNE_OFF.player1 = {}
    for _, k in ipairs(opts.off or {}) do
        Bot.TUNE_OFF.player1[k] = true
    end
    Bot.TUNE_OFF.player2 = {}
    Bot._PP.reset_game_state()
    Bot._PP.joint_mem = {}
    Bot.eval_reset()
    return b
end

function L.teardown()
    Bot.TUNE_OFF.player1 = nil
    Bot.TUNE_OFF.player2 = nil
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    State.pending_decision = nil
    State.current_activation = nil
    _tts_mock.restore()
end

function L.nearest_enemy(uid)
    local u = State.units[uid]
    local best = math.huge
    for _, e in pairs(State.units) do
        if e.owner ~= u.owner and e.position then
            local dx, dz = e.position[1] - u.position[1], e.position[3] - u.position[3]
            best = math.min(best, math.sqrt(dx * dx + dz * dz))
        end
    end
    return best
end

---Play `uid`'s activation by the bot's own answers (fixed dice seed). Returns { chosen = { { type, label,
---value }.. }, d0, d1 (nearest enemy before / after, centre to centre), strike (a charge or attack was
---chosen), order (the bot's unit order labels) }.
function L.play(uid)
    math.randomseed(187)
    local d0 = L.nearest_enemy(uid)
    Phases._prompt_activate("player1")
    local d = State.pending_decision
    assert(d and d.type == "action_select_unit", "no unit picker: " .. tostring(d and d.type))
    local order = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        order[#order + 1] = tostring(a.label)
    end
    State.resolve_decision({ unit_id = uid })
    local chosen, strike = {}, false
    for _ = 1, 40 do
        local x = State.pending_decision
        if not x or x.type == "action_select_unit" then
            break
        end
        local v, label = nil, nil
        for _, a in ipairs(Bot.decision_answers(x)) do
            if not a.tried then
                v, label = a.value, a.label
                break
            end
        end
        if x.player_key == "player1" and x.type == "action_choose_action" then
            local lab = tostring(label)
            if lab:find("^charge") or lab:find("^attack") or lab:find("^skill") then
                strike = true
            end
        end
        chosen[#chosen + 1] = { type = x.type, label = label, value = v }
        State.resolve_decision(v ~= Bot.NIL and v or nil)
    end
    local u = State.units[uid]
    local d1 = (u and u.position) and L.nearest_enemy(uid) or -1
    return { chosen = chosen, d0 = d0, d1 = d1, strike = strike, order = order }
end

function L.labels(res)
    local out = {}
    for _, c in ipairs(res.chosen) do
        if c.type == "action_choose_action" then
            out[#out + 1] = tostring(c.label)
        end
    end
    return table.concat(out, " ; ")
end

return L
