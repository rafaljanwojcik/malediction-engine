-- S269 (review finding): every AB.DISCARD_REUSE entry in lua/agent_view.lua agrees with the ENGINE's own candidate /
-- eligibility / refusal function for that effect, card by card and pile by pile; Expropriate's NOT-REUSE entry says
-- which discard it reads; Deadly Bargain's `does` and its relic-carrier warning state the engine's facts.
--
-- The comparison never restates the table: for each effect the table's own `filter` (AV.reuse_allows) is evaluated
-- over EVERY CARD_DB name and compared with what the engine function offers or accepts from a discard holding all of
-- them; then one card the table allows is placed in each seat's discard alone, and the engine must reach it exactly
-- when the table's `pile` names that seat. Every card is a REAL CARD_DB row. S269_VIEW (an environment variable) loads
-- another agent_view.lua (a pre-fix copy, to watch these fail).
--
-- Card texts:
--   Deadly Bargain: "Banish a basic or elite ally you own. If you do, you may return one unit from your discard to
--     your hand. You may play one Spirit unit, deploying it in place of the banished ally, and it equips any
--     attachments the banished ally had."
--   Necrophage: "Whenever this unit activates, you may banish a unit from any discard pile. This unit gains all the
--     abilities of the banished unit until the end of its activation."
--   Expropriate: "As a spell is played, banish a card of its rank from your discard pile. If you do, cancel that
--     spell, then you may play that spell without spending echo."

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S269_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local HOLDER = "player1"
local OTHER = "player2"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, { name = s, level = 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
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
    State.current_phase = "action"
    State.round = 3
    State.initiative = HOLDER
    State.active_player = HOLDER
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ HOLDER, OTHER }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 99
        State.players[pk].mastery = 20
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

-- every CARD_DB name, sorted (the discard the engine is asked about)
local ALL = {}
for name in pairs(CARD_DB) do
    ALL[#ALL + 1] = name
end
table.sort(ALL)

local function copy(list)
    local out = {}
    for i, v in ipairs(list) do
        out[i] = v
    end
    return out
end

---Names of a list of strings or of { name = } / { value = } entries, as a sorted distinct list.
local function names(list)
    local seen, out = {}, {}
    for _, e in ipairs(list or {}) do
        local n = type(e) == "table" and (e.name or e.value or e.card_name) or e
        if type(n) == "string" and n ~= "" and not seen[n] then
            seen[n] = true
            out[#out + 1] = n
        end
    end
    table.sort(out)
    return out
end

local function has(list, name)
    for _, n in ipairs(list) do
        if n == name then
            return true
        end
    end
    return false
end

---The cards of ALL the table's own filter allows for `effect` (the user's rank `rank`, Reforge).
local function table_allows(AV, effect, rank)
    local def = AV.DISCARD_REUSE[effect]
    assert(def, "no DISCARD_REUSE entry " .. effect)
    local out = {}
    for _, n in ipairs(ALL) do
        if AV.reuse_allows(def.filter, n, rank) then
            out[#out + 1] = n
        end
    end
    return out
end

---Both directions of disagreement, by name.
local function assert_agree(engine, tbl, label)
    local eng_only, tbl_only = {}, {}
    for _, n in ipairs(engine) do
        if not has(tbl, n) then
            eng_only[#eng_only + 1] = n
        end
    end
    for _, n in ipairs(tbl) do
        if not has(engine, n) then
            tbl_only[#tbl_only + 1] = n
        end
    end
    assert.are.same(
        { engine_only = {}, table_only = {} },
        { engine_only = eng_only, table_only = tbl_only },
        label .. ": the engine and AB.DISCARD_REUSE disagree"
    )
end

---The comparison. `offered(holder)` returns the names the engine offers (or accepts) the holder from the discards as
---they stand. First the filter: the discard the table's pile names holds every CARD_DB name. Then the pile: one card
---the table allows, alone in each seat's discard in turn.
---@param effect string
---@param offered fun(holder: string): table
---@param opts table|nil { rank = the user's rank, setup = fn() run after every reset of the piles }
local function check(effect, offered, opts)
    opts = opts or {}
    local AV = view(HOLDER)
    local def = AV.DISCARD_REUSE[effect]
    local tbl = table_allows(AV, effect, opts.rank)
    assert.is_true(#tbl > 0 and #tbl < #ALL, effect .. ": PRECONDITION the filter discriminates")
    local function piles(holder_pile, other_pile)
        State.players[HOLDER].discard = holder_pile
        State.players[OTHER].discard = other_pile
        if opts.setup then
            opts.setup()
        end
    end
    local read_seat = (def.pile == "opp") and OTHER or HOLDER
    if read_seat == HOLDER then
        piles(copy(ALL), {})
    else
        piles({}, copy(ALL))
    end
    assert_agree(names(offered(HOLDER)), tbl, effect .. " (" .. read_seat .. "'s discard)")
    -- the pile: a card both allow, alone in one seat's discard
    local probe = nil
    for _, n in ipairs(tbl) do
        probe = probe or n
    end
    local reach = {}
    for _, seat in ipairs({ HOLDER, OTHER }) do
        if seat == HOLDER then
            piles({ probe }, {})
        else
            piles({}, { probe })
        end
        reach[seat] = has(names(offered(HOLDER)), probe)
    end
    local want = {
        [HOLDER] = def.pile == "own" or def.pile == "any",
        [OTHER] = def.pile == "opp" or def.pile == "any",
    }
    assert.are.same(
        { own = want[HOLDER], opp = want[OTHER] },
        { own = reach[HOLDER], opp = reach[OTHER] },
        effect .. ": the engine reads another seat's discard than pile '" .. tostring(def.pile) .. "' (" .. probe .. ")"
    )
end

---The names a spell's `card_name` slot `i` offers `pk` from the discards as they stand: the slot's own filter over the
---pile the engine's probe reads (Phases._slot_has_candidates, one card at a time, the slot made compulsory so the
---probe answers for the pile rather than for the "may").
local function slot_offers(spell, i, pk)
    local def = Spells.DEFINITIONS[spell]
    local slot = setmetatable({ optional = false, decline_skips = false }, { __index = def.target_slots[i] })
    local out = {}
    local held = { State.players[HOLDER].discard, State.players[OTHER].discard }
    for _, seat_pile in ipairs(held) do
        for _, n in ipairs(names(seat_pile)) do
            if not has(out, n) then
                local h, o = State.players[HOLDER].discard, State.players[OTHER].discard
                State.players[HOLDER].discard = has(h, n) and { n } or {}
                State.players[OTHER].discard = has(o, n) and { n } or {}
                if Phases._slot_has_candidates(pk, def, slot, nil) then
                    out[#out + 1] = n
                end
                State.players[HOLDER].discard, State.players[OTHER].discard = h, o
            end
        end
    end
    return out
end

-- =========================================================================
describe("S269 AB.DISCARD_REUSE agrees with the engine", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. Salvage: PackSpellsB.salvage_eligible", function()
        check("Salvage", function(pk)
            return PackSpellsB.salvage_eligible(pk)
        end)
    end)

    it("R2. Necromancy: Phases._valid_necromancy_cards (the picker the skill raises)", function()
        check("Necromancy", function(pk)
            return Phases._valid_necromancy_cards(pk)
        end)
    end)

    it("R3. Graft: APSkills.graft_pile_units over the discard", function()
        check("Graft", function(pk)
            return APSkills.graft_pile_units(pk, "discard")
        end)
    end)

    it("R4. Necrophage: Necrophage.candidates", function()
        check("Necrophage", function()
            return Necrophage.candidates()
        end)
    end)

    it("R5. Spell Recall: the discard-spell picker Phases._prompt_skill_discard_spell raises", function()
        card_unit("h", HOLDER, { 0, 1, 0 }, "Conclave Scholar")
        activate("h")
        check("Spell Recall", function()
            State.pending_decision = nil
            Phases._prompt_skill_discard_spell("h", "Spell Recall", APSkills.DEFINITIONS["Spell Recall"])
            local pd = State.pending_decision
            local list = pd and pd.type == "action_select_skill_discard_spell" and pd.context.valid_spells or {}
            State.pending_decision = nil
            Phases._action_mode = nil
            return list
        end)
    end)

    it("R6. Runefold Acquisition: Legacies.get_runefold_spells in an activation", function()
        card_unit("h", HOLDER, { 0, 1, 0 }, "Conclave Scholar")
        activate("h")
        State.current_activation._runefold_available = true
        check("Runefold Acquisition", function(pk)
            return Legacies.get_runefold_spells(pk)
        end)
    end)

    it("R7. Reclaim Spell: Spells.cast_from_discard_refusal from the defeated enemy's owner's discard", function()
        card_unit("h", HOLDER, { 0, 1, 0 }, "Epitaph Librarian")
        activate("h")
        check("Reclaim Spell", function(pk)
            local out = {}
            -- Spells.reclaim_spell_offer(bid, pk, owner_pk): owner_pk is the defeated enemy's owner
            for _, seat in ipairs({ OTHER }) do
                for _, n in ipairs(names(State.players[seat].discard)) do
                    if Spells.cast_from_discard_refusal(pk, seat, n, { extra_channel = true }) == nil then
                        out[#out + 1] = n
                    end
                end
            end
            return out
        end)
    end)

    it("R8. Spell Plunder: its card_name slot (Phases._slot_has_candidates)", function()
        check("Spell Plunder", function(pk)
            return slot_offers("Spell Plunder", 1, pk)
        end)
    end)

    it("R9. Back for More: its card_name slot (Phases._slot_has_candidates)", function()
        check("Back for More", function(pk)
            return slot_offers("Back for More", 1, pk)
        end)
    end)

    it("R10. Deadly Bargain: its discard-return slot (Phases._slot_has_candidates)", function()
        check("Deadly Bargain", function(pk)
            return slot_offers("Deadly Bargain", 2, pk)
        end)
    end)

    it("R11. Reforge: the item picker and the rank rule, for a user of each rank", function()
        -- Reforge's printed bearer is Auric Evenhand (legendary); the lower ranks carry it as a seeded skill, as a
        -- Reforge from any lower-rank user would (the rule compares the USER's rank: July 2026 FAQ, REFORGE)
        local users = {
            { "Auric Evenhand", nil },
            { "Epitaph Librarian", { "Reforge" } },
            { "Boneclaw Raider", { "Reforge" } },
            { "Conclave Scholar", { "Reforge" } },
        }
        local ranks = {}
        for i, u in ipairs(users) do
            if i > 1 then
                teardown()
                fresh()
            end
            local uid = "u" .. i
            card_unit(uid, HOLDER, { 0, 1, 0 }, u[1], u[2])
            local rank = CARD_DB[u[1]].rank
            ranks[rank] = true
            check("Reforge", function(pk)
                local out = {}
                for _, e in ipairs(Phases._valid_discard_attachments(pk)) do
                    for _, row in ipairs(Phases.reforge_targets_verdict(uid, e.name, 6)) do
                        if row.unit_id == uid and row.status == "ok" then
                            out[#out + 1] = e.name
                        end
                    end
                end
                return out
            end, { rank = rank })
        end
        assert.are.same({ basic = true, elite = true, unique = true, legendary = true }, ranks, "PRECONDITION")
    end)
end)

-- =========================================================================
describe("S269 the texts", function()
    before_each(fresh)
    after_each(teardown)

    it("T1. Expropriate reads its holder's OWN discard for a card of the played spell's rank", function()
        local AV = view(HOLDER)
        assert.is_nil(AV.DISCARD_REUSE["Expropriate"])
        local txt = AV.DISCARD_NOT_REUSE["Expropriate"]
        -- the engine: the fodder is the reactor's own discard, any card type, the played spell's printed rank
        State.players[HOLDER].discard = { "Twin Flames", "Conclave Scholar" }
        State.players[OTHER].discard = { "Healing Light" }
        assert.are.equal("basic", CARD_DB["Twin Flames"].rank, "fixture drift")
        assert.are.equal("basic", CARD_DB["Conclave Scholar"].rank, "fixture drift")
        assert.are.equal("basic", CARD_DB["Healing Light"].rank, "fixture drift")
        assert.are.same({ "Conclave Scholar", "Twin Flames" }, JonruSpells.expropriate_fodder(HOLDER, "Healing Light"))
        assert.are.same({}, JonruSpells.expropriate_fodder(OTHER, "Demanifest"))
        assert.truthy(txt:find("own discard", 1, true), txt)
        assert.truthy(txt:find("rank", 1, true), txt)
    end)

    it("T2. Deadly Bargain's `does` names the Spirit deployed at once with its echo paid", function()
        local AV = view(HOLDER)
        local does = AV.DISCARD_REUSE["Deadly Bargain"].does
        assert.truthy(does:find("Spirit", 1, true), does)
        assert.truthy(does:find("echo", 1, true), does)
        -- the engine: a Spirit returned by the same cast is deployed, its echo paid
        card_unit("c", HOLDER, { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("b", HOLDER, { 4, 1, 0 }, "Mashr")
        State.players[HOLDER].hand = { "Deadly Bargain" }
        State.players[HOLDER].discard = { "Tragedy of Greed" }
        State.players[HOLDER].echo = 10
        activate("c")
        Phases._action_spell(HOLDER, "Deadly Bargain", nil)
        State.resolve_decision({ target_id = "b" })
        State.resolve_decision({ card_name = "Tragedy of Greed" })
        State.resolve_decision({ card_name = "Tragedy of Greed" })
        local spirit = nil
        for uid, u in pairs(State.units) do
            if u.card_name == "Tragedy of Greed" then
                spirit = uid
            end
        end
        assert.truthy(spirit, "the returned Spirit is deployed")
        assert.are.equal(10 - 2 - CARD_DB["Tragedy of Greed"].echo_cost, State.players[HOLDER].echo)
    end)

    local function carrier_board()
        card_unit("c", HOLDER, { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("k", HOLDER, { 4, 1, 0 }, "Brighthold Custodian")
        local ok, why = EffectRegistry.equip_attachment("k", "Fang of the Damned", nil, { reason = "transfer" })
        assert(ok, "fixture: equip Fang of the Damned: " .. tostring(why))
        card_unit("e", OTHER, { 20, 1, 0 }, "Boneclaw Raider")
        State.players[HOLDER].hand = { "Deadly Bargain", "Tragedy of Greed" }
        State.players[HOLDER].echo = 10
        activate("c")
        Phases._action_spell(HOLDER, "Deadly Bargain", nil)
        assert.is_table(State.pending_decision, "PRECONDITION: the banish pick")
    end

    it("T3. the carrier warning states the condition: a Spirit the cast deploys there takes the relic", function()
        carrier_board()
        local AV = view(HOLDER)
        local opts = AV.options({ pk = HOLDER, kind = "decision", decision = State.pending_decision })
        local txt = nil
        for _, o in ipairs(opts) do
            if o.target == AV.code("k") then
                txt = o.text
            end
        end
        assert.truthy(
            tostring(txt):find(
                "RELIC CARRIER: unless a Spirit this cast deploys in its place (its echo paid) equips the relic, "
                    .. "banishing it loses its relic, costs you 10 mastery and leaves a husk",
                1,
                true
            ),
            txt
        )
    end)

    it("T4. the engine: the Spirit deployed in the carrier's place equips its relic; no mastery is lost", function()
        carrier_board()
        State.resolve_decision({ target_id = "k" })
        -- (an empty discard: the return slot is skipped) the Spirit slot
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        State.resolve_decision({ card_name = "Tragedy of Greed" })
        local spirit = nil
        for uid, u in pairs(State.units) do
            if u.card_name == "Tragedy of Greed" then
                spirit = uid
            end
        end
        assert.truthy(spirit, "the Spirit is deployed")
        assert.truthy(has(State.units[spirit].attachments or {}, "Fang of the Damned"), "the Spirit carries the relic")
        assert.are.equal(20, State.players[HOLDER].mastery)
    end)

    it("T5. the engine: with no Spirit deployed the relic is lost and 10 mastery with it", function()
        carrier_board()
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        State.resolve_decision("decline")
        assert.are.equal(10, State.players[HOLDER].mastery)
    end)
end)
