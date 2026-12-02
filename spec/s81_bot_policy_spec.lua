-- S81 (Stage 3 milestone 1, "Clash vs Bot"): the policy and the enumerator.
-- Bot.choose for each type with a SPECIFIC answer (the setup chain, deploy,
-- the action phase, dice, the end phase, the placement turn), the attack-over-
-- move rule (BOT-g), and the enumerator offering only engine-legal moves.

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
-- S85 fix round 1 (T7): the husk example drops through the real onObjectDrop.
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- unit, SPD 6, melee only, 4/2, 12 HP, 6 echo
local SHIELDMAGE = "Akhenzan Shieldmage" -- unit, RNG 8
local SWIFT = "Drown in Oblivion" -- swift, 2 echo

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    Combat._die_override = nil
    Combat._die_override_persist = false
end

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
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

before_each(function()
    _tts_mock.snapshot()
    -- S109: this file pins the S81 / S89 deploy answers (staging list and
    -- placement points): the S109 deploy / buy plans are off here.
    Bot.TUNE_OFF =
        { player1 = { buy_plan = true, deploy_plan = true }, player2 = { buy_plan = true, deploy_plan = true } }
    reset_all()
end)

after_each(function()
    Bot.TUNE_OFF = {}
    State.bot_players = {}
    State.pending_decision = nil
    State._decision_auto_resolver = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S81 bot policy -- the setup chain (BOT-j / BOT-c)", function()
    it("mulligan: keep", function()
        assert.are.equal("keep", Bot.choose({ type = "mulligan", player_key = "player2", context = {} }))
    end)

    it("setup bid: the cheapest NON-unit card in its own hand", function()
        State.players.player2.hand = { RAIDER, "Amblis Transposition", SWIFT }
        assert.are.equal(SWIFT, Bot.choose({ type = "setup_bid", player_key = "player2", context = {} }))
        -- A unit cheaper than every spell is still never the bid.
        State.players.player2.hand = { "Cursehost Boar", "Amblis Transposition" }
        assert.are.equal(2, CARD_DB["Cursehost Boar"].echo_cost, "fixture: a 2-echo unit")
        assert.are.equal(4, CARD_DB["Amblis Transposition"].echo_cost, "fixture: a 4-echo spell")
        assert.are.equal("Amblis Transposition", Bot.choose({ type = "setup_bid", player_key = "player2" }))
    end)

    it("setup bid: never reads the opponent's hand (BOT-m)", function()
        State.players.player2.hand = { SWIFT }
        State.players.player1.hand = setmetatable({}, {
            __index = function()
                error("the bot read player1's hand")
            end,
            __len = function()
                error("the bot read player1's hand")
            end,
        })
        assert.are.equal(SWIFT, Bot.choose({ type = "setup_bid", player_key = "player2", context = {} }))
    end)

    it("bid reward: the deployment corner first", function()
        local d = { type = "setup_bid_choice", player_key = "player2", context = {} }
        assert.are.equal("deployment_zone", Bot.choose(d))
    end)

    it("corner: the first one offered (1), answered through the corner button handler", function()
        local got = nil
        State.set_pending_decision({
            type = "deployment_zone_choice",
            player_key = "player2",
            context = {},
            callback = function(zone)
                got = zone
            end,
        })
        State.bot_players = { player2 = true }
        -- No battlefield object: the corner router skips its button clear.
        _G.getObjectFromGUID = function()
            return nil
        end
        assert.are.equal(1, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, got)
    end)

    it("who deploys first / who activates first: the bot itself", function()
        local d1 = { type = "deploy_order", player_key = "player2", context = {} }
        local d2 = { type = "action_first_activator", player_key = "player2", context = {} }
        assert.are.same({ first = "player2" }, Bot.choose(d1))
        assert.are.same({ first = "player2" }, Bot.choose(d2))
    end)

    it("the TERRAIN ORDER roll and a die roll are a virtual d20 (BOT-i), rolled only when delivered", function()
        -- S81 F-15: a QUERY never rolls or announces; the deliver does.
        local lines = {}
        local saved = _G.printToAll
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        for _, ty in ipairs({ "setup_bid_tiebreak_roll", "die_roll" }) do
            local d = { type = ty, player_key = "player2", context = { label = "TERRAIN ORDER" } }
            assert.are.equal(Bot.D20, Bot.choose(d), ty)
            Bot.answers({ decision = d })
            assert.are.equal(0, #lines, ty .. ": a query announced a roll")
            local got = nil
            d.callback = function(v)
                got = v
            end
            State.pending_decision = d
            Bot.decision_answers(d)[1].deliver(d)
            assert.is_true(type(got) == "number" and got >= 1 and got <= 20 and got == math.floor(got), ty)
            assert.are.equal(1, #lines, ty .. ": the deliver announces its roll once")
            assert.is_truthy(lines[1]:find(": " .. got, 1, true))
            lines = {}
        end
        _G.printToAll = saved
    end)
end)

-- =========================================================================
describe("S81 bot policy -- deploy (BOT-j)", function()
    it("stages the seeker first, then units cheapest first, then Done", function()
        State.players.player2.seeker_card = "My Seeker"
        local d = {
            type = "deploy_select",
            player_key = "player2",
            context = {
                deployable = {
                    { card_name = "Pricey", echo_cost = 9 },
                    { card_name = "Cheap", echo_cost = 3 },
                    { card_name = "My Seeker", echo_cost = 12 },
                },
            },
        }
        local answers = Bot.decision_answers(d)
        assert.are.same({ card_name = "My Seeker" }, answers[1].value)
        assert.are.same({ card_name = "Cheap" }, answers[2].value)
        assert.are.same({ card_name = "Pricey" }, answers[3].value)
        assert.are.equal("done_staging", answers[4].value)
    end)

    it("an empty deployable list finishes staging", function()
        local d = { type = "deploy_select", player_key = "player2", context = { deployable = {} } }
        assert.are.equal("done_staging", Bot.choose(d))
    end)

    it("places at a point Bridge.validate_placement accepts, in its own zone", function()
        State.deployment_zone = { player1 = 4, player2 = 1 }
        -- An ally already stands on the generator's first fan point (2.5" in at
        -- 45 degrees from the (+15, +15) corner): that point must be skipped.
        local first = 15 - 2.5 * math.cos(math.rad(45))
        State.add_test_unit({ unit_id = "blocker", owner = "player2", position = { first, 1.1, first } })
        assert.is_false(Bridge.validate_placement("player2", { first, 1.1, first }, nil, RAIDER))
        State.deploy_state = { staged = { player1 = {}, player2 = { { card_name = RAIDER } } } }
        local d = { type = "deploy_place", player_key = "player2", context = {} }
        local answers = Bot.decision_answers(d)
        assert.is_true(#answers >= 2, "at least one placement and the generic Done")
        local pos = answers[1].value.position
        assert.is_true(Bridge.validate_placement("player2", pos, nil, RAIDER))
        assert.is_true(pos[1] > 0 and pos[3] > 0, "zone 1 is the (+15, +15) corner")
        assert.are.equal("done", answers[#answers].value)
    end)

    it("equip: Done (the bot equips nothing in M1)", function()
        assert.are.equal("done", Bot.choose({ type = "deploy_equip_select", player_key = "player2", context = {} }))
    end)
end)

-- =========================================================================
describe("S81 bot policy -- the action phase (BOT-g)", function()
    it("picks an ATTACK over a move when one is legal", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, SHIELDMAGE)
        activate("sm")
        assert.is_true(Combat.validate_melee_attack("sm", "rd").valid, "fixture: rd is in melee reach")
        local kinds = {}
        for _, a in ipairs(Bot.legal_actions("sm")) do
            kinds[a.kind] = true
        end
        assert.is_true(kinds.attack and kinds["end"])
        assert.are.same({ action = "attack", target_id = "rd", attack_type = "melee" }, Bot.choose(menu("sm")))
    end)

    it("with an attack legal it never charges, and an engaged unit never walks away", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        -- Rim 0.95": engaged and in reach, with half an inch a sampler could
        -- still close -- only the engaged rule keeps the move off the list.
        card_unit("rd", "player2", { 2.45, 1, 0 }, SHIELDMAGE)
        card_unit("far", "player2", { 0, 1, 8 }, SHIELDMAGE)
        activate("sm")
        assert.is_true(Engagement.is_engaged("sm"), "fixture: engaged")
        assert.is_true(Movement.validate_charge("sm", "far").valid, "fixture: a charge exists")
        for _, a in ipairs(Bot.decision_answers(menu("sm"))) do
            local act = type(a.value) == "table" and a.value.action or a.value
            assert.are_not.equal("charge", act)
            assert.are_not.equal("move", act)
        end
    end)

    it("prefers the likely kill, then the lowest health", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("big", "player2", { 1.6, 1, 0 }, SHIELDMAGE, 10)
        card_unit("low", "player2", { -1.6, 1, 0 }, SHIELDMAGE, 3)
        activate("sm")
        assert.are.equal("low", Bot.choose(menu("sm")).target_id)
    end)

    it("charges at full AP when nothing is in reach but a charge is legal", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 0, 1, 8 }, SHIELDMAGE)
        activate("sm")
        assert.is_true(Movement.validate_charge("sm", "rd").valid, "fixture: the charge is legal")
        local first = Bot.choose(menu("sm"))
        assert.are.equal("charge", first.action)
        assert.is_true(Movement.validate_charge_destination("sm", "rd", first.destination).valid)
    end)

    it("moves toward the enemy when it can neither attack nor charge, by a legal move", function()
        card_unit("sm", "player1", { -10, 1, -10 }, RAIDER)
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        activate("sm")
        local first = Bot.choose(menu("sm"))
        assert.are.equal("move", first.action)
        assert.is_true(Movement.validate_move("sm", first.destination).valid)
        local before = Movement.to_inches(Movement.distance(State.units.sm.position, State.units.rd.position))
        local after = Movement.to_inches(Movement.distance(first.destination, State.units.rd.position))
        assert.is_true(after < before - 3, "the move closes the distance")
    end)

    it("ends the activation when nothing else is legal (the last fallback is always End)", function()
        card_unit("sm", "player1", { -10, 1, -10 }, RAIDER)
        activate("sm")
        State.current_activation.ap = 0
        local answers = Bot.decision_answers(menu("sm"))
        assert.are.equal("end", answers[1].value)
    end)

    it("orders units: one that can attack before one that cannot", function()
        card_unit("far", "player1", { -12, 1, -12 }, RAIDER)
        card_unit("near", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, SHIELDMAGE)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        local d = {
            type = "action_select_unit",
            player_key = "player1",
            context = { activatable = { { unit_id = "far" }, { unit_id = "near" } } },
        }
        -- S111 (amended): with "group_attack" both Raiders are one fight on
        -- the Shieldmage and its set-up (the charger, the weaker line) goes
        -- first (spec/s111_group_attack_spec.lua A1b); this pins BOT-g's own
        -- order, read with that key off.
        Bot.TUNE_OFF.player1 = { group_attack = true }
        assert.are.same({ unit_id = "near" }, Bot.choose(d))
        Bot.TUNE_OFF.player1 = nil
    end)

    it("answers a multi-enemy charge landing with the target it declared", function()
        Bot._charge_plan = { unit_id = "sm", target_id = "b" }
        local d = {
            type = "action_charge_pick_target",
            player_key = "player1",
            context = { unit_id = "sm", candidates = { "a", "b" } },
        }
        assert.are.same({ target_id = "b" }, Bot.choose(d))
    end)
end)

-- =========================================================================
describe("S81 bot enumerator -- moves are only what validate_move accepts", function()
    -- S105 amendment: the call counts below are the S81 fan's (10 calls of
    -- any kind, the PATH_NODE_CAP worst case reserved before each). The S105
    -- fan (key "move_fan") and the scored menu's wider keep (key
    -- "move_score") have their own bounds, pinned in
    -- spec/s105_dont_go_alone_spec.lua (E: the fan's budget).
    before_each(function()
        Bot.TUNE_OFF.player1 = { move_fan = true, move_score = true }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    it("every offered move passes the engine predicate, within the sampler's budget", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        activate("sm")
        local real = Movement.validate_move
        local calls = 0
        Movement.validate_move = function(uid, dest, opts)
            calls = calls + 1
            -- Only the half-plane x <= z is legal: the straight line to (12, 12)
            -- sits on the boundary, so roughly half the fan is refused.
            if dest[1] > dest[3] + 0.01 then
                return { valid = false, reason = "spec: refused" }
            end
            return real(uid, dest, opts)
        end
        local moves = {}
        for _, a in ipairs(Bot.legal_actions("sm")) do
            if a.kind == "move" then
                table.insert(moves, a)
            end
        end
        Movement.validate_move = real
        assert.is_true(#moves >= 1, "some move was legal")
        for _, m in ipairs(moves) do
            assert.is_true(m.destination[1] <= m.destination[3] + 0.01, "an offered move the predicate refused")
            assert.is_true(real("sm", m.destination).valid)
        end
        assert.is_true(calls <= Bot.MOVE_SAMPLE_CALLS, "the sampler stayed within its call budget")
        assert.are.equal(calls, Bot._last_sample.calls)
    end)

    it("offers no move at all when the engine refuses every destination", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        activate("sm")
        -- S100: with every fan point refused, the route lever (key "route")
        -- walks a route's legs through validate_move too, under its own call
        -- cap (Bot.TUNE.ROUTE_LEG_CALLS): the whole call stays bounded.
        local real = Movement.validate_move
        local calls = 0
        Movement.validate_move = function()
            calls = calls + 1
            return { valid = false, reason = "spec: refused" }
        end
        local any = false
        for _, a in ipairs(Bot.legal_actions("sm")) do
            any = any or a.kind == "move"
        end
        Movement.validate_move = real
        assert.is_false(any)
        local s = Bot._last_sample
        assert.are.equal(Bot.MOVE_SAMPLE_CALLS, s.calls, "every fan refusal spent one call, and the fan budget held")
        assert.are.equal(s.calls + s.route_legs, calls, "every call is counted")
        assert.are.equal(Bot.TUNE.ROUTE_LEG_CALLS, s.route_legs, "the route's leg cap held")
        assert.is_true(calls <= Bot.MOVE_SAMPLE_CALLS + Bot.TUNE.ROUTE_LEG_CALLS)
    end)

    it("stops sampling once the path searches have spent the expansion budget", function()
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        activate("sm")
        local real = Movement.validate_move
        local fan_calls, calls = 0, 0
        Movement.validate_move = function(_, _, opts)
            calls = calls + 1
            -- Every call "searched" 500 nodes (or the node cap it was given,
            -- the real search's bound) and still found no path.
            local cap = opts and opts.node_cap
            if cap == nil then
                fan_calls = fan_calls + 1
            end
            Movement._last_path_stats = { expansions = math.min(500, cap or 500), cap_hit = false, passes = 1 }
            return { valid = false, reason = "spec: no path" }
        end
        Bot.sample_moves("sm", Bot.move_goal("sm"))
        Movement.validate_move = real
        -- S81 F-12: the budget is checked BEFORE a call -- 500 spent + a
        -- possible 600 (PATH_NODE_CAP) would overrun 900, so the second
        -- search is never started.
        local s = Bot._last_sample
        assert.are.equal(1, fan_calls, "500 + PATH_NODE_CAP > 900: no second fan search")
        assert.are.equal(500, s.expansions)
        -- S100: the route (key "route") draws only on what the fan left: the
        -- whole call stays inside MOVE_EXPANSION_BUDGET, every call counted.
        assert.are.equal(1 + s.route_legs, calls)
        assert.is_true(s.route_legs <= Bot.TUNE.ROUTE_LEG_CALLS)
        assert.is_true(s.route_searches <= Bot.TUNE.ROUTE_SEARCH_CALLS)
        assert.is_true(s.route_legs >= 1, "fixture: the route walked a leg")
        assert.is_true(
            s.expansions + s.route_expansions <= Bot.MOVE_EXPANSION_BUDGET,
            "spent " .. (s.expansions + s.route_expansions)
        )
    end)

    it("a stationary unit (null SPD) is offered no move", function()
        State.add_test_unit({
            unit_id = "totem",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 0, pow = "0/0", rng = 0, spd = nil, def = 3, hp = 5 },
        })
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        activate("totem")
        for _, a in ipairs(Bot.legal_actions("totem")) do
            assert.are_not.equal("move", a.kind)
        end
    end)
end)

-- =========================================================================
describe("S81 bot policy -- the end phase and initiative (BOT-k)", function()
    it("claim order: the bot claims first", function()
        local d = { type = "end_phase_claim_order", player_key = "player2", context = {} }
        assert.are.equal("player2", Bot.choose(d))
    end)

    -- S93 (M6 stage 2, ruling M6-S2-h): Normal and Hard now pick the claim by
    -- the relic value table; BOT-k's first-offered pair is the EASY seat's
    -- answer (owner ruling M6-own-2: Easy keeps today's behaviour), so this
    -- pin runs at Easy. ("Fang of Ruin" is not a CARD_DB relic -- the S81
    -- fixture; the value table reads it as 0.)
    it("relic claim: the first claimable pair, from the display when a card is there", function()
        Bot.set_level("player2", "easy")
        local d = {
            type = "relic_claim",
            player_key = "player2",
            context = {
                claimable = { { unit_id = "u", husk_id = "h" } },
                available_relics = { "Fang of Ruin" },
                deck_has_cards = true,
            },
        }
        local answers = Bot.decision_answers(d)
        assert.are.same(
            { unit_id = "u", husk_id = "h", source = { type = "display", relic_name = "Fang of Ruin" } },
            answers[1].value
        )
        assert.are.same({ unit_id = "u", husk_id = "h", source = { type = "deck" } }, answers[2].value)
        -- S127 (amended): no Pass behind an offered claim -- RB July 2026 p16
        -- "A unit must claim a relic if all four of these conditions are
        -- true"; FAQ p14 RELICS "Can a unit intentionally not claim a relic
        -- even though it is able to? A: No." (the engine refuses it, S121).
        assert.is_nil(answers[3])
        Bot.set_level("player2", "normal")
    end)

    it("relic claim with nothing claimable passes", function()
        local d = { type = "relic_claim", player_key = "player2", context = { claimable = {} } }
        assert.are.same({ pass = true }, Bot.choose(d))
    end)

    it("initiative bid: bids nothing (pass), and a holder forfeits", function()
        assert.are.equal("pass", Bot.choose({ type = "initiative_bid_challenger", player_key = "player2" }))
        assert.are.equal("forfeit", Bot.choose({ type = "initiative_bid_holder", player_key = "player2" }))
    end)

    it("retaliation: takes the free hit (the offer's own default)", function()
        assert.are.same({ retaliate = true }, Bot.choose({ type = "retaliation_offer", player_key = "player2" }))
    end)

    it("knockback / pull: no push, through the distance panel's handler", function()
        local got = "unset"
        State.bot_players = { player2 = true }
        State.set_pending_decision({
            type = "knockback_decision",
            player_key = "player2",
            context = { max_inches = 3 },
            callback = function(v)
                got = v
            end,
        })
        assert.are.equal(0, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(0, got)
    end)
end)

-- =========================================================================
describe("S81 bot policy -- the placement turn (BOT-j)", function()
    local function placement(stage, turn)
        State.current_phase = "setup"
        State.placement = State.placement or {}
        State.placement.stage = stage
        State.placement.turn = turn
        State.placement._drops_open = true
        State.placement.skip_request = { p1 = false, p2 = false }
        State.placement._stage_placements = 0
        State.placement.pending_drop = nil
    end

    it("is the bot's item only on the bot's own turn", function()
        State.bot_players = { player2 = true }
        placement("terrain_1", 1)
        assert.is_nil(Bot.next_item())
        placement("terrain_1", 2)
        local item = Bot.next_item()
        assert.are.equal("placement", item.kind)
        assert.are.equal("player2", item.pk)
    end)

    -- S85 (M3 stage 2, BOT3-n..p) FLIPPED: BOT-j's "the bot skips its
    -- placements" is overturned -- the bot now carries its size-order piece
    -- to a spread point (spec/s85_bot_placement_spec.lua). Skip survives only
    -- as the LAST answer, which is what this example now pins: with no piece
    -- in its tray (or no legal point) the bot skips and the turn passes.
    it("terrain: with no piece in its tray the bot skips, and the turn passes", function()
        State.bot_players = { player2 = true }
        placement("terrain_1", 2)
        State.terrain_trays.player2 = {}
        assert.are.equal("acted", Bot.tick())
        assert.is_true(State.placement.skip_request.p2)
        assert.are.equal(1, State.placement.turn, "the turn went to the human")
    end)

    -- S85 (BOT3-q/r) FLIPPED: the husk is no longer teleported and confirmed
    -- inside one tick. It is CARRIED (pickup -> lift -> exact set -> rest ->
    -- onObjectDrop) toward the planned corner, and the confirm is its own
    -- item one pace later. This example pins the carry's target; the full
    -- carry and confirm are in spec/s85_bot_placement_spec.lua.
    it("husks: carries one husk toward a legal point near its planned corner", function()
        State.bot_players = { player2 = true }
        placement("husks", 2)
        State.husk_tray =
            { hg1 = { position = { x = -20, y = 1, z = 0 } }, hg2 = { position = { x = -20, y = 1, z = 2 } } }
        State.husks = {}
        -- T7 (r2): positions that stick, so the drop lands where it was set
        -- and the OUTCOME can be asserted, not just the target.
        local at = {}
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            local o = _tts_mock.make_object({ guid = g })
            o.resting = true
            o.getPosition = function()
                local p = at[g] or { x = -20, y = 1, z = 0 }
                return { x = p.x, y = p.y, z = p.z }
            end
            o.setPosition = function(p)
                at[g] = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
            end
            o.setPositionSmooth = o.setPosition
            return o
        end
        local cc = Config.DEPLOYMENT_CORNERS[Bot.planned_corner("player2")]
        local legal = Bot.husk_points(1, { cc[1], cc[3] })[1]
        assert.is_true(Placement.validate_husk_placement(legal))
        assert.are.equal("acted", Bot.tick())
        local c = Bot._last_carry
        assert.are.equal("hg1", c.guid)
        assert.are.equal("accepted", c.outcome)
        assert.are.same({ legal[1], legal[3] }, { c.target[1], c.target[3] })
        assert.are.equal("hg1", State.placement.pending_drop.guid)
    end)

    it("a later husk keeps the engine's spacing from the first", function()
        State.husks = { h1 = { guid = "x", position = { 0, 1, 0 }, active = true } }
        for _, p in ipairs(Bot.husk_points(3)) do
            local d = Movement.to_inches(Movement.distance(p, { 0, 1, 0 }))
            assert.is_true(d >= Placement.husk_min_center_distance() - 0.001)
        end
    end)

    it("arbitrates the HUMAN's husk on an unknown piece: allows it", function()
        State.bot_players = { player2 = true }
        placement("husks", 1)
        State.placement.pending_drop = {
            guid = "hg",
            position = { 0, 1, 0 },
            kind = "husk",
            requires_arbitration = true,
            placing_player = "player1",
        }
        local item = Bot.next_item()
        assert.are.equal("arbitrate", item.kind)
        assert.are.equal("player2", item.pk)
    end)
end)
