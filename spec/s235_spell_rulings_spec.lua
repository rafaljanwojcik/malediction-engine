-- S235: four owner rulings on spells (docs/TODO.md, "Answered by the owner on 2026-12-10").
--
--   1. Swap Spellbound ("Swap the position of this unit with a Spellbound ally within 10 inches, ignoring
--      obstacles.") and Amblis Transposition ("Swap the positions of two units that are within 10 inches from each
--      other ignoring obstacles."): the card wins -- "ignoring obstacles" waives line of effect for the 10 inch check.
--   2. Spell Immunity ("Whenever a spell would affect this unit, it may ignore that spell") is also offered for
--      Fortune's Favor against an immune attacker, Thunderous Devastation's push, Rites of Might's extra damage and
--      Disembody on the caster's own immune unit.
--   3. Barter ("Search your deck for an item and reveal it. ..."): the picked card is public -- named in chat and in
--      the game log.
--   4. Liastrum Transmuter with Dual Spell: the hand's channel, the Transmuter's spell and Dual Spell's second channel
--      are all playable in one activation, in either order.
--
-- Every unit is a REAL CARD_DB row: Boneclaw Raider (ACC 2, POW 4/2, DEF 12, HP 12), Londriel, Spellwarden (Spell
-- Immunity; ACC 4, RNG 8, POW 5/3, DEF 14, HP 16), Nariev, Master of the Grotesque (Swap Spellbound), Spellbound
-- Devourer (subtype Spellbound), Polinore, Prime Archivist (Dual Spell).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local LONDRIEL = "Londriel, Spellwarden"
local NARIEV = "Nariev, Master of the Grotesque"
local DEVOURER = "Spellbound Devourer"
local POLINORE = "Polinore, Prime Archivist"
local AMBLIS = "Amblis Transposition"
local RITES = "Rites of Might"
local THUNDER = "Thunderous Devastation"
local HEAL = "Healing Light"

local said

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
    APSkills.reset()
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local saved_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Terrain.reset()
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function cast(pk, name, targets)
    table.insert(State.players[pk].hand, name)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        got[#got + 1] = r
    end)
    assert.is_nil(State.pending_decision, "fixture: the cast raised a prompt")
    assert.is_true(got[1] ~= nil and got[1].valid == true, "cast refused: " .. tostring(got[1] and got[1].reason))
    return got[1]
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Answer every spell_immunity prompt with `ignore`, recording who was asked and about which spell; every other
---prompt goes to `other(d)` (nil answers nil).
local function immunity(ignore, other)
    local asked = {}
    State._decision_auto_resolver = function(d)
        if d.type == "spell_immunity" then
            table.insert(asked, d.unit_id .. ":" .. tostring(d.context and d.context.spell_name))
            return { ignore = ignore }
        end
        if other then
            return other(d)
        end
        return nil
    end
    return asked
end

---A tall wall between z = 0.9 and z = 1.1, x in [-4, 4]: it cuts line of effect between the two sides.
local function wall()
    local poly = { { -4, 0.9 }, { 4, 0.9 }, { 4, 1.1 }, { -4, 1.1 } }
    Terrain.register_terrain({
        guid = "w",
        card_name = "Wall w",
        position = { 0, 0, 1 },
        footprint = Geometry.make_footprint({ poly }, { 0, 1 }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

-- =========================================================================
describe("S235 item 1: 'ignoring obstacles' waives line of effect", function()
    it("SW1. Swap Spellbound offers and swaps with a Spellbound ally behind a tall wall", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        card_unit("s", "player1", { 0, 1, 2.5 }, DEVOURER)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        wall()
        assert.is_false(Movement.units_in_loe("n", "s"), "fixture: the wall cuts line of effect")
        assert.is_true(Movement.is_within_distance("n", "s", 10), "fixture: within 10 inches")
        -- catches: the range check through Movement.is_within (line of effect required)
        assert.is_true(APSkills.is_valid_target("n", "Swap Spellbound", "s"))
        activate("n")
        local got
        APSkills.use_skill("n", "Swap Spellbound", { "s" }, function(r)
            got = r
        end)
        assert.is_true(got ~= nil and got.valid ~= false, "swap refused: " .. tostring(got and got.reason))
        assert.are.same({ 0, 1, 2.5 }, State.units.n.position)
        assert.are.same({ 0, 1, 0 }, State.units.s.position)
    end)

    it("SW2. Swap Spellbound still measures 10 inches", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        card_unit("s", "player1", { 0, 1, 14 }, DEVOURER)
        assert.is_false(Movement.is_within_distance("n", "s", 10), "fixture: beyond 10 inches")
        assert.is_false(APSkills.is_valid_target("n", "Swap Spellbound", "s"))
    end)

    it("SW3. the agent view's NOT OFFERED line no longer blames line of effect", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        card_unit("s", "player1", { 0, 1, 2.5 }, DEVOURER)
        wall()
        dofile("lua/agent_view.lua")
        local gaps = AgentView.skill_target_gaps({ skill_name = "Swap Spellbound", unit_id = "n" }, {})
        assert.is_falsy(gaps and gaps:find("line of effect", 1, true), tostring(gaps))
    end)

    it("AT1. Amblis Transposition: slot 2 offers a unit behind a tall wall, and the swap happens", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 2.5 }, RAIDER)
        card_unit("c", "player1", { 10, 1, 10 }, RAIDER)
        wall()
        assert.is_false(Movement.units_in_loe("a", "b"), "fixture: the wall cuts line of effect")
        local slot2 = Spells.DEFINITIONS[AMBLIS].target_slots[2]
        -- catches: Movement.is_within (line of effect) in the slot filter
        assert.is_true(slot2.candidate_filter("b", { "a" }, {}, "player1") and true)
        activate("c")
        State.players.player1.echo = 20
        cast("player1", AMBLIS, { "a", "b" })
        -- catches: Movement.is_within (line of effect) in the resolver
        assert.are.same({ 0, 1, 2.5 }, State.units.a.position, chat())
        assert.are.same({ 0, 1, 0 }, State.units.b.position)
    end)

    it("AT2. Amblis Transposition still measures 10 inches", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 14 }, RAIDER)
        local slot2 = Spells.DEFINITIONS[AMBLIS].target_slots[2]
        assert.is_false(slot2.candidate_filter("b", { "a" }, {}, "player1") and true or false)
    end)
end)

-- =========================================================================
describe("S235 item 2: Spell Immunity in the four cases left out before", function()
    it("FF1. Fortune's Favor against an immune attacker: the attacker is asked; ignored, the roll stands", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL)
            card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
            assert.is_true(Combat.validate_ranged_attack("L", "D").valid, "fixture: L can shoot D")
            activate("L")
            State.players.player2.hand = { "Fortune's Favor" }
            State.players.player2.echo = 20
            local asked = immunity(ignore, function(d)
                if d.type == "swift_reaction" then
                    Combat._die_override = 15 -- the extra die
                    return { card_name = "Fortune's Favor" }
                end
                if d.type == "action_select_spell_slot_mode" then
                    return { card_name = "new" }
                end
                return nil
            end)
            Combat._die_override = 5 -- 5 + 4 vs DEF 12: a graze, 3 damage; the extra 15 is a hit, 5
            Actions.perform_attack("L", "D", "ranged", function() end)
            assert.are.equal(0, #State.players.player2.hand, "Fortune's Favor was cast: " .. chat())
            -- catches: fortunes_favor missing from the attacker walk (nobody asked, the new die used)
            assert.are.same({ "L:Fortune's Favor" }, asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(12 - (ignore and 3 or 5), State.units.D.health, "ignore = " .. tostring(ignore))
        end
    end)

    it("DS1. Disembody on the caster's own immune unit: the ally is asked; ignored, the hit stays a hit", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("L", "player2", { 1.6, 1, 0 }, LONDRIEL)
            activate("R")
            die(15) -- 15 + 2 vs DEF 14: a hit, 4 damage (a graze: 2)
            State.players.player2.hand = { "Disembody" }
            State.players.player2.echo = 20
            State.end_of_activation_grants = {}
            local asked = immunity(ignore, function(d)
                if d.type == "swift_reaction" then
                    return { card_name = "Disembody" }
                end
                return nil
            end)
            Actions.perform_attack("R", "L", "melee", function() end)
            assert.are.equal(0, #State.players.player2.hand, "Disembody was cast: " .. chat())
            -- catches: only the attacker walked for graze_and_move
            assert.are.same({ "L:Disembody" }, asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(16 - (ignore and 4 or 2), State.units.L.health, "ignore = " .. tostring(ignore))
            assert.are.equal(ignore and 0 or 1, #(State.end_of_activation_grants or {}), "the free move")
        end
    end)

    it("DS2. Disembody with an immune attacker and an immune ally: both asked, the attacker first", function()
        card_unit("A", "player1", { 0, 1, 0 }, LONDRIEL)
        card_unit("L", "player2", { 7.4, 1, 0 }, LONDRIEL)
        activate("A")
        die(15) -- 15 + 4 vs DEF 14: a hit
        State.players.player2.hand = { "Disembody" }
        State.players.player2.echo = 20
        local asked = immunity(false, function(d)
            if d.type == "swift_reaction" then
                return { card_name = "Disembody" }
            end
            return nil
        end)
        Actions.perform_attack("A", "L", "ranged", function() end)
        assert.are.same({ "A:Disembody", "L:Disembody" }, asked, chat())
        assert.are.equal(16 - 3, State.units.L.health, "both allowed: a graze")
    end)

    ---Red's Raider `a` (active) and `b` engaged with Blue's Londriel `e`; Red holds 20 echo.
    local function rites_board()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 2, 1, 1.5 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.5 }, LONDRIEL)
        State.units.e.max_health = 40
        State.units.e.health = 40
        State.players.player1.echo = 20
        activate("a")
        assert.is_true(Combat.validate_melee_attack("a", "e").valid, "fixture: a can melee e")
    end

    it(
        "RM1. Rites of Might's extra damage on an immune defender: asked; ignored, the extra damage is not dealt",
        function()
            for _, ignore in ipairs({ true, false }) do
                reset_all()
                rites_board()
                cast("player1", RITES, { "a" }) -- X = 2 engaged allies
                local asked = immunity(ignore)
                die(20) -- a critical hit: 4 + 2 = 6, + 2 extra = 8
                Actions.perform_attack("a", "e", "melee", function() end)
                -- catches: no Spell Immunity offer for the extra damage
                assert.are.same({ "e:" .. RITES }, asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
                assert.are.equal(40 - (ignore and 6 or 8), State.units.e.health, "ignore = " .. tostring(ignore))
            end
        end
    )

    it("RM2. Rites of Might on a defender without Spell Immunity: nobody is asked", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 2, 1, 1.5 }, RAIDER)
        card_unit("e", "player2", { 0, 1, 1.5 }, RAIDER)
        State.units.e.max_health = 40
        State.units.e.health = 40
        State.players.player1.echo = 20
        activate("a")
        cast("player1", RITES, { "a" })
        local asked = immunity(true)
        die(20)
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.same({}, asked)
        assert.are.equal(40 - 8, State.units.e.health)
    end)

    it("RM3. a later attack without the extra damage is not asked about Rites of Might", function()
        rites_board()
        cast("player1", RITES, { "a" })
        local asked = immunity(false)
        die(20)
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.same({ "e:" .. RITES }, asked)
        State.current_activation.ap = 2
        local hp = State.units.e.health
        Actions.perform_attack("a", "e", "melee", function() end)
        assert.are.same({ "e:" .. RITES }, asked, "asked once only: " .. chat())
        assert.are.equal(hp - 6, State.units.e.health, "the second attack: no extra damage")
    end)

    it("TD1. Thunderous Devastation's push on an immune defender: asked; ignored, no push prompt", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            rites_board()
            cast("player1", THUNDER, { "a" })
            local knock = 0
            local asked = immunity(ignore, function(d)
                if d.type == "knockback_decision" then
                    knock = knock + 1
                    return { distance = 0 }
                end
                return nil
            end)
            die(15) -- 15 + 2 vs DEF 14: a hit, upgraded to a critical hit
            Actions.perform_attack("a", "e", "melee", function() end)
            -- catches: the push offered with no Spell Immunity question
            assert.are.same({ "e:" .. THUNDER }, asked, "ignore = " .. tostring(ignore) .. ": " .. chat())
            assert.are.equal(ignore and 0 or 1, knock, "the push prompt, ignore = " .. tostring(ignore))
            assert.are.equal(40 - 6, State.units.e.health, "the upgrade is not the defender's to ignore")
        end
    end)
end)

-- =========================================================================
describe("S235 item 3: Barter's picked card is public", function()
    it("BT1. the revealed item is named in chat and in the game log", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        activate("a")
        State.players.player1.echo = 20
        State.players.player1.deck = { "Amulet of Vigor", RAIDER }
        GameLog.reset()
        cast("player1", "Barter", { "Amulet of Vigor", Spells.BARTER_NONE })
        local log = GameLog.text(50)
        -- catches: the pick left out of the game log (a card-name target is never named by the cast line)
        assert.truthy(log:find("reveals Amulet of Vigor", 1, true), log)
        assert.truthy(chat():find("reveals Amulet of Vigor", 1, true), chat())
    end)
end)

-- =========================================================================
describe("S235 item 4: Liastrum Transmuter with Dual Spell -- three channels", function()
    ---Red's Polinore (Dual Spell) active, an ally, a far enemy; Red owns Liastrum Transmuter, holds echo.
    local function board()
        card_unit("p", "player1", { 0, 1, 0 }, POLINORE)
        card_unit("ally", "player1", { 2, 1, 0 }, RAIDER, 5)
        card_unit("far", "player2", { 20, 1, 20 }, RAIDER)
        State.players.player1.echo = 30
        activate("p")
        Legacies._register_liastrum_transmuter("player1")
    end

    local function transmute()
        table.insert(State.players.player1.hand, HEAL)
        State._decision_auto_resolver = function(d)
            if d.type == "liastrum_transmuter" then
                return { card_name = HEAL }
            end
            if d.target_slot or (d.context and d.context.valid_targets) then
                return { target_id = "ally" }
            end
            return nil
        end
        Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
        State._decision_auto_resolver = nil
        assert.is_true(State.current_activation._liastrum_used == true, "fixture: the Transmuter fired: " .. chat())
        for _, c in ipairs(State.players.player1.hand) do
            assert.are_not.equal(HEAL, c, "fixture: the Transmuter's spell was played: " .. chat())
        end
    end

    it("LT1. a hand channel, then the Transmuter's spell: Dual Spell's second channel is still playable", function()
        board()
        cast("player1", HEAL, { "ally" })
        transmute()
        table.insert(State.players.player1.hand, HEAL)
        local r = Spells.can_play_spell("player1", HEAL)
        -- catches: the Transmuter's channel counted as a channel from the hand (Dual Spell's count reached 2)
        assert.is_true(r.valid, tostring(r.reason))
        table.remove(State.players.player1.hand)
        cast("player1", HEAL, { "ally" })
        table.insert(State.players.player1.hand, HEAL)
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid, "a fourth channel is over the limit")
    end)

    it("LT2. the Transmuter's spell first, then the hand channel and Dual Spell's second", function()
        board()
        transmute()
        cast("player1", HEAL, { "ally" })
        table.insert(State.players.player1.hand, HEAL)
        local r = Spells.can_play_spell("player1", HEAL)
        assert.is_true(r.valid, tostring(r.reason))
    end)

    it("LT3. a hand channel and Dual Spell's second, then the Transmuter's spell", function()
        board()
        cast("player1", HEAL, { "ally" })
        cast("player1", HEAL, { "ally" })
        transmute()
    end)
end)
