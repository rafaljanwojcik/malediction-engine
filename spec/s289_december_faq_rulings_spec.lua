-- S289: December 2026 FAQ, batch 2 -- the entries the owner ruled on (2026-12-23).
--
-- Each describe block quotes its FAQ entry (docs/reference/faq_december2026.md). Every fixture unit and card is a
-- REAL CARD_DB row. Authority: card text > FAQ > owner rulings (docs/decisions.md, "December 2026 FAQ, batch 2:
-- owner's rulings").

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite: ACC 2, POW 4/2, HP 12, SPD 6, RNG 0
local MASHR = "Mashr"
local SCHOLAR = "Conclave Scholar" -- Empower Spell 1; ACC 1, POW 3/1, HP 8, RNG 6
local FILLER = "Healing Light"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local said

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { FILLER, FILLER, FILLER }
    end
    UI_Decision.hide()
    said = {}
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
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
    Combat._die_override = 15
    Combat._die_override_persist = true
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function said_line(needle)
    for _, m in ipairs(said) do
        if m:find(needle, 1, true) then
            return true
        end
    end
    return false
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
    assert.is_true(res and res.valid or false, "fixture: activation opens: " .. tostring(res and res.reason))
end

local function attack(a, t, kind)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end)
    return res
end

-- Records the context of every `window_type` window opened (the real scan still runs).
local function spy_window(window_type)
    local seen = {}
    local real = SpellsSwift.check_timing_window
    stub(SpellsSwift, "check_timing_window", function(win, ctx, cb)
        if win == window_type then
            seen[#seen + 1] = ctx
        end
        return real(win, ctx, cb)
    end)
    return seen
end

-- =====================================================================================================================
-- 1. NEUTRALIZING WARD / REVERSION / RUNEFOLD WARD (pp27-29)
-- =====================================================================================================================
describe("S289 item 1 -- the counter window carries no declared targets", function()
    -- FAQ p27 (NEUTRALIZING WARD), p28 (REVERSION), p29 (RUNEFOLD GAUNTLET): "Q: Can I play this spell after my
    -- opponent has declared the target for an effect of a spell? A: No." Owner: the counter window opens with no
    -- targets in its context.
    it("N1. a channel's spell_play window names the spell and the caster, no targets", function()
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("al", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("att")
        local seen = spy_window("spell_play")
        State.players.player1.hand = { "Writhing Pain" }
        Spells.play_spell("player1", "Writhing Pain", { "al" }, function() end)
        assert.are.equal(1, #seen, chat())
        assert.are.equal("Writhing Pain", seen[1].card_name)
        assert.are.equal("player1", seen[1].player_key)
        assert.is_nil(seen[1].targets, "no declared target rides the counter window")
    end)

    it("N2. a proactive swift's spell_play window carries no targets either", function()
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("al", "player1", { 4, 1, 0 }, RAIDER, 6)
        activate("att")
        local seen = spy_window("spell_play")
        State.players.player1.hand = { "Somber Surrender" }
        Spells.play_spell("player1", "Somber Surrender", { "att", "al" }, function() end)
        assert.is_true(#seen >= 1, chat())
        assert.is_nil(seen[1].targets)
    end)
end)

-- =====================================================================================================================
-- 2. AMBLIS TRANSPOSITION (p18) -- and Swap Spellbound, the same swap
-- =====================================================================================================================
describe(
    "S289 item 2 -- AMBLIS TRANSPOSITION: a unit that cannot fit goes to the nearest point its base fits",
    function()
        -- FAQ p18: "Q: If a unit cannot fit in the position it would occupy after resolving Amblis Transposition, must
        -- its owner place it in the nearest possible position where its base can fit? A: Yes." Owner: the engine
        -- computes the nearest fitting point; Swap Spellbound changes the same way.
        local MAX = Config.BATTLEFIELD_BOUNDS.max_x
        local function px(id)
            return Movement.xyz(State.units[id].position)
        end
        local function pz(id)
            local _, _, z = Movement.xyz(State.units[id].position)
            return z
        end

        it(
            "AM1. a wide base swapped onto a narrow one's edge spot lands at the nearest point fully on the board",
            function()
                card_unit("caster", "player1", { -5, 1, -5 }, SCHOLAR)
                card_unit("wide", "player1", { 6, 1, 0 }, RAIDER)
                State.units.wide.base_radius = 1.5
                card_unit("narrow", "player2", { MAX - 0.8, 1, 0 }, RAIDER)
                State.units.narrow.base_radius = 0.75
                local slot = Spells.DEFINITIONS["Amblis Transposition"].target_slots[2]
                assert.is_true((slot.candidate_filter("narrow", { "wide" })), "the pair is offered")
                activate("caster")
                State.players.player1.hand = { "Amblis Transposition" }
                Spells.play_spell("player1", "Amblis Transposition", { "wide", "narrow" })
                assert.is_near(6, px("narrow"), 1e-6, "the narrow base fits at the wide one's spot: " .. chat())
                assert.is_near(MAX - 1.5, px("wide"), 0.06, "nearest point whose 1.5in base is on the board")
                assert.is_near(0, pz("wide"), 0.06)
                assert.is_true((Movement.place_point_ok("wide", State.units.wide.position)))
            end
        )

        it("AM2. a third unit under the spot: the wide base slides to the nearest free point", function()
            card_unit("caster", "player1", { -5, 1, -5 }, SCHOLAR)
            card_unit("wide", "player1", { -6, 1, 0 }, RAIDER)
            State.units.wide.base_radius = 1.5
            card_unit("narrow", "player2", { 0, 1, 0 }, RAIDER)
            State.units.narrow.base_radius = 0.75
            card_unit("third", "player2", { 2, 1, 0 }, RAIDER)
            State.units.third.base_radius = 0.75
            activate("caster")
            State.players.player1.hand = { "Amblis Transposition" }
            Spells.play_spell("player1", "Amblis Transposition", { "wide", "narrow" })
            assert.is_near(-6, px("narrow"), 1e-6, chat())
            -- 2.25 centre to centre clears the third unit: 0.25 west of the narrow one's old spot
            assert.is_near(-0.25, px("wide"), 0.06, chat())
            assert.is_true((Movement.place_point_ok("wide", State.units.wide.position)))
        end)

        it("AM5. the second unit keeps clear of where the first one landed", function()
            card_unit("caster", "player1", { -5, 1, -5 }, SCHOLAR)
            card_unit("wide", "player1", { 0, 1, 0 }, RAIDER)
            State.units.wide.base_radius = 1.5
            card_unit("narrow", "player2", { 2.3, 1, 0 }, RAIDER)
            State.units.narrow.base_radius = 0.75
            card_unit("third", "player2", { 4, 1, 0 }, RAIDER)
            State.units.third.base_radius = 0.75
            activate("caster")
            State.players.player1.hand = { "Amblis Transposition" }
            Spells.play_spell("player1", "Amblis Transposition", { "wide", "narrow" })
            -- wide cannot stand at 2.3 (third at 4): it lands about 1.75; narrow's own spot (0) would overlap it
            local wx, _, wz = Movement.xyz(State.units.wide.position)
            local nx, _, nz = Movement.xyz(State.units.narrow.position)
            local apart = math.sqrt((wx - nx) ^ 2 + (wz - nz) ^ 2)
            assert.is_true(apart >= 2.25 - 1e-6, "bases apart: " .. apart .. " " .. chat())
            assert.is_true(
                (Movement.place_point_ok("narrow", State.units.narrow.position, { exclude = { wide = true } }))
            )
        end)

        it("AM3. control: a pair that fits both ways swaps exactly", function()
            card_unit("caster", "player1", { -5, 1, -5 }, SCHOLAR)
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("b", "player2", { 8, 1, 0 }, RAIDER)
            activate("caster")
            State.players.player1.hand = { "Amblis Transposition" }
            Spells.play_spell("player1", "Amblis Transposition", { "a", "b" })
            assert.are.equal(8, px("a"))
            assert.are.equal(0, px("b"))
        end)

        it(
            "AM4. Swap Spellbound: Nariev's wide base onto a Spellbound ally's edge spot, nearest fitting point",
            function()
                card_unit("na", "player1", { 6, 1, 0 }, "Nariev, Master of the Grotesque")
                State.units.na.base_radius = 1.5
                card_unit("sb", "player1", { MAX - 0.8, 1, 0 }, "Arcane Sentinel")
                State.units.sb.base_radius = 0.75
                assert.is_true(APSkills.is_valid_target("na", "Swap Spellbound", "sb"), "the ally is offered")
                activate("na")
                local res
                APSkills.use_skill("na", "Swap Spellbound", { "sb" }, function(r)
                    res = r
                end)
                assert.is_true(res and res.valid, chat())
                assert.is_near(6, px("sb"), 1e-6)
                assert.is_near(MAX - 1.5, px("na"), 0.06)
            end
        )
    end
)

-- =====================================================================================================================
-- 3. FOR HATE'S SAKE (p25)
-- =====================================================================================================================
describe(
    "S289 item 3 -- FOR HATE'S SAKE: before the enemy channel resolves; a charge it makes impossible ends",
    function()
        -- FAQ p25: "Q: If an enemy declares a charge and For Hate's Sake makes that charge impossible to perform, does
        -- the enemy's charge end without being performed? A: Yes." / "Q: Can I play and resolve For Hate's Sake before
        -- resolving the enemy Channel spell that triggered it? A: Yes." Owner: build both, for For Hate's Sake only.
        local FHS = "For Hate's Sake"
        local HEAL = "Healing Light"

        local function pending()
            return State.pending_decision or {}
        end

        -- Red's active Raider "a" at the origin; Red's Mashr "r2" far away at 3 health; Blue's Raider "x" 8in up the z
        -- axis (a charge on "a" in reach). Blue holds For Hate's Sake.
        local function board(a_health)
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER, a_health)
            card_unit("r2", "player1", { 30, 1, 30 }, MASHR, 3)
            card_unit("x", "player2", { 0, 1, 8 }, RAIDER)
            State.players.player2.hand = { FHS }
            activate("a")
        end

        it("H1. Red's channel: after its counter window, before it resolves, Blue may cast For Hate's Sake", function()
            board()
            State.players.player1.hand = { HEAL }
            local done = nil
            Spells.play_spell("player1", HEAL, { "r2" }, function(r)
                done = r
            end)
            local d = pending()
            assert.are.equal("proactive_swift_window", d.type, chat())
            assert.are.equal("player2", d.player_key)
            assert.are.equal("enemy_channel", d.context.step)
            assert.are.same({ FHS }, d.context.available_swifts)
            assert.are.equal(3, State.units.r2.health, "Healing Light has not resolved yet")
            assert.is_nil(done)
            State.resolve_decision({ card_name = FHS })
            assert.are.equal("action_select_spell_target", pending().type, chat())
            State.resolve_decision({ target_id = "x" })
            assert.are.equal("action_granted_ap_choose", pending().type, chat())
            State.resolve_decision({ action = "charge", target_id = "a" })
            assert.is_true(State.units.a.health < 12, "x charged and hit a: " .. chat())
            assert.are.equal(6, State.units.r2.health, "then Healing Light resolved")
            assert.is_truthy(done, chat())
        end)

        it("H2. a pass: Red's channel resolves at once, nothing else happens", function()
            board()
            State.players.player1.hand = { HEAL }
            Spells.play_spell("player1", HEAL, { "r2" }, function() end)
            assert.are.equal("enemy_channel", pending().context and pending().context.step)
            State.resolve_decision({})
            assert.are.equal(6, State.units.r2.health, chat())
            assert.are.equal(12, State.units.a.health)
            assert.are.same({ FHS }, State.players.player2.hand)
        end)

        it("H3. scope: no offer of another quickened channel (Consume Carcass) at that point", function()
            board()
            State.players.player2.hand = { "Consume Carcass" }
            State.players.player2.discard = { RAIDER }
            State.players.player1.hand = { HEAL }
            Spells.play_spell("player1", HEAL, { "r2" }, function() end)
            assert.is_nil(State.pending_decision, chat())
            assert.are.equal(6, State.units.r2.health)
        end)

        -- Red played a channel this activation (For Hate's Sake is quickened for Blue), then "a" declares a charge on
        -- Blue's "t".
        local function charge_board(a_health)
            board(a_health)
            card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
            State.players.player1.hand = { HEAL }
            Spells.play_spell("player1", HEAL, { "r2" }, function() end)
            -- Blue passes the channel's offer
            if State.pending_decision and State.pending_decision.type == "proactive_swift_window" then
                State.resolve_decision({})
            end
            assert.is_nil(State.pending_decision, "fixture: the channel resolved: " .. chat())
            assert.is_true(Spells.quicken_holds("player2", Spells.DEFINITIONS[FHS]), "fixture: quickened for Blue")
        end

        local function declare_charge()
            local land = Phases._charge_landing("a", "t", { 4.4, 1, 0 })
            assert.is_true(land.valid, "fixture: the charge is legal: " .. tostring(land.reason))
            Phases._action_charge_execute("a", "t", land.dest)
        end

        it(
            "H4. at the charge's declaration Blue is offered For Hate's Sake (before the free hits and the move)",
            function()
                charge_board()
                declare_charge()
                local d = pending()
                assert.are.equal("proactive_swift_window", d.type, chat())
                assert.are.equal("charge_declared", d.context.step)
                assert.are.equal("player2", d.player_key)
                assert.are.same({ 0, 1, 0 }, State.units.a.position, "the charger has not moved")
                -- a pass: the charge is performed
                State.resolve_decision({})
                assert.is_true(State.units.t.health < 12, "the charge attack hit t: " .. chat())
            end
        )

        it("H5. For Hate's Sake defeats the charger: the declared charge ends without being performed", function()
            charge_board(3)
            local handed = 0
            local real = Phases._action_after_activation
            stub(Phases, "_action_after_activation", function(...)
                handed = handed + 1
                return real(...)
            end)
            declare_charge()
            State.resolve_decision({ card_name = FHS })
            State.resolve_decision({ target_id = "x" })
            State.resolve_decision({ action = "charge", target_id = "a" })
            assert.is_nil(State.units.a, "x's charge defeated the charger: " .. chat())
            assert.are.equal(12, State.units.t.health, "the declared charge was not performed")
            assert.is_nil(State.current_activation)
            assert.are.equal(1, handed, "the seat is handed off once")
        end)

        it("H6. the charge became impossible (its landing is taken): it ends without being performed", function()
            charge_board()
            declare_charge()
            assert.are.equal("charge_declared", pending().context and pending().context.step, chat())
            -- what For Hate's Sake could do to the board, set directly: a unit now stands on the declared landing point
            card_unit("w", "player2", { 4.4, 1, 0 }, RAIDER)
            State.resolve_decision({})
            assert.are.same({ 0, 1, 0 }, State.units.a.position, "the charger did not move")
            assert.are.equal(12, State.units.t.health)
            assert.is_true(said_line("charge ends without being performed"), chat())
            assert.is_falsy(State.current_activation.is_charging)
            assert.are.equal(0, State.current_activation.ap, "the declared charge's 2 AP stay spent")
        end)

        it("H7. scope: no offer at a charge's declaration when For Hate's Sake is not quickened", function()
            board()
            card_unit("t", "player2", { 6, 1, 0 }, RAIDER)
            declare_charge()
            assert.is_nil(State.pending_decision, chat())
            assert.is_true(State.units.t.health < 12, "the charge was performed: " .. chat())
        end)
    end
)

-- =====================================================================================================================
-- 4. LAST WAIL + RETALIATION (p26)
-- =====================================================================================================================
describe("S289 item 4 -- IHRENIV: a retaliation does not defeat a Spirit acting through Last Wail again", function()
    -- FAQ p26: "Q: Can a unit perform a move or charge that provokes retaliation while resolving Last Wail? A: Yes.
    -- Follow-up Question: Does damage suffered from retaliation while a unit is resolving Last Wail cause that unit to
    -- be defeated a second time? A: No." Owner: the action continues (the Spirit finishes its move or charge and its
    -- attack).
    local GREED = "Tragedy of Greed" -- basic Spirit; POW 4/2, HP 8

    -- Blue's Mashr "wa" (active) beside Red's Tragedy of Greed "sp" (2 health); Blue's Mashr "t2" 8in up the spirit's
    -- z line. Red holds Last Wail.
    local function wail_board()
        Legacies.register("player1", "Last Wail")
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 2)
        card_unit("t2", "player2", { 1.6, 1, 8 }, MASHR)
        activate("wa")
    end

    it("LW1. the free hit for charging away does not defeat it: it charges, attacks, and is defeated once", function()
        wail_board()
        local wails, defeats = 0, 0
        Events.on("on_unit_defeated", function(p)
            if p.unit_id == "sp" then
                defeats = defeats + 1
            end
        end, { source_id = "spec:s289:lw" })
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                wails = wails + 1
                return { last_wail = true }
            end
            if d.type == "action_granted_ap_choose" then
                return { action = "charge", target_id = "t2" }
            end
            return nil
        end
        Actions.perform_attack("wa", "sp", "melee", function() end)
        assert.are.equal(1, wails, "one Last Wail")
        assert.are.equal(6 - 4, State.units.t2.health, "the charge attack ran: " .. chat())
        assert.are.equal(1, defeats, "defeated once")
        assert.is_nil(State.units.sp, "removed after its action")
        assert.is_true(said_line("is not defeated again by the retaliation"), chat())
        assert.is_false(Legacies._last_wail_active)
    end)

    it("LW2. scope: outside its Last Wail action the same free hit still defeats a Spirit", function()
        card_unit("wa", "player2", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 1)
        activate("sp")
        Phases._action_move("sp", { 1.6, 1, 6 })
        assert.is_nil(State.units.sp, "the free hit defeated it: " .. chat())
    end)
end)

-- =====================================================================================================================
-- 5. SHIFTING WINDS (p30)
-- =====================================================================================================================
describe("S289 item 5 -- SHIFTING WINDS: a second Shifting Winds answers the new target's declaration", function()
    -- FAQ p30: "Q: After a ranged attack is redirected through Shifting Winds, can I play another Shifting Winds in
    -- response to the declaration of the attack's new target? A: Yes." Owner: the new target's owner may play it,
    -- measured from the new target (the card's normal condition).
    local SHIELDMAGE = "Akhenzan Shieldmage"
    local WINDS = "Shifting Winds"

    -- Red's Shieldmage "A" shoots Blue's "D"; Red's "C" is within 6in of D; Blue's "E" is within 6in of C, not of D.
    local function winds_board()
        card_unit("A", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
        card_unit("C", "player1", { 13, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 16, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within("C", "E", 6), "fixture")
        assert.is_false(Movement.is_within("D", "E", 6), "fixture")
        activate("A")
        State.players.player2.hand = { WINDS }
        State.players.player1.hand = { WINDS }
    end

    it("SW1. Blue redirects onto Red's C; Red (C's owner) is offered its Shifting Winds and redirects to E", function()
        winds_board()
        Actions.perform_attack("A", "D", "ranged", function() end)
        assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key, chat())
        State.resolve_decision({ card_name = WINDS })
        State.resolve_decision({ target_id = "C" })
        local d = State.pending_decision
        assert.is_table(d, "the new declaration opens a window: " .. chat())
        assert.are.equal("player1", d.player_key, "the new target's owner answers")
        assert.are.equal("C", d.context.trigger_context.target_id)
        assert.is_true(d.context.trigger_context.redirected)
        assert.are.same({ WINDS }, d.context.available_swifts)
        State.resolve_decision({ card_name = WINDS })
        State.resolve_decision({ target_id = "E" })
        assert.is_true(State.units.E.health < 12, "the attack concluded against E: " .. chat())
        assert.are.equal(12, State.units.C.health)
        assert.are.equal(12, State.units.D.health)
    end)

    it("SW2. Red may pass: the attack concludes against C", function()
        winds_board()
        Actions.perform_attack("A", "D", "ranged", function() end)
        State.resolve_decision({ card_name = WINDS })
        State.resolve_decision({ target_id = "C" })
        assert.are.equal("player1", State.pending_decision and State.pending_decision.player_key, chat())
        State.resolve_decision({})
        assert.is_true(State.units.C.health < 12, chat())
        assert.are.equal(12, State.units.E.health)
        assert.are.equal(1, #State.players.player1.hand, "Red kept its card")
    end)

    it("SW3. the second redirect is measured from the new target (E is 6in from C, not from D)", function()
        local filter = Spells.DEFINITIONS[WINDS].target_slots[1].candidate_filter
        winds_board()
        local rctx = { attacker_id = "A", target_id = "C", attack_type = "ranged", redirected = true }
        assert.is_true(filter("E", {}, {}, "player1", rctx))
    end)

    it("SW4. scope: the redirected declaration offers Shifting Winds only (no Rush of Salvation)", function()
        winds_board()
        card_unit("R", "player1", { 13, 1, 3 }, RAIDER)
        State.players.player1.hand = { "Rush of Salvation" }
        Actions.perform_attack("A", "D", "ranged", function() end)
        State.resolve_decision({ card_name = WINDS })
        State.resolve_decision({ target_id = "C" })
        assert.is_nil(State.pending_decision, "nothing offered to Red: " .. chat())
        assert.is_true(State.units.C.health < 12)
    end)
end)

-- =====================================================================================================================
-- 6. TEMPEST SCEPTER (p31)
-- =====================================================================================================================
describe("S289 item 6 -- TEMPEST SCEPTER: the extras happen only if the main attack still happens", function()
    -- FAQ p31: "Q: Do the extra attacks from this relic's effect trigger after checking if the target of the attack is
    -- valid or after resolving the attack against the initial target? A: After checking if the target is valid
    -- (within [RNG] and LoS)." Owner: the order between the extras and the declared target does not matter (the
    -- engine keeps the declared target first); the extras happen only if the main attack still happens (bearer
    -- defeated before its attack -> no extras); "next attack" effects stay on the main attack only.
    local function board(athan_health, engaged)
        card_unit("at", "player1", { 0, 1, 0 }, "Athan, Prime Decimator", athan_health)
        card_unit("p1", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 10, 1, 0 }, RAIDER)
        if engaged then
            card_unit("eg", "player2", { 0, 1, -1.6 }, RAIDER)
        end
        assert.is_true(EffectRegistry.equip_attachment("at", "Tempest Scepter") ~= false)
        activate("at")
        State._decision_auto_resolver = function()
            return {}
        end
    end

    it("TS1. the bearer is defeated by the free hit before its attack: no extra attack", function()
        board(1, true)
        attack("at", "en", "ranged")
        assert.is_nil(State.units.at, "the free hit defeated Athan: " .. chat())
        assert.are.equal(12, State.units.en.health, "no main attack")
        assert.are.equal(12, State.units.p1.health, "no extra attack")
    end)

    it("TS2. control: the main attack happens -- the declared target first, then the extra attack", function()
        board(nil, false)
        local order = {}
        Events.on("on_damage_dealt", function(p)
            if p.target_id == "en" or p.target_id == "p1" then
                order[#order + 1] = p.target_id
            end
        end, { source_id = "spec:s289:ts" })
        local res = attack("at", "en", "ranged")
        assert.is_true(res and res.valid, chat())
        assert.are.same({ "en", "p1" }, order, chat())
    end)
end)

-- =====================================================================================================================
-- 7. DEVASTATE AND REND (ATTACK p12)
-- =====================================================================================================================
describe("S289 item 7 -- DEVASTATE / REND are part of the attack's damage", function()
    -- FAQ p12 (ATTACK): "Q: Is extra damage added directly to an attack considered part of that attack's damage?
    -- A: Yes." Owner: Devastate and Rend are part of the attack's damage -- a defeated attacker's Devastate / Rend
    -- damage is not dealt; Resistance / Shielded reduce the total once; one instance for wards and Protection.
    local ROGARTH = "Rogarth, the Breaker" -- Devastate 2; POW 6/2
    local function applies_on(tid)
        local out = {}
        local real = Combat.apply_damage
        stub(Combat, "apply_damage", function(t, amount, ctx, done)
            if t == tid then
                out[#out + 1] = amount
            end
            return real(t, amount, ctx, done)
        end)
        return out
    end

    it("DV1. Rogarth's critical hit: one damage of 6 + 2 + 2, before the Counterattack answers", function()
        Combat._die_override = 20
        card_unit("x", "player1", { 0, 1, 0 }, ROGARTH, 3)
        card_unit("d", "player2", { 1.6, 1, 0 }, "Armored Revenant")
        activate("x")
        local applies = applies_on("d")
        State._decision_auto_resolver = function(pd)
            if pd.type == "retaliation_offer" then
                return { retaliate = true }
            end
            return nil
        end
        attack("x", "d")
        assert.are.same({ 10 }, applies, "one instance: " .. chat())
        assert.are.equal(12 - 10, State.units.d.health)
        assert.is_true(said_line("Devastate adds 2 damage to the attack"), chat())
    end)

    it("DV2. against Resistance 1 the total is reduced once (10 - 1)", function()
        Combat._die_override = 20
        card_unit("x", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("d", "player2", { 1.7, 1, 0 }, "Behemoth Khuyakine")
        activate("x")
        State._decision_auto_resolver = function(pd)
            if pd.type == "retaliation_offer" then
                return { retaliate = false }
            end
            return nil
        end
        attack("x", "d")
        assert.are.equal(14 - 9, State.units.d.health, chat())
    end)

    it("DV3. an attacker defeated before its attack's damage: neither the attack's nor Devastate's is dealt", function()
        Combat._die_override = 20
        card_unit("x", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("x")
        -- the attacker falls in its own hit window (as an Echo of Sarstan reveal would make it)
        Events.on("on_attack_hit_pre_damage", function(p)
            if p.attacker_id == "x" then
                State.units.x.health = 0
            end
        end, { source_id = "spec:s289:dv3" })
        local applies = applies_on("d")
        attack("x", "d")
        assert.are.equal(12, State.units.d.health, chat())
        assert.is_false(said_line("Devastate adds"), chat())
        for _, a in ipairs(applies) do
            assert.are_not.equal(2, a, "no separate Devastate damage")
        end
    end)

    it("DV5. Caldera's Fist's recount: a Rend the destroyed item gave comes off with it", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_true(
            EffectRegistry.equip_attachment("x", "Feral Gauntlets") ~= false,
            "fixture: Rend 3 from the item"
        )
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        local result = { result_type = "hit", damage = 7, riders = { { name = "Rend", amount = 3 } } }
        local with_item = Legacies._attack_damage_now("x", "d", result, "melee")
        EffectRegistry.unequip_attachment("x", "Feral Gauntlets")
        local without = Legacies._attack_damage_now("x", "d", result, "melee")
        assert.are.equal(3, with_item - without, "the item's Rend 3 is part of the recount")
    end)

    it("DV4. Rend: the second melee hit on the same enemy deals 4 + Rend 4 in one damage", function()
        card_unit("x", "player1", { 0, 1, 0 }, "Anga Ravager")
        card_unit("d", "player2", { 1.6, 1, 0 }, "Armored Revenant", 20)
        State.units.d.max_health = 20
        activate("x")
        State._decision_auto_resolver = function(pd)
            if pd.type == "retaliation_offer" then
                return { retaliate = false }
            end
            return nil
        end
        local applies = applies_on("d")
        attack("x", "d")
        attack("x", "d")
        assert.are.same({ 4, 8 }, applies, chat())
        assert.is_true(said_line("Rend adds 4 damage to the attack"), chat())
    end)
end)

-- =====================================================================================================================
-- 8. BOMBARDMENT'S SPLASH (GUISE OF THE VIDERE p26: "flat damage")
-- =====================================================================================================================
describe("S289 item 8 -- BOMBARDMENT: the splash is not the attack's damage", function()
    -- FAQ p26 (GUISE OF THE VIDERE): "Do effects or abilities that deal flat damage to a target apply to determine
    -- Stone's Dominance's effect (such as Bombardment)? A: No." Owner: the splash is NOT the attack's damage: it lands
    -- even when the attacker was defeated before the attack's damage.
    local SEK = "Sek'Takar, Scarred Arsonist" -- Bombardment

    local function bomb(fall)
        card_unit("x", "player1", { 0, 1, 0 }, SEK)
        card_unit("d", "player2", { 5, 1, 0 }, RAIDER)
        card_unit("s", "player2", { 7, 1, 0 }, RAIDER)
        activate("x")
        if fall then
            Events.on("on_attack_hit_pre_damage", function(p)
                if p.attacker_id == "x" then
                    State.units.x.health = 0
                end
            end, { source_id = "spec:s289:bomb" })
        end
        local got
        APSkills.use_skill("x", "Bombardment", { "d" }, function(r)
            got = r
        end)
        return got
    end

    it("BO1. the attacker falls before the attack's damage: no damage to the defender, the splash lands", function()
        bomb(true)
        assert.are.equal(12, State.units.d.health, "the attack's damage is not dealt: " .. chat())
        assert.are.equal(12 - 3, State.units.s.health, "the splash's 3: " .. chat())
    end)

    it("BO2. control: the attacker stands -- the hit and the splash land", function()
        bomb(false)
        assert.is_true(State.units.d.health < 12, chat())
        assert.are.equal(12 - 3, State.units.s.health, chat())
    end)
end)

-- =====================================================================================================================
-- 9. AN ATTACKER REMOVED WITHOUT BEING DEFEATED
-- =====================================================================================================================
describe("S289 item 9 -- an attacker returned to hand before its damage: the damage is dealt", function()
    -- FAQ p12 (ATTACK): "If an attacker is defeated before dealing damage, is damage from that attack still dealt?
    -- A: No." -- "defeated". ECHO OF SARSTAN (p24): moving the enemy out of range does not stop the damage. Owner: an
    -- attacker removed without being defeated still deals its attack's damage.
    it("RM1. the attacker leaves the battlefield (not defeated) in its own hit window: the damage is dealt", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("x")
        -- the attacker returned to hand by an effect in its hit window (no defeat): seeded directly
        Events.on("on_attack_hit_pre_damage", function(p)
            if p.attacker_id == "x" then
                State.units.x = nil
            end
        end, { source_id = "spec:s289:rm" })
        attack("x", "d")
        assert.are.equal(12 - 4, State.units.d.health, chat())
        assert.is_false(said_line("before its attack's damage was dealt"), chat())
    end)

    it("RM2. control: an attacker DEFEATED there deals nothing", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("x")
        Events.on("on_attack_hit_pre_damage", function(p)
            if p.attacker_id == "x" then
                State.units.x.health = 0
            end
        end, { source_id = "spec:s289:rm" })
        attack("x", "d")
        assert.are.equal(12, State.units.d.health, chat())
        assert.is_true(said_line("was defeated before its attack's damage was dealt"), chat())
    end)
end)

-- =====================================================================================================================
-- 11. SOUL SACRIFICE + REGENERATION (p51)
-- =====================================================================================================================
describe("S289 item 11 -- the activation-start step offers ALL the active player's proactive swifts", function()
    -- FAQ p51: "Q: When a unit with Soul Sacrifice and Regeneration is activated, can I use Soul Sacrifice to play a
    -- Swift spell before resolving Regeneration? A: Yes." Owner: at activation start, before the activation-start
    -- triggers (Regeneration), offer ALL of the active player's proactive swifts, not only Brutal Outburst.
    local function start(uid)
        State.activation_order = {
            last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        State.active_player = State.units[uid].owner
        local done = false
        Actions.begin_activation(uid, function()
            done = true
        end)
        return function()
            return done
        end
    end

    it("SS1. the active seat is offered Somber Surrender before the activation-start triggers", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 4, 1, 0 }, RAIDER, 6)
        card_unit("e", "player2", { 0, 1, 20 }, RAIDER)
        State.players.player1.hand = { "Somber Surrender" }
        local started = false
        Events.on("on_activation_start", function()
            started = true
        end, { source_id = "spec:s289:ss" })
        start("a")
        local d = State.pending_decision
        assert.is_table(d, chat())
        assert.are.equal("proactive_swift_window", d.type)
        assert.are.equal("activation_start", d.context.step)
        assert.are.equal("player1", d.player_key)
        assert.are.same({ "Somber Surrender" }, d.context.available_swifts)
        assert.is_false(started, "before the activation-start triggers")
        State.resolve_decision({})
        assert.is_true(started)
    end)

    it("SS2. scope: the other seat is still offered Brutal Outburst only", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 20 }, RAIDER)
        card_unit("f", "player2", { 4, 1, 20 }, RAIDER, 6)
        State.players.player2.hand = { "Somber Surrender" }
        local done = start("a")
        assert.is_nil(State.pending_decision, chat())
        assert.is_true(done())
    end)
end)
