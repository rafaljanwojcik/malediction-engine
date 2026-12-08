-- S209 (Nar'Tak stages 13 and 14): the bot and the agent view with For Hate's Sake and Triumph Over Weakness.
--
--   LB1  For Hate's Sake's base mode is Valorous Command's grant (the GRANT_EFFECTS valuation: an ally that can
--        attack); quickened at the quiet point of an enemy activation (Normal and Hard; never Easy) when an own ally
--        can attack or charge the ACTIVE enemy; the granted prompt's answers are an attack or a charge on the active
--        enemy (at Normal too), never a move.
--   LB2  Triumph Over Weakness is in Bot.SPELL_EXCLUDED and cast on a plan (M7.CAST_PLANS, key "plan_gaps", Normal
--        and Hard): a DAMAGED (health <= 1/3 of max) or CHEAP (cost <= 2) ally, never the Seeker, replaced by the
--        costliest hand unit that fits and costs strictly more. Never without a replacement; never at Easy.
--   LB3  the agent view: Triumph's note (the cap and the legal replacements, the certain defeat and the opponent's
--        mastery) and For Hate's Sake's Quicken note, on the seat's own cast step only (hidden information); the
--        quiet-point window says why For Hate's Sake is castable; the granted prompt lists no move.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_PROMPT = Phases._prompt_action

local FHS = "For Hate's Sake"
local TRIUMPH = "Triumph Over Weakness"
local RAIDER = "Boneclaw Raider" -- 6 echo, HP 12
local MASHR = "Mashr" -- 2 echo, HP 6
local SHAMAN = "Spirit Shaman" -- 4 echo
local KNIGHT = "Knight of Astaris" -- 5 echo
local VORENDAL = "Vorendal, the Dreadheart"
local HEAL = "Healing Light"

local function card_unit(id, owner, pos, card_name, health)
    card_name = card_name or RAIDER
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
        base_radius = 0.75,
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
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    ResolutionStack.reset()
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
    Phases._prompt_action = function() end
    Bot._levels = {}
    Bot._skill_plan = nil
    Bot._running = false
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Bot._levels = {}
    Bot._skill_plan = nil
    Bot._running = false
    Combat._die_override = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

local function seat(pk, level)
    State.bot_players = { [pk] = true }
    State.set_bot_driving(true)
    Bot.set_level(pk, level)
end

local function castable(pk, uid, name)
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        if s.card_name == name then
            return s
        end
    end
    return nil
end

-- =========================================================================
describe("S209 LB1 -- For Hate's Sake", function()
    ---Red's active Raider "a" at the origin; Blue's Raider "x" 8" away (a charge on "a"); Blue's Raider "y" engaged
    ---with Red's Mashr "r2" far away. Red played Healing Light (a channel) this activation.
    local function quick_board(opts)
        opts = opts or {}
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("r2", "player1", { 30, 1, 30 }, MASHR, 3)
        card_unit("y", "player2", { 30, 1, 31.6 })
        if not opts.no_x then
            card_unit("x", "player2", { 0, 1, 8 })
        end
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { FHS }
        activate("a")
        if not opts.no_channel then
            Spells.play_spell("player1", HEAL, { "r2" }, function() end)
        end
    end

    local function quiet(pk)
        return Bot.proactive_swift_choice(pk, { active_pk = "player1", unit_id = "a", available_swifts = { FHS } })
    end

    it("the base mode is a grant attack: GRANT_EFFECTS valuation (castable for an ally that can attack)", function()
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("e", "player2", { 0, 1, 1.5 })
        State.players.player1.echo = 10
        State.players.player1.hand = { FHS }
        activate("a")
        seat("player1", "normal")
        local s = castable("player1", "a", FHS)
        assert.is_table(s, "castable: the active Raider can attack")
        assert.are.equal(1, s.tier, "a grant spell's tier (GRANT_EFFECTS), as Valorous Command")
        State.units.e.position = { 0, 1, 30 }
        Engagement.update()
        assert.is_nil(castable("player1", "a", FHS), "control: no ally can attack")
    end)

    it("quickened at the quiet point (Normal, Hard): the ally that charges the active enemy is the pick", function()
        quick_board()
        seat("player2", "normal")
        Bot._running = true
        local name, plan = quiet("player2")
        assert.are.equal(FHS, name)
        assert.are.equal("x", plan.seeker_plan and plan.seeker_plan.picks[0])
        seat("player2", "hard")
        Bot._running = true
        assert.are.equal(FHS, (quiet("player2")))
        seat("player2", "easy")
        Bot._running = true
        assert.is_nil((quiet("player2")), "Easy never casts at the quiet point")
        -- the plan itself is keyed (plan_gaps): nil at Easy, a plan at Normal
        local d = Spells.DEFINITIONS[FHS]
        assert.is_nil(Bot._M7.hates_sake_plan("player2", d))
        seat("player2", "normal")
        assert.is_table(Bot._M7.hates_sake_plan("player2", d))
    end)

    it("control: no channel played -- not offered by the engine, so nothing to choose; no reach -- no cast", function()
        quick_board({ no_channel = true })
        assert.is_false(Spells.quicken_holds("player2", Spells.DEFINITIONS[FHS]))
        assert.is_false(Spells.can_play_spell("player2", FHS).valid)
        -- an ally that can neither attack nor charge the active enemy: no plan
        State.units.x.position = { -30, 1, -30 }
        State.current_activation.channels_played_by = { player1 = true }
        seat("player2", "normal")
        Bot._running = true
        assert.is_nil((quiet("player2")))
    end)

    it("the granted prompt: a charge on the active enemy at NORMAL, and never a move", function()
        quick_board()
        seat("player2", "normal")
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "x",
                ap_budget = 2,
                targets = {},
                available_skills = {},
                attack_or_charge = true,
                source = FHS,
                charge_target_id = "a",
                charge_targets = { { target_id = "a", dest = { 0, 1, 1.55 } } },
            },
        }
        local ans = Bot.decision_answers(d)
        assert.is_true(#ans >= 1)
        assert.are.equal("charge", ans[1].value.action)
        assert.are.equal("a", ans[1].value.target_id)
        for _, a in ipairs(ans) do
            local v = type(a.value) == "table" and a.value or {}
            assert.is_nil(v.destination ~= nil and v.action == nil or nil, "no move answer")
        end
        -- control: the same prompt for an ordinary grant offers moves and (at Normal) no charge
        d.context.attack_or_charge, d.context.source, d.context.charge_target_id = nil, nil, nil
        local plain = Bot.decision_answers(d)
        local moves, charges = 0, 0
        for _, a in ipairs(plain) do
            local v = type(a.value) == "table" and a.value or {}
            if v.action == "charge" then
                charges = charges + 1
            elseif v.destination ~= nil then
                moves = moves + 1
            end
        end
        assert.are.equal(0, charges)
        assert.is_true(moves > 0)
    end)
end)

-- =========================================================================
describe("S209 LB2 -- Triumph Over Weakness", function()
    local function board(opts)
        opts = opts or {}
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("m", "player1", { 10, 1, 10 }, opts.m_card or MASHR, opts.m_health)
        card_unit("e", "player2", { 25, 1, 25 })
        State.players.player1.echo = 10
        State.players.player1.hand = opts.hand or { TRIUMPH, SHAMAN, KNIGHT }
        activate("a")
    end

    it("excluded and cast on a plan, Normal and Hard", function()
        local M7 = Bot._M7
        assert.is_string(Bot.SPELL_EXCLUDED[TRIUMPH])
        assert.are.equal("plan_gaps", M7.KEYED_CASTS[TRIUMPH])
        assert.is_true(M7.NORMAL_CASTS[TRIUMPH])
        assert.is_function(M7.CAST_PLANS[TRIUMPH])
        assert.is_nil(Bot.SPELL_EXCLUDED[FHS], "For Hate's Sake: the grant valuation")
    end)

    it("a cheap Mashr -> the costliest hand unit that fits (Knight 5); Easy never", function()
        board()
        seat("player1", "normal")
        local s = castable("player1", "a", TRIUMPH)
        assert.is_table(s)
        assert.are.equal("m", s.seeker_plan.picks[1])
        assert.are.equal(KNIGHT, s.seeker_plan.cards[2])
        seat("player1", "hard")
        assert.is_table(castable("player1", "a", TRIUMPH))
        seat("player1", "easy")
        assert.is_nil(castable("player1", "a", TRIUMPH))
    end)

    it("never without a replacement that costs strictly more and fits", function()
        board({ hand = { TRIUMPH, MASHR } })
        seat("player1", "normal")
        assert.is_nil(castable("player1", "a", TRIUMPH), "a Mashr for a Mashr: no gain")
        State.players.player1.hand = { TRIUMPH }
        assert.is_nil(castable("player1", "a", TRIUMPH), "no unit in hand")
    end)

    it("a healthy, costly ally is never the pick; a damaged one is (control: healthy)", function()
        board({ m_card = SHAMAN, hand = { TRIUMPH, KNIGHT, RAIDER } })
        seat("player1", "normal")
        assert.is_nil(castable("player1", "a", TRIUMPH), "a healthy Shaman (4) and a healthy Raider: no plan")
        State.units.m.health = 4 -- 4 of 12: one third
        local s = castable("player1", "a", TRIUMPH)
        assert.is_table(s)
        assert.are.equal("m", s.seeker_plan.picks[1])
        assert.are.equal(RAIDER, s.seeker_plan.cards[2], "Shaman 4 + 3 = 7: the Raider (6) fits")
    end)

    it("never the Seeker, even damaged (control: the same board with a Mashr is cast)", function()
        -- No unit card costs more than a Seeker's 10, so "strictly costlier" alone already refuses it.
        board({ m_card = VORENDAL, m_health = 1 })
        seat("player1", "normal")
        assert.is_nil(castable("player1", "a", TRIUMPH), "the Seeker at 1 health is never traded")
    end)

    it("S224 fix round: the engine allows the Seeker; the bot's explicit fence alone keeps it out", function()
        -- The cost read is stubbed to 2 for the Seeker only (CHEAP, and the Shaman / Knight cost strictly more and
        -- fit), so only the fence (PP.is_seeker_unit) stops the plan. Control: a Mashr (2) in the same spot is taken.
        board({ m_card = VORENDAL, m_health = 1 })
        assert.is_nil(NartakSpells.triumph_ally_refusal("m", "player1"), "the engine allows the Seeker")
        local real_cost = Config.printed_echo_cost
        Config.printed_echo_cost = function(x)
            local nm = type(x) == "table" and x.name or x
            if nm == VORENDAL then
                return 2
            end
            return real_cost(x)
        end
        local ok, err = pcall(function()
            for _, level in ipairs({ "normal", "hard" }) do
                seat("player1", level)
                local s = castable("player1", "a", TRIUMPH)
                assert.is_true(s == nil or s.seeker_plan.picks[1] ~= "m", level)
            end
        end)
        Config.printed_echo_cost = real_cost
        assert(ok, err)
        State.units.m = nil
        card_unit("m2", "player1", { 10, 1, 10 }, MASHR)
        seat("player1", "normal")
        local s = castable("player1", "a", TRIUMPH)
        assert.are.equal("m2", s and s.seeker_plan.picks[1])
    end)

    it("S224 fix round (F2): the bot's own Triumph row is valid for the agent seat", function()
        dofile("lua/agent_view.lua")
        dofile("lua/agent_snapshot.lua")
        board()
        seat("player1", "normal")
        local s = castable("player1", "a", TRIUMPH)
        assert.is_table(s)
        local r =
            Bot.recipe_of(Bot.recipe("spell_before", "player1", { card_name = TRIUMPH, seeker_plan = s.seeker_plan }))
        local tag = setmetatable({ name = r.name, args = r.args }, AgentSnapshot.RECIPE_MT)
        local ok, err = pcall(AgentView.row_from_data, {
            pk = "player1",
            decision = { type = "action_choose_action", player_key = "player1" },
        }, {
            o = { label = "cast " .. TRIUMPH, i = 1 },
            a = { label = "cast " .. TRIUMPH, value = { action = "spell", card_name = TRIUMPH }, before = tag },
        }, "player1")
        assert.is_true(ok, tostring(err))
    end)

    it("never an Entrapped enemy, never an ally being defeated: the engine's refusal (control: owned, cast)", function()
        board()
        seat("player1", "normal")
        State.units.m._entrapped_true_owner = "player2"
        assert.is_nil(castable("player1", "a", TRIUMPH), "Blue's Mashr under Entrap the Mind")
        State.units.m._entrapped_true_owner = nil
        assert.is_table(castable("player1", "a", TRIUMPH))
        -- an ally already being defeated: only the engine's refusal knows it
        State.units.m._defeating = true
        assert.is_nil(castable("player1", "a", TRIUMPH), "Mashr is already being defeated")
    end)

    it("never when the mastery it pays would reach the winning total (control: one less)", function()
        board()
        seat("player1", "normal")
        State.players.player2.mastery = Config.MASTERY_TO_WIN - 2
        assert.is_nil(castable("player1", "a", TRIUMPH), "Mashr's 2 would win the game for Blue")
        State.players.player2.mastery = Config.MASTERY_TO_WIN - 3
        assert.is_table(castable("player1", "a", TRIUMPH))
    end)
end)

-- =========================================================================
describe("S209 LB2-F5 -- Triumph's pick: the kit and the active unit (review fix F5)", function()
    local SENTINEL = "Arcane Sentinel" -- basic, 4 echo, Clumsy
    local AEGIS = "Guardian's Aegis" -- relic
    local AMULET = "Amulet of Vigor" -- item

    local function equip(uid, name, guid)
        assert(EffectRegistry.equip_attachment(uid, name, guid, { reason = "play" }), "fixture: equip " .. name)
    end

    local function board(opts)
        opts = opts or {}
        card_unit("a", "player1", { 0, 1, 0 }, opts.a_card or RAIDER)
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        if opts.m2 then
            card_unit("m2", "player1", { -10, 1, 10 }, MASHR)
        end
        card_unit("e", "player2", { 25, 1, 25 })
        State.players.player1.echo = 10
        State.players.player1.hand = opts.hand or { TRIUMPH, SHAMAN }
        activate("a")
        seat("player1", "normal")
    end

    local function plan()
        return Bot._PP.triumph_plan("player1")
    end

    it("a relic carrier: never replaced by a unit that cannot equip the relic (control: no relic)", function()
        board({ hand = { TRIUMPH, SENTINEL } })
        local p = plan()
        assert.is_table(p, "control: Mashr -> Arcane Sentinel with no kit")
        assert.are.same({ "m" }, p.picks)
        assert.are.equal(SENTINEL, p.cards[2])
        equip("m", AEGIS, "g_aegis")
        assert.is_nil(plan(), "the Clumsy Sentinel cannot equip the Aegis")
        -- a replacement that can carry it is picked instead (the Sentinel wins the 4-cost tie by name otherwise)
        State.players.player1.hand = { TRIUMPH, SENTINEL, SHAMAN }
        p = plan()
        assert.is_table(p)
        assert.are.equal(SHAMAN, p.cards[2])
    end)

    it("an item: the replacement that carries the whole kit is preferred, and so is the ally it fits", function()
        board({ hand = { TRIUMPH, SENTINEL, SHAMAN } })
        equip("m", AMULET, "g_amulet")
        local p = plan()
        assert.are.equal(SHAMAN, p.cards[2], "the Shaman keeps the Amulet; the Sentinel would drop it")
        -- two Mashrs, only the Sentinel in hand: the one whose kit it carries (none) is the pick
        State.units.m = nil
        State.players.player1.hand = { TRIUMPH, SENTINEL }
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("m2", "player1", { -10, 1, 10 }, MASHR)
        equip("m", AMULET, "g_amulet")
        p = plan()
        assert.are.same({ "m2" }, p.picks, "m would lose its Amulet")
        -- control: without the Amulet the first in id order
        EffectRegistry.unequip_attachment("m", AMULET)
        assert.are.same({ "m" }, plan().picks)
    end)

    it("never the bot's own active unit while it has AP; a non-active ally is preferred", function()
        board({ a_card = MASHR, hand = { TRIUMPH, SHAMAN } })
        State.units.m = nil
        assert.is_nil(plan(), "the active Mashr still has its AP")
        State.current_activation.ap = 0
        local p = plan()
        assert.is_table(p, "control: its AP spent, it may be traded")
        assert.are.same({ "a" }, p.picks)
        -- a non-active ally is preferred to the spent active unit ("a" comes first in id order)
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        assert.are.same({ "m" }, plan().picks)
    end)
end)

-- =========================================================================
describe("S209 LB3 -- the agent view", function()
    local function view(pk)
        dofile("lua/agent_view.lua")
        AgentView.C.me = pk
    end

    it("Triumph's note: the cap, the legal replacements, the certain defeat and the mastery; own seat only", function()
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("e", "player2", { 25, 1, 25 })
        State.players.player1.hand = { TRIUMPH, SHAMAN, KNIGHT, RAIDER }
        State.players.player2.hand = {}
        activate("a")
        view("player1")
        local notes = AgentView.last_spells_notes("player1")
        local n = notes and notes[TRIUMPH] or ""
        assert.is_truthy(n:find(AgentView.code("m") .. " (Mashr, cost 2): up to 5", 1, true), n)
        assert.is_truthy(n:find(SHAMAN, 1, true), n)
        assert.is_truthy(n:find(KNIGHT, 1, true), n)
        assert.is_truthy(n:find("certain", 1, true), n)
        assert.is_truthy(n:find("mastery", 1, true), n)
        -- the Raider (6) is over Mashr's cap: it is listed only under the Raider ally (6 + 3)
        local mline = n:match(AgentView.code("m") .. "[^;]*")
        assert.is_nil(mline:find(RAIDER, 1, true), mline)
        assert.is_nil(n:find("Seeker zone", 1, true), "no Seeker on the board: no Seeker clause")
        -- S224 fix round (S2): with the seat's Seeker on the board, the note says what it costs
        card_unit("sk", "player1", { -10, 1, -10 }, VORENDAL)
        n = AgentView.last_spells_notes("player1")[TRIUMPH]
        local want = "your Seeker returns to your Seeker zone and the opponent gains its cost ("
            .. Combat.defeat_mastery(VORENDAL)
            .. ")"
        assert.is_truthy(n:find(want, 1, true), n)
        State.units.sk = nil
        -- hidden information: Blue's view carries no note naming Red's hand
        view("player2")
        assert.is_nil(AgentView.last_spells_notes("player2"))
        assert.is_nil(AgentView._view(true).opp.hand)
    end)

    it("the action menu's description carries the Triumph note (control: no Triumph in hand, no note)", function()
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("m", "player1", { 10, 1, 10 }, MASHR)
        card_unit("e", "player2", { 25, 1, 25 })
        State.players.player1.echo = 10
        State.players.player1.hand = { SHAMAN }
        activate("a")
        view("player1")
        local function menu()
            State.pending_decision = nil
            State._decision_queue = {}
            local d
            State._on_pending_decision = function(x)
                d = d or x
            end
            REAL_PROMPT({ quiet_point_done = true })
            State._on_pending_decision = nil
            assert.are.equal("action_choose_action", d and d.type)
            return AgentView._l.describe({ pk = "player1", kind = "decision", decision = d })
        end
        assert.is_nil((menu().grant_notes or {})[TRIUMPH], "control: not in hand")
        State.players.player1.hand = { TRIUMPH, SHAMAN }
        local n = (menu().grant_notes or {})[TRIUMPH] or ""
        assert.is_truthy(n:find("certain", 1, true), n)
        assert.is_truthy(n:find(AgentView.code("m"), 1, true), n)
        assert.is_nil(n:find(AgentView.code("e"), 1, true), "an enemy is never listed: " .. n)
    end)

    it("For Hate's Sake's Quicken note and the quiet-point trigger", function()
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("r2", "player1", { 30, 1, 30 }, MASHR)
        card_unit("x", "player2", { 0, 1, 8 })
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { FHS }
        activate("a")
        view("player2")
        local n0 = (AgentView.last_spells_notes("player2") or {})[FHS] or ""
        assert.is_truthy(n0:find("no Quicken", 1, true), n0)
        Spells.play_spell("player1", HEAL, { "r2" }, function() end)
        local n1 = (AgentView.last_spells_notes("player2") or {})[FHS] or ""
        assert.is_truthy(n1:find("Quicken: an opponent played a channel this activation", 1, true), n1)
        local wt = AgentView.window_triggers("player2", { FHS })
        assert.are.equal("channel", wt[FHS] and wt[FHS].kind)
        assert.is_truthy(wt[FHS].text:find("castable only because of it", 1, true))
    end)

    it("the granted prompt's rows: attacks and the charge on the active enemy, no move", function()
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("x", "player2", { 0, 1, 8 })
        activate("a")
        view("player2")
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "x",
                ap_budget = 2,
                targets = {},
                available_skills = {},
                attack_or_charge = true,
                source = FHS,
                charge_target_id = "a",
                charge_targets = { { target_id = "a", dest = { 0, 1, 1.55 } } },
            },
        }
        State.pending_decision = d
        local rows = AgentView.full_options({ pk = "player2", kind = "decision", decision = d })
        local kinds = {}
        for _, r in ipairs(rows) do
            kinds[r.kind] = (kinds[r.kind] or 0) + 1
        end
        assert.are.equal(1, kinds.charge)
        assert.is_nil(kinds.move)
        local chk = AgentView.grant_check("x", false)
        assert.is_truthy(chk and chk.refused and chk.refused:find("no move", 1, true), tostring(chk and chk.refused))
        -- control: an ordinary grant lists moves
        d.context.attack_or_charge = nil
        rows = AgentView.full_options({ pk = "player2", kind = "decision", decision = d })
        local moves = 0
        for _, r in ipairs(rows) do
            if r.kind == "move" then
                moves = moves + 1
            end
        end
        assert.is_true(moves > 0)
        State.pending_decision = nil
    end)
end)
