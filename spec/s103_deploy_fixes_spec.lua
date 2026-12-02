-- S103: two engine defects in how a unit reaches the battlefield.
--
-- A. A staged unit that is never placed was silently lost. Bridge.stage_unit
--    takes the card out of the hand and the echo out of the pool at STAGING;
--    finishing placement ("done", the bot's fallback answer) with an entry still
--    staged used to leave it on State.deploy_state.staged until the phase nilled
--    the table -- the card in no zone, the echo gone, nothing said. Now each
--    unplaced entry is UNSTAGED when its seat finishes: card back to the hand
--    (a Seeker back to its Seeker zone), echo_paid refunded, one chat line.
--
-- B. Duplicate ("Play and deploy this copy nearby that ally") deployed the copy
--    at the ally's own position -- distance 0, one base inside the other. It
--    now deploys at the nearest legal point nearby (within 1", game_rules
--    §Glossary "Nearby"), judged by the one Answer the Call rule
--    (Spells._answer_the_call_point_ok: rim-to-rim range, fully on the
--    battlefield, overlapping no unit or husk), and refuses loudly -- with the
--    card still in the deck -- when the ally is boxed in.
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
require("flow")
require("test_harness")
require("main")
require("bot")

local RAIDER = "Boneclaw Raider" -- unit, basic
local UNIQUE = "Athan, Prime Decimator" -- unit, unique
local SEEKER = "Auric Evenhand" -- seeker

local said
local saved_print
local saved = {}
local moved_to_hand, moved_to_seeker

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function cost_of(pk, name)
    local c = Bridge.effective_unit_cost(pk, name)
    assert(type(c) == "number" and c > 0, "spec: " .. name .. " has a positive echo cost")
    return c
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.vs_bot = false
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    moved_to_hand, moved_to_seeker = {}, {}
    -- The physical doors, spied: a headless mock has no hand zone to land in.
    stub(Bridge, "move_card_to_hand", function(pk, guid)
        table.insert(moved_to_hand, { pk = pk, guid = guid })
        return true
    end)
    stub(Bridge, "move_card_to_seeker_zone", function(pk, guid)
        table.insert(moved_to_seeker, { pk = pk, guid = guid })
    end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = saved_print
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    Bridge._base_radius_cache = {}
    _tts_mock.restore()
end)

---A physical card object the stage door can read a GUID from.
local function card_obj(guid)
    return {
        getGUID = function()
            return guid
        end,
    }
end

-- =========================================================================
describe("S103 A -- a staged unit that is never placed goes back to the hand", function()
    local function arm(first)
        State.current_phase = "deploy"
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        Phases.start_deploy_phase(first or "player1")
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].echo = 40
            State.players[pk].hand = { RAIDER, UNIQUE }
            State.players[pk].seeker_card = SEEKER
        end
    end

    it("one of two staged units placed, then done: the other is back in hand, echo refunded once", function()
        arm("player1")
        local p1 = State.players.player1
        assert.is_true(Bridge.stage_unit("player1", RAIDER, card_obj("g_raider")).valid)
        assert.is_true(Bridge.stage_unit("player1", UNIQUE, card_obj("g_unique")).valid)
        local after_stage = p1.echo
        assert.are.equal(40 - cost_of("player1", RAIDER) - cost_of("player1", UNIQUE), after_stage)
        assert.are.equal(0, #p1.hand, "PRECONDITION: staging took both cards out of the hand")

        -- Place the Raider (index 1) for real, then finish.
        -- The bot's own oracle finds a point the engine accepts in player1's zone.
        local pos = Bot.deploy_points("player1", RAIDER, 1)[1]
        assert.is_truthy(pos, "PRECONDITION: a legal point inside player1's zone")
        assert.is_true(Bridge.place_unit("player1", 1, pos, nil).valid)
        assert.are.equal(1, #State.deploy_state.staged.player1)

        Phases._deploy_player_done("player1")

        assert.are.equal(1, count(p1.hand, UNIQUE), "the unplaced unit is back in the hand")
        assert.are.equal(0, count(p1.hand, RAIDER), "the placed one is not")
        assert.are.equal(after_stage + cost_of("player1", UNIQUE), p1.echo, "its echo, and only its, is refunded")
        assert.are.equal(0, #State.deploy_state.staged.player1, "nothing is left staged")
        assert.are.same({ { pk = "player1", guid = "g_unique" } }, moved_to_hand, "the physical card goes home")
        assert.are.equal(1, #lines_with(UNIQUE .. " was not placed: returned to hand"))
        -- Deploy proceeds: the other seat now stages.
        assert.are.equal("player2", State.deploy_state.active_deployer)
        assert.are.equal("deploy_select", State.pending_decision and State.pending_decision.type)

        -- A second finish (player2, closing the phase) must not refund again.
        local echo_now = p1.echo
        Phases._deploy_player_done("player2")
        assert.are.equal(echo_now, p1.echo, "refunded exactly once")
        assert.are.equal(1, count(p1.hand, UNIQUE))
    end)

    it("the deploy_place 'done' answer itself unstages (the decision door, not just the helper)", function()
        arm("player1")
        assert.is_true(Bridge.stage_unit("player1", RAIDER).valid)
        Phases._deploy_done_staging("player1")
        assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)
        local echo = State.players.player1.echo
        State.resolve_decision("done")
        assert.are.equal(1, count(State.players.player1.hand, RAIDER))
        assert.are.equal(echo + cost_of("player1", RAIDER), State.players.player1.echo)
        assert.are.same({}, moved_to_hand, "no physical card was bound (headless stage): nothing to move")
    end)

    it("a staged Seeker goes back to its Seeker zone, not the hand, and is deployable again", function()
        arm("player1")
        local p1 = State.players.player1
        assert.is_true(Bridge.stage_unit("player1", SEEKER, card_obj("g_seeker")).valid)
        local echo = p1.echo
        Phases._deploy_player_done("player1")
        assert.are.equal(0, count(p1.hand, SEEKER), "a Seeker never enters the hand")
        assert.are.equal(SEEKER, p1.seeker_card)
        assert.are.equal(echo + cost_of("player1", SEEKER), p1.echo)
        assert.are.same({ { pk = "player1", guid = "g_seeker" } }, moved_to_seeker)
        assert.are.same({}, moved_to_hand)
        assert.are.equal(1, #lines_with(SEEKER .. " was not placed: returned to Seeker zone"))
        local listed = false
        for _, e in ipairs(Bridge.get_deployable_cards("player1")) do
            listed = listed or e.card_name == SEEKER
        end
        assert.is_true(listed, "the Seeker is offered again next deploy")
    end)

    it("both seats: each seat's unplaced units go back to that seat", function()
        arm("player1")
        assert.is_true(Bridge.stage_unit("player1", RAIDER).valid)
        Phases._deploy_player_done("player1")
        assert.is_true(Bridge.stage_unit("player2", UNIQUE).valid)
        local e1, e2 = State.players.player1.echo, State.players.player2.echo
        Phases._deploy_player_done("player2")
        assert.is_nil(State.deploy_state, "both done: the phase moved on")
        assert.are.equal(1, count(State.players.player1.hand, RAIDER))
        assert.are.equal(1, count(State.players.player2.hand, UNIQUE))
        assert.are.equal(1, count(State.players.player1.hand, UNIQUE), "player1 kept its own unique")
        assert.are.equal(e1, State.players.player1.echo, "player1 was refunded at its own finish, not again")
        assert.are.equal(e2 + cost_of("player2", UNIQUE), State.players.player2.echo)
    end)

    it("the staging 'pass' route (via equip) unstages too", function()
        arm("player1")
        assert.is_true(Bridge.stage_unit("player1", RAIDER).valid)
        local echo = State.players.player1.echo
        Phases._prompt_deploy_stage("player1")
        State.resolve_decision("pass")
        -- An empty-handed equip step auto-finishes or waits for "done".
        if State.deploy_state and State.deploy_state.active_deployer == "player1" then
            State.resolve_decision("done")
        end
        assert.are.equal(1, count(State.players.player1.hand, RAIDER))
        assert.are.equal(echo + cost_of("player1", RAIDER), State.players.player1.echo)
    end)

    it("a bot seat answering 'done' (no legal point) gets its unit back", function()
        arm("player2")
        State.bot_players = { player2 = true }
        -- No zone: Bot.deploy_points finds nothing, so the bot falls back to "done".
        State.deployment_zone = { player1 = 4 }
        assert.is_true(Bridge.stage_unit("player2", RAIDER).valid)
        local echo = State.players.player2.echo
        Phases._deploy_done_staging("player2")
        assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, count(State.players.player2.hand, RAIDER), "the bot's unit is back in its hand")
        assert.are.equal(echo + cost_of("player2", RAIDER), State.players.player2.echo)
        assert.are.equal("player1", State.deploy_state and State.deploy_state.active_deployer)
    end)
end)

-- =========================================================================
describe("S103 B -- Duplicate deploys its copy nearby, never on top of a base", function()
    local function activate(uid)
        local unit = State.units[uid]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(uid)
    end

    local function unit_at(id, owner, pos, r, name)
        State.add_test_unit({ unit_id = id, owner = owner, position = pos, guid = "g_" .. id, card_name = name })
        EffectRegistry.register_unit_skills(id)
        Bridge._base_radius_cache["g_" .. id] = r
        return id
    end

    local function copies()
        local out = {}
        for id, u in pairs(State.units) do
            if u.card_name == RAIDER and id:find("^deployed_") then
                table.insert(out, id)
            end
        end
        return out
    end

    ---Every unit / husk the copy (radius `r`) is measured against.
    local function assert_no_overlap(copy_id, r)
        local cp = State.units[copy_id].position
        for id, u in pairs(State.units) do
            if id ~= copy_id then
                local d = Movement.to_inches(Movement.distance(cp, u.position))
                local need = r + Bridge.get_base_radius(u.guid)
                assert.is_true(d >= need - 0.001, "copy overlaps " .. id .. " (" .. d .. " < " .. need .. ")")
            end
        end
        for hid, h in pairs(State.husks or {}) do
            local d = Movement.to_inches(Movement.distance(cp, h.position))
            local need = r + Bridge.get_base_radius(h.guid)
            assert.is_true(d >= need - 0.001, "copy overlaps husk " .. hid)
        end
    end

    local function cast(ally)
        State.current_phase = "action"
        local caster = unit_at("caster", "player1", { -12, 1, -12 }, 0.75, UNIQUE)
        activate(caster)
        table.insert(State.players.player1.hand, "Duplicate")
        State.players.player1.echo = 10
        State.players.player1.deck = { UNIQUE, RAIDER, UNIQUE }
        return Spells.play_spell("player1", "Duplicate", { ally })
    end

    for _, r in ipairs({ 0.75, 1.15, 1.5 }) do
        it("open board, ally radius " .. r .. ': the nearest nearby point, +x first, rims 0.25" apart', function()
            local ally = unit_at("ally", "player1", { 0, 1, 0 }, r, RAIDER)
            cast(ally)
            local c = copies()
            assert.are.equal(1, #c, "one copy deployed")
            local p = State.units[c[1]].position
            local x, _, z = Movement.xyz(p)
            assert.is_true(math.abs(x - (2 * r + 0.25)) < 1e-6, "x = " .. tostring(x))
            assert.is_true(math.abs(z) < 1e-6)
            assert.are_not.equal(State.units.ally.position, p, "a fresh table, never the ally's own")
            assert_no_overlap(c[1], r)
            assert.is_true(Movement.is_within_position("ally", p, Config.REINFORCEMENT_RANGE, r), "nearby the ally")
            assert.are.equal(0, count(State.players.player1.deck, RAIDER), "the copy came out of the deck")
        end)
    end

    it("crowded: blockers of mixed sizes on the first bearings -- the copy takes the next legal point", function()
        local r = 1.15
        local ally = unit_at("ally", "player1", { 0, 1, 0 }, r, RAIDER)
        -- +x, +x+z diagonal and +z blocked by bases of three sizes.
        unit_at("b1", "player2", { 2.6, 1, 0 }, 1.31, UNIQUE)
        unit_at("b2", "player1", { 1.9, 1, 1.9 }, 0.75, UNIQUE)
        unit_at("b3", "player2", { 0, 1, 2.8 }, 1.5, UNIQUE)
        State.husks = { husk_1 = { guid = "g_husk", position = { -2.6, 1, 2.6 } } }
        Bridge._base_radius_cache["g_husk"] = 0.75
        cast(ally)
        local c = copies()
        assert.are.equal(1, #c)
        assert_no_overlap(c[1], r)
        local p = State.units[c[1]].position
        assert.is_true(Movement.is_within_position("ally", p, Config.REINFORCEMENT_RANGE, r))
        -- Measured without the copy itself (it now stands on the point).
        local copy = State.units[c[1]]
        State.units[c[1]] = nil
        local ok = Spells._answer_the_call_point_ok("ally", p)
        State.units[c[1]] = copy
        assert.is_true(ok, "the chosen point passes the one nearby-deploy rule")
        local x, _, z = Movement.xyz(p)
        assert.is_false(x > 0 and math.abs(z) < 1e-6, "the blocked +x bearing was not taken")
    end)

    it("boxed in: nothing is deployed, the copy stays in the deck, the refusal is said", function()
        local r = 1.15
        local ally = unit_at("ally", "player1", { 0, 1, 0 }, r, RAIDER)
        local ring = 2 * r + 0.5
        for i = 0, 15 do
            local a = i * math.pi / 8
            unit_at("w" .. i, "player2", { ring * math.cos(a), 1, ring * math.sin(a) }, r, UNIQUE)
        end
        local ring2 = 2 * r + 2.6
        for i = 0, 23 do
            local a = i * math.pi / 12
            unit_at("v" .. i, "player2", { ring2 * math.cos(a), 1, ring2 * math.sin(a) }, r, UNIQUE)
        end
        cast(ally)
        assert.are.equal(0, #copies(), "no copy on top of anything")
        assert.are.equal(1, count(State.players.player1.deck, RAIDER), "the copy never left the deck")
        assert.are.equal(1, #lines_with("[Duplicate]"))
    end)

    it("an ally at the table edge: the copy stays fully on the battlefield", function()
        local r = 1.15
        local ally = unit_at("ally", "player1", { 15 - r, 1, 0 }, r, RAIDER)
        cast(ally)
        local c = copies()
        assert.are.equal(1, #c)
        local p = State.units[c[1]].position
        assert.is_true(Movement.base_in_bounds(p, r))
        assert_no_overlap(c[1], r)
    end)
end)
