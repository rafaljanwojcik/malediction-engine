-- S321: step-8 triage, the rules-engine items (triage8.md, owner "Lua engine"), spec-first.
--
--  T8-M7    Call Spellbound: "You may play it and deploy it within 6 inches." The engine always picked the spot;
--           the mode prompt now takes a point (6" rim to rim of the caster, LoE, room), refused before anything
--           is spent.
--  T8-L-E1  A Liastrum Transmuter cast that is cancelled said "played without spending echo" though the door paid.
--  T8-L-E2  The roll note named the printed POW where Graft / Spirit Master supplied the POW used.
--  T8-L-E3  Body Harvest "(no search)" said no reason.
--  T8-L-E4  An Ambush unit's refused deploy point said nothing about Ambush when no Concealing terrain held it.
--  T8-L-E5  A Teleport point refused for room named no nearby legal point.
--  MH       Owner ruling 2026-12-26: Mind Harvest's forced deploy follows the normal deploy rules (the deploying
--           seat's zone, or from round 2 a reinforcement point), not free placement. Dimension Breach unchanged.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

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
    Legacies.reset()
    Legacies._last_wail_active = false
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_terrain_skill

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    real_terrain_skill = Terrain.get_terrain_with_skill
end)

after_each(function()
    Terrain.get_terrain_with_skill = real_terrain_skill
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, " | ")
end

local function line_with(pat)
    for _, s in ipairs(said) do
        if s:find(pat) then
            return s
        end
    end
    return nil
end

---A unit built from its REAL card (stats, skills), its base radius cached.
local function real_unit(id, owner, card, pos, hp)
    local cd = CARD_DB[card]
    assert(cd, "spec: no card " .. card)
    local stats = Bridge._map_card_stats(cd)
    local skills = {}
    for _, s in ipairs(cd.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level or 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = hp or stats.hp,
        guid = "g_" .. id,
    })
    Bridge._base_radius_cache["g_" .. id] = 0.75
    EffectRegistry.register_unit_skills(id)
    return id
end

local function give_skill(id, name, level)
    table.insert(State.units[id].skills, { name = name, level = level or 1 })
    EffectRegistry.register_unit_skills(id)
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

local HEAL = "Healing Light" -- channel, cost 2, target_filter "allies"
local NARIEV = "Nariev, Master of the Grotesque" -- Call Spellbound
local GARGOYLE = "Spellbound Gargoyle"

-- ===========================================================================
describe("S321 T8-M7 -- Call Spellbound deploys at the player's point within 6 inches", function()
    local saved_bridge = {}
    before_each(function()
        for _, k in ipairs({ "take_card_to_deployed_area", "take_deck_card_to_hand", "shuffle_deck" }) do
            saved_bridge[k] = Bridge[k]
        end
        Bridge.take_card_to_deployed_area = function(_pk, _name, source, cb)
            if cb then
                cb(true, "CARD_CALLED", source)
            end
        end
        Bridge.take_deck_card_to_hand = function(_pk, _name, cb)
            if cb then
                cb(true)
            end
        end
        Bridge.shuffle_deck = function() end
    end)
    after_each(function()
        for k, v in pairs(saved_bridge) do
            Bridge[k] = v
        end
        saved_bridge = {}
    end)

    local function caller()
        real_unit("N", "player1", NARIEV, { 0, 1, 0 })
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        State.players.player1.deck = { GARGOYLE, "Boneclaw Raider" }
        State.players.player1.echo = 10
        activate("N")
    end

    local function called_unit()
        for id, u in pairs(State.units) do
            if u.card_name == GARGOYLE then
                return id, u
            end
        end
        return nil
    end

    it("CS1. a point 4 inches away is where the unit is deployed", function()
        caller()
        Phases._prompt_skill_call_spellbound_mode("N", "Call Spellbound", GARGOYLE)
        local d = State.pending_decision
        assert.is_function(d.context.check, "the prompt carries its check")
        local ok, why = d.context.check({ 5.5, 1, 0 })
        assert.is_true(ok, tostring(why))
        State.resolve_decision({ mode = "deploy", position = { 5.5, 1, 0 } })
        local id, u = called_unit()
        assert.is_truthy(id, chat())
        local x, _, z = Movement.xyz(u.position)
        assert.is_true(math.abs(x - 5.5) < 0.05 and math.abs(z) < 0.05, "at the point asked: " .. x .. "," .. z)
    end)

    it("CS2. a point past 6 inches is refused before anything is spent, and the prompt comes back", function()
        caller()
        Phases._prompt_skill_call_spellbound_mode("N", "Call Spellbound", GARGOYLE)
        local ok, why = State.pending_decision.context.check({ 12, 1, 0 })
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find('allows 6"', 1, true), tostring(why))
        local ap = State.current_activation.ap_remaining
        State.resolve_decision({ mode = "deploy", position = { 12, 1, 0 } })
        assert.is_nil(called_unit(), "not deployed")
        assert.are.equal(2, #State.players.player1.deck, "still in the deck")
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(ap, State.current_activation.ap_remaining, "no AP spent")
        assert.are.equal("action_select_skill_call_spellbound_mode", State.pending_decision.type, chat())
    end)

    it("CS3. no point: deployed beside the caster, as before (control)", function()
        caller()
        Phases._prompt_skill_call_spellbound_mode("N", "Call Spellbound", GARGOYLE)
        State.resolve_decision({ mode = "deploy" })
        local _, u = called_unit()
        assert.is_truthy(u, chat())
        local x, _, z = Movement.xyz(u.position)
        assert.is_true(math.sqrt(x * x + z * z) < 4, "beside the caster")
    end)

    it("CS4. the resolver's own request is judged by the 6-inch range too (falls back to the caster's side)", function()
        caller()
        local res
        APSkills.use_skill("N", "Call Spellbound", { GARGOYLE, "deploy", { 12, 1, 0 } }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        local _, u = called_unit()
        local x = Movement.xyz(u.position)
        assert.is_true(x < 4, "not at the far point: " .. tostring(x))
        assert.is_truthy(chat():find("not legal now", 1, true), chat())
    end)
end)

-- ===========================================================================
describe("S321 T8-L-E1 -- a cancelled Transmuter cast says its echo was spent", function()
    it("TM1. the Transmuter's cut price is named on the cancel line", function()
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        real_unit("b", "player1", "Boneclaw Raider", { 3, 1, 0 }, 4)
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        activate("a")
        State.players.player1.hand = { "Liastrum Discharge" }
        State.players.player1.echo = 10
        State.players.player2.hand = { "Reversion" }
        State.players.player2.echo = 10
        local cost = Spells.get_echo_cost("player1", "Liastrum Discharge")
        assert.is_true(cost > 2, "fixture: the cut leaves a price")
        State._decision_auto_resolver = function(d)
            if d.type == "liastrum_transmuter" then
                return { card_name = "Liastrum Discharge" }
            end
            if d.type == "swift_reaction" and d.player_key == "player2" then
                return { card_name = "Reversion" }
            end
            if d.player_key == "player1" and d.context and d.context.valid_targets then
                local t = d.context.valid_targets[1]
                return { target_id = type(t) == "table" and (t.unit_id or t.id) or t }
            end
            return nil
        end
        local run, find_playable = Legacies._liastrum_build("player1", State.current_activation)
        assert.are.same({ "Liastrum Discharge" }, find_playable())
        local seen = {}
        local auto = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = tostring(d.type)
            return auto(d)
        end
        run(function() end)
        assert.is_truthy(
            #seen > 1,
            table.concat(seen, ",") .. " / " .. tostring(State.pending_decision and State.pending_decision.type)
        )
        assert.are.equal(
            10 - (cost - 2),
            State.players.player1.echo,
            "paid the cut price: " .. table.concat(seen, ",") .. " :: " .. chat()
        )
        local line = line_with("is cancelled")
        assert.is_truthy(line, chat())
        assert.is_nil(line:find("without spending echo", 1, true), line)
        assert.is_truthy(line:find("paid through Liastrum Transmuter", 1, true), line)
        assert.is_nil(Spells._runefold_paid, "the marker is spent")
    end)
end)

-- ===========================================================================
describe("S321 T8-L-E2 -- the roll note names the POW the attack used", function()
    it("PW1. Graft's leased POW", function()
        real_unit("A", "player1", "Boneclaw Raider", { 0, 1, 0 }) -- POW 4/2
        real_unit("D", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("A")
        State.current_activation.granted_actions = {
            { unit_id = "A", stat_lease = { stat = "pow", hit = 6, graze = 3 } },
        }
        Combat._die_override = 19
        Actions.perform_attack("A", "D", "melee", function() end)
        local line = line_with("damage=")
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find("damage=6 (Graft's POW 6)", 1, true), line)
    end)

    it("PW2. Spirit Master: the master's POW", function()
        real_unit("A", "player1", "Boneclaw Raider", { 0, 1, 0 }) -- POW 4/2: the Spirit (loan open)
        real_unit("M", "player1", "Nar'Tak Bluebane", { -3, 1, 0 }) -- POW 6/2: the master
        real_unit("D", "player2", "Boneclaw Raider", { 1.6, 1, 0 })
        activate("M")
        local note
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "A")
        note = Combat.damage_note("A", "hit", 6)
        restore()
        assert.are.equal(" (Nar'Tak Bluebane's POW (Spirit Master) 6)", note)
        assert.are.equal(" (POW 4 + 2 from modifiers)", Combat.damage_note("A", "hit", 6), "loan closed: printed")
    end)
end)

-- ===========================================================================
describe("S321 T8-L-E3 -- Body Harvest's no-search line says why", function()
    local function harvest(deck)
        real_unit("a", "player1", "Boneclaw Raider", { 0, 1, 0 })
        activate("a")
        State.players.player1.deck = deck
        local fallen = "Boneclaw Raider"
        State.players.player1.discard = { fallen }
        JonruSpells.harvest_fallen = function(_pk, name)
            return name == fallen
        end
        return fallen
    end
    local real_fallen
    before_each(function()
        real_fallen = JonruSpells.harvest_fallen
    end)
    after_each(function()
        JonruSpells.harvest_fallen = real_fallen
    end)

    it("BH1. nothing in the deck answers: said", function()
        local fallen = harvest({ HEAL })
        Spells._resolvers["body_harvest"]({}, { fallen, JonruSpells.HARVEST_NONE }, "player1")
        assert.is_truthy(chat():find("your deck holds no unit that answers", 1, true), chat())
    end)
end)

-- ===========================================================================
-- Owner ruling 2026-12-26: Mind Harvest ("your opponent must deploy it exhausted without spending echo") names no
-- place, so the normal deploy rules apply: fully within the deploying seat's zone, or from round 2 a reinforcement
-- point (within 1" and in LoE of an unengaged unit it owns from a previous round). Engaged is allowed (FAQ).
-- ===========================================================================
describe("S321 MH -- Mind Harvest's forced deploy follows the normal deploy rules", function()
    local slot
    local function board(round)
        State.round = round
        State.deployment_zone = { player1 = 4, player2 = 1 } -- player2's corner (15, 15)
        real_unit("c", "player1", "Boneclaw Raider", { -12, 1, -12 })
        real_unit("o", "player2", "Boneclaw Raider", { 0, 1, -5 })
        State.units.o.deployed_this_round = false
        activate("c")
        State.players.player1.echo = 10
        State.players.player2.hand = { "Boneclaw Raider" }
        slot = Spells.DEFINITIONS["Mind Harvest"].target_slots[2]
    end
    local function filter(p)
        return slot.position_filter(p, { "Boneclaw Raider" }, {}, "player1")
    end

    it("MH1. a point outside the zone and away from the seat's own units is refused", function()
        board(1)
        local ok, why = filter({ 0, 1, 8 })
        assert.is_false(ok)
        assert.is_truthy(why, "a reason")
    end)

    it("MH2. a point inside the deploying seat's zone is accepted", function()
        board(1)
        assert.is_true((filter({ 12, 1, 12 })))
    end)

    it(
        "MH3. round 2: a reinforcement point beside its own unit is accepted; the same point in round 1 is not",
        function()
            board(2)
            assert.is_true((filter({ 1.8, 1, -5 })))
            State.round = 1
            assert.is_false((filter({ 1.8, 1, -5 })))
        end
    )

    it("MH4. the resolver refuses an illegal point too (the steal does not happen)", function()
        board(1)
        Spells._resolvers["mind_harvest"]({}, { "Boneclaw Raider", { 0, 1, 8 } }, "player1")
        assert.are.equal(1, #State.players.player2.hand, "not taken: " .. chat())
        Spells._resolvers["mind_harvest"]({}, { "Boneclaw Raider", { 12, 1, 12 } }, "player1")
        assert.are.equal(0, #State.players.player2.hand, "taken and deployed: " .. chat())
    end)

    it("MH5. Dimension Breach keeps 'anywhere on the battlefield' (control)", function()
        board(1)
        local db = Spells.DEFINITIONS["Dimension Breach"]
        local pslot
        for _, s in ipairs(db.target_slots or {}) do
            if s.kind == "position" then
                pslot = s
            end
        end
        assert.is_table(pslot)
        local ok = pslot.position_filter and pslot.position_filter({ 0, 1, 8 }, { "Boneclaw Raider" }, {}, "player1")
        assert.is_true(pslot.position_filter == nil or ok == true)
    end)

    it("MH6. the scripted bot answers the compelled slot with a legal point", function()
        board(1)
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player2",
            context = {
                card_name = "Mind Harvest",
                mandatory = true,
                free = true,
                check = function(dest)
                    return Phases.spell_position_check(slot, dest, { "Boneclaw Raider" }, {}, "player1", nil)
                end,
            },
        }
        local answers = Bot._P.spell_position_answers(d)
        assert.is_true(#answers > 0)
        local first = answers[1]
        local dest = (first.value or first).destination
        assert.is_true((filter(dest)), "first answer legal: " .. tostring(dest[1]) .. "," .. tostring(dest[3]))
    end)
end)

-- ===========================================================================
describe("S321 T8-L-E4 -- an Ambush unit's refused deploy point says what Ambush needed", function()
    local SESTINAR = "Sestinar, the Silent"
    before_each(function()
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
    end)

    it("AM1. no Concealing terrain at the point: the refusal names Ambush", function()
        assert.is_truthy(EffectRegistry.card_has_skill(SESTINAR, "Ambush"), "fixture: Sestinar prints Ambush")
        local ok, why = Bridge.validate_placement("player1", { 0, 1, 0 }, nil, SESTINAR, 0.75)
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("Ambush", 1, true), tostring(why))
    end)

    it("AM2. a unit without Ambush keeps the plain message (control)", function()
        local ok, why = Bridge.validate_placement("player1", { 0, 1, 0 }, nil, "Boneclaw Raider", 0.75)
        assert.is_false(ok)
        assert.is_nil(tostring(why):find("Ambush", 1, true), tostring(why))
    end)
end)

-- ===========================================================================
describe("S321 T8-L-E5 -- a Teleport point refused for room names the nearest legal point", function()
    local real_ok
    before_each(function()
        real_ok = Movement.place_point_ok
    end)
    after_each(function()
        Movement.place_point_ok = real_ok
    end)

    it("TP1. the refusal line carries the nearest point the same check takes", function()
        real_unit("a", "player1", "Boneclaw Raider", { -8, 1, 0 })
        give_skill("a", "Teleport")
        real_unit("r", "player2", "Boneclaw Raider", { 0, 1, 20 })
        activate("a")
        -- a stand-in obstacle: x < 1 has no room (the real reason words are the room check's own)
        Movement.place_point_ok = function(uid, dest)
            if dest[1] < 1 and dest[1] > -2 then
                return false, "destination overlaps obstacle Stand-in"
            end
            return real_ok(uid, dest)
        end
        Phases._prompt_skill_position("a", "Teleport", APSkills.DEFINITIONS["Teleport"])
        State.resolve_decision({ destination = { 0, 1, 0 } })
        local line = line_with("overlaps obstacle Stand%-in")
        assert.is_truthy(line, chat())
        assert.is_truthy(line:find("nearest legal point about", 1, true), line)
        assert.are.equal("action_select_skill_position", State.pending_decision.type)
    end)
end)

-- ===========================================================================
describe("S321 MH -- the compelled seat's forfeit lands on a legal deploy point", function()
    it("FF1. a stalled Mind Harvest deploy forfeits to the legal point nearest the centre, not the centre", function()
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        real_unit("c", "player1", "Boneclaw Raider", { -12, 1, -12 })
        activate("c")
        State.players.player2.hand = { "Boneclaw Raider" }
        State._decision_auto_resolver = function(d)
            if d.type == "action_select_spell_slot_position" then
                return "cancel"
            end
            if d.player_key == "player1" and d.type ~= "action_choose_action" then
                return { card_name = "Boneclaw Raider" }
            end
            return nil
        end
        local got
        Phases._walk_target_slots("player1", "Mind Harvest", Spells.DEFINITIONS["Mind Harvest"], {
            no_defer = true, -- slot 1 (a hidden-hand look) would hold the walk for the payment
            on_targets = function(t)
                got = t
            end,
        })
        assert.is_table(got, chat())
        local p = got[2]
        assert.is_table(p, tostring(got[1]) .. " :: " .. chat())
        assert.is_true(Spells.mind_harvest_point_ok("player1", "Boneclaw Raider", p), p[1] .. "," .. p[3])
        assert.is_truthy(chat():find("legal point nearest the battlefield centre", 1, true), chat())
    end)
end)
