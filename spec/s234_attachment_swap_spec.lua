-- S234: the deploy-phase attachment swap at ATTACHMENT granularity (game_rules.md:139-142).
--
-- "During deploy phase, any two unengaged allies you own, within 1" of each other, may swap
-- attachments. Each attachment may only be swapped once per deploy phase. Units must respect
-- attachment limits (1 item, 1 relic)."
--
-- The unit-granularity swap moved the WHOLE still-swappable set of both units. Three live players hit it:
--   * A holds an item, B a relic; moving only the relic moved both.
--   * Auric Evenhand (Man-at-Arms: 2 items + 1 relic) next to a 1-item unit and a Revalis Penitent
--     (1 relic): no pair with Auric was offered at all, though moving one item or swapping the relics
--     is legal.
-- The flow is now: source unit -> which attachment (an `ability_choice`, skipped when one) -> partner
-- -> hand over or exchange for which (an `ability_choice`, skipped when one).
--
-- Every fixture unit and attachment is a REAL CARD_DB row. "Armored Revenant" stands in for the
-- 1-item unit the report named ("Rogath" is not in CARD_DB).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local AURIC = "Auric Evenhand" -- Man-at-Arms 1: item cap 2
local REVENANT = "Armored Revenant" -- no Man-at-Arms: item cap 1
local PENITENT = "Revalis Penitent"
local HELMET = "Horned Helmet"
local BOW = "Hunter's Bow"
local GAUNTLETS = "Feral Gauntlets"
local BOOTS = "Boots of Celerity" -- relic
local HEART = "Everlasting Heart" -- relic

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local moves
local printed

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, name, guid)
    assert(CARD_DB[name], "fixture drift: no CARD_DB row for " .. name)
    local ok, why = EffectRegistry.equip_attachment(uid, name, guid)
    assert(ok, "fixture: could not equip " .. name .. " on " .. uid .. ": " .. tostring(why))
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function ids(list)
    local out = {}
    for _, e in ipairs(list) do
        out[e.unit_id] = true
    end
    return out
end

local function option_keys(d)
    local out = {}
    for _, o in ipairs((d.context or {}).options or {}) do
        out[#out + 1] = o.key
    end
    return table.concat(out, ",")
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.reset()
    EffectRegistry.reset()
    Engagement.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.current_phase = "deploy"
    State.deploy_state = {
        active_deployer = "player1",
        sub_phase = "item_equip",
        staged = { player1 = {}, player2 = {} },
        done = { player1 = false, player2 = false },
        swapped = { player1 = {}, player2 = {} },
    }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    UI_Decision.hide()
    moves = {}
    printed = {}
    stub(_G, "printToAll", function(msg)
        table.insert(printed, tostring(msg))
    end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "hide_reinforcement_anchors", function() end)
    stub(Bridge, "get_deployable_cards", function()
        return {}
    end)
    stub(Bridge, "move_card_to_attachment_slot", function(uid, guid, index)
        table.insert(moves, { unit_id = uid, guid = guid, index = index })
    end)
    -- Rim = centre distance (0" bases): the positions below are the inches they assert on.
    stub(Bridge, "get_base_radius", function()
        return 0
    end)
    stub(Bridge, "within_rim", function(a, b, r)
        local ua, ub = State.units[a], State.units[b]
        if not ua or not ub then
            return false
        end
        return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= r + 0.001
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State.deploy_state = nil
    _tts_mock.restore()
end

---Auric (Helmet, Bow, Boots), a Revenant (Gauntlets) and a Penitent (Heart), all within 1".
local function auric_board()
    local auric = card_unit("auric", "player1", { 0, 1, 0 }, AURIC)
    local rev = card_unit("rev", "player1", { 0.5, 1, 0 }, REVENANT)
    local pen = card_unit("pen", "player1", { 0, 1, 0.5 }, PENITENT)
    equip(auric, HELMET, "gHelmet")
    equip(auric, BOW, "gBow")
    equip(auric, BOOTS, "gBoots")
    equip(rev, GAUNTLETS, "gGaunt")
    equip(pen, HEART, "gHeart")
    return auric, rev, pen
end

describe("S234 attachment swap -- one attachment per move", function()
    before_each(fresh)
    after_each(teardown)

    it("moves ONLY the relic when the player picks the relic (item on A, relic on B)", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        equip(b, BOOTS, "gBoots")

        Phases._prompt_deploy_swap_source("player1")
        assert.are.equal("deploy_swap_source", ptype())
        State.resolve_decision({ target_id = b })
        -- one attachment on b: the attachment pick is skipped
        assert.are.equal("deploy_swap_target", ptype())
        assert.are.equal(BOOTS, State.pending_decision.context.attachment_name)
        assert.are.equal(1, State.pending_decision.context.attachment_index)
        assert.is_true(ids(State.pending_decision.context.valid_targets)[a])
        State.resolve_decision({ target_id = a })

        -- a has relic room and no relic to exchange: one move, committed at once
        assert.are.same({ HELMET, BOOTS }, State.units[a].attachments, "the item the player kept stays put")
        assert.are.same({}, State.units[b].attachments)
        assert.are.equal(1, #moves, "only the moved card is carried")
        assert.are.same({ unit_id = a, guid = "gBoots", index = 2 }, moves[1])
        assert.is_true(State.deploy_state.swapped.player1["gBoots"])
        assert.is_nil(State.deploy_state.swapped.player1["gHelmet"], "the Helmet never moved, so it is not spent")
        assert.are.equal("deploy_equip_select", ptype(), "control comes back to the swapping seat")
        assert.are.equal("player1", State.pending_decision.player_key)
    end)

    it("offers Auric pairs that the whole-set exchange refused, and lists his three attachments", function()
        local auric, rev, pen = auric_board()
        assert.is_true(ids(Phases._get_swap_sources("player1"))[auric], "Auric can open a swap")
        local partners = ids(Phases._get_swap_partners("player1", auric))
        assert.is_true(partners[rev], "the Revenant can trade item for item")
        assert.is_true(partners[pen], "the Penitent can take an item or trade relics")

        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = auric })
        assert.are.equal("ability_choice", ptype())
        local d = State.pending_decision
        assert.are.equal(Phases.SWAP_CHOICE_SOURCE, d.context.source)
        assert.are.equal("att1,att2,att3,back", option_keys(d))
        assert.are.equal(HELMET .. " (item)", d.context.options[1].label)
        assert.are.equal(BOOTS .. " (relic)", d.context.options[3].label)
        assert.are.equal("att1", d.context.default, "the default makes a move, never Back")
    end)

    it("Auric hands ONE item to the Penitent (it has item room)", function()
        local auric, rev, pen = auric_board()
        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = auric })
        State.resolve_decision("att1")
        assert.are.equal("deploy_swap_target", ptype())
        assert.are.equal(HELMET, State.pending_decision.context.attachment_name)
        local partners = ids(State.pending_decision.context.valid_targets)
        assert.is_true(partners[pen])
        assert.is_true(partners[rev], "the full Revenant is a partner through the item exchange")
        State.resolve_decision({ target_id = pen })

        assert.are.same({ BOW, BOOTS }, State.units[auric].attachments)
        assert.are.same({ HEART, HELMET }, State.units[pen].attachments)
        assert.are.same({ GAUNTLETS }, State.units[rev].attachments, "the bystander is untouched")
        assert.are.equal(1, #moves)
        assert.are.equal("gHelmet", moves[1].guid)
    end)

    it("Auric exchanges his relic for the Penitent's (no relic room: the exchange is the only move)", function()
        local auric, _, pen = auric_board()
        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = auric })
        State.resolve_decision("att3")
        State.resolve_decision({ target_id = pen })

        assert.are.same({ HELMET, BOW, HEART }, State.units[auric].attachments)
        assert.are.same({ BOOTS }, State.units[pen].attachments)
        assert.are.equal(2, #moves, "both relic cards are carried")
        assert.is_true(State.deploy_state.swapped.player1["gBoots"])
        assert.is_true(State.deploy_state.swapped.player1["gHeart"])
        assert.is_nil(State.deploy_state.swapped.player1["gHelmet"])
        -- Auric's two items are still free to move this phase
        assert.is_true(ids(Phases._get_swap_sources("player1"))[auric])
    end)

    it("asks hand-over OR exchange when the partner has room AND a same-kind attachment", function()
        local rev = card_unit("rev", "player1", { 0, 1, 0 }, REVENANT)
        local auric = card_unit("auric", "player1", { 0.5, 1, 0 }, AURIC)
        equip(rev, GAUNTLETS, "gGaunt")
        equip(auric, HELMET, "gHelmet")

        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = rev })
        State.resolve_decision({ target_id = auric })
        assert.are.equal("ability_choice", ptype())
        local d = State.pending_decision
        assert.are.equal("give,take1,back", option_keys(d))
        assert.are.equal("Hand over " .. GAUNTLETS .. " only", d.context.options[1].label)
        assert.are.equal("Exchange for " .. HELMET, d.context.options[2].label)
        State.resolve_decision("take1")

        assert.are.same({ HELMET }, State.units[rev].attachments)
        assert.are.same({ GAUNTLETS }, State.units[auric].attachments)
    end)

    it("the hand-over answer of the same prompt moves one card only", function()
        local rev = card_unit("rev", "player1", { 0, 1, 0 }, REVENANT)
        local auric = card_unit("auric", "player1", { 0.5, 1, 0 }, AURIC)
        equip(rev, GAUNTLETS, "gGaunt")
        equip(auric, HELMET, "gHelmet")

        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = rev })
        State.resolve_decision({ target_id = auric })
        State.resolve_decision("give")

        assert.are.same({}, State.units[rev].attachments)
        assert.are.same({ HELMET, GAUNTLETS }, State.units[auric].attachments)
        assert.are.equal(1, #moves)
        assert.is_nil(State.deploy_state.swapped.player1["gHelmet"], "the Helmet stayed, so it is not spent")
    end)

    it("Back on the hand-over / exchange pick returns to the partner picker for the same attachment", function()
        local rev = card_unit("rev", "player1", { 0, 1, 0 }, REVENANT)
        local auric = card_unit("auric", "player1", { 0.5, 1, 0 }, AURIC)
        equip(rev, GAUNTLETS, "gGaunt")
        equip(auric, HELMET, "gHelmet")
        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = rev })
        State.resolve_decision({ target_id = auric })
        State.resolve_decision("back")
        assert.are.equal("deploy_swap_target", ptype())
        assert.are.equal(GAUNTLETS, State.pending_decision.context.attachment_name)
        assert.are.same({ GAUNTLETS }, State.units[rev].attachments, "nothing moved")
    end)

    it("asks WHICH to exchange when a full partner holds several of the same kind", function()
        local rev = card_unit("rev", "player1", { 0, 1, 0 }, REVENANT)
        local auric = card_unit("auric", "player1", { 0.5, 1, 0 }, AURIC)
        equip(rev, GAUNTLETS, "gGaunt")
        equip(auric, HELMET, "gHelmet")
        equip(auric, BOW, "gBow")

        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = rev })
        State.resolve_decision({ target_id = auric })
        local d = State.pending_decision
        assert.are.equal("take1,take2,back", option_keys(d), "no hand-over: Auric is full")
        State.resolve_decision("take2")
        assert.are.same({ BOW }, State.units[rev].attachments)
        assert.are.same({ HELMET, GAUNTLETS }, State.units[auric].attachments)
    end)

    it(
        "an item never exchanges for a relic, and a full partner with only spent same-kind cards is no partner",
        function()
            local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
            local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
            equip(a, BOOTS, "gBoots")
            equip(b, HELMET, "gHelmet")
            equip(b, HEART, "gHeart")
            -- b's relic is spent: a's relic has no room on b and nothing to exchange for
            State.deploy_state.swapped.player1["gHeart"] = true
            assert.are.equal(0, #Phases._get_swap_options("player1", a, 1, b))
            assert.is_nil(ids(Phases._get_swap_partners("player1", a, 1))[b])
            -- b's Helmet: a has item room -> a hand-over only (never an exchange for a's relic)
            local opts = Phases._get_swap_options("player1", b, 1, a)
            assert.are.equal(1, #opts)
            assert.is_nil(opts[1].take)
        end
    )

    it("each attachment moves once per deploy phase: a moved card is spent on its new unit too", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        Phases._deploy_swap_execute("player1", a, b, { give = 1, give_name = HELMET })
        assert.are.same({ HELMET }, State.units[b].attachments)
        assert.are.equal(0, #Phases._get_swap_sources("player1"), "the Helmet may not move back this phase")
        local line = Phases._swap_refusal_reason("player1")
        assert.truthy(line:lower():find("already", 1, true), line)
    end)

    it("the executor refuses a move the board no longer allows, moving nothing", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        equip(b, GAUNTLETS, "gGaunt")
        -- a hand-over into a full unit is not a legal move
        Phases._deploy_swap_execute("player1", a, b, { give = 1, give_name = HELMET })
        assert.are.same({ HELMET }, State.units[a].attachments)
        assert.are.same({ GAUNTLETS }, State.units[b].attachments)
        assert.are.equal(0, #moves)
        assert.truthy(table.concat(printed, " | "):find("That swap is off", 1, true))
        assert.are.equal("deploy_equip_select", ptype())
        -- a name that no longer matches the index is refused too
        Phases._deploy_swap_execute("player1", a, b, { give = 1, give_name = BOW, take = 1, take_name = GAUNTLETS })
        assert.are.same({ HELMET }, State.units[a].attachments)
    end)

    it("engaged, Clumsy and out-of-range allies are not partners", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local near = card_unit("near", "player1", { 0.5, 1, 0 }, REVENANT)
        local far = card_unit("far", "player1", { 2.5, 1, 0 }, REVENANT)
        equip(a, HELMET, "gHelmet")
        assert.is_true(ids(Phases._get_swap_partners("player1", a, 1))[near])
        assert.is_nil(ids(Phases._get_swap_partners("player1", a, 1))[far], 'beyond 1"')

        State.units[near].skills = { { name = "Clumsy", level = 1 } }
        assert.is_nil(ids(Phases._get_swap_partners("player1", a, 1))[near], "Clumsy")
        State.units[near].skills = {}

        card_unit("foe", "player2", { 0.5, 1, 0.4 }, REVENANT)
        Engagement.update()
        assert.is_true(Engagement.is_engaged(near), "precondition: the foe engages the partner")
        assert.is_nil(ids(Phases._get_swap_partners("player1", a, 1))[near], "engaged")
    end)

    it("names the attachment limit, truthfully, when caps are the only thing in the way", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, REVENANT)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, REVENANT)
        equip(a, BOOTS, "gBoots")
        equip(b, HEART, "gHeart")
        State.deploy_state.swapped.player1["gHeart"] = true
        assert.are.equal(0, #Phases._get_swap_sources("player1"))
        local line = Phases._swap_refusal_reason("player1")
        assert.truthy(line:find("attachment limit", 1, true), line)
        assert.truthy(line:find("nothing of the same kind free to exchange", 1, true), line)
        assert.is_nil(line:lower():find("no ally", 1, true), line)
    end)

    it("two BOUND copies on one unit are independent: the unspent one moves, by position", function()
        local a = card_unit("a", "player1", { 0, 1, 0 }, AURIC)
        local b = card_unit("b", "player1", { 0.5, 1, 0 }, AURIC)
        equip(a, HELMET, "copy1")
        equip(a, HELMET, "copy2")
        State.deploy_state.swapped.player1["copy1"] = true
        local atts = Phases._get_swap_attachments("player1", a)
        assert.are.equal(1, #atts)
        assert.are.equal(2, atts[1].index, "only the second copy is free")

        Phases._deploy_swap_execute("player1", a, b)
        assert.are.same({ HELMET }, State.units[a].attachments)
        assert.are.equal("copy1", EffectRegistry.attachment_guid(State.units[a], 1), "the spent copy stays")
        assert.are.equal("copy2", EffectRegistry.attachment_guid(State.units[b], 1), "the picked copy moved")
        assert.are.same({ unit_id = b, guid = "copy2", index = 1 }, moves[1])
    end)
end)

describe("S234 attachment swap -- a bot seat and the agent view", function()
    before_each(fresh)
    after_each(teardown)

    ---The first answer in Bot.decision_answers(d) whose value is not a cancel.
    local function first_move(d)
        for _, a in ipairs(Bot.decision_answers(d)) do
            if not (type(a.value) == "table" and a.value.cancel) then
                return a.value
            end
        end
        return nil
    end

    it("a bot seat driven into the swap answers every prompt and lands back on the equip prompt", function()
        local auric = auric_board()
        State.bot_players = { player1 = true }

        Phases._prompt_deploy_equip("player1")
        assert.are.equal("deploy_equip_select", ptype())
        local swap = nil
        for _, a in ipairs(Bot.decision_answers(State.pending_decision)) do
            if type(a.value) == "table" and a.value.swap then
                swap = a.value
            end
        end
        assert.is_table(swap, "the swap is in the bot's answer list")
        State.resolve_decision(swap)

        local steps = {}
        for _ = 1, 8 do
            local d = State.pending_decision
            assert.is_not_nil(d, "never left without a prompt")
            if d.type == "deploy_equip_select" then
                break
            end
            steps[#steps + 1] = d.type
            assert.is_true(#Bot.decision_answers(d) > 0, "the bot can answer " .. d.type)
            local answer
            if d.type == "ability_choice" then
                answer = Bot.choose(d)
                assert.are_not.equal("back", answer, "the bot's default makes a move")
            else
                answer = first_move(d)
            end
            assert.is_not_nil(answer, "an answer for " .. d.type)
            State.resolve_decision(answer)
        end
        assert.are.equal("deploy_equip_select", ptype())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal(
            "deploy_swap_source,ability_choice,deploy_swap_target",
            table.concat(steps, ","),
            "source, which attachment, partner (one move left: committed at once)"
        )
        assert.are.equal(2, #State.units[auric].attachments, "one of Auric's attachments moved")
    end)

    it("the agent view describes the target pick by attachment, and both choice prompts in plain text", function()
        local auric, _, pen = auric_board()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}

        Phases._prompt_deploy_swap_source("player1")
        State.resolve_decision({ target_id = auric })
        local pick = State.pending_decision
        local rows = AV.full_options({ pk = "player1", kind = "decision", decision = pick })
        assert.are.equal("att1", rows[1].send)
        assert.are.equal("back", rows[#rows].send, "Back is last")
        local info = AV.CHOICE_INFO.ability_choice(nil, pick, pick.context)
        assert.truthy(info:find("SWAP ATTACHMENTS", 1, true), info)
        assert.truthy(info:find(HELMET .. " (item)", 1, true), info)

        State.resolve_decision("att1")
        local tg = State.pending_decision
        local trows = AV.full_options({ pk = "player1", kind = "decision", decision = tg })
        local found = nil
        for _, r in ipairs(trows) do
            if type(r.send) == "table" and r.send.target_id == pen then
                found = r
            end
        end
        assert.is_not_nil(found)
        assert.truthy(found.label:find("give " .. HELMET .. " from ", 1, true), found.label)
    end)
end)
