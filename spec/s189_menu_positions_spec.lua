-- S189 (item 5; the owner: the agent "should be allowed to take different actions than the bot could"): on the action
-- menu, every relic active (ActiveRelics.get_available) and legacy verb (Legacies.get_available_actions) the engine
-- lists now, beside the engine's legal spells and AP skills, each offered once. Adopted from review B's proposal
-- (s189 review b, proposal_s189_menu_positions_spec.lua) with the builder's position: the reader matches a row the
-- BOT's list carries (its value in list[o.i], no o.send) by the relic's name (review B #6: the builder's reader looked
-- only at o.send). Real CARD_DB rows only; relics through EffectRegistry.equip_attachment, the Runefold verb through
-- the engine's own legacy registration and activation start.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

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

local function menu(AV, uid)
    local avail = ActiveRelics.get_available(uid)
    local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = uid } }
    local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
    local got = { relic = {}, legacy = {}, spell = {}, skill = {} }
    local dup = {}
    local runefold_rows = 0
    for _, o in ipairs(opts) do
        local v = o.send
        if tostring(o.label):find("^runefold") then
            runefold_rows = runefold_rows + 1
        end
        if type(v) == "table" and v.action == "relic" then
            if got.relic[v.relic_button] then
                dup[#dup + 1] = "relic " .. v.relic_button
            end
            got.relic[v.relic_button] = true
        elseif type(v) == "table" and v.action == "legacy" then
            if got.legacy[v.legacy_name] then
                dup[#dup + 1] = "legacy " .. v.legacy_name
            end
            got.legacy[v.legacy_name] = true
        elseif o.kind == "relic" and o.i then
            -- a bot-list row (its value sits in the bot's list, not on o.send): matched by the relic's name
            for _, e in ipairs(avail) do
                local lab = tostring(o.label)
                local variant = e.attack_type and lab:find("(" .. e.attack_type .. ")", 1, true) or not e.attack_type
                if lab:find(e.relic_name, 1, true) and variant then
                    if got.relic[e.button_id] then
                        dup[#dup + 1] = "relic " .. e.button_id
                    end
                    got.relic[e.button_id] = true
                end
            end
        elseif o.i and v == nil and tostring(o.label):find("^runefold") then
            -- the bot list's own Runefold row (value { action = "legacy", legacy_name = "Runefold Acquisition" })
            if got.legacy["Runefold Acquisition"] then
                dup[#dup + 1] = "legacy Runefold Acquisition"
            end
            got.legacy["Runefold Acquisition"] = true
        elseif o.kind == "spell" and o.card then
            got.spell[o.card] = true
        elseif o.kind == "skill" and o.skill then
            got.skill[o.skill] = true
        end
    end
    return got, dup, opts, runefold_rows
end

local function engine_lists(AV, uid)
    local want = { relic = {}, legacy = {}, spell = {}, skill = {} }
    for _, e in ipairs(ActiveRelics.get_available(uid)) do
        want.relic[e.button_id] = true
    end
    for _, e in ipairs(Legacies.get_available_actions(uid)) do
        want.legacy[e.legacy_name] = true
    end
    for _, c in ipairs(State.players.player1.hand) do
        local chk = Spells.can_play_spell("player1", c)
        local def = Spells.DEFINITIONS[c]
        if chk.valid and not (def and AV.spell_has_targets("player1", def) == false) then
            want.spell[c] = true
        end
    end
    for sname in pairs(APSkills.DEFINITIONS) do
        local chk = APSkills.can_use_skill(uid, sname)
        local gate = Phases.action_gate_refusal and Phases.action_gate_refusal(uid, "skill")
        if chk.valid and not gate then
            want.skill[sname] = true
        end
    end
    return want
end

local function check(AV, uid)
    local got, dup, opts, rf = menu(AV, uid)
    local want = engine_lists(AV, uid)
    for kind, set in pairs(want) do
        for name in pairs(set) do
            assert.is_true(got[kind][name] == true, kind .. " " .. name .. " offered")
        end
    end
    assert.are.same({}, dup, "no relic / legacy row offered twice")
    return got, want, opts, rf
end

---The engine's own Runefold door: the legacy registered (EffectRegistry.register_legacy) and the unit's activation
---start fired (its handler sets current_activation._runefold_available, effects/legacies.lua).
local function runefold_activation(uid)
    EffectRegistry.register_legacy("player1", "Runefold Gauntlet")
    State.current_activation = { unit_id = uid, ap_remaining = 2, ap = 2 }
    Events.fire("on_activation_start", { unit_id = uid })
    assert.is_true(State.current_activation._runefold_available == true, "PRECONDITION: the engine's Runefold door")
end

describe("S189 item 5: the action menu against the engine's legal lists", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
            State.players[pk].mastery = 0
        end
    end)
    after_each(function()
        if State then
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
            State.relic_display = nil
        end
        if EffectRegistry and EffectRegistry._legacy_registered then
            EffectRegistry._legacy_registered["player1:Runefold Gauntlet"] = nil
        end
        if Events and Events.off then
            Events.off("legacy:runefold_acquisition_start:player1")
            Events.off("legacy:runefold_acquisition_end:player1")
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function board()
        Engagement.update()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end

    it("P0. Spelleater Mask, a channel in hand and the Runefold verb: each offered once", function()
        card_unit("S", "player1", { 0, 1, 0 }, "Sigrith Andravos")
        card_unit("E", "player2", { 1.6, 1, 0 }, "Cabra Mauler")
        assert.is_true(EffectRegistry.equip_attachment("S", "Spelleater Mask") ~= false, "PRECONDITION: equip")
        State.players.player1.hand = { "Heartstab Blast" }
        State.players.player1.discard = { "Healing Light", "Barter" }
        runefold_activation("S")
        local AV = board()
        local _, want, opts, rf = check(AV, "S")
        assert.is_true(want.relic.spelleater == true, "PRECONDITION: the engine lists Spelleater")
        assert.is_true(want.legacy["Runefold Acquisition"] == true, "PRECONDITION: the engine lists Runefold")
        -- the Runefold verb under its own label, once
        assert.are.equal(1, rf)
        -- S189 fix 2 (verify I5h): the rows added from the engine's lists state no AP cost (AB.ap_cost knows none for
        -- a relic active or a legacy verb), never a made-up 0
        local n = 0
        for _, o in ipairs(opts) do
            if type(o.send) == "table" and (o.send.action == "relic" or o.send.action == "legacy") then
                n = n + 1
                assert.is_nil(o.ap, tostring(o.label))
            end
        end
        assert.are.equal(2, n, "PRECONDITION: the relic row and the Runefold row")
    end)

    it("P1. a Fang of the Damned carrier with an enemy in melee: fang_melee offered once", function()
        card_unit("B", "player1", { 0, 1, 0 }, "Bloodfrenzy Berserker")
        card_unit("E", "player2", { 1.6, 1, 0 }, "Cabra Mauler")
        assert.is_true(EffectRegistry.equip_attachment("B", "Fang of the Damned") ~= false, "PRECONDITION: equip")
        State.current_activation = { unit_id = "B", ap_remaining = 2, ap = 2 }
        local AV = board()
        local _, want = check(AV, "B")
        assert.is_true(want.relic.fang_melee == true, "PRECONDITION: the engine lists Fang (melee)")
    end)

    it("P2. an Everkeep Reliquary carrier with a relic in the display: everkeep offered once", function()
        card_unit("M", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, 0 }, "Cabra Mauler")
        assert.is_true(EffectRegistry.equip_attachment("M", "Everkeep Reliquary") ~= false, "PRECONDITION: equip")
        State.relic_display = { "Fang of the Damned" }
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local _, want = check(AV, "M")
        assert.is_true(want.relic.everkeep == true, "PRECONDITION: the engine lists Everkeep")
    end)

    it("P4. the bot's own Runefold row (a damaged ally, Healing Light in the discard) is not offered twice", function()
        card_unit("S", "player1", { 0, 1, 0 }, "Sigrith Andravos")
        card_unit("A", "player1", { 0, 1, 1.6 }, "Cabra Mauler", 2)
        card_unit("E", "player2", { 3, 1, 0 }, "Cabra Mauler", 3)
        State.players.player1.deck = { "Barter", "Barter", "Barter" }
        State.players.player1.discard = { "Healing Light" }
        runefold_activation("S")
        local AV = board()
        local _, want, opts, rf = check(AV, "S")
        assert.is_true(want.legacy["Runefold Acquisition"] == true, "PRECONDITION: the engine lists Runefold")
        local from_bot = false
        for _, o in ipairs(opts) do
            if tostring(o.label):find("^runefold") and o.send == nil then
                from_bot = true
            end
        end
        assert.is_true(from_bot, "PRECONDITION: the bot's list holds the Runefold row")
        assert.are.equal(1, rf)
    end)

    it("P3. Rites of Might (in the bot's SPELL_EXCLUDED) with an engaged ally, plus Runefold, no relic", function()
        card_unit("S", "player1", { 0, 1, 0 }, "Sigrith Andravos")
        card_unit("A", "player1", { 0, 1, 1.6 }, "Cabra Mauler")
        card_unit("E", "player2", { 1.6, 1, 0 }, "Cabra Mauler")
        State.players.player1.hand = { "Rites of Might" }
        State.players.player1.discard = { "Healing Light", "Barter" }
        runefold_activation("S")
        local AV = board()
        local got, want, _, rf = check(AV, "S")
        assert.is_true(want.spell["Rites of Might"] == true, "PRECONDITION: Rites of Might is engine-legal")
        assert.is_true(got.spell["Rites of Might"] == true)
        assert.are.equal(1, rf)
    end)
end)
