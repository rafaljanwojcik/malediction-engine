-- S241: the equip aid (S240) on the remaining pickers where a seat clicks a
-- friendly unit to receive, give or claim an attachment (owner, 2026-12-13).
--
--   SS. The attachment swap's SOURCE picker (deploy_swap_source):
--       Phases.swap_sources_verdict -- every own unit, "ok" or "blocked" with
--       "carries no attachment", "already swapped <names> this deploy phase",
--       "engaged with <enemy>", "Clumsy", 'no ally within 1"', 'every ally
--       within 1" is engaged or Clumsy', 'no ally within 1" has room for
--       <names>, or one of the same kind it may still swap'.
--       Phases._get_swap_sources is built on it.
--   SP. The swap's PARTNER picker (deploy_swap_target):
--       Phases.swap_partners_verdict -- every own unit but the source:
--       "engaged with <enemy>", "Clumsy", 'more than 1" from <source>',
--       "already carries <names> and has nothing of the same kind it may still
--       swap". Phases._get_swap_partners is built on it.
--   RC. The relic claim (relic_claim): Endgame.claim_verdict -- every own
--       unit with a claim "ok"; a unit within 2" of a husk that cannot claim
--       "blocked" with the end phase's own words (Endgame.tell_failed_claims
--       is built on it too). Endgame._find_valid_claims is built on it.
--   SB. Barter's and Call to Arms' ally slot (action_select_spell_target):
--       the slot's candidate_filter returns the reason with its refusal, and
--       Phases._get_valid_spell_targets hands those back as its second value.
--       Call to Arms: "engaged with <enemy>" (FAQ July 2026: no engaged
--       bearer), "Clumsy", "already carries <items>". Barter: "Clumsy",
--       "already carries <items>" (FAQ: an engaged ally may take it).
--   UI. Each picker, for a human seat: green ring + its own button on an able
--       unit, red ring + a hover area (S242: an invisible button, the reason as
--       its tooltip) on a blocked one, a count in the prompt. Its click spends
--       nothing, keeps the prompt, tells only that seat. A bot or agent seat:
--       no hover areas, no rings. S242: the swap source picker leaves out a
--       unit that carries nothing.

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
local AURIC = "Auric Evenhand" -- Man-at-Arms: two items
local SHIELD = "Great Shield" -- basic item
local HELMET = "Horned Helmet" -- elite item
local GAUNTLETS = "Feral Gauntlets" -- elite item
local AXE = "Goredrinker Axe" -- basic item
local RELIC = "Boots of Celerity"

local said, told, vector_calls, objects, buttons, prompt_text, btn1_text
local orig_radius, orig_is_bot, orig_equip_menu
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
    Bridge.get_base_radius = function()
        return 0.5
    end
    reset_all()
    said, told, vector_calls, objects, buttons, prompt_text, btn1_text = {}, {}, {}, {}, {}, nil, nil
    Phases._prompt_deploy_equip = function(pk)
        said[#said + 1] = "<equip menu " .. tostring(pk) .. ">"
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
        if id == "enginePromptBtn1" and attr == "text" then
            btn1_text = val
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
    _G.Player = saved_player
    State.hot_seat = true
    State._decision_auto_resolver = nil
    State.pending_decision = nil
    State._decision_queue = {}
    UI_Decision.hide()
    Events.restore(PRISTINE_EVENTS)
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
        health = stats.hp,
        base_radius = 0.5,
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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Actions.begin_activation(uid)
end

---The pre-S241 Phases._swap_unit_rows, kept here as SS3's and SP2's
---reference (it had no caller left once the verdicts built the lists): the
---units `pred` keeps, sorted by id, as {unit_id, card_name, attack_type="swap"}.
local function old_swap_unit_rows(pred)
    local ids = {}
    for uid, unit in pairs(State.units) do
        if pred(uid, unit) then
            ids[#ids + 1] = uid
        end
    end
    table.sort(ids)
    local out = {}
    for _, uid in ipairs(ids) do
        out[#out + 1] = { unit_id = uid, card_name = State.units[uid].card_name, attack_type = "swap" }
    end
    return out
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

local function online()
    State.hot_seat = false
    local seats = { Red = { color = "Red", seated = true }, Blue = { color = "Blue", seated = true } }
    _G.Player = setmetatable({}, {
        __index = function(_, color)
            return seats[color]
        end,
    })
end

local function bot_p1()
    State.is_bot = function(pk)
        return pk == "player1"
    end
end

local function assert_why(id)
    local b = buttons_on(id)
    assert.are.equal(1, #b, id .. " has one button")
    -- S242: the hover area -- no label, invisible, no scale key
    assert.are.equal("", b[1].label, id)
    assert.are.equal("onUnitTargetClick", b[1].click_function, id)
    assert.are.equal(0, b[1].color[4], id .. " is invisible")
    assert.is_nil(b[1].scale, id .. ": a hover area carries no scale")
end

-- ======================================================================
-- SS. swap source
-- ======================================================================

---Own: A (Great Shield) within 1" of B (carries nothing) and C (carries
---nothing); D (Horned Helmet) engaged with the enemy E; G (Axe) alone, far away.
local function swap_board()
    card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
    card_unit("B", "player1", FREE, { 1.5, 1, 0 })
    card_unit("C", "player1", FREE, { 0, 1, 1.5 })
    card_unit("D", "player1", FREE, { 1.5, 1, 1.5 }, { attachments = { HELMET } })
    card_unit("G", "player1", FREE, { 40, 1, 0 }, { attachments = { AXE } })
    card_unit("E", "player2", FOE, { 1.5, 1, 3 })
    engage("D", "E")
end

describe("S241 SS. Phases.swap_sources_verdict", function()
    it("SS1. one row per own unit, with the swap's own reasons", function()
        swap_board()
        local rows = Phases.swap_sources_verdict("player1")
        local r = by_unit(rows)
        assert.are.equal(5, #rows, "own units only")
        assert.is_nil(r.E)
        assert.are.equal("ok", r.A.status)
        assert.are.equal("carries no attachment", r.B.reason)
        assert.are.equal("carries no attachment", r.C.reason)
        assert.are.equal("blocked", r.D.status)
        assert.are.equal("engaged with " .. FOE, r.D.reason)
        assert.are.equal("E", r.D.blocker_id)
        assert.are.equal('no ally within 1"', r.G.reason)
        -- sorted by unit id, as the painted list is
        local ids = {}
        for _, row in ipairs(rows) do
            ids[#ids + 1] = row.unit_id
        end
        assert.are.same({ "A", "B", "C", "D", "G" }, ids)
    end)

    it("SS2. already swapped, Clumsy, neighbours all engaged or Clumsy, neighbours full", function()
        -- A: its Shield already moved this phase.
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
        State.deploy_state.swapped.player1[Phases._swap_ledger_key("A", 1)] = true
        -- K: Clumsy (registry transfer is refused for Clumsy, so the list is written directly)
        card_unit("K", "player1", CLUMSY, { 20, 1, 0 })
        State.units.K.attachments = { AXE }
        -- M: the only ally within 1" is engaged
        card_unit("M", "player1", FREE, { 30, 1, 0 }, { attachments = { AXE } })
        card_unit("N", "player1", FREE, { 31.5, 1, 0 })
        card_unit("E", "player2", FOE, { 31.5, 1, 1.5 })
        engage("N", "E")
        -- P: the ally within 1" carries a Helmet already moved (full, nothing free to exchange)
        card_unit("P", "player1", FREE, { 50, 1, 0 }, { attachments = { AXE } })
        card_unit("Q", "player1", FREE, { 51.5, 1, 0 }, { attachments = { HELMET } })
        State.deploy_state.swapped.player1[Phases._swap_ledger_key("Q", 1)] = true
        local r = by_unit(Phases.swap_sources_verdict("player1"))
        assert.are.equal("already swapped " .. SHIELD .. " this deploy phase", r.A.reason)
        assert.are.equal("Clumsy", r.K.reason)
        assert.are.equal('every ally within 1" is engaged or Clumsy', r.M.reason)
        assert.are.equal(
            'no ally within 1" has room for ' .. AXE .. ", or one of the same kind it may still swap",
            r.P.reason
        )
        assert.are.equal("already swapped " .. HELMET .. " this deploy phase", r.Q.reason)
    end)

    it("SS3. _get_swap_sources is exactly the ok rows, and the old list, on a sweep", function()
        -- The pre-S241 filter, verbatim, as the reference.
        local function reference(pk)
            return old_swap_unit_rows(function(uid, unit)
                return unit.owner == pk and #Phases._get_swap_attachments(pk, uid) > 0
            end)
        end
        local loadouts = { {}, { SHIELD }, { RELIC }, { SHIELD, RELIC }, { HELMET } }
        local checked = 0
        for mask = 0, 80 do
            reset_all()
            for i = 1, 4 do
                local bits = math.floor(mask / (3 ^ (i - 1))) % 3
                local id = "U" .. i
                card_unit(
                    id,
                    "player1",
                    (i == 4 and bits == 2) and AURIC or FREE,
                    { (i % 2) * 1.5 + ((mask % 2 == 1 and i == 3) and 5 or 0), 1, math.floor((i - 1) / 2) * 1.5 },
                    { attachments = loadouts[(mask + i) % 5 + 1] }
                )
                if bits == 1 then
                    engage(id, "E")
                end
            end
            card_unit("E", "player2", FOE, { 0, 1, 9 })
            if mask % 3 == 0 then
                State.deploy_state.swapped.player1[Phases._swap_ledger_key("U1", 1) or "x"] = true
            end
            local got = Phases._get_swap_sources("player1")
            assert.are.same(reference("player1"), got, "mask " .. mask)
            local oks = {}
            for _, row in ipairs(Phases.swap_sources_verdict("player1")) do
                if row.status == "ok" then
                    oks[#oks + 1] = row.unit_id
                end
                assert.is_true(row.status == "ok" or type(row.reason) == "string", "every blocked row says why")
            end
            local ids = {}
            for _, e in ipairs(got) do
                ids[#ids + 1] = e.unit_id
            end
            assert.are.same(ids, oks, "mask " .. mask)
            checked = checked + 1
        end
        assert.are.equal(81, checked)
    end)
end)

-- ======================================================================
-- SP. swap partner
-- ======================================================================

describe("S241 SP. Phases.swap_partners_verdict", function()
    it("SP1. every own unit but the source, with the partner's reasons", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 }, { attachments = { SHIELD } })
        card_unit("B", "player1", FREE, { 1.5, 1, 0 }) -- room: ok
        card_unit("C", "player1", FREE, { -1.5, 1, 0 }, { attachments = { HELMET } }) -- exchange: ok
        card_unit("D", "player1", FREE, { 0, 1, 1.5 }) -- engaged
        card_unit("F", "player1", FREE, { 30, 1, 0 }) -- far
        card_unit("H", "player1", FREE, { 0, 1, -1.5 }, { attachments = { AXE } }) -- Axe already moved
        card_unit("E", "player2", FOE, { 0, 1, 3 })
        card_unit("K", "player1", CLUMSY, { 1.2, 1, 1.2 })
        engage("D", "E")
        State.deploy_state.swapped.player1[Phases._swap_ledger_key("H", 1)] = true
        local rows = Phases.swap_partners_verdict("player1", "A", 1)
        local r = by_unit(rows)
        assert.is_nil(r.A, "never the source")
        assert.is_nil(r.E, "never an enemy")
        assert.are.equal("ok", r.B.status)
        assert.are.equal("ok", r.C.status)
        assert.are.equal("engaged with " .. FOE, r.D.reason)
        assert.are.equal("E", r.D.blocker_id)
        assert.are.equal('more than 1" from ' .. FREE, r.F.reason)
        assert.are.equal("Clumsy", r.K.reason)
        assert.are.equal("already carries " .. AXE .. " and has nothing of the same kind it may still swap", r.H.reason)
    end)

    it("SP2. _get_swap_partners is exactly the ok rows, and the old list, on a sweep", function()
        local function reference(pk, source_id, give_index)
            local a_unit = State.units[source_id]
            if not a_unit or a_unit.owner ~= pk then
                return {}
            end
            if Engagement.is_engaged(source_id) or EffectRegistry.has_skill(source_id, "Clumsy") then
                return {}
            end
            return old_swap_unit_rows(function(uid)
                return uid ~= source_id and #Phases._get_swap_options(pk, source_id, give_index, uid) > 0
            end)
        end
        local loadouts = { {}, { SHIELD }, { RELIC }, { HELMET, RELIC }, { AXE } }
        local checked = 0
        for mask = 0, 80 do
            reset_all()
            card_unit("S", "player1", (mask % 4 == 3) and AURIC or FREE, { 0, 1, 0 }, {
                attachments = (mask % 2 == 0) and { SHIELD, RELIC } or { GAUNTLETS },
            })
            for i = 1, 4 do
                local bits = math.floor(mask / (3 ^ (i - 1))) % 3
                local id = "U" .. i
                local far = (bits == 2) and 4 or 0
                card_unit(id, "player1", FREE, { math.cos(i) * 1.5 + far, 1, math.sin(i) * 1.5 }, {
                    attachments = loadouts[(mask + i) % 5 + 1],
                })
                if bits == 1 then
                    engage(id, "E")
                end
                if (mask + i) % 4 == 0 and #(State.units[id].attachments or {}) > 0 then
                    State.deploy_state.swapped.player1[Phases._swap_ledger_key(id, 1)] = true
                end
            end
            card_unit("E", "player2", FOE, { 0, 1, 9 })
            if mask % 9 == 4 then
                engage("S", "E")
            end
            for _, gi in ipairs({ 1, 2 }) do
                local got = Phases._get_swap_partners("player1", "S", gi)
                assert.are.same(reference("player1", "S", gi), got, "mask " .. mask .. " give " .. gi)
                local oks = {}
                for _, row in ipairs(Phases.swap_partners_verdict("player1", "S", gi)) do
                    if row.status == "ok" then
                        oks[#oks + 1] = row.unit_id
                    end
                    assert.is_true(row.status == "ok" or type(row.reason) == "string")
                end
                local ids = {}
                for _, e in ipairs(got) do
                    ids[#ids + 1] = e.unit_id
                end
                assert.are.same(ids, oks, "mask " .. mask .. " give " .. gi)
                checked = checked + 1
            end
        end
        assert.are.equal(162, checked)
    end)
end)

-- ======================================================================
-- RC. relic claim
-- ======================================================================

---Own: A can claim h1; B near h1 but engaged with E; C near h2 with an enemy
---(X) near h2; D near h1 already carrying a relic; K near h1 and Clumsy; F
---1.4" (rim) from h1; G far from every husk (no row).
local function claim_board()
    State.current_phase = "end_phase"
    State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
    State.add_test_husk({ husk_id = "h2", position = { 20, 1, 0 } })
    State.relic_display = { RELIC }
    State.relic_deck = {}
    card_unit("A", "player1", FREE, { 1.2, 1, 0 })
    card_unit("B", "player1", FREE, { -1.2, 1, 0 })
    card_unit("E", "player2", FOE, { -2.4, 1, 0.6 })
    card_unit("C", "player1", FREE, { 21.2, 1, 0 })
    card_unit("X", "player2", FOE, { 18.8, 1, 0 })
    card_unit("D", "player1", FREE, { 0, 1, 1.2 }, { attachments = { RELIC } })
    card_unit("K", "player1", CLUMSY, { 0, 1, -1.2 })
    card_unit("F", "player1", FREE, { 0.85, 1, 2.2 })
    card_unit("G", "player1", FREE, { 40, 1, 40 })
    engage("B", "E")
end

describe("S241 RC. Endgame.claim_verdict", function()
    it("RC1. a claimant is ok; a unit near a husk that cannot claim says why; a far one is no row", function()
        claim_board()
        local rows, claims = Endgame.claim_verdict("player1")
        local r = by_unit(rows)
        assert.are.equal("ok", r.A.status)
        assert.are.equal("it is engaged", r.B.reason)
        assert.are.equal("E", r.B.blocker_id)
        assert.are.equal('an enemy is within 1" of the husk', r.C.reason)
        assert.are.equal("X", r.C.blocker_id)
        assert.are.equal("it already carries a relic", r.D.reason)
        assert.are.equal("it has Clumsy", r.K.reason)
        assert.truthy(r.F.reason:find('^too far: [%d%.]+" from the husk, the limit is 1"$'), r.F.reason)
        assert.is_nil(r.G, "far from every husk: not a row")
        assert.is_nil(r.E)
        assert.are.same({ { unit_id = "A", husk_id = "h1" } }, claims)
    end)

    it("RC2. _find_valid_claims is the verdict's claims and the old pairs, on a sweep", function()
        local function reference(pk)
            local out = {}
            for unit_id, unit in pairs(State.units) do
                if unit.owner == pk then
                    for husk_id in pairs(State.husks) do
                        if Endgame.can_claim_relic(unit_id, husk_id).valid then
                            out[#out + 1] = { unit_id = unit_id, husk_id = husk_id }
                        end
                    end
                end
            end
            return out
        end
        local checked = 0
        for mask = 0, 63 do
            reset_all()
            State.current_phase = "end_phase"
            State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "h2", position = { 3, 1, 0 } })
            if mask % 5 == 0 then
                State.husks.h2.active = false
            end
            for i = 1, 3 do
                local bits = math.floor(mask / (4 ^ (i - 1))) % 4
                local id = "U" .. i
                card_unit(id, "player1", (bits == 3) and CLUMSY or FREE, { i * 1.1 - 0.5, 1, (bits % 2) * 1.1 }, {
                    attachments = (bits == 2) and { RELIC } or nil,
                })
                if bits == 1 then
                    engage(id, "E")
                end
            end
            card_unit("E", "player2", FOE, { 1.5, 1, (mask % 2 == 0) and 9 or 1.2 })
            local _, claims = Endgame.claim_verdict("player1")
            assert.are.same(reference("player1"), claims, "mask " .. mask)
            assert.are.same(reference("player1"), Endgame._find_valid_claims("player1"), "mask " .. mask)
            checked = checked + 1
        end
        assert.are.equal(64, checked)
    end)

    it("RC3. the end phase's private lines are the verdict's reasons", function()
        online()
        claim_board()
        told = {}
        Endgame.tell_failed_claims()
        local msgs = {}
        for _, t in ipairs(told) do
            msgs[t.msg] = t.color
        end
        assert.are.equal("Red", msgs[FREE .. " cannot claim a relic: it is engaged."])
        assert.are.equal("Red", msgs[CLUMSY .. " cannot claim a relic: it has Clumsy."])
        assert.are.equal("Red", msgs[FREE .. " cannot claim a relic: it already carries a relic."])
    end)
end)

-- ======================================================================
-- SB. Barter / Call to Arms
-- ======================================================================

describe("S241 SB. Barter's and Call to Arms' ally slot reasons", function()
    it("SB1. Call to Arms' candidate_filter: engaged (with the enemy), Clumsy, already carries", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("B", "player1", FREE, { 10, 1, 0 })
        card_unit("C", "player1", FREE, { 20, 1, 0 }, { attachments = { SHIELD } })
        card_unit("K", "player1", CLUMSY, { 30, 1, 0 })
        card_unit("R", "player1", FREE, { 40, 1, 0 }, { attachments = { RELIC } })
        card_unit("E", "player2", FOE, { 10, 1, 1 })
        engage("B", "E")
        local cf = Spells.DEFINITIONS["Call to Arms"].target_slots[2].candidate_filter
        assert.are.same({ true }, { cf("A", { "play" }) })
        assert.are.same({ false, "engaged with " .. FOE, "E" }, { cf("B", { "play" }) })
        local ok, why = cf("C", { "play" })
        assert.is_false(ok)
        assert.are.equal("already carries " .. SHIELD, why)
        ok, why = cf("K", { "play" })
        assert.is_false(ok)
        assert.are.equal("Clumsy", why)
        assert.is_true((cf("R", { "play" })), "a relic does not fill the item slot")
    end)

    it(
        "SB2. Barter's candidate_filter: Clumsy, already carries; the holder's own return frees it; engaged is fine",
        function()
            card_unit("A", "player1", FREE, { 0, 1, 0 })
            card_unit("C", "player1", FREE, { 20, 1, 0 }, { attachments = { GAUNTLETS } })
            card_unit("K", "player1", CLUMSY, { 30, 1, 0 })
            card_unit("W", "player1", AURIC, { 40, 1, 0 }, { attachments = { AXE, SHIELD } })
            card_unit("B", "player1", FREE, { 10, 1, 0 })
            card_unit("E", "player2", FOE, { 10, 1, 1 })
            engage("B", "E")
            local cf = Spells.DEFINITIONS["Barter"].target_slots[3].candidate_filter
            local ret = { HELMET, "C|" .. GAUNTLETS }
            assert.is_true((cf("A", ret)))
            assert.is_true((cf("B", ret)), "Barter: an engaged ally may take it (FAQ)")
            assert.is_true((cf("C", ret)), "the holder's own returned item frees its slot")
            local ok, why = cf("K", ret)
            assert.is_false(ok)
            assert.are.equal("Clumsy", why)
            ok, why = cf("W", ret)
            assert.is_false(ok)
            assert.are.equal("already carries " .. AXE .. " and " .. SHIELD, why)
            -- W returns its own Axe: one item left, room under Man-at-Arms
            assert.is_true((cf("W", { HELMET, "W|" .. AXE })))
        end
    )

    it("SB3. _get_valid_spell_targets hands the refused own units back with their reasons", function()
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("K", "player1", CLUMSY, { 30, 1, 0 })
        card_unit("E", "player2", FOE, { 10, 1, 1 })
        -- S261 (amended): the bearer picker is the resolver's own, raised after the reveal with the item named
        -- (Spells.call_to_arms_bearer_def); the walk's slot 2 is never asked any more
        local synth = Spells.call_to_arms_bearer_def(HELMET)
        local list, blocked = Phases._get_valid_spell_targets("player1", synth)
        assert.are.equal(1, #list)
        assert.are.equal("A", list[1].unit_id)
        assert.are.equal(1, #blocked)
        assert.are.equal("K", blocked[1].unit_id)
        assert.are.equal("blocked", blocked[1].status)
        assert.are.equal("Clumsy", blocked[1].reason)
        assert.are.equal(HELMET, synth.equip_aid_item)
    end)
end)

-- ======================================================================
-- UI. the pickers
-- ======================================================================

describe("S241 UI. the pickers get the equip aid", function()
    it("UI1. swap source: Target + green ring on the able, hover area + red ring on the rest", function()
        online()
        swap_board()
        Phases._prompt_deploy_swap_source("player1")
        local d = State.pending_decision
        assert.are.equal("deploy_swap_source", d.type)
        UI_Decision.show(d)
        assert.are.equal("Target", buttons_on("A")[1].label)
        for _, id in ipairs({ "D", "G" }) do
            assert_why(id)
        end
        -- S242: B and C carry nothing -- no row at all
        assert.are.equal(0, #buttons_on("B"))
        assert.are.equal(0, #buttons_on("C"))
        -- the tooltip is the picker's own line, as the click's
        assert.are.equal("Cannot swap from " .. FREE .. ": engaged with " .. FOE, buttons_on("D")[1].tooltip)
        assert.are.equal(0, #buttons_on("E"))
        assert.is_not_nil(ring_at(last_lines(), 0, 0, is_green))
        assert.is_not_nil(ring_at(last_lines(), 1.5, 1.5, is_red))
        assert.truthy(prompt_text:find("(1 of 3 can)", 1, true), prompt_text)
        told = {}
        onUnitTargetClick(objects.standee_D, "Red")
        assert.are.equal(d, State.pending_decision, "the decision stays pending")
        assert.are.equal(1, #told)
        assert.are.equal("Red", told[1].color)
        assert.are.equal("Cannot swap from " .. FREE .. ": engaged with " .. FOE, told[1].msg)
        assert.is_not_nil(ring_at(last_lines(), 1.5, 3, is_red), "the enemy is outlined")
        onUnitTargetClick(objects.standee_G, "Blue")
        assert.are.equal(1, #told, "the other seat's click is ignored")
        -- the able unit's Target still answers: on to the partner picker (one attachment, one partner)
        onUnitTargetClick(objects.standee_A, "Red")
        assert.are.equal("deploy_swap_target", State.pending_decision.type)
    end)

    it("UI2. swap partner: same aid; Cancel takes rings and buttons away", function()
        swap_board()
        -- F: full (a Helmet) and its Helmet already moved, so no hand-over and no exchange
        card_unit("F", "player1", FREE, { -1.5, 1, 0 }, { attachments = { HELMET } })
        State.deploy_state.swapped.player1[Phases._swap_ledger_key("F", 1)] = true
        Phases._prompt_deploy_swap_target("player1", "A", 1)
        local d = State.pending_decision
        assert.are.equal("deploy_swap_target", d.type)
        UI_Decision.show(d)
        assert.are.equal("Target", buttons_on("B")[1].label)
        assert_why("F")
        assert_why("G")
        assert.truthy(prompt_text:find("(2 of 5 can), or Cancel", 1, true), prompt_text)
        onUnitTargetClick(objects.standee_F, "Red")
        assert.are.equal(d, State.pending_decision)
        local last = told[#told] or { msg = said[#said] }
        assert.are.equal(last.msg, buttons_on("F")[1].tooltip, "the tooltip is the click's line")
        assert.are.equal(
            "Cannot swap "
                .. SHIELD
                .. " with "
                .. FREE
                .. ": already carries "
                .. HELMET
                .. " and has nothing of the same kind it may still swap",
            last.msg
        )
        UI_Decision.resolve({ cancel = true })
        -- back on the source picker: its own rings, no partner hover area left on F
        assert.are.equal("deploy_swap_source", State.pending_decision.type)
        UI_Decision.resolve({ cancel = true })
        assert.are.equal(0, #circles(last_lines()), "no rings once the swap flow is left")
        assert.are.equal(0, #buttons)
    end)

    it("UI2b. swap partner: an able partner's Target still swaps, and the rings go", function()
        swap_board()
        Phases._prompt_deploy_swap_target("player1", "A", 1)
        assert.is_not_nil(ring_at(last_lines(), 1.5, 0, is_green))
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.same({ SHIELD }, State.units.B.attachments, table.concat(said, "\n"))
        assert.are.equal(0, #circles(last_lines()), "no rings after the swap")
    end)

    it("UI3. relic claim: Claim on the able, hover areas on the blocked; a click keeps the prompt", function()
        online()
        claim_board()
        Endgame._claiming_round("player1", "player2", false, false, function() end)
        local d = State.pending_decision
        assert.are.equal("relic_claim", d.type)
        UI_Decision.show(d)
        assert.are.equal("Claim", buttons_on("A")[1].label)
        for _, id in ipairs({ "B", "C", "D", "K", "F" }) do
            assert_why(id)
        end
        assert.are.equal(0, #buttons_on("G"))
        assert.truthy(prompt_text:find("(1 of 6 can claim)", 1, true), prompt_text)
        assert.is_not_nil(ring_at(last_lines(), 1.2, 0, is_green))
        assert.is_not_nil(ring_at(last_lines(), -1.2, 0, is_red))
        told = {}
        onUnitTargetClick(objects.standee_C, "Red")
        assert.are.equal(d, State.pending_decision)
        assert.are.equal(1, #told)
        assert.are.equal(FREE .. ' cannot claim a relic: an enemy is within 1" of the husk.', told[1].msg)
        assert.are.equal(told[1].msg, buttons_on("C")[1].tooltip, "the tooltip is the click's line")
        assert.is_not_nil(ring_at(last_lines(), 18.8, 0, is_red), "the enemy near the husk is outlined")
        assert.are.equal(RELIC, State.relic_display[1], "nothing claimed")
        onClaimUnitClick(objects.standee_A, "Red")
        assert.are.equal("source", UI_Decision.get_relic_claim_sub_step())
        assert.are.equal(0, #circles(last_lines()), "the rings go once the claimant is picked")
    end)

    it("UI4. Barter's ally slot: Target on the able, hover areas on the rest; spends nothing; prompt counts", function()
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
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d.type)
        UI_Decision.show(d)
        assert.are.equal("Target", buttons_on("a2")[1].label)
        assert.are.equal("Target", buttons_on("c1")[1].label)
        assert_why("K")
        assert_why("W")
        -- S242: the tooltip is the click's own line
        assert.are.equal(
            "Cannot equip " .. HELMET .. " to " .. FREE .. ": already carries " .. AXE,
            buttons_on("W")[1].tooltip
        )
        assert.are.equal("Cannot equip " .. HELMET .. " to " .. CLUMSY .. ": Clumsy", buttons_on("K")[1].tooltip)
        assert.is_true(d.context.mandatory == true, "the slot is compelled while its buttons paint")
        assert.truthy(prompt_text:find("(2 of 4 can take it)", 1, true), prompt_text)
        assert.is_not_nil(ring_at(last_lines(), 3, 0, is_green))
        assert.is_not_nil(ring_at(last_lines(), 9, 0, is_red))
        local echo = State.players.player1.echo
        onUnitTargetClick(objects.standee_W, "Red")
        assert.are.equal(d, State.pending_decision)
        assert.are.equal(echo, State.players.player1.echo)
        assert.are.equal(
            "Cannot equip " .. HELMET .. " to " .. FREE .. ": already carries " .. AXE,
            (told[#told] or { msg = said[#said] }).msg
        )
        -- the able unit's Target still casts
        onSpellTargetClick(objects.standee_a2, "Red")
        assert.are.same({ HELMET }, State.units.a2.attachments)
        assert.is_nil(ring_at(last_lines(), 9, 0, is_red), "the aid's rings go with the prompt")
        assert.is_nil(ring_at(last_lines(), 6, 0, is_red))
        assert.is_nil(ring_at(last_lines(), 3, 0, is_green))
    end)

    it("UI5. Call to Arms' ally slot: the engaged ally's hover area names the enemy and outlines it", function()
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
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d.type)
        UI_Decision.show(d)
        assert_why("B")
        assert.are.equal(
            -- S261 (amended): revealed before the picker, so the line names the item
            "Cannot equip " .. HELMET .. " to " .. FREE .. ": engaged with " .. FOE,
            buttons_on("B")[1].tooltip
        )
        assert.truthy(prompt_text:find("(1 of 2 can take it)", 1, true), prompt_text)
        told = {}
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(d, State.pending_decision)
        assert.are.equal("Cannot equip " .. HELMET .. " to " .. FREE .. ": engaged with " .. FOE, told[1].msg)
        assert.is_not_nil(ring_at(last_lines(), 10, 1, is_red))
    end)

    it("UI6. other spells' unit pickers are untouched (no hover areas, no aid in the context)", function()
        State.current_phase = "action"
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("K", "player1", CLUMSY, { 6, 1, 0 })
        local def = {
            target_filter = "allies",
            candidate_filter = function(uid)
                return uid == "A", "not A"
            end,
        }
        Phases._prompt_spell_target("player1", "Mend the Dead", def, { on_targets = function() end })
        local d = State.pending_decision
        assert.is_nil(d.context.equip_aid)
        assert.are.equal(0, #buttons_on("K"))
    end)

    it("UI6b. a bearer slot's answer takes its rings away even when nothing else redraws", function()
        State.current_phase = "action"
        card_unit("A", "player1", FREE, { 0, 1, 0 })
        card_unit("K", "player1", CLUMSY, { 6, 1, 0 })
        -- S261 (amended): the bearer picker is the resolver's own, raised after the reveal with the item named
        -- (Spells.call_to_arms_bearer_def); the walk's slot 2 is never asked any more
        local synth = Spells.call_to_arms_bearer_def(HELMET)
        local picked = nil
        Phases._prompt_spell_target("player1", "Call to Arms", synth, {
            on_targets = function(t)
                picked = t
            end,
        })
        assert.is_not_nil(ring_at(last_lines(), 6, 0, is_red))
        UI_Decision.resolve({ target_id = "A" })
        assert.are.same({ "A" }, picked)
        assert.are.equal(0, #circles(last_lines()), "the rings go with the answer")
    end)

    it("UI7. a bot seat: own buttons only, no hover areas, no rings, on every new picker", function()
        bot_p1()
        swap_board()
        Phases._prompt_deploy_swap_source("player1")
        assert.are.equal("Target", buttons_on("A")[1].label)
        assert.are.equal(0, #buttons_on("B"))
        assert.are.equal(0, #circles(last_lines()))
        assert.is_nil(Bridge.equip_aid_decision())
        State.pending_decision = nil
        reset_all()
        buttons = {}
        bot_p1()
        claim_board()
        Endgame._claiming_round("player1", "player2", false, false, function() end)
        UI_Decision.show(State.pending_decision)
        assert.are.equal("Claim", buttons_on("A")[1].label)
        assert.are.equal(0, #buttons_on("B"))
        assert.is_nil(Bridge.equip_aid_decision())
    end)

    it("UI8. the hover area's params constructor names no key that may be nil (the TTS zero-scale trap)", function()
        -- MoonSharp turns a nil-valued constructor key (`scale = nil`) into a
        -- zero vector -- an invisible button. Plain Lua cannot see such a key
        -- (the table simply has none), so no createButton capture in busted can
        -- tell `{ scale = x or nil }` from a conditional assignment. This reads
        -- the source instead: in Bridge._paint_why the optional tooltip is set
        -- after the constructor, under a `~= nil` guard; S242: no scale key at all.
        local f = assert(io.open("lua/bridge.lua", "r"))
        local src = f:read("*a")
        f:close()
        local body = src:match("function Bridge%._paint_why%(.-\nend\n")
        assert.is_string(body, "Bridge._paint_why is in lua/bridge.lua")
        local ctor = body:match("local params = (%b{})")
        assert.is_string(ctor, "it builds `local params = { ... }`")
        assert.is_nil(ctor:find("[%s{,]scale%s*="), "no scale key in the constructor")
        assert.is_nil(ctor:find("[%s{,]tooltip%s*="), "no tooltip key in the constructor")
        assert.is_nil(body:find("scale%s*="), "S242: a hover area sets no scale at all")
        assert.truthy(body:find("if entry.tooltip ~= nil then%s+params.tooltip ="), "tooltip set under a guard")
        assert.truthy(body:find("obj.createButton(params)", 1, true))
    end)

    ---Barter cast to its ally slot (slot 3): c1 returns its Gauntlets, the
    ---Helmet is revealed; c1 and a2 may take it, K (Clumsy) and W (full) not.
    local function barter_to_ally_slot()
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
        return State.pending_decision
    end

    it("UI9. hover areas never count as painted: a compelled slot whose Targets cannot paint offers Cancel", function()
        -- The offered units' standees are gone; the blocked ones are still on
        -- the table, so only hover areas can paint. Those answer nothing, so
        -- the mandatory-slot freeze guard must still see zero painted.
        _G.getObjectFromGUID = function(guid)
            if guid == "standee_c1" or guid == "standee_a2" then
                return nil
            end
            return objects[guid]
        end
        local d = barter_to_ally_slot()
        assert.are.equal("action_select_spell_target", d.type)
        assert_why("K")
        assert_why("W")
        assert.are.equal(0, #buttons_on("c1"))
        assert.are.equal(0, #buttons_on("a2"))
        assert.is_nil(d.context.mandatory, "no live Target: the slot drops `mandatory`")
        UI_Decision.show(d)
        assert.are.equal("Cancel", btn1_text, "and the prompt offers Cancel")
    end)

    it("UI10. a throw in the aid's rows or its hover-area entries still raises the picker", function()
        local orig_rows, orig_why = Phases.equip_aid_rows, Bridge.equip_why_entries
        finally(function()
            Phases.equip_aid_rows, Bridge.equip_why_entries = orig_rows, orig_why
        end)
        Phases.equip_aid_rows = function()
            error("rows fault")
        end
        local d = barter_to_ally_slot()
        assert.are.equal("action_select_spell_target", d.type, "the rows' fault skips no raise")
        assert.are.equal("Target", buttons_on("a2")[1].label)
        assert.are.equal(0, #buttons_on("W"), "no hover area without rows")
        assert.is_nil(d.context.equip_aid)
        assert.is_true(d.context.mandatory == true)

        State.pending_decision = nil
        State._decision_queue = {}
        reset_all()
        buttons = {}
        Phases.equip_aid_rows = orig_rows
        Bridge.equip_why_entries = function()
            error("why fault")
        end
        d = barter_to_ally_slot()
        assert.are.equal("action_select_spell_target", d.type, "the hover-area entries' fault skips no raise")
        assert.are.equal("Target", buttons_on("a2")[1].label)
        assert.are.equal(0, #buttons_on("W"), "no hover area when its entries fault")
        assert.is_table(d.context.equip_aid, "the rows (and the rings) still stand")
    end)
end)
