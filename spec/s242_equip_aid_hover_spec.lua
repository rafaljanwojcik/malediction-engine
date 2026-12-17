-- S242: the equip aid's hover areas (owner, 2026-12-14). Four changes to the
-- S240 / S241 aid, approved by the owner:
--
--   H. The small red "Why?" button is gone. Each blocked row gets an INVISIBLE
--      button on its standee instead -- label "", colour and font alpha 0, a
--      tooltip holding the full reason line -- centred on the unit, low
--      (Bridge.EQUIP_WHY_Y), square, as wide as the red ring (the ring radius
--      in world units * Bridge.BUTTON_UNITS_PER_WORLD / the standee's scale.x).
--      Its tooltip is the very line its click prints (one function builds both).
--      It is never spread (Bridge._spread_button_z) and never put on a painter's
--      `placed` list, and it is never painted on a unit that carries a real
--      button (measured live: on one object a big invisible button takes every
--      click from the other buttons of that object).
--   S. The swap SOURCE picker: a unit that carries no attachment is no row
--      (verdict field `no_attachment`); the verdict itself is unchanged.
--   P. The swap PARTNER picker: the chosen source gets an amber ring
--      (Bridge.EQUIP_AID_CHOSEN_COLOR) and no hover area.
--   C. The relic claim: blocked neighbours do not move the Claim button.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local FREE = "Knight of Astaris"
local RAIDER = "Boneclaw Raider"
local CLUMSY = "Arcane Sentinel" -- Clumsy
local FOE = "Warden's Lancer"
local ITEM = "Feral Gauntlets" -- elite item
local SHIELD = "Great Shield" -- basic item
local HELMET = "Horned Helmet" -- elite item
local GAUNTLETS = "Feral Gauntlets"
local AXE = "Goredrinker Axe" -- basic item
local RELIC = "Boots of Celerity"

local said, told, vector_calls, objects, buttons, prompt_text
local orig_radius, orig_is_bot, orig_equip_menu, orig_reforge_item
local saved_player

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Placement.reset()
    Spells.reset()
    SpellsSwift.reset()
    State.placement.stage = "done"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Phases._action_mode = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge._charge_aid = nil
    Bridge._charge_flash = nil
    Bridge._equip_flash = nil
    Bridge._unit_buttons = {}
    State.current_phase = "deploy"
    State.initiative = "player1"
    State.active_player = "player1"
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    State.players.player1.echo = 10
    State.players.player1.hand = { ITEM }
    State.deploy_state = {
        active_deployer = "player1",
        sub_phase = "item_equip",
        staged = { player1 = {}, player2 = {} },
        done = { player1 = false, player2 = false },
        swapped = { player1 = {}, player2 = {} },
    }
end

before_each(function()
    _tts_mock.snapshot()
    orig_radius = Bridge.get_base_radius
    orig_is_bot = State.is_bot
    orig_equip_menu = Phases._prompt_deploy_equip
    orig_reforge_item = Phases._prompt_skill_reforge_item
    Bridge.get_base_radius = function()
        return 0.5
    end
    reset_all()
    said, told, vector_calls, objects, buttons, prompt_text = {}, {}, {}, {}, {}, nil
    Phases._prompt_deploy_equip = function(pk)
        said[#said + 1] = "<equip menu " .. tostring(pk) .. ">"
    end
    Phases._prompt_skill_reforge_item = function()
        said[#said + 1] = "<reforge item picker>"
    end
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _G.printToColor = function(msg, color)
        table.insert(told, { msg = tostring(msg), color = color })
    end
    _G.broadcastToAll = function() end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
    _G.UI.setAttribute = function(id, attr, val)
        if id == "enginePromptText" and attr == "text" then
            prompt_text = val
        end
    end
    _G.getObjectFromGUID = function(guid)
        return objects[guid] or _tts_mock.make_object({ guid = guid })
    end
    saved_player = _G.Player
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    Bridge.get_base_radius = orig_radius
    State.is_bot = orig_is_bot
    Phases._prompt_deploy_equip = orig_equip_menu
    Phases._prompt_skill_reforge_item = orig_reforge_item
    _G.Player = saved_player
    if UI_Decision.is_equip_confirm_active() then
        UI_Decision.resolve_equip_confirm("cancel")
    end
    State.hot_seat = true
    State._decision_auto_resolver = nil
    State.pending_decision = nil
    State._decision_queue = {}
    UI_Decision.hide()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee that records every
---createButton param (and whether a `scale` key was passed at all).
---opts: attachments, base_radius, scale (the standee's scale.x; false = no getScale)
local function card_unit(id, owner, card_name, pos, opts)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, sk in ipairs(card.skills or {}) do
        skills[#skills + 1] = { name = sk.name, level = sk.level }
    end
    opts = opts or {}
    State.add_test_unit({
        skills = skills,
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        guid = "standee_" .. id,
        stats = stats,
        max_health = stats.hp,
        health = stats.hp,
        base_radius = opts.base_radius or 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    for _, a in ipairs(opts.attachments or {}) do
        assert(CARD_DB[a], "fixture drift: no CARD_DB row for " .. a)
        local ok, why = EffectRegistry.equip_attachment(id, a, nil, { reason = "transfer" })
        assert(ok, "fixture: could not equip " .. a .. " on " .. id .. ": " .. tostring(why))
    end
    local obj = _tts_mock.make_object({ guid = "standee_" .. id })
    obj.type = "Generic"
    obj.getPosition = function()
        return { x = pos[1], y = pos[2], z = pos[3] }
    end
    obj.getGUID = function()
        return "standee_" .. id
    end
    if opts.scale == false then
        obj.getScale = nil
    elseif opts.scale ~= nil then
        obj.getScale = function()
            return { x = opts.scale, y = opts.scale, z = opts.scale }
        end
    end
    obj.createButton = function(b)
        local rec = { guid = "standee_" .. id, has_scale = false }
        for k, v in pairs(b) do
            rec[k] = v
            if k == "scale" then
                rec.has_scale = true
            end
        end
        buttons[#buttons + 1] = rec
    end
    obj.getButtons = function()
        local out = {}
        for _, b in ipairs(buttons) do
            if b.guid == "standee_" .. id then
                out[#out + 1] = { index = #out, click_function = b.click_function, rec = b }
            end
        end
        return out
    end
    obj.clearButtons = function()
        for i = #buttons, 1, -1 do
            if buttons[i].guid == "standee_" .. id then
                table.remove(buttons, i)
            end
        end
    end
    obj.removeButton = function(index)
        local k = -1
        for i, b in ipairs(buttons) do
            if b.guid == "standee_" .. id then
                k = k + 1
                if k == index then
                    table.remove(buttons, i)
                    return
                end
            end
        end
    end
    objects["standee_" .. id] = obj
    return id, obj
end

local function engage(a, b)
    local key = (a < b) and (a .. "|" .. b) or (b .. "|" .. a)
    Engagement._engaged_pairs[key] = { a, b }
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Actions.begin_activation(uid)
end

local function online()
    State.hot_seat = false
    local seats = { Red = { color = "Red", seated = true }, Blue = { color = "Blue", seated = true } }
    _G.Player = setmetatable({}, {
        __index = function(_, color)
            return seats[color]
        end,
    })
end

local function last_lines()
    return vector_calls[#vector_calls] or {}
end

local function is_green(c)
    return c[2] > 0.8 and c[1] < 0.5 and c[3] < 0.5
end
local function is_red(c)
    return c[1] > 0.8 and c[2] < 0.5 and c[3] < 0.5
end
local function is_chosen(c)
    return c[1] > 0.8 and c[2] > 0.55 and c[3] < 0.4
end
local function any(_c)
    return true
end

local function circles(lines)
    local out = {}
    for _, ln in ipairs(lines) do
        local pts = ln.points
        if type(pts) == "table" and #pts == 49 then
            local sx, sz = 0, 0
            for i = 1, 48 do
                sx, sz = sx + pts[i][1], sz + pts[i][3]
            end
            out[#out + 1] = { x = sx / 48, z = sz / 48, color = ln.color }
        end
    end
    return out
end

local function rings_at(lines, x, z, pred)
    local out = {}
    for _, c in ipairs(circles(lines)) do
        if math.abs(c.x - x) < 1e-3 and math.abs(c.z - z) < 1e-3 and pred(c.color) then
            out[#out + 1] = c
        end
    end
    return out
end

local function ring_at(lines, x, z, pred)
    return rings_at(lines, x, z, pred)[1]
end

local function buttons_on(id)
    local out = {}
    for _, b in ipairs(buttons) do
        if b.guid == "standee_" .. id then
            out[#out + 1] = b
        end
    end
    return out
end

---The side a unit's hover area must have: the ring's diameter in world units,
---times the measured button units per world unit, over the standee's scale.x.
local function expected_side(id, scale_x)
    local u = State.units[id]
    local r = Movement.to_tts(Movement.base_radius_of(u) + Bridge.CHARGE_AID_RING_GAP)
    return math.floor(2 * r * 416 / (scale_x or 1))
end

---Exactly one button on `id`, and it is a hover area.
local function assert_area(id, scale_x)
    local b = buttons_on(id)
    assert.are.equal(1, #b, id .. " carries exactly one button")
    b = b[1]
    assert.are.equal("", b.label, id .. ": no label")
    assert.are.equal("onUnitTargetClick", b.click_function, id)
    assert.are.equal(0, b.color[4], id .. ": invisible")
    assert.are.equal(0, b.font_color[4], id .. ": no visible text")
    assert.is_string(b.tooltip, id)
    assert.is_true(#b.tooltip > 0, id .. ": a tooltip")
    assert.are.same({ 0, Bridge.EQUIP_WHY_Y, 0 }, b.position, id .. ": centred, low, never spread")
    assert.is_false(b.has_scale, id .. ": no scale key at all")
    local side = expected_side(id, scale_x)
    assert.is_true(side > 0)
    assert.are.equal(side, b.width, id .. ": as wide as the ring")
    assert.are.equal(side, b.height, id .. ": square")
    return b
end

---Click `id` and return the line told to the seat (either channel).
local function click_line(id)
    told, said = {}, {}
    onUnitTargetClick(objects["standee_" .. id], "Red")
    local t = told[#told]
    if t then
        return t.msg
    end
    return said[#said]
end

local function by_unit(rows)
    local out = {}
    for _, r in ipairs(rows) do
        out[r.unit_id] = r
    end
    return out
end

-- ======================================================================
describe("S242 H. the hover area replaces the Why? button", function()
    it("H0. the constants", function()
        assert.are.equal(0.1, Bridge.EQUIP_WHY_Y)
        assert.are.equal(416, Bridge.BUTTON_UNITS_PER_WORLD)
        assert.is_nil(Bridge.EQUIP_WHY_SCALE, "the Why? button's scale is gone")
    end)

    it("H1. deploy equip: an invisible ring-sized area on each blocked unit; its tooltip is its click", function()
        online()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 }, { base_radius = 0.75, scale = 2 })
        card_unit("C", "player1", FREE, { 20, 1, 0 }, { attachments = { SHIELD }, scale = false })
        card_unit("D", "player1", CLUMSY, { 30, 1, 0 }, { scale = 0 })
        card_unit("E", "player2", FOE, { 10, 1, 1 })
        engage("B", "E")
        Phases._prompt_deploy_equip_target("player1", ITEM, nil)
        local d = State.pending_decision
        assert.are.equal("deploy_equip_target", d.type)
        UI_Decision.show(d)
        assert.are.equal("Target", buttons_on("A")[1].label)
        local b = assert_area("B", 2)
        assert_area("C", 1) -- no getScale: treated as 1
        assert_area("D", 1) -- scale 0: treated as 1
        assert.are.equal("Cannot equip " .. ITEM .. " to " .. FREE .. ": engaged with " .. FOE, b.tooltip)
        assert.are.equal("Cannot equip " .. ITEM .. " to " .. CLUMSY .. ": Clumsy", buttons_on("D")[1].tooltip)
        for _, id in ipairs({ "B", "C", "D" }) do
            local tip = buttons_on(id)[1].tooltip
            assert.are.equal(tip, click_line(id), id .. ": the tooltip is the click's line")
            assert.are.equal(d, State.pending_decision, "nothing is spent")
        end
        assert.is_not_nil(ring_at(last_lines(), 10, 1, is_red), "the click still outlines the enemy")
        local why = 0
        for _, e in ipairs(Bridge._unit_buttons) do
            if e.btn_type == "equip_why" then
                why = why + 1
            end
        end
        assert.are.equal(3, why, "the areas are booked for the clear")
        UI_Decision.resolve("cancel")
        assert.are.equal(0, #buttons, "the clear takes the areas")
    end)

    it("H2. Reforge, Barter, Call to Arms: the tooltip is the click's line", function()
        online()
        -- Reforge
        State.current_phase = "action"
        card_unit("A", "player1", "Auric Evenhand", { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 2, 1, 0 })
        card_unit("F", "player1", FREE, { 60, 1, 0 })
        Phases._prompt_skill_reforge_target("A", "Reforge", SHIELD)
        UI_Decision.show(State.pending_decision)
        local tip = assert_area("F").tooltip
        assert.truthy(tip:find("Cannot equip " .. SHIELD .. " to " .. FREE .. ": more than 6", 1, true), tip)
        assert.are.equal(tip, click_line("F"))

        -- Barter's ally slot
        State.pending_decision = nil
        State._decision_queue = {}
        reset_all()
        buttons, objects = {}, {}
        online()
        State.current_phase = "action"
        card_unit("c1", "player1", RAIDER, { 0, 1, 0 }, { attachments = { GAUNTLETS } })
        card_unit("a2", "player1", RAIDER, { 3, 1, 0 })
        card_unit("K", "player1", CLUMSY, { 6, 1, 0 })
        card_unit("W", "player1", FREE, { 9, 1, 0 }, { attachments = { AXE } })
        State.players.player1.deck = { "Other", HELMET }
        State.players.player1.hand = { "Barter" }
        activate("c1")
        Phases._action_spell("player1", "Barter", nil)
        State.resolve_decision({ card_name = HELMET })
        State.resolve_decision({ card_name = "c1|" .. GAUNTLETS })
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        UI_Decision.show(State.pending_decision)
        local wtip = assert_area("W").tooltip
        assert.are.equal("Cannot equip " .. HELMET .. " to " .. FREE .. ": already carries " .. AXE, wtip)
        assert.are.equal(wtip, click_line("W"))
        assert_area("K")
        assert.are.equal(buttons_on("K")[1].tooltip, click_line("K"))

        -- Call to Arms' ally slot
        State.pending_decision = nil
        State._decision_queue = {}
        reset_all()
        buttons, objects = {}, {}
        online()
        State.current_phase = "action"
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 })
        card_unit("E", "player2", FOE, { 10, 1, 1 })
        engage("B", "E")
        State.players.player1.deck = { HELMET }
        State.players.player1.hand = { "Call to Arms" }
        activate("A")
        Phases._action_spell("player1", "Call to Arms", nil)
        State.resolve_decision({ card_name = "play" })
        UI_Decision.show(State.pending_decision)
        local btip = assert_area("B").tooltip
        -- S261 (amended): the item is revealed before this picker now, so the line names it
        assert.are.equal("Cannot equip " .. HELMET .. " to " .. FREE .. ": engaged with " .. FOE, btip)
        assert.are.equal(btip, click_line("B"))
    end)

    it("H3. one function builds both lines (equip_why_line), for every picker type", function()
        assert.is_function(Bridge.equip_why_line)
        local rows = { { unit_id = "B", status = "blocked", reason = "Clumsy" } }
        card_unit("B", "player1", CLUMSY, { 0, 1, 0 })
        for _, case in ipairs({
            { "deploy_equip_target", { item_name = ITEM } },
            { "action_select_skill_reforge_target", { item_name = SHIELD } },
            { "action_select_spell_target", { equip_aid_item = HELMET } },
            { "deploy_swap_source", {} },
            { "deploy_swap_target", { attachment_name = AXE } },
            { "relic_claim", {} },
        }) do
            local e = Bridge.equip_why_entries("player1", rows, case[1], case[2])
            assert.are.equal(1, #e, case[1])
            assert.are.equal(Bridge.equip_why_line(case[1], case[2], CLUMSY, "Clumsy"), e[1].tooltip, case[1])
        end
        -- and the click reads the same function
        local orig = Bridge.equip_why_line
        finally(function()
            Bridge.equip_why_line = orig
        end)
        Bridge.equip_why_line = function()
            return "THE LINE"
        end
        State.pending_decision = nil
        State.set_pending_decision({
            type = "deploy_equip_target",
            player_key = "player1",
            context = { valid_targets = {}, item_name = ITEM, equip_aid = rows },
            callback = function() end,
        })
        assert.are.equal("THE LINE", click_line("B"))
    end)

    it("H4. the source names no visible label, no scale, no Why? anywhere in bridge.lua", function()
        local f = assert(io.open("lua/bridge.lua", "r"))
        local src = f:read("*a")
        f:close()
        local body = src:match("function Bridge%._paint_why%(.-\nend\n")
        assert.is_string(body, "Bridge._paint_why is in lua/bridge.lua")
        assert.is_nil(body:find("scale%s*="), "no scale key on a hover area")
        assert.truthy(body:find("if entry.tooltip ~= nil then%s+params.tooltip ="), "tooltip set under a guard")
        assert.is_nil(src:find('"Why?"', 1, true), 'no "Why?" label left')
        assert.is_nil(src:find("EQUIP_WHY_SCALE", 1, true))
    end)
end)

-- ======================================================================
describe("S242 N. a unit never carries a hover area and another button", function()
    it("N1. the attack painter (show_equip_buttons): a Target unit gets no area", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 })
        Bridge.show_equip_buttons("player1", { { unit_id = "A", card_name = FREE, attack_type = "equip" } }, {
            { unit_id = "A", status = "blocked", reason = "contradiction" },
            { unit_id = "B", status = "blocked", reason = "Clumsy" },
        }, "equip", "deploy_equip_target", { item_name = ITEM })
        assert.are.equal(1, #buttons_on("A"))
        assert.are.equal("Target", buttons_on("A")[1].label)
        assert_area("B")
        -- and straight through the painter, an area entry listed BEFORE the Target
        buttons = {}
        Bridge._unit_buttons = {}
        Bridge.show_attack_target_buttons({
            { unit_id = "A", card_name = FREE, attack_type = "equip_why", tooltip = "x" },
            { unit_id = "A", card_name = FREE, attack_type = "equip" },
        }, "equip")
        assert.are.equal(1, #buttons_on("A"))
        assert.are.equal("Target", buttons_on("A")[1].label)
    end)

    it("N2. the spell painter: a Target unit gets no area; areas are not counted", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 })
        local painted = Bridge.show_spell_target_buttons({ { unit_id = "A", card_name = FREE } }, {
            { unit_id = "A", card_name = FREE, attack_type = "equip_why", tooltip = "x" },
            { unit_id = "B", card_name = FREE, attack_type = "equip_why", tooltip = "y" },
        })
        assert.are.equal(1, painted)
        assert.are.equal(1, #buttons_on("A"))
        assert.are.equal("Target", buttons_on("A")[1].label)
        assert_area("B")
    end)

    it("N3. the claim painter: a Claim unit gets no area", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 })
        Bridge.show_claim_buttons("player1", { { unit_id = "A", husk_id = "h1" } }, {
            { unit_id = "A", card_name = FREE, attack_type = "equip_why", tooltip = "x" },
            { unit_id = "B", card_name = FREE, attack_type = "equip_why", tooltip = "y" },
        })
        assert.are.equal(1, #buttons_on("A"))
        assert.are.equal("Claim", buttons_on("A")[1].label)
        assert_area("B")
    end)
end)

-- ======================================================================
describe("S242 L. areas take no spot in a painter's spread", function()
    ---Spy on Bridge._spread_button_z: the `placed` list the painter uses.
    local function spy_placed()
        local orig = Bridge._spread_button_z
        local seen = {}
        Bridge._spread_button_z = function(obj, placed)
            seen.placed = placed
            return orig(obj, placed)
        end
        return seen, function()
            Bridge._spread_button_z = orig
        end
    end

    local function neighbours()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 0.3, 1, 0.2 })
        card_unit("C", "player1", FREE, { -0.3, 1, -0.2 })
        card_unit("T", "player1", FREE, { 0.1, 1, 0.3 })
    end
    local whys = {
        { unit_id = "B", card_name = FREE, attack_type = "equip_why", tooltip = "b" },
        { unit_id = "C", card_name = FREE, attack_type = "equip_why", tooltip = "c" },
    }

    it("L1. attack painter: the placed list holds the real buttons only; a Target never moves", function()
        neighbours()
        local seen, undo = spy_placed()
        finally(undo)
        local real = {
            { unit_id = "A", card_name = FREE, attack_type = "equip" },
            { unit_id = "T", card_name = FREE, attack_type = "equip" },
        }
        Bridge.show_attack_target_buttons(real, "equip")
        local pa, pt = buttons_on("A")[1].position, buttons_on("T")[1].position
        buttons = {}
        local list = { whys[1], real[1], whys[2], real[2] }
        Bridge.show_attack_target_buttons(list, "equip")
        assert.are.equal(2, #seen.placed, "only the two Targets took a spot")
        assert.are.same(pa, buttons_on("A")[1].position)
        assert.are.same(pt, buttons_on("T")[1].position)
        assert_area("B")
        assert_area("C")
    end)

    it("L2. spell painter: the same", function()
        neighbours()
        local seen, undo = spy_placed()
        finally(undo)
        Bridge.show_spell_target_buttons({ { unit_id = "A" }, { unit_id = "T" } }, whys)
        assert.are.equal(2, #seen.placed)
        assert_area("B")
        assert_area("C")
    end)

    it("L3. claim painter: a blocked row adds nothing to placed; the Claim is where it was", function()
        neighbours()
        local seen, undo = spy_placed()
        finally(undo)
        local claims = { { unit_id = "A", husk_id = "h1" }, { unit_id = "T", husk_id = "h1" } }
        Bridge.show_claim_buttons("player1", claims, nil)
        local pa, pt = buttons_on("A")[1].position, buttons_on("T")[1].position
        buttons = {}
        Bridge.show_claim_buttons("player1", claims, whys)
        assert.are.equal(2, #seen.placed, "only the two Claims took a spot")
        assert.are.same(pa, buttons_on("A")[1].position)
        assert.are.same(pt, buttons_on("T")[1].position)
        assert_area("B")
        assert_area("C")
    end)

    it("L4. the relic claim through its prompt: neighbours' areas leave the Claim alone", function()
        online()
        State.current_phase = "end_phase"
        State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
        State.relic_display = { RELIC }
        State.relic_deck = {}
        card_unit("A", "player1", FREE, { 1.2, 1, 0 })
        card_unit("B", "player1", FREE, { 1.2, 1, 0.9 })
        card_unit("E", "player2", FOE, { 2.4, 1, 1.8 })
        card_unit("D", "player1", FREE, { 1.2, 1, -0.9 }, { attachments = { RELIC } })
        engage("B", "E")
        Endgame._claiming_round("player1", "player2", false, false, function() end)
        local d = State.pending_decision
        assert.are.equal("relic_claim", d.type)
        UI_Decision.show(d)
        local claim = buttons_on("A")
        assert.are.equal(1, #claim)
        assert.are.equal("Claim", claim[1].label)
        assert.are.equal(0, claim[1].position[3], "the Claim is not pushed by its blocked neighbours")
        local tip = assert_area("B").tooltip
        assert.are.equal(tip, click_line("B"))
        assert_area("D")
    end)
end)

-- ======================================================================
describe("S242 S. the swap source picker drops units that carry nothing", function()
    ---Own: A (Shield) within 1" of B and C (carry nothing); D (Helmet) engaged
    ---with E; G (Axe) alone.
    local function swap_board()
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
        card_unit("B", "player1", FREE, { 1.5, 1, 0 })
        card_unit("C", "player1", FREE, { 0, 1, 1.5 })
        card_unit("D", "player1", FREE, { 1.5, 1, 1.5 }, { attachments = { HELMET } })
        card_unit("G", "player1", FREE, { 40, 1, 0 }, { attachments = { AXE } })
        card_unit("E", "player2", FOE, { 1.5, 1, 3 })
        engage("D", "E")
    end

    it("S1. the verdict marks them (unchanged otherwise); the aid drops them", function()
        swap_board()
        local r = by_unit(Phases.swap_sources_verdict("player1"))
        assert.is_true(r.B.no_attachment)
        assert.are.equal("blocked", r.B.status)
        assert.are.equal("carries no attachment", r.B.reason)
        assert.is_nil(r.G.no_attachment)
        assert.is_nil(r.A.no_attachment)
        assert.is_nil(r.D.no_attachment)
        Phases._prompt_deploy_swap_source("player1")
        local d = State.pending_decision
        assert.are.equal("deploy_swap_source", d.type)
        UI_Decision.show(d)
        assert.are.equal(0, #buttons_on("B"))
        assert.are.equal(0, #buttons_on("C"))
        assert.is_nil(ring_at(last_lines(), 1.5, 0, any), "no ring on B")
        assert.is_nil(ring_at(last_lines(), 0, 1.5, any), "no ring on C")
        assert_area("D")
        assert_area("G")
        assert.is_not_nil(ring_at(last_lines(), 40, 0, is_red), "a unit that carries something stays red")
        assert.is_not_nil(ring_at(last_lines(), 0, 0, is_green))
        assert.truthy(prompt_text:find("(1 of 3 can)", 1, true), prompt_text)
        -- the offered list (what a bot reads) is unchanged
        assert.are.same({ { unit_id = "A", card_name = FREE, attack_type = "swap" } }, d.context.valid_targets)
    end)

    it("S2. the field decides, not the reason text", function()
        swap_board()
        local orig = Phases.swap_sources_verdict
        finally(function()
            Phases.swap_sources_verdict = orig
        end)
        Phases.swap_sources_verdict = function(pk)
            local rows = orig(pk)
            for _, row in ipairs(rows) do
                if row.unit_id == "B" then
                    row.no_attachment = nil -- the text stays "carries no attachment"
                elseif row.unit_id == "G" then
                    row.no_attachment = true -- the text stays 'no ally within 1"'
                end
            end
            return rows
        end
        Phases._prompt_deploy_swap_source("player1")
        local ids = {}
        for _, row in ipairs(State.pending_decision.context.equip_aid) do
            ids[row.unit_id] = true
        end
        assert.is_true(ids.B, "no flag: kept, whatever the text")
        assert.is_nil(ids.G, "flagged: dropped, whatever the text")
        assert.is_nil(ids.C)
    end)
end)

-- ======================================================================
describe("S242 P. the swap partner picker rings the chosen source", function()
    it("P0. the chosen colour is its own", function()
        local c = Bridge.EQUIP_AID_CHOSEN_COLOR
        assert.is_table(c)
        assert.is_true(is_chosen(c))
        assert.is_false(is_green(c))
        assert.is_false(is_red(c))
        assert.are_not.same(Bridge.MOVE_PREVIEW_COLORS.ok, c)
        assert.are_not.same(Bridge.MOVE_PREVIEW_COLORS.refused, c)
    end)

    it("P1. the source gets the chosen ring and no button", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
        card_unit("B", "player1", FREE, { 1.5, 1, 0 })
        card_unit("G", "player1", FREE, { 40, 1, 0 })
        Phases._prompt_deploy_swap_target("player1", "A", 1)
        local d = State.pending_decision
        assert.are.equal("deploy_swap_target", d.type)
        UI_Decision.show(d)
        local at_a = rings_at(last_lines(), 0, 0, any)
        assert.are.equal(1, #at_a, "one ring on the source")
        assert.is_true(is_chosen(at_a[1].color))
        assert.are.same(Bridge.EQUIP_AID_CHOSEN_COLOR, at_a[1].color)
        assert.are.equal(0, #buttons_on("A"))
        assert.is_not_nil(ring_at(last_lines(), 1.5, 0, is_green))
        assert_area("G")
    end)

    it("P2. a source that is also a row: the chosen ring replaces its ring; no area", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 5, 1, 0 })
        local rows = {
            { unit_id = "A", status = "blocked", reason = "x" },
            { unit_id = "B", status = "blocked", reason = "y" },
        }
        local lines = Bridge._equip_aid_lines({
            type = "deploy_swap_target",
            context = { source_id = "A", equip_aid = rows },
        })
        local at_a = rings_at(lines, 0, 0, any)
        assert.are.equal(1, #at_a)
        assert.is_true(is_chosen(at_a[1].color))
        assert.is_not_nil(ring_at(lines, 5, 0, is_red))
        local e = Bridge.equip_why_entries("player1", rows, "deploy_swap_target", { source_id = "A" })
        assert.are.equal(1, #e)
        assert.are.equal("B", e[1].unit_id)
        -- only the partner picker rings a chosen unit
        local src_lines = Bridge._equip_aid_lines({
            type = "deploy_swap_source",
            context = { source_id = "A", equip_aid = rows },
        })
        local at_a2 = rings_at(src_lines, 0, 0, any)
        assert.are.equal(1, #at_a2)
        assert.is_true(is_red(at_a2[1].color))
    end)

    it("P3. through the partner prompt: a verdict that lists the source paints it no area", function()
        -- Today's verdict never lists the source; this pins the prompt's own
        -- hand-off of `source_id` should a future verdict do so.
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
        card_unit("B", "player1", FREE, { 1.5, 1, 0 })
        local orig = Phases.swap_partners_verdict
        finally(function()
            Phases.swap_partners_verdict = orig
        end)
        Phases.swap_partners_verdict = function(pk, source_id, give_index)
            local rows = orig(pk, source_id, give_index)
            table.insert(
                rows,
                1,
                { unit_id = source_id, card_name = FREE, status = "blocked", reason = "is the source" }
            )
            return rows
        end
        Phases._prompt_deploy_swap_target("player1", "A", 1)
        local d = State.pending_decision
        assert.are.equal("deploy_swap_target", d.type)
        UI_Decision.show(d)
        assert.are.equal(0, #buttons_on("A"), "the chosen source carries no hover area")
        local at_a = rings_at(last_lines(), 0, 0, any)
        assert.are.equal(1, #at_a)
        assert.is_true(is_chosen(at_a[1].color))
        assert.are.equal(nil, click_line("A"), "and a click on it tells nothing")
    end)
end)
