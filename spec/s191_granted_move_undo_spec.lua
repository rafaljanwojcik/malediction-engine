-- S191: take back a GRANTED move (owner, 2026-12-03: "only the move part can
-- be retracted, card usage stays").
--
--   G1. Liastrum Stride (a real channel spell) through the real menu door: after
--       the granted move the menu offers "Undo Last" on the same button; the
--       button puts the ally back and re-opens the same grant (the same
--       no-retaliation option); the card stays in the discard pile and the echo
--       stays paid; the move can be made again and taken back again.
--   G2. Declining the re-opened grant leaves the ally where it stood.
--   G3. A granted move that took Hazardous damage stays final.
--   G4. Relentless Surge (a real legacy, 3" grant): the take-back re-opens the
--       3" grant and the discarded card stays discarded; a Relentless Surge move
--       out of engagement provokes a free hit and stays final.
--   G5. The basic move's undo is unchanged: back to the menu, not a grant.
--   G6. A bot seat's granted move pushes no undo point.
--   G7. Command Beast (a real skill) is taken back the same way.
--   G8. A declined Overwatch on the granted move makes it final.
--   F.  The footprint: only the pushed grant's `consumed` flag joins it.
--   R.  A granted move execute_granted_move refuses offers no take-back; a
--       previous undo point is put back, as _action_move's put-backs do.
--   P.  Only the active seat's own unit gets a granted move's undo point.
--   U.  A refused basic move (validation, then the pay step) keeps the granted
--       move's take-back.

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
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local STRIDE = "Liastrum Stride" -- basic channel 1: an ally moves without provoking retaliation
local CASTER = "Warden's Lancer" -- SPD 8
local ALLY = "Boneclaw Raider" -- SPD 6 (Nimble: never provokes a free hit)
local WALKER = "Armored Revenant" -- SPD 5, no Nimble
local IRYNIA = "Irynia and Aratan" -- unique, Command Beast 1
local TAROK = "Tarok Beast" -- basic Beast, SPD 10
local WATCHER = "Arcane Sentinel" -- Overwatch
local ENEMY = "Knight of Astaris"
local FILLER = "Healing Light"

-- ingor terrain_2 (Noxious Fleshgardens), local frame (spec/s185_hazard_route_spec.lua)
local FLESHGARDEN = {
    { -2.489, -0.196 },
    { -1.239, -1.446 },
    { 0.511, -1.446 },
    { 1.761, -0.696 },
    { 2.511, 0.054 },
    { 2.511, 0.804 },
    { 1.511, 1.304 },
    { -1.489, 1.304 },
    { -1.989, 1.054 },
    { -2.489, 0.554 },
}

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
    Flow._record = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.players.player1.deck = { FILLER, FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER, FILLER }
end

local said, attrs
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said, attrs = {}, {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Terrain.reset()
    _tts_mock.restore()
end)

---A unit built from its REAL CARD_DB row: stats and printed skills.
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
        base_radius = 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation of " .. uid)
end

---The real activation door (Phases._action_activate), as the activate click.
local function activate_door(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    Phases._action_activate(u.owner, uid)
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function x_of(uid)
    local p = State.units[uid].position
    return p[1] or p.x
end

local function count_of(list, v)
    local n = 0
    for _, x in ipairs(list or {}) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

local function fleshgarden(guid, cx, cz)
    local poly = {}
    for i, p in ipairs(FLESHGARDEN) do
        poly[i] = { p[1] + cx, p[2] + cz }
    end
    local level
    for _, s in ipairs(CARD_DB["Noxious Fleshgardens"].skills or {}) do
        if s.name == "Hazardous" then
            level = s.level
        end
    end
    assert(level, "fixture drift: Noxious Fleshgardens has no Hazardous")
    Terrain.register_terrain({
        guid = guid,
        card_name = "Noxious Fleshgardens",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = {},
        skills = { { name = "Hazardous", level = level } },
    })
end

---Red casts Liastrum Stride on the ally from the real action menu.
local function cast_stride()
    card_unit("caster", "player1", { -8, 1, -8 }, CASTER)
    card_unit("ally", "player1", { 0, 1, 0 }, ALLY)
    card_unit("foe", "player2", { 0, 1, 14 }, ENEMY)
    State.players.player1.hand = { STRIDE, FILLER }
    State.players.player1.echo = 10
    State.players.player2.hand = {}
    activate("caster")
    Phases._prompt_action()
    assert.are.equal("action_choose_action", ptype())
    State.resolve_decision({ action = "spell", card_name = STRIDE })
    if ptype() ~= "action_granted_move" then
        State.resolve_decision({ target_id = "ally" })
    end
    assert.are.equal("action_granted_move", ptype(), "the grant's move prompt is up")
end

---The menu's second button, as the HUD paints it.
local function menu_btn2()
    attrs = {}
    UI_Decision._show_action_choose_action(State.pending_decision)
    return attrs["enginePromptBtn2.active"], attrs["enginePromptBtn2.text"]
end

describe("S191 G. take back a granted move", function()
    it("G1. Liastrum Stride: the same Undo button puts the ally back and re-opens the same grant", function()
        cast_stride()
        local echo_after_cast = State.players.player1.echo
        assert.are.equal(9, echo_after_cast, "PRECONDITION: Stride's 1 echo is paid")
        assert.are.equal(1, count_of(State.players.player1.discard, STRIDE), "PRECONDITION: Stride discarded")
        local ctx_before = State.pending_decision.context
        assert.is_true(ctx_before.no_retaliation, "PRECONDITION: Stride's option")

        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.is_near(3, x_of("ally"), 1e-6, "the granted move happened")
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available, "the take-back is offered")
        local active, label = menu_btn2()
        assert.are.equal("true", active)
        assert.are.equal("Undo Last", label)

        onDecisionBtn2(nil)
        assert.is_near(0, x_of("ally"), 1e-6, "the ally is back where it stood")
        assert.are.equal("action_granted_move", ptype(), "the same grant is open again")
        local ctx = State.pending_decision.context
        assert.are.equal("ally", ctx.unit_id)
        assert.are.equal(ctx_before.no_retaliation, ctx.no_retaliation)
        assert.are.equal(ctx_before.max_inches, ctx.max_inches)
        assert.are.equal("granted_move", Phases._action_mode)
        -- Card usage stays.
        assert.are.equal(1, count_of(State.players.player1.discard, STRIDE), "the card stays in the discard")
        assert.are.equal(0, count_of(State.players.player1.hand, STRIDE), "the card is not back in hand")
        assert.are.equal(echo_after_cast, State.players.player1.echo, "the echo stays paid")

        -- The move again, and the take-back again.
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.is_near(2, x_of("ally"), 1e-6)
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available)
        State.resolve_decision("undo")
        assert.is_near(0, x_of("ally"), 1e-6)
        assert.are.equal("action_granted_move", ptype())
    end)

    it("G1b. a misdropped granted move re-raises and the next drop is still undoable", function()
        cast_stride()
        State.resolve_decision({ destination = { 30, 1, 0 } })
        assert.are.equal("action_granted_move", ptype(), "PRECONDITION: the misdrop re-raised the grant")
        assert.is_near(0, x_of("ally"), 1e-6)
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available)
    end)

    it("G2. declining the re-opened grant leaves the ally where it stood, at the menu", function()
        cast_stride()
        State.resolve_decision({ destination = { 3, 1, 0 } })
        State.resolve_decision("undo")
        assert.are.equal("action_granted_move", ptype())
        State.resolve_decision("decline")
        assert.are.equal("action_choose_action", ptype())
        assert.is_near(0, x_of("ally"), 1e-6)
        assert.is_false(State.undo_available)
    end)

    it("G3. a granted move that took Hazardous damage stays final", function()
        cast_stride()
        fleshgarden("fg", 3, 0)
        local hp = State.units.ally.health
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.is_true(State.units.ally.health < hp, "PRECONDITION: the landing took Hazardous damage")
        assert.are.equal("action_choose_action", ptype())
        assert.is_false(State.undo_available, "no take-back")
        local active = menu_btn2()
        assert.are.equal("false", active)
    end)

    it("G4a. Relentless Surge: the take-back re-opens the 3 in grant; the discarded card stays discarded", function()
        Legacies.register("player1", "Relentless Surge")
        card_unit("mover", "player1", { 0, 1, 0 }, ALLY)
        card_unit("foe", "player2", { 0, 1, 14 }, ENEMY)
        State.players.player1.hand = { FILLER }
        activate_door("mover")
        assert.are.equal("relentless_surge", ptype())
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("action_granted_move", ptype())
        assert.are.equal(3, State.pending_decision.context.max_inches)
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.is_near(2, x_of("mover"), 1e-6)
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available)
        State.resolve_decision("undo")
        assert.is_near(0, x_of("mover"), 1e-6)
        assert.are.equal("action_granted_move", ptype())
        assert.are.equal(3, State.pending_decision.context.max_inches, "the same cap")
        assert.are.equal(1, count_of(State.players.player1.discard, FILLER), "the discarded card stays discarded")
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it("G4b. a Relentless Surge move out of engagement provokes a free hit and stays final", function()
        Legacies.register("player1", "Relentless Surge")
        card_unit("mover", "player1", { 0, 1, 0 }, WALKER)
        card_unit("foe", "player2", { 1.1, 1, 0 }, ENEMY)
        State.players.player1.hand = { FILLER }
        Combat._die_override = 1 -- the free hit misses
        Combat._die_override_persist = true
        activate_door("mover")
        assert.is_true(Engagement.is_engaged("mover"), "PRECONDITION: engaged")
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("action_granted_move", ptype())
        State.resolve_decision({ destination = { -2, 1, 0 } })
        for _ = 1, 6 do
            if ptype() == "action_choose_action" or ptype() == nil then
                break
            end
            State.resolve_decision({})
        end
        assert.is_near(-2, x_of("mover"), 1e-6, "PRECONDITION: the move went through")
        assert.are.equal("action_choose_action", ptype())
        local hit = false
        for _, s in ipairs(said) do
            hit = hit or s:find("free-hits", 1, true) ~= nil
        end
        assert.is_true(hit, "PRECONDITION: the free hit was rolled: " .. table.concat(said, " | "))
        assert.is_false(State.undo_available, "the free hit made the move final")
    end)

    it("G5. the basic move's undo is unchanged: back to the menu", function()
        card_unit("mover", "player1", { 0, 1, 0 }, ALLY)
        card_unit("foe", "player2", { 0, 1, 14 }, ENEMY)
        activate("mover")
        Phases._prompt_action()
        State.resolve_decision({ action = "move", destination = { 3, 1, 0 } })
        assert.is_near(3, x_of("mover"), 1e-6)
        assert.is_true(State.undo_available)
        State.resolve_decision("undo")
        assert.is_near(0, x_of("mover"), 1e-6)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("G6. a bot seat's granted move pushes no undo point", function()
        cast_stride()
        State.bot_players = { player1 = true }
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.is_near(3, x_of("ally"), 1e-6)
        assert.is_false(State.undo_available)
    end)

    it("G7. Command Beast (a skill): the take-back puts the beast back and re-opens its move", function()
        card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
        card_unit("tb", "player1", { 5, 1, 0 }, TAROK)
        card_unit("foe", "player2", { -12, 1, -12 }, ENEMY)
        activate_door("ia")
        assert.are.equal("command_beast", ptype())
        State.resolve_decision({ card_name = "tb" })
        assert.are.equal("action_granted_move", ptype())
        State.resolve_decision({ destination = { 8, 1, 0 } })
        assert.is_near(8, x_of("tb"), 1e-6)
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available)
        State.resolve_decision("undo")
        assert.is_near(5, x_of("tb"), 1e-6)
        assert.are.equal("action_granted_move", ptype())
        assert.are.equal("tb", State.pending_decision.context.unit_id)
    end)

    it("G8. a declined Overwatch on the granted move (nothing written) still makes it final", function()
        cast_stride()
        card_unit("ow", "player2", { 6, 1, -2 }, WATCHER)
        State.resolve_decision({ destination = { 0, 1, -2 } })
        assert.are.equal("overwatch", ptype(), "PRECONDITION: the Overwatch holder is asked")
        State.resolve_decision({ overwatch = false })
        assert.are.equal("action_choose_action", ptype())
        assert.is_near(-2, State.units.ally.position[3], 1e-6, "the move went through")
        assert.is_false(State.undo_available, "the other seat had a say: no take-back")
    end)
end)

describe("S191 F. the granted move's footprint", function()
    local function board()
        card_unit("x", "player1", { 0, 1, 0 }, ALLY)
        card_unit("y", "player1", { 4, 1, 0 }, ALLY)
        State.current_activation = {
            unit_id = "x",
            ap = 2,
            granted_actions = {
                { unit_id = "x", action = "move" },
                { unit_id = "y", action = "move" },
            },
        }
        State.push_undo("x", 1)
    end

    it("F1. only the pushed grant's consumed flag and the mover's position are inside it", function()
        board()
        State.current_activation.granted_actions[1].consumed = true
        State.units.x.position = { 2, 1, 0 }
        assert.is_true((State.undo_is_clean()))
        State.current_activation.granted_actions[2].consumed = true
        local clean, why = State.undo_is_clean()
        assert.is_false(clean)
        assert.are.equal("current_activation.granted_actions.2.consumed", why)
    end)

    it("F2. skipping the pushed grant is outside it", function()
        board()
        State.current_activation.granted_actions[1].skipped = true
        local clean, why = State.undo_is_clean()
        assert.is_false(clean)
        assert.are.equal("current_activation.granted_actions.1.skipped", why)
    end)

    it("F3. clear, pop and init forget the grant index", function()
        board()
        assert.are.equal(1, State.undo_grant)
        State.clear_undo()
        assert.is_nil(State.undo_grant)
        State.push_undo("x", 1)
        State.pop_undo()
        assert.is_nil(State.undo_grant)
        State.push_undo("x", 1)
        State.init()
        assert.is_nil(State.undo_grant)
    end)
end)

describe("S191 R. a granted move that did not happen offers no take-back", function()
    ---Actions.execute_granted_move runs for real, but its own second validation
    ---refuses (the door's first one passed): the grant is consumed, nothing moves.
    local function refuse_second_validation()
        local real_exec = Actions.execute_granted_move
        local real_validate = Movement.validate_move
        local refused = 0
        Actions.execute_granted_move = function(uid, dest, cb)
            Movement.validate_move = function()
                refused = refused + 1
                return { valid = false, reason = "path blocked by spec" }
            end
            local ok, err = pcall(real_exec, uid, dest, cb)
            Movement.validate_move = real_validate
            Actions.execute_granted_move = real_exec
            assert(ok, err)
        end
        return function()
            return refused
        end
    end

    it("R1. the refused move leaves the menu with no Undo Last", function()
        cast_stride()
        local refused = refuse_second_validation()
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.are.equal(1, refused(), "PRECONDITION: the second validation ran and refused")
        assert.is_near(0, x_of("ally"), 1e-6, "PRECONDITION: nothing moved")
        assert.are.equal("action_choose_action", ptype())
        assert.is_false(State.undo_available, "no take-back for a move that did not happen")
        assert.is_nil(State.undo_grant)
        local active = menu_btn2()
        assert.are.equal("false", active)
    end)

    ---The undo point as the menu is raised (before its footprint check).
    local function undo_at_menu()
        local seen = {}
        local real = Phases._prompt_action
        Phases._prompt_action = function(...)
            if not seen.raised then
                seen.raised = true
                seen.snapshot, seen.mover, seen.grant = State.undo_snapshot, State.undo_mover, State.undo_grant
            end
            return real(...)
        end
        seen.restore = function()
            Phases._prompt_action = real
        end
        return seen
    end

    it("R2. refused with nothing consumed: a previous undo point is put back and stays offered", function()
        cast_stride()
        -- The previous point is seeded (a real cast clears it); this pins the
        -- put-back's shape, as _action_move's put-backs.
        State.push_undo("caster")
        local prev_snapshot = State.undo_snapshot
        local real_exec = Actions.execute_granted_move
        local real_consume = Spells.consume_granted_action
        Actions.execute_granted_move = function(uid, dest, cb)
            Spells.consume_granted_action = function()
                return nil
            end
            local ok, err = pcall(real_exec, uid, dest, cb)
            Spells.consume_granted_action = real_consume
            Actions.execute_granted_move = real_exec
            assert(ok, err)
        end
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.is_near(0, x_of("ally"), 1e-6, "PRECONDITION: nothing moved")
        -- The grant is still open, so the drain offers it again.
        assert.are.equal("action_granted_move", ptype())
        assert.are.equal(prev_snapshot, State.undo_snapshot, "the previous snapshot is back")
        assert.are.equal("caster", State.undo_mover)
        assert.is_nil(State.undo_grant)
        assert.is_true(State.undo_available)
    end)

    it("R3. refused after the grant was consumed: the previous point is put back, then the menu drops it", function()
        cast_stride()
        State.push_undo("caster")
        local prev_snapshot = State.undo_snapshot
        local refused = refuse_second_validation()
        local seen = undo_at_menu()
        State.resolve_decision({ destination = { 3, 1, 0 } })
        seen.restore()
        assert.are.equal(1, refused(), "PRECONDITION: the second validation refused")
        assert.is_true(seen.raised, "PRECONDITION: the menu was raised")
        assert.are.equal(prev_snapshot, seen.snapshot, "the previous point is back when the menu rises")
        assert.are.equal("caster", seen.mover)
        assert.is_nil(seen.grant)
        -- The consumed grant is outside a basic point's footprint: no Undo.
        assert.is_false(State.undo_available)
    end)
end)

describe("S191 P. who gets a granted move's undo point", function()
    it("P1. a mover that is not the active seat's own pushes nothing; the seat's own does", function()
        card_unit("act", "player1", { -8, 1, -8 }, CASTER)
        card_unit("theirs", "player2", { 0, 1, 0 }, ALLY)
        card_unit("mine", "player1", { 4, 1, 0 }, ALLY)
        local e_theirs = { unit_id = "theirs", action = "move" }
        local e_mine = { unit_id = "mine", action = "move" }
        State.active_player = "player1"
        State.current_activation =
            { unit_id = "act", player_key = "player1", ap = 2, granted_actions = { e_theirs, e_mine } }
        assert.is_nil(Phases._push_granted_move_undo("theirs", e_theirs))
        assert.is_false(State.undo_available)
        assert.is_not_nil(Phases._push_granted_move_undo("mine", e_mine), "control: the seat's own unit pushes")
        assert.are.equal(2, State.undo_grant)
    end)
end)

describe("S191 U. a refused basic move keeps the granted move's take-back", function()
    local function after_stride_move()
        cast_stride()
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available, "PRECONDITION: the granted move is undoable")
        assert.is_not_nil(State.undo_grant, "PRECONDITION: the point is a grant's")
    end

    local function take_back_reopens_the_grant()
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(State.undo_available)
        State.resolve_decision("undo")
        assert.is_near(0, x_of("ally"), 1e-6, "the ally is back")
        assert.are.equal("action_granted_move", ptype(), "the grant is open again")
    end

    it("U1. a basic move refused by validation (too far) puts the grant's point back", function()
        after_stride_move()
        State.resolve_decision({ action = "move", destination = { -8, 1, 12 } })
        assert.is_near(-8, x_of("caster"), 1e-6, "PRECONDITION: the caster did not move")
        take_back_reopens_the_grant()
    end)

    it("U2. a basic move refused at the pay step puts the grant's point back", function()
        after_stride_move()
        local real = Phases.move_ap_refusal
        Phases.move_ap_refusal = function()
            return "insufficient AP"
        end
        State.resolve_decision({ action = "move", destination = { -6, 1, -8 } })
        Phases.move_ap_refusal = real
        assert.is_near(-8, x_of("caster"), 1e-6, "PRECONDITION: the caster did not move")
        local failed = false
        for _, s in ipairs(said) do
            failed = failed or s:find("Move failed", 1, true) ~= nil
        end
        assert.is_true(failed, "PRECONDITION: the pay step refused: " .. table.concat(said, " | "))
        take_back_reopens_the_grant()
    end)
end)
