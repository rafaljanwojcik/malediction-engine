-- S240: the equip aid (owner, 2026-12-13). When a seat picks the bearer of an
-- item by clicking a unit, every own unit on the battlefield is classified:
--
--   V. Phases.equip_targets_verdict -- one row per own unit, "ok" or "blocked"
--      with a plain reason: "engaged with <enemy>" (that enemy is the
--      blocker), "already carries <item or relic>", "Clumsy". A unit deployed
--      this round may take an item while engaged during the deploy phase (D6).
--      Phases._get_equip_targets returns exactly the "ok" rows it always did.
--   U. The picker (deploy equip, Reforge): for a human seat, a green ring and
--      the Target button on each unit that can take the item, a red ring and a
--      hover area (S242: an invisible button the ring's size, the reason as its
--      tooltip) on each one that cannot. Its click spends nothing,
--      keeps the prompt and tells only that seat why (and outlines the enemy it
--      is engaged with for a few seconds). Rings and buttons go with the
--      prompt. A bot or agent seat gets neither. The prompt counts them.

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

local ITEM = "Feral Gauntlets" -- an elite item (2 echo)
local SHIELD = "Great Shield" -- a basic item
local RELIC = "Boots of Celerity"
local FREE = "Knight of Astaris"
local CLUMSY = "Arcane Sentinel" -- Clumsy
local FOE = "Warden's Lancer"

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
    Terrain.reset()
    Placement.reset()
    State.placement.stage = "done"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Phases._action_mode = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge._charge_aid = nil
    Bridge._charge_flash = nil
    Bridge._equip_flash = nil
    Bridge._unit_buttons = {}
    State.current_phase = "deploy"
    State.active_player = "player1"
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    State.players.player1.echo = 10
    State.players.player1.hand = { ITEM }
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
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee that records its buttons.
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
        base_radius = 0.5,
        attachments = opts.attachments,
        deployed_this_round = opts.deployed_this_round,
    })
    local obj = _tts_mock.make_object({ guid = "standee_" .. id })
    obj.type = "Generic"
    obj.getPosition = function()
        return { x = pos[1], y = pos[2], z = pos[3] }
    end
    obj.getGUID = function()
        return "standee_" .. id
    end
    obj.createButton = function(b)
        buttons[#buttons + 1] = {
            guid = "standee_" .. id,
            label = b.label,
            tooltip = b.tooltip,
            color = b.color,
            scale = b.scale,
            click_function = b.click_function,
        }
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

---Own: A free, B engaged with the enemy E, C already carrying a Great Shield,
---D Clumsy. Enemy: E.
local function board()
    card_unit("A", "player1", FREE, { 0, 1, 0 })
    card_unit("B", "player1", FREE, { 10, 1, 0 })
    card_unit("C", "player1", FREE, { 20, 1, 0 }, { attachments = { SHIELD } })
    card_unit("D", "player1", CLUMSY, { 30, 1, 0 })
    card_unit("E", "player2", FOE, { 10, 1, 1 })
    engage("B", "E")
end

local function by_unit(rows)
    local out = {}
    for _, r in ipairs(rows) do
        out[r.unit_id] = r
    end
    return out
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

local function ring_at(lines, x, z, pred)
    for _, c in ipairs(circles(lines)) do
        if math.abs(c.x - x) < 1e-3 and math.abs(c.z - z) < 1e-3 and pred(c.color) then
            return c
        end
    end
    return nil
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

local function flush()
    for _ = 1, 5000 do
        if _tts_mock.wait_time_step() == 0 then
            return
        end
    end
end

---The deploy equip picker for ITEM, raised the way a drop raises it.
local function open_picker()
    Phases._prompt_deploy_equip_target("player1", ITEM, nil)
    local d = State.pending_decision
    assert.is_table(d)
    assert.are.equal("deploy_equip_target", d.type)
    UI_Decision.show(d)
    return d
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

-- ======================================================================
describe("S240 V. Phases.equip_targets_verdict", function()
    it("V1. one row per own unit: ok, engaged (with the blocker), already carries, Clumsy", function()
        board()
        local rows = Phases.equip_targets_verdict("player1", ITEM)
        local r = by_unit(rows)
        assert.are.equal(4, #rows, "own units only")
        assert.is_nil(r.E, "an enemy is never a row")
        assert.are.equal("ok", r.A.status)
        assert.is_nil(r.A.reason)
        assert.are.equal("blocked", r.B.status)
        assert.are.equal("engaged with " .. FOE, r.B.reason)
        assert.are.equal("E", r.B.blocker_id)
        assert.are.equal("blocked", r.C.status)
        assert.are.equal("already carries " .. SHIELD, r.C.reason)
        assert.are.equal("blocked", r.D.status)
        assert.are.equal("Clumsy", r.D.reason)
        assert.are.equal(FREE, r.A.card_name)
    end)

    it("V2. deploy phase: a unit deployed this round may take an item while engaged", function()
        board()
        State.units.B.deployed_this_round = true
        local r = by_unit(Phases.equip_targets_verdict("player1", ITEM, { deploy_phase = true }))
        assert.are.equal("ok", r.B.status)
        -- outside the deploy phase (Reforge) the engagement still blocks it
        local r2 = by_unit(Phases.equip_targets_verdict("player1", ITEM))
        assert.are.equal("blocked", r2.B.status)
        -- and in the deploy phase a unit NOT deployed this round stays blocked
        State.units.B.deployed_this_round = false
        local r3 = by_unit(Phases.equip_targets_verdict("player1", ITEM, { deploy_phase = true }))
        assert.are.equal("engaged with " .. FOE, r3.B.reason)
    end)

    it("V3. relics: a second relic names the relic held; an item holder may take a relic", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { RELIC } })
        card_unit("C", "player1", FREE, { 20, 1, 0 }, { attachments = { SHIELD } })
        local r = by_unit(Phases.equip_targets_verdict("player1", RELIC))
        assert.are.equal("already carries " .. RELIC, r.A.reason)
        assert.are.equal("ok", r.C.status)
    end)

    it("V4. a dead item: no rows and the reason, as _get_equip_targets gives it", function()
        board()
        for _, sk in ipairs(CARD_DB[ITEM].skills) do
            EffectRegistry.UNIMPLEMENTED_SKILLS[sk.name] = true
        end
        local rows, why = Phases.equip_targets_verdict("player1", ITEM)
        local list, why2 = Phases._get_equip_targets("player1", ITEM)
        assert.are.same({}, rows)
        assert.are.same({}, list)
        assert.is_string(why)
        assert.are.equal(why, why2)
    end)

    it("V5. _get_equip_targets returns exactly the ok rows, in order, on a sweep", function()
        -- The old filter, verbatim in behaviour, as the reference.
        local function reference(pk, item_name, opts)
            local out = {}
            local deploy_phase = (opts and opts.deploy_phase) == true
            local is_relic = CARD_DB[item_name].card_type == "relic"
            for uid, unit in pairs(State.units) do
                if unit.owner == pk then
                    local engaged = Engagement.is_engaged(uid) and true or false
                    local eng_ok = (not engaged) or (deploy_phase and unit.deployed_this_round == true)
                    local clumsy = false
                    for _, s in ipairs(unit.skills or {}) do
                        if s.name == "Clumsy" then
                            clumsy = true
                        end
                    end
                    local items, relics = 0, 0
                    for _, a in ipairs(unit.attachments or {}) do
                        if CARD_DB[a] and CARD_DB[a].card_type == "relic" then
                            relics = relics + 1
                        else
                            items = items + 1
                        end
                    end
                    local room = is_relic and relics < 1 or (not is_relic and items < 1)
                    if eng_ok and not clumsy and room then
                        out[#out + 1] = { unit_id = uid, card_name = unit.card_name, attack_type = "equip" }
                    end
                end
            end
            return out
        end
        local loadouts = { {}, { SHIELD }, { RELIC }, { SHIELD, RELIC } }
        local checked = 0
        for mask = 0, 63 do
            reset_all()
            local n = 0
            for i = 1, 3 do
                local bits = math.floor(mask / (4 ^ (i - 1))) % 4
                local id = "U" .. i
                card_unit(
                    id,
                    "player1",
                    (bits == 3) and CLUMSY or FREE,
                    { i * 10, 1, 0 },
                    { attachments = loadouts[(mask + i) % 4 + 1], deployed_this_round = (bits % 2 == 1) }
                )
                if bits >= 2 then
                    engage(id, "E")
                end
                n = n + 1
            end
            card_unit("E", "player2", FOE, { 0, 1, 5 })
            for _, item in ipairs({ ITEM, RELIC }) do
                for _, opts in ipairs({ { deploy_phase = true }, {}, { deploy_phase = false } }) do
                    local got = Phases._get_equip_targets("player1", item, opts)
                    assert.are.same(reference("player1", item, opts), got, "mask " .. mask .. " item " .. item)
                    local oks = {}
                    for _, r in ipairs(Phases.equip_targets_verdict("player1", item, opts)) do
                        if r.status == "ok" then
                            oks[#oks + 1] = r.unit_id
                        end
                    end
                    local ids = {}
                    for _, e in ipairs(got) do
                        ids[#ids + 1] = e.unit_id
                    end
                    assert.are.same(ids, oks)
                    checked = checked + 1
                end
            end
            assert.are.equal(3, n)
        end
        assert.are.equal(64 * 6, checked)
    end)

    it("V6. Reforge: out of range and rank are their own reasons; the list is the ok rows", function()
        card_unit("A", "player1", "Auric Evenhand", { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 2, 1, 0 })
        card_unit("F", "player1", FREE, { 60, 1, 0 })
        local rows = by_unit(Phases.reforge_targets_verdict("A", SHIELD, 6))
        assert.are.equal("ok", rows.B.status)
        assert.are.equal("blocked", rows.F.status)
        assert.truthy(rows.F.reason:find('more than 6" from', 1, true), rows.F.reason)
        local list = Phases._get_reforge_targets("A", SHIELD, 6)
        local ids = {}
        for _, e in ipairs(list) do
            ids[e.unit_id] = e.attack_type
        end
        assert.are.equal("reforge", ids.B)
        assert.is_nil(ids.F)
    end)
end)

-- ======================================================================
describe("S240 U. the equip picker", function()
    it("U1. human seat: Target + green ring on the able, hover area + red ring on the rest", function()
        board()
        open_picker()
        assert.are.equal("Target", buttons_on("A")[1].label)
        for _, id in ipairs({ "B", "C", "D" }) do
            local b = buttons_on(id)
            assert.are.equal(1, #b, id)
            -- S242: the hover area -- no label, invisible, no scale key
            assert.are.equal("", b[1].label, id)
            assert.are.equal(0, b[1].color[4], id .. " is invisible")
            assert.is_nil(b[1].scale, "a hover area carries no scale")
            assert.is_string(b[1].tooltip, id)
        end
        assert.are.equal(0, #buttons_on("E"), "no button on the enemy")
        local lines = last_lines()
        assert.is_not_nil(ring_at(lines, 0, 0, is_green), "green ring on A")
        assert.is_not_nil(ring_at(lines, 10, 0, is_red), "red ring on B")
        assert.is_not_nil(ring_at(lines, 20, 0, is_red), "red ring on C")
        assert.is_not_nil(ring_at(lines, 30, 0, is_red), "red ring on D")
        assert.is_nil(ring_at(lines, 10, 1, is_red), "the blocker is not outlined before a click")
    end)

    it("U2. prompt counts the able out of all", function()
        board()
        open_picker()
        assert.are.equal(
            "EQUIP — Click a highlighted friendly unit to equip " .. ITEM .. " (1 of 4 can take it), or Cancel",
            prompt_text
        )
    end)

    it("U3. a hover-area click spends nothing, keeps the prompt, tells only the owner, outlines the enemy", function()
        online()
        board()
        local d = open_picker()
        local echo = State.players.player1.echo
        said = {}
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(d, State.pending_decision, "the decision stays pending")
        assert.is_false(UI_Decision.is_equip_confirm_active(), "no equip-confirm dialog")
        assert.are.equal(echo, State.players.player1.echo, "no echo spent")
        assert.are.same({ ITEM }, State.players.player1.hand)
        assert.are.equal(1, #told)
        assert.are.equal("Red", told[1].color)
        assert.are.equal("Cannot equip " .. ITEM .. " to " .. FREE .. ": engaged with " .. FOE, told[1].msg)
        for _, m in ipairs(said) do
            assert.is_nil(m:find("Cannot equip", 1, true), "never to every seat online: " .. m)
        end
        assert.is_not_nil(ring_at(last_lines(), 10, 1, is_red), "the enemy outlined")
        assert.are.equal("", buttons_on("B")[1].label, "the buttons stay")
        assert.are.equal("Target", buttons_on("A")[1].label)
        local asked = {}
        for i = 1, _tts_mock.wait_time_pending() do
            asked[_tts_mock.wait_time_seconds(i)] = true
        end
        assert.is_true(asked[Bridge.CHARGE_FLASH_REFUSED_S], "the refused charge click's timer")
        flush()
        assert.is_nil(ring_at(last_lines(), 10, 1, is_red), "the outline goes after a few seconds")
        assert.is_not_nil(ring_at(last_lines(), 10, 0, is_red), "the unit's own ring stays")
        -- a non-engagement reason outlines nothing
        onUnitTargetClick(objects.standee_D, "Red")
        assert.are.equal("Cannot equip " .. ITEM .. " to " .. CLUMSY .. ": Clumsy", told[2].msg)
        assert.is_nil(ring_at(last_lines(), 10, 1, is_red))
        -- the other seat's click is ignored
        onUnitTargetClick(objects.standee_C, "Blue")
        assert.are.equal(2, #told)
    end)

    it("U4. an able unit's click still opens the equip-confirm dialog; rings and buttons go", function()
        board()
        open_picker()
        onUnitTargetClick(objects.standee_A, "Red")
        assert.is_true(UI_Decision.is_equip_confirm_active())
        assert.are.equal("deploy_equip_target", State.pending_decision.type)
        assert.are.equal(0, #buttons)
        assert.are.equal(0, #circles(last_lines()), "no rings while the dialog is up")
        -- the dialog's Cancel: the card goes back, rings and buttons stay gone
        UI_Decision.resolve_equip_confirm("cancel")
        assert.are.equal(0, #buttons)
        assert.are.equal(0, #circles(last_lines()))
    end)

    it("U5. the prompt's Cancel and a confirmed equip take the rings and buttons away", function()
        board()
        open_picker()
        onUnitTargetClick(objects.standee_B, "Red") -- an outline up too
        UI_Decision.resolve("cancel")
        assert.are.equal(0, #buttons)
        assert.are.equal(0, #circles(last_lines()))
        assert.is_nil(Bridge._equip_flash, "the outline ends with the picker, not only out of sight")
        flush()
        -- confirmed
        reset_all()
        board()
        open_picker()
        onUnitTargetClick(objects.standee_A, "Red")
        UI_Decision.resolve_equip_confirm("confirm")
        assert.are.equal(0, #circles(last_lines()))
        local wears = false
        for _, a in ipairs(State.units.A.attachments) do
            wears = wears or a == ITEM
        end
        assert.is_true(wears, "the confirmed equip happened")
    end)

    it("U6. a bot or agent seat: Target buttons only, no hover areas, no rings", function()
        State.is_bot = function(pk)
            return pk == "player1"
        end
        board()
        open_picker()
        assert.are.equal("Target", buttons_on("A")[1].label)
        for _, id in ipairs({ "B", "C", "D" }) do
            assert.are.equal(0, #buttons_on(id), id)
        end
        assert.are.equal(0, #circles(last_lines()))
        assert.is_nil(Bridge.equip_aid_decision())
    end)

    it("U7. Reforge's picker gets the same aid, with its own reasons", function()
        State.current_phase = "action"
        card_unit("A", "player1", "Auric Evenhand", { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 2, 1, 0 })
        card_unit("F", "player1", FREE, { 60, 1, 0 })
        Phases._prompt_skill_reforge_target("A", "Reforge", SHIELD)
        local d = State.pending_decision
        assert.are.equal("action_select_skill_reforge_target", d.type)
        UI_Decision.show(d)
        assert.truthy(prompt_text:find("(2 of 3 can take it)", 1, true), prompt_text)
        assert.are.equal("", buttons_on("F")[1].label)
        assert.is_not_nil(ring_at(last_lines(), 60, 0, is_red))
        onUnitTargetClick(objects.standee_F, "Red")
        assert.are.equal(d, State.pending_decision)
        local last = said[#said]
        assert.truthy(last:find("Cannot equip " .. SHIELD .. " to " .. FREE .. ": more than 6", 1, true), last)
        UI_Decision.resolve("cancel")
        assert.are.equal(0, #circles(last_lines()))
    end)
end)
