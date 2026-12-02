-- S113 engine round, spec-first, every unit a REAL CARD_DB row. Candidates from
-- the play-console hand play-tests (play4 K / L / M):
--
--   E1  Entrap the Mind "did nothing": the opponent's Neutralizing Ward
--       countered it, and no line said so (a bot answers reactions silently).
--   E2  Chaotic Impulse offered "play" and refused it "(the activation ended)":
--       Gift of Flesh fired on_unit_defeated BARE, so the queued prompt surfaced
--       only after the resolver had removed the active unit.
--   E3  A skill attack's hit never offered Knockback: the skill attacks never
--       opened on_attack_hit_pre_damage.
--   E4  (withdrawn: whether a granted attack provokes is the owner's ruling;
--       the standing behaviour, ruling SA-b, is unchanged.)
--   E5  Phasing took a graze's damage while the attack line read "damage=1".
--   E6  Necromancy / Call Spellbound judged the summon at a fixed 0.75" base.
--   E7  The 19.8" SPD 8 charge: Boosting (+2 SPD) makes 2xSPD 20" -- correct.
--   E9  A deploy / reinforcement / Answer the Call / summon could put a base
--       into an obstacle.
--   E11 The claim check read the 0.4" husk constant, every physical reader
--       the husk's model.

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
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Terrain.reset()
    _tts_mock.restore()
end)

local function chat_has(fragment)
    for _, s in ipairs(said) do
        if s:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

---A unit built from its REAL CARD_DB row: stats and printed skills.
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
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---A square tall obstacle centred at (cx, cz), half-width `half`.
local function rock(guid, cx, cz, half)
    local poly = {
        { cx - half, cz - half },
        { cx + half, cz - half },
        { cx + half, cz + half },
        { cx - half, cz + half },
    }
    Terrain.register_terrain({
        guid = guid,
        card_name = "Rock " .. guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

-- ===========================================================================
describe("S113 E1 -- a countered channel says so", function()
    it("a bot's Neutralizing Ward on Entrap the Mind is announced, and the cast reads cancelled", function()
        card_unit("sw", "player2", { 0, 1, 0 }, "Soulwhisperer")
        card_unit("ar", "player1", { 0, 1, 8 }, "Deadeye Archer")
        State.units.ar.exhausted = true
        State.players.player2.hand = { "Entrap the Mind" }
        State.players.player2.echo = 22
        State.players.player1.hand = { "Neutralizing Ward" }
        State.players.player1.echo = 18
        State.players.player1.color = "Red"
        State.bot_players = { player1 = true }
        local old = SpellsSwift.bot_reaction_chooser
        SpellsSwift.bot_reaction_chooser = function()
            return "Neutralizing Ward"
        end
        activate("sw")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Entrap the Mind" })
        State.resolve_decision({ target_id = "ar" })
        SpellsSwift.bot_reaction_chooser = old

        assert.are.equal("player1", State.units.ar.owner, "countered: no control")
        assert.are.equal(15, State.players.player1.echo, "the Ward was paid")
        assert.is_true(
            chat_has("Red plays Neutralizing Ward in response to Entrap the Mind."),
            table.concat(said, "\n")
        )
        assert.is_true(chat_has("Entrap the Mind is cancelled"), table.concat(said, "\n"))
    end)

    it("uncountered, an EXHAUSTED target is controlled (the brief's suspect is not the cause)", function()
        card_unit("sw", "player2", { 0, 1, 0 }, "Soulwhisperer")
        card_unit("ar", "player1", { 0, 1, 8 }, "Deadeye Archer")
        State.units.ar.exhausted = true
        State.players.player2.hand = { "Entrap the Mind" }
        State.players.player2.echo = 20
        activate("sw")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Entrap the Mind" })
        State.resolve_decision({ target_id = "ar" })
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.units.ar.owner)
    end)
end)

-- ===========================================================================
describe("S113 E2 -- Gift of Flesh drains the defeat's triggers before the removal", function()
    it("Chaotic Impulse's free spell is offered AND castable when the caster eats the active unit", function()
        Legacies.register("player2", "Chaotic Impulse")
        card_unit("boar", "player2", { 0, 1, 0 }, "Cursehost Boar")
        card_unit("en", "player1", { 0, 1, 12 }, "Boneclaw Raider")
        State.players.player2.hand = { "Gift of Flesh" }
        State.players.player2.deck = { "Cataclysmic Blast", "Gift of Flesh" }
        State.players.player2.echo = 20
        activate("boar")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Gift of Flesh" })
        State.resolve_decision({ target_id = "boar" })
        local d = State.pending_decision
        for _ = 1, 4 do
            if not (d and d.type == "concurrent_trigger_order") then
                break
            end
            State.resolve_decision({})
            d = State.pending_decision
        end
        assert.are.equal("chaotic_impulse", d and d.type)
        assert.is_not_nil(State.current_activation, "the activation is still live while the offer is up")
        State.resolve_decision({ play = true })
        assert.is_false(chat_has("the activation ended"), table.concat(said, "\n"))
        -- Cataclysmic Blast now walks its own target prompt (it was played).
        assert.is_false(
            State.players.player2.deck[1] == "Cataclysmic Blast" and chat_has("cannot be played"),
            "the revealed spell was not lost to a refusal"
        )
    end)

    it("the half-mastery and echo still land, and the unit is removed once", function()
        card_unit("boar", "player2", { 0, 1, 0 }, "Cursehost Boar")
        card_unit("other", "player2", { 4, 1, 0 }, "Cursehost Boar")
        card_unit("en", "player1", { 0, 1, 12 }, "Boneclaw Raider")
        State.players.player2.hand = { "Gift of Flesh" }
        State.players.player2.echo = 20
        State.players.player1.mastery = 0
        activate("boar")
        Phases._prompt_action()
        State.resolve_decision({ action = "spell", card_name = "Gift of Flesh" })
        State.resolve_decision({ target_id = "other" })
        assert.is_nil(State.units.other)
        assert.are.equal(1, State.players.player1.mastery, "half of 2, rounded down")
        assert.are.equal(20 - 1 + 1, State.players.player2.echo)
        local n = 0
        for _, c in ipairs(State.players.player2.discard) do
            if c == "Cursehost Boar" then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
        assert.is_not_nil(State.current_activation, "eating a NON-active ally keeps the turn running")
    end)
end)

-- ===========================================================================
describe("S113 E3 -- a skill attack's hit offers Knockback", function()
    it("Cabra Mauler's Wild Strike hit raises the knockback prompt and pushes", function()
        card_unit("cab", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("rd", "player2", { 1.6, 1, 0 }, "Boneclaw Raider")
        activate("cab")
        die(18)
        local asked = 0
        State._decision_auto_resolver = function(entry)
            if entry.type == "knockback_decision" then
                asked = asked + 1
                return 3
            end
            return nil
        end
        local res
        APSkills.use_skill("cab", "Wild Strike", { "rd" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal(1, asked, "the push is offered on a skill-attack hit")
        assert.is_true(State.units.rd.position[1] > 4.5, "pushed away: " .. tostring(State.units.rd.position[1]))
    end)

    it("a graze offers no push", function()
        card_unit("cab", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("rd", "player2", { 1.6, 1, 0 }, "Boneclaw Raider")
        activate("cab")
        die(3)
        local asked = 0
        State._decision_auto_resolver = function(entry)
            if entry.type == "knockback_decision" then
                asked = asked + 1
                return 3
            end
            return nil
        end
        APSkills.use_skill("cab", "Wild Strike", { "rd" }, function() end)
        assert.are.equal(0, asked)
    end)
end)

-- ===========================================================================
describe("S113 E5 -- Phasing's prevention is announced", function()
    it("a graze on Murder of Shriekers prints the prevention", function()
        card_unit("rd", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("ms", "player2", { 1.6, 1, 0 }, "Murder of Shriekers")
        activate("rd")
        die(5)
        local hp0 = State.units.ms.health
        Actions.perform_attack("rd", "ms", "melee", function() end)
        assert.are.equal(hp0, State.units.ms.health, "Phasing prevented it")
        assert.is_true(chat_has("[Phasing] Murder of Shriekers prevents the graze damage"), table.concat(said, "\n"))
    end)
end)

-- ===========================================================================
describe("S113 E6 -- a summon is judged at the summoned card's real base", function()
    it("Necromancy rings the raised unit at caster radius + ITS radius + the gap", function()
        card_unit("mo", "player1", { 0, 1, 0 }, "Countess Morrida Umberland")
        State.players.player1.discard = { "Dead-at-Arms" }
        activate("mo")
        local real = Bridge.modelless_place_radius
        Bridge.modelless_place_radius = function(entry)
            if entry and entry.card_name == "Dead-at-Arms" then
                return 1.3
            end
            return real(entry)
        end
        local res
        APSkills.use_skill("mo", "Necromancy", { "Dead-at-Arms" }, function(r)
            res = r
        end)
        Bridge.modelless_place_radius = real
        assert.is_true(res and res.valid, tostring(res and res.reason))
        local raised
        for uid, u in pairs(State.units) do
            if u.card_name == "Dead-at-Arms" then
                raised = uid
            end
        end
        assert.is_not_nil(raised)
        local d = Movement.to_inches(Movement.distance(State.units.mo.position, State.units[raised].position))
        local want = Movement.base_radius_of(State.units.mo) + 1.3 + 0.25
        assert.is_true(math.abs(d - want) < 0.01, "centre distance " .. d .. " want " .. want)
    end)
end)

-- ===========================================================================
describe('S113 E7 -- the 19.8" charge of an SPD 8 unit', function()
    local function setup(on_boosting)
        Terrain.register_terrain({
            guid = "bst",
            card_name = "Astarian Pathways",
            position = on_boosting and { 12, 0, 4 } or { -100, 0, -100 },
            radius = 4,
            skills = { { name = "Boosting", level = 1 } },
        })
        card_unit("tw", "player2", { 10.1, 1, 1.4 }, "Twinblades Skirmisher")
        card_unit("wc", "player1", { -9.4, 1, 10.3 }, "Warfront Commander")
        activate("tw")
    end

    it('starting on Boosting terrain (+2 SPD -> 20") it is legal', function()
        setup(true)
        assert.are.equal(10, Combat.effective_stat("tw", "spd"))
        local land = Phases._charge_landing("tw", "wc", { -7.9, 1, 9.7 })
        assert.is_true(land.valid, tostring(land.reason))
    end)

    it('off Boosting (16") the same charge is refused', function()
        setup(false)
        assert.are.equal(8, Combat.effective_stat("tw", "spd"))
        local land = Phases._charge_landing("tw", "wc", { -7.9, 1, 9.7 })
        assert.is_false(land.valid)
    end)
end)

-- ===========================================================================
describe("S113 E9 -- no placement puts a base into an obstacle", function()
    it("the deploy door (drag confirm and scripted answer) refuses a base over a rock", function()
        rock("r1", -5, -11, 0.5)
        local ok, why = Bridge.validate_placement("player1", { -5.0, 1.1, -11.6 }, nil, "Bloodfrenzy Berserker", 0.75)
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("overlaps obstacle", 1, true), tostring(why))
    end)

    it("Answer the Call / Duplicate's nearby point refuses a rock", function()
        card_unit("al", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        rock("r2", 1.9, 0, 0.3)
        local ok, why = Spells._answer_the_call_point_ok("al", { 1.7, 1, 0 })
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("overlaps obstacle", 1, true), tostring(why))
        local p = Spells._nearby_deploy_point("al")
        assert.is_not_nil(p)
        assert.is_nil(Movement.base_obstacle_reason(p, Movement.base_radius_of(State.units.al)))
    end)

    it("Necromancy's summon search skips a spot over a rock", function()
        card_unit("mo", "player1", { 0, 1, 0 }, "Countess Morrida Umberland")
        local r = Movement.base_radius_of(State.units.mo)
        -- the first ring spot, +x at the 0.25" gap
        rock("r3", r + 0.75 + 0.25, 0, 0.3)
        State.players.player1.discard = { "Dead-at-Arms" }
        activate("mo")
        local res
        APSkills.use_skill("mo", "Necromancy", { "Dead-at-Arms" }, function(x)
            res = x
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        for _, u in pairs(State.units) do
            if u.card_name == "Dead-at-Arms" then
                assert.is_nil(Movement.base_obstacle_reason(u.position, 0.75))
            end
        end
    end)
end)

-- ===========================================================================
describe("S113 E11 -- one husk radius", function()
    it("the claim reads the husk's measured base, as Landshift does", function()
        State.husks = {
            h1 = { position = { 0, 1, 0 }, active = true, guid = "husk_obj", base_radius = 0.55, relic = "Fang" },
        }
        assert.are.equal(0.55, Endgame.husk_radius(State.husks.h1))
        assert.are.equal(SpellsSwift.husk_radius(State.husks.h1), Endgame.husk_radius(State.husks.h1))
        card_unit("u", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        local ur = Movement.base_radius_of(State.units.u)
        -- 0.95" from the measured rim: inside 1", outside it at 0.4"
        State.units.u.position = { ur + 0.55 + 0.95, 1, 0 }
        Engagement.update()
        local check = Endgame.can_claim_relic("u", "h1")
        assert.are_not.equal("unit too far from husk", check.reason)
    end)

    it("a husk with no model reads the constant", function()
        assert.are.equal(Placement.HUSK_BASE_RADIUS, Endgame.husk_radius({ position = { 0, 1, 0 } }))
    end)
end)
