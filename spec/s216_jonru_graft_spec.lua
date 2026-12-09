-- S216 (Mad Jonru stage 6): Graft, with Chimer Fleshgrafter and the Seeker Mad Jonru, Starving Maw
-- (docs/dev/jonru_deck_plan.md, row 6; rulings 2-6).
--
--   Graft (1AP): "Banish a unit from your hand or discard pile and choose one of its abilities or stats. If you do,
--   another ally you own within 3" performs an action of up to 1AP using the chosen ability or stat."
--
-- Rulings: 2. stats ACC, POW (both numbers), RNG, SPD; not DEF or HP. 3. an AP ability of at most 1 AP is the action;
-- a passive rides any action of at most 1 AP; SPD a move; ACC / POW / RNG an attack (RNG: ranged). 4. the stat
-- replaces the ally's printed value for that action, modifiers still apply. 5. another ally the seat owns, within 3"
-- with line of effect; exhausted allowed. 6. its banish triggers Echoing / Salvage (the banish seam).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local JONRU = "Mad Jonru, Starving Maw" -- 3, 5/3, 0, 5, 12, 18
local GRAFTER = "Chimer Fleshgrafter" -- 2, 3/1, 3, 6, 12, 10
local LEECH = "Corpseleech" -- 1, 3/1, 0, 6, 10, 7
local ATROCITY = "Preserved Atrocity" -- 2, 6/3, 0, 6, 13, 18
local LIB = "Epitaph Librarian" -- 3, 4/2, 8, 4, 12, 16
local HYBRID = "Abyssal Hybrid" -- Invigorated 1 (+1 POW above half health)
local SHAMAN = "Spirit Shaman" -- Heal 2 (1 AP)
local KARAA = "Ka'Raa, Eyes of Avakra" -- Discharge Spell (a slot walk)
local NARTAK = "Nar'Tak Bluebane" -- Rushdown (a charge skill)
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local COLLECTOR = "Jonru's Collector" -- Echoing 2
local HEAL = "Healing Light"

local said
local real_print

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
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Flow._door_skipped = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 5
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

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
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Combat._lease_probe = nil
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

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Red's Jonru at the origin, Red's Corpseleech 2" north of it, Blue's Raider in melee with the Corpseleech (out of
---Jonru's own reach), a Red ally out of Graft's 3". Red's discard holds `discard`, its hand `hand`.
local function board(discard, hand)
    card_unit("jr", "player1", { 0, 1, 0 }, JONRU)
    card_unit("cl", "player1", { 0, 1, 2 }, LEECH)
    card_unit("en", "player2", { 0, 1, 3.6 }, RAIDER)
    card_unit("far", "player1", { 0, 1, -9 }, LEECH)
    State.players.player1.discard = discard or { ATROCITY }
    State.players.player1.hand = hand or {}
end

---Mad Jonru's Necrophage asks first when a discard pile holds a unit card: these tests decline it.
local function decline_necrophage()
    if pending_type() == "necrophage" then
        State.resolve_decision("decline")
    end
end

---The production seat door: Phases._action_activate, then the skill menu's Graft.
local function door(uid)
    uid = uid or "jr"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    Phases._action_activate("player1", uid)
    decline_necrophage()
    assert.are.equal("action_choose_action", pending_type())
    local offered = false
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == "Graft" then
            offered = true
        end
    end
    assert.is_true(offered, "Graft is offered in the skill menu: " .. chat())
    State.resolve_decision({ action = "skill", skill_name = "Graft" })
end

local function offered_in_menu(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    Engagement.update()
    Phases._action_activate("player1", uid or "jr")
    decline_necrophage()
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == "Graft" then
            return true
        end
    end
    return false
end

---Walk Graft's four slots with `pile`, `card`, `use` and `ally` (each asserted offered).
local function walk(pile, card, use, ally)
    assert.are.equal("action_select_spell_slot_mode", pending_type(), chat())
    assert.is_truthy(State.pending_decision.context.prompt:find("which pile", 1, true))
    State.resolve_decision({ card_name = pile })
    assert.are.equal("action_select_spell_slot_card_name", pending_type(), chat())
    State.resolve_decision({ card_name = card })
    assert.are.equal("action_select_spell_slot_mode", pending_type(), chat())
    assert.is_truthy(State.pending_decision.context.prompt:find("abilities or stats", 1, true))
    State.resolve_decision({ card_name = use })
    assert.are.equal("action_select_spell_target", pending_type(), chat())
    State.resolve_decision({ target_id = ally })
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function watch_banish()
    local seen = {}
    Events.on("on_cards_banished", function(ev)
        seen[#seen + 1] = ev
    end, { source_id = "s216_watch" })
    return seen
end

-- =========================================================================
describe("S216 C0 -- the cards", function()
    it("C0a. Mad Jonru is a supported Seeker with its printed stats, Graft and Necrophage", function()
        local c = CARD_DB[JONRU]
        assert.truthy(c, "Mad Jonru is in CARD_DB")
        assert.are.equal("seeker", c.card_type)
        assert.are.equal("legendary", c.rank)
        assert.are.equal(10, c.echo_cost)
        assert.are.same({ { name = "Graft", level = 1 }, { name = "Necrophage", level = 1 } }, c.skills)
        assert.are.same({ 3, 5, 3, 0, 5, 12, 18 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
    end)

    it("C0b. Chimer Fleshgrafter is a supported elite with Graft and Essence Binder 2", function()
        local c = CARD_DB[GRAFTER]
        assert.truthy(c)
        assert.are.equal("elite", c.rank)
        assert.are.equal(5, c.echo_cost)
        assert.are.same({ { name = "Graft", level = 1 }, { name = "Essence Binder", level = 2 } }, c.skills)
        assert.are.same({ 2, 3, 1, 3, 6, 12, 10 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
    end)

    it("C0c. Graft is an AP skill of 1 AP that walks slots, in SKILL_DB, and is not itself grantable", function()
        local def = APSkills.DEFINITIONS["Graft"]
        assert.is_table(def)
        assert.are.equal(1, def.ap_cost)
        assert.are.equal("graft", def.slots)
        assert.is_table(SKILL_DB["Graft"])
        assert.is_true(EffectRegistry.is_skill_implemented("Graft"))
        assert.is_not_nil(APSkills.grant_refusal(def, 1, {}))
    end)
end)

-- =========================================================================
describe("S216 GR -- the walk, the banish and the gate", function()
    it("GR1. from the discard: the walk names the pile, the card, the use, the ally; the card is banished", function()
        local seen = watch_banish()
        board({ ATROCITY, HEAL })
        die(19)
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        door()
        assert.are.same({ "discard" }, option_values(), "only the discard holds a unit card")
        State.resolve_decision({ card_name = "discard" })
        assert.are.same({ ATROCITY }, option_values(), "the unit cards of the pile, not the spell")
        State.resolve_decision({ card_name = ATROCITY })
        local uses = option_values()
        assert.are.same({ "stat:acc", "stat:pow", "stat:spd" }, uses, "ACC, POW, SPD (Drained is deploy-only)")
        State.resolve_decision({ card_name = "stat:pow" })
        assert.are.equal("action_select_spell_target", pending_type())
        local ids = {}
        for _, t in ipairs(State.pending_decision.context.valid_targets or {}) do
            ids[#ids + 1] = t.unit_id
        end
        table.sort(ids)
        assert.are.same({ "cl" }, ids, 'another owned ally within 3" that can attack; not Jonru, not the far one')
        State.resolve_decision({ target_id = "cl" })
        assert.are.same({ HEAL }, State.players.player1.discard)
        assert.are.same({ ATROCITY }, State.players.player1.banish)
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Graft", seen[1].source)
        assert.are.same({ ATROCITY }, seen[1].cards)
        assert.are.equal(1, State.current_activation.ap, "Graft cost 1 AP")
    end)

    it("GR2. from the hand: the card leaves the hand for the banish pile (from = hand)", function()
        local seen = watch_banish()
        board({}, { HEAL, ATROCITY })
        die(19)
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        door()
        assert.are.same({ "hand" }, option_values())
        walk("hand", ATROCITY, "stat:pow", "cl")
        assert.are.same({ HEAL }, State.players.player1.hand)
        assert.are.same({ ATROCITY }, State.players.player1.banish)
        assert.are.equal("hand", seen[1].from)
    end)

    it(
        "GR2b. the physical card: a hand zone not re-read yet is retried, and the card goes to the BANISH pile",
        function()
            board({}, { HEAL, ATROCITY })
            die(19)
            State._on_pending_decision = function(d)
                if d.type == "action_granted_attack_target" then
                    State.resolve_decision({ target_id = "en", attack_type = "melee" })
                end
            end
            -- Red's hand zone: empty at the first read (not re-read yet), the card there at the retry
            local hand = {}
            local physical = {
                tag = "Card",
                getGUID = function()
                    return "s216_atrocity"
                end,
                getName = function()
                    return ATROCITY
                end,
                getData = function()
                    return {}
                end,
                getPosition = function()
                    return { x = 0, y = 1, z = -30 }
                end,
                setLock = function() end,
                setPosition = function() end,
                setRotation = function() end,
                setPositionSmooth = function() end,
            }
            _G.Player = setmetatable({}, {
                __index = function()
                    return {
                        getHandObjects = function()
                            return hand
                        end,
                    }
                end,
            })
            local to_banish, to_discard = {}, {}
            Bridge.move_card_to_banish = function(pk, guid)
                to_banish[#to_banish + 1] = pk .. ":" .. tostring(guid)
            end
            Bridge.move_card_to_discard = function(pk, guid)
                to_discard[#to_discard + 1] = pk .. ":" .. tostring(guid)
            end
            _tts_mock.wait_time_defer(true)
            door()
            walk("hand", ATROCITY, "stat:pow", "cl")
            assert.are.same({ ATROCITY }, State.players.player1.banish)
            assert.are.same({}, to_banish, "the first read found nothing")
            hand[1] = physical
            _tts_mock.wait_time_step()
            assert.are.same({ "player1:s216_atrocity" }, to_banish, "the retry banished the physical card")
            assert.are.same({}, to_discard, "never to the discard pile")
        end
    )

    it("GR3. both piles hold a unit: both are offered", function()
        board({ ATROCITY }, { LIB })
        door()
        assert.are.same({ "hand", "discard" }, option_values())
    end)

    it('GR4. not offered with no unit card in the hand or discard, nor with no ally within 3"', function()
        board({ HEAL }, { HEAL })
        assert.is_false(offered_in_menu())
        reset_all()
        board({ ATROCITY })
        State.units.cl.position = { 0, 1, 7 }
        State.units.en.position = { 0, 1, 8.6 }
        assert.is_false(offered_in_menu(), 'the only ally in reach of an enemy is 7" away')
    end)

    it("GR5. backing out of the walk spends nothing: the card stays, the AP stays", function()
        board({ ATROCITY })
        door()
        State.resolve_decision({ card_name = "discard" })
        State.resolve_decision("cancel")
        assert.are.same({ ATROCITY }, State.players.player1.discard)
        assert.are.equal(0, #State.players.player1.banish)
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("GR6. a tall wall between Jonru and the ally: no line of effect, not an ally for Graft", function()
        board({ ATROCITY })
        local use = APSkills.graft_use(ATROCITY, "stat:pow")
        assert.is_true(APSkills.graft_ally_ok("jr", "cl", use), "control: no wall")
        local poly = { { -2, 0.9 }, { 2, 0.9 }, { 2, 1.1 }, { -2, 1.1 } }
        Terrain.register_terrain({
            guid = "w",
            card_name = "Wall w",
            position = { 0, 0, 1 },
            footprint = Geometry.make_footprint({ poly }, { 0, 1 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        assert.is_false(Movement.units_in_loe("jr", "cl"), "fixture: the wall cuts line of effect")
        assert.is_false(APSkills.graft_ally_ok("jr", "cl", use))
    end)

    it("GR7. an exhausted ally may act; an enemy, an Entrapped enemy and Jonru himself may not", function()
        board({ ATROCITY })
        State.units.cl.exhausted = true
        local use = APSkills.graft_use(ATROCITY, "stat:pow")
        assert.is_true(APSkills.graft_ally_ok("jr", "cl", use))
        assert.is_false(APSkills.graft_ally_ok("jr", "jr", use))
        card_unit("e2", "player2", { 1.5, 1, 1 }, LEECH)
        card_unit("en2", "player2", { 1.5, 1, 2.6 }, RAIDER)
        assert.is_false(APSkills.graft_ally_ok("jr", "e2", use), "an enemy")
        State.units.e2.owner = "player1"
        State.units.e2._entrapped_true_owner = "player2"
        assert.is_false(APSkills.graft_ally_ok("jr", "e2", use), "an enemy controlled through Entrap the Mind")
    end)

    it("GR8. Chimer Fleshgrafter grafts too", function()
        card_unit("fg", "player1", { 0, 1, 0 }, GRAFTER)
        card_unit("cl", "player1", { 0, 1, 2 }, LEECH)
        card_unit("en", "player2", { 0, 1, 3.6 }, RAIDER)
        State.players.player1.discard = { ATROCITY }
        assert.is_true(offered_in_menu("fg"))
    end)
end)

-- =========================================================================
describe("S216 ST -- each stat reaches the granted action, and only that action", function()
    it("ST1. POW (hit): the Corpseleech hits for the Atrocity's 6, not its own 3", function()
        board({ ATROCITY })
        die(19)
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal(6, State.units.en.health, chat())
        assert.are.equal(3, Combat.effective_stat("cl", "pow_hit"), "the lease ended with the action")
    end)

    it("ST2. POW (graze): the graze deals the Atrocity's 3, not the Corpseleech's 1", function()
        board({ ATROCITY })
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        local results = {}
        Events.on("on_attack_outcome", function(p)
            results[#results + 1] = p.result_type
        end, { source_id = "s216_outcome" })
        die(8)
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal("graze", results[1], chat())
        assert.are.equal(9, State.units.en.health, chat())
    end)

    it("ST3. ACC: the roll uses the Atrocity's ACC 2 (a hit the Corpseleech's ACC 1 would only graze)", function()
        board({ ATROCITY })
        local seen_acc = {}
        Events.on("on_attack_outcome", function(p)
            seen_acc[#seen_acc + 1] = { Combat.effective_stat("cl", "acc"), p.result_type }
        end, { source_id = "s216_outcome" })
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        die(10) -- 10 + 2 = 12 = DEF: a hit; 10 + 1 = 11: a graze
        door()
        walk("discard", ATROCITY, "stat:acc", "cl")
        assert.are.same({ 2, "hit" }, seen_acc[1], chat())
        assert.are.equal(1, Combat.effective_stat("cl", "acc"))
    end)

    it("ST4. RNG: the Corpseleech (RNG 0) shoots 6\" with the Librarian's RNG 8; only a ranged attack", function()
        card_unit("jr", "player1", { 0, 1, 0 }, JONRU)
        card_unit("cl", "player1", { 0, 1, 2 }, LEECH)
        card_unit("en", "player2", { 0, 1, 8 }, RAIDER)
        State.players.player1.discard = { LIB }
        die(19)
        local offered = nil
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                offered = d.context.targets
                State.resolve_decision({ target_id = "en", attack_type = "ranged" })
            end
        end
        door()
        walk("discard", LIB, "stat:rng", "cl")
        assert.is_table(offered, chat())
        for _, t in ipairs(offered) do
            assert.are.equal("ranged", t.attack_type)
        end
        assert.are.equal(9, State.units.en.health, chat())
        assert.are.equal(0, Combat.effective_stat("cl", "rng"))
    end)

    it("ST5. SPD: the Librarian (SPD 4) moves 5.5\" with a Corpseleech's SPD 6", function()
        card_unit("jr", "player1", { 0, 1, 0 }, JONRU)
        card_unit("lb", "player1", { 0, 1, 2 }, LIB)
        State.players.player1.discard = { LEECH }
        local moved = nil
        State._on_pending_decision = function(d)
            if d.type == "action_granted_move" then
                moved = Combat.effective_stat("lb", "spd")
                State.resolve_decision({ destination = { 5.5, 1, 2 } })
            end
        end
        door()
        walk("discard", LEECH, "stat:spd", "lb")
        assert.are.equal(6, moved, chat())
        assert.are.same({ 5.5, 1, 2 }, State.units.lb.position, chat())
        assert.are.equal(4, Combat.effective_stat("lb", "spd"))
    end)

    it("ST6. a modifier still applies on top of the leased stat (ruling 4): +2 POW from a buff", function()
        board({ ATROCITY })
        Spells.arm_activation_effect("damage_and_buff", {
            target_id = "cl",
            buff_stat = "pow_mod",
            buff_value = 2,
            spell_name = "S216 buff",
        })
        die(19)
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal(4, State.units.en.health, chat())
    end)

    it("ST7. DEF and HP are never offered (ruling 2); a null RNG or a 0 RNG is not offered", function()
        local keys = {}
        for _, u in ipairs(APSkills.graft_uses(ATROCITY)) do
            keys[#keys + 1] = u.key
        end
        assert.are.same({ "stat:acc", "stat:pow", "stat:spd" }, keys)
        for _, k in ipairs(keys) do
            assert.is_nil(k:find("def", 1, true))
            assert.is_nil(k:find("hp", 1, true))
        end
    end)
end)

-- =========================================================================
describe("S216 AB -- an ability as the action, a passive on an action, refused kinds", function()
    it("AB1. an AP ability of 1 AP is the action: the Corpseleech Heals an ally 2 with the Shaman's Heal", function()
        board({ SHAMAN })
        State.units.en.position = { 0, 1, 9 } -- not engaged: a skill would provoke the Raider's free hit
        State.units.far.position = { 1.5, 1, 1 }
        State.units.far.health = 3
        local skill_prompt = nil
        State._on_pending_decision = function(d)
            if d.type == "action_granted_ap_skill_target" then
                skill_prompt = d
                State.resolve_decision({ targets = { "far" } })
            end
        end
        door()
        walk("discard", SHAMAN, "skill:Heal", "cl")
        assert.is_table(skill_prompt, chat())
        assert.are.equal(5, State.units.far.health, chat())
        assert.is_false(EffectRegistry.has_skill("cl", "Heal") and true or false, "the skill was lent, not granted")
    end)

    -- S219 (R6): the Speak no Evil guard in APSkills.graft_ally_ok had no test.
    it("AB1b. Speak no Evil on the ally: it cannot take a lent ability as its action; a stat use still can", function()
        board({ SHAMAN })
        State.units.en.position = { 0, 1, 9 }
        State.units.far.position = { 1.5, 1, 1 }
        State.units.far.health = 3
        door()
        local heal = APSkills.graft_use(SHAMAN, "skill:Heal")
        local spd = APSkills.graft_use(SHAMAN, "stat:spd")
        assert.is_true(APSkills.graft_ally_ok("jr", "cl", heal), "fixture: Heal is open without the ban")
        State.current_activation.speak_no_evil = { unit_id = "cl" }
        assert.is_false(APSkills.graft_ally_ok("jr", "cl", heal), "no action abilities under the ban")
        assert.is_true(APSkills.graft_ally_ok("jr", "far", heal), "another ally is not banned")
        assert.is_true(APSkills.graft_ally_ok("jr", "cl", spd), "a stat use is no ability")
    end)

    it("AB2. a passive rides the action: Invigorated 1 gives the Corpseleech +1 POW on its attack", function()
        board({ HYBRID })
        die(19)
        local choose = nil
        State._on_pending_decision = function(d)
            if d.type == "action_granted_ap_choose" then
                choose = d
                State.resolve_decision({ target_id = "en", attack_type = "melee" })
            end
        end
        door()
        walk("discard", HYBRID, "skill:Invigorated", "cl")
        assert.is_table(choose, chat())
        assert.are.equal(1, choose.context.ap_budget)
        assert.are.equal(8, State.units.en.health, "3 + 1 POW: " .. chat())
        assert.is_falsy(EffectRegistry.has_skill("cl", "Invigorated"), "the passive ended with the action")
    end)

    it(
        "AB3. refused kinds: a slot walk (Discharge Spell), a charge (Rushdown), Graft itself are not offered",
        function()
            local function keys(name)
                local out = {}
                for _, u in ipairs(APSkills.graft_uses(name)) do
                    out[#out + 1] = u.key
                end
                return out
            end
            for _, k in ipairs(keys(KARAA .. "")) do
                assert.are_not.equal("skill:Discharge Spell", k)
            end
            for _, k in ipairs(keys(NARTAK)) do
                assert.are_not.equal("skill:Rushdown", k)
            end
            assert.are.same({}, keys(JONRU), "a Seeker card is no unit card for Graft")
            for _, k in ipairs(keys(GRAFTER)) do
                assert.are_not.equal("skill:Graft", k)
            end
            assert.are.same({ "stat:acc", "stat:pow", "stat:rng", "stat:spd" }, keys(GRAFTER))
        end
    )

    it("AB4. a Seeker card or a spell is never a pile entry; the pile reads unit cards only", function()
        State.players.player1.discard = { HEAL, JONRU, ATROCITY, ATROCITY }
        assert.are.same({ ATROCITY }, APSkills.graft_pile_units("player1", "discard"))
    end)
end)

-- =========================================================================
describe("S216 LS -- the lease ends: on close, on a defeat, on a reload", function()
    it("LS1. declined: the lease ends, the card stays banished (the Graft was done)", function()
        board({ ATROCITY })
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision("decline")
            end
        end
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal(3, Combat.effective_stat("cl", "pow_hit"))
        assert.are.same({ ATROCITY }, State.players.player1.banish)
        assert.are.equal("action_choose_action", pending_type(), "back to Jonru's menu")
    end)

    -- S219 (R6): LS2 used to set the ally's health to 0 by hand (no defeat ran); now a real one.
    it("LS2. the ally defeated during its action (a ranged shot while engaged: the retaliation kills it)", function()
        board({ LIB })
        State.units.cl.health = 1
        die(19)
        local seen = {}
        State._on_pending_decision = function(d)
            seen[#seen + 1] = d.type
            if d.type == "action_granted_attack_target" then
                State.resolve_decision({ target_id = "en", attack_type = "ranged" })
            end
        end
        door()
        walk("discard", LIB, "stat:rng", "cl")
        State._on_pending_decision = nil
        decline_necrophage()
        assert.is_nil(State.units.cl, "the Corpseleech fell to the retaliation: " .. chat())
        assert.are.equal(1, count(State.players.player1.discard, LEECH), "a real defeat: its card to the discard")
        assert.are.equal("action_choose_action", pending_type(), "Jonru's menu returns: " .. table.concat(seen, ","))
        assert.are.equal("jr", State.current_activation.unit_id)
        assert.are.equal(1, State.current_activation.ap, "Graft cost 1 AP; the granted action none of Jonru's")
        for _, e in ipairs(State.current_activation.granted_actions) do
            assert.is_true(e.stat_lease == nil or e.lease_done == true, "no lease left open")
        end
    end)

    it("LS3. a reload with the grant open ends the lease and the lent passive, and says the action was lost", function()
        board({ HYBRID })
        State._on_pending_decision = nil
        door()
        walk("discard", HYBRID, "skill:Invigorated", "cl")
        assert.are.equal("action_granted_ap_choose", pending_type())
        assert.truthy(EffectRegistry.has_skill("cl", "Invigorated"), "lent while the action is open")
        -- the reload: the prompt is lost; the record half of the settle
        State.pending_decision = nil
        Flow.settle_logical()
        assert.is_falsy(EffectRegistry.has_skill("cl", "Invigorated"))
        local ga = State.current_activation.granted_actions[1]
        assert.is_true(ga.lease_done)
        assert.is_true(ga.skipped)
        local doors = {}
        for _, row in ipairs(Flow._door_skipped or {}) do
            doors[#doors + 1] = row.door .. "@" .. tostring(row.player_key)
        end
        assert.are.same({ "Graft action@player1" }, doors, "the lost action is announced to its seat")
    end)

    it("LS4. a reload with a stat lease open: the stat is the printed one again", function()
        board({ ATROCITY })
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal("action_granted_attack_target", pending_type())
        assert.are.equal(6, Combat.effective_stat("cl", "pow_hit"), "leased while open")
        State.pending_decision = nil
        Flow.settle_logical()
        assert.are.equal(3, Combat.effective_stat("cl", "pow_hit"))
        assert.are.equal("Graft action", (Flow._door_skipped or {})[1] and Flow._door_skipped[1].door)
    end)

    -- S219 (R6): LS5 used to nil State.current_activation by hand; now the real end of the activation, with the
    -- action still open, for a lent passive (a grant in the saved unit.skills) and a stat lease.
    it("LS5. the activation ends with the action open: the lent passive and the lease go with it", function()
        board({ HYBRID })
        State._on_pending_decision = nil
        door()
        walk("discard", HYBRID, "skill:Invigorated", "cl")
        assert.are.equal("action_granted_ap_choose", pending_type())
        assert.truthy(EffectRegistry.has_skill("cl", "Invigorated"), "lent while the action is open")
        State.pending_decision = nil
        Actions.end_activation()
        assert.is_nil(State.current_activation)
        assert.is_falsy(EffectRegistry.has_skill("cl", "Invigorated"), "the activation's end takes the passive back")
        -- the ally's own next activation: the printed POW, no passive
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.units.cl.exhausted = false
        Actions.begin_activation("cl")
        assert.are.equal(3, Combat.effective_stat("cl", "pow_hit"))
        assert.is_falsy(EffectRegistry.has_skill("cl", "Invigorated"))
    end)
end)

-- =========================================================================
describe("S216 SEAM -- Graft's banish is a banish (ruling 6)", function()
    it("SM1. a Collector grafted from the discard pays its owner Echoing 2", function()
        board({ COLLECTOR })
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision("decline")
            end
        end
        door()
        walk("discard", COLLECTOR, "stat:pow", "cl")
        assert.are.equal(7, State.players.player1.echo, chat())
        assert.are.equal(1, count(State.players.player1.banish, COLLECTOR))
    end)

    it("SM2. the game log names the banish and the Graft", function()
        board({ ATROCITY })
        State._on_pending_decision = function(d)
            if d.type == "action_granted_attack_target" then
                State.resolve_decision("decline")
            end
        end
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        local text = table.concat(GameLog.lines(30), "\n")
        assert.truthy(text:find("[Graft]", 1, true), text)
        assert.truthy(text:find("Preserved Atrocity", 1, true), text)
    end)
end)

-- =========================================================================
describe("S216 BOT -- the Normal bot grafts with a plan and answers every prompt", function()
    local function bot_seat()
        State.bot_players = { player1 = true }
        Bot._levels = {}
        Bot.set_level("player1", "normal")
    end

    ---Answer every player1 prompt with the bot's first untried answer (its `before` run first, as the loop does).
    local function drive(max)
        local seen = {}
        for _ = 1, max or 20 do
            local d = State.pending_decision
            if not d or d.player_key ~= "player1" or d.type == "action_choose_action" and #seen > 0 then
                break
            end
            seen[#seen + 1] = d.type
            local pick = nil
            for _, a in ipairs(Bot.decision_answers(d)) do
                if not a.tried then
                    pick = a
                    break
                end
            end
            assert.is_table(pick, "the bot has an answer to " .. d.type)
            if type(pick.before) == "function" then
                pick.before()
            end
            local v = pick.value
            if v == Bot.NIL then
                v = nil
            end
            State.resolve_decision(v)
        end
        return seen
    end

    local function menu_head()
        local d = State.pending_decision
        for _, a in ipairs(Bot.decision_answers(d)) do
            if not a.tried then
                return a
            end
        end
        return nil
    end

    local function start(uid)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        Engagement.update()
        Phases._action_activate("player1", uid or "jr")
        decline_necrophage()
        assert.are.equal("action_choose_action", pending_type())
    end

    it("B1. Jonru (no attack of his own) grafts the Atrocity's POW onto the engaged Corpseleech, which hits", function()
        bot_seat()
        board({ ATROCITY })
        die(19)
        start()
        local head = menu_head()
        assert.are.equal("skill", head.value.action)
        assert.are.equal("Graft", head.value.skill_name)
        local seen = drive()
        assert.are.same({ ATROCITY }, State.players.player1.banish, table.concat(seen, ","))
        assert.are.equal(6, State.units.en.health, table.concat(seen, ",") .. "\n" .. chat())
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("B2. the plan: a discard card first; a hand card only when it cannot be afforded", function()
        board({}, { ATROCITY })
        State.players.player1.echo = 20
        assert.is_nil(Bot.graft_plan("jr", "player1"), "an affordable hand card is kept for its deploy")
        State.players.player1.echo = 2
        local p = Bot.graft_plan("jr", "player1")
        assert.are.same({ "hand", ATROCITY, "stat:pow", "cl" }, { p.pile, p.card, p.use, p.ally })
        State.players.player1.discard = { ATROCITY }
        p = Bot.graft_plan("jr", "player1")
        assert.are.equal("discard", p.pile)
    end)

    it("B3. no gain, no Graft: a card weaker than the ally is never planned, and the menu does not offer it", function()
        bot_seat()
        board({ LEECH })
        State.units.cl.stats.acc = 3
        assert.is_nil(Bot.graft_plan("jr", "player1"), "the Corpseleech card's POW 3/1 equals the ally's own")
        start()
        for _, a in ipairs(Bot.decision_answers(State.pending_decision)) do
            assert.are_not.equal("Graft", a.value and a.value.skill_name)
        end
    end)

    it("B4. RNG: an ally with nothing to attack takes the Librarian's Range and shoots", function()
        bot_seat()
        card_unit("jr", "player1", { 0, 1, 0 }, JONRU)
        card_unit("cl", "player1", { 0, 1, 2 }, LEECH)
        card_unit("en", "player2", { 0, 1, 8 }, RAIDER)
        State.players.player1.discard = { LIB }
        die(19)
        local p = Bot.graft_plan("jr", "player1")
        assert.are.same({ "discard", LIB, "stat:rng", "cl" }, { p.pile, p.card, p.use, p.ally })
        start()
        drive()
        assert.are.equal(9, State.units.en.health, chat())
    end)

    it("B5. the role tag and the skill kind", function()
        assert.are.equal("graft", Bot.SKILL_KINDS["Graft"])
        assert.are.equal("commander", Bot._PP.SKILL_TAGS["Graft"])
    end)
end)

-- =========================================================================
describe("S216 AV -- the agent view", function()
    it("AV1. the Graft row names the unit cards it could banish now, per pile", function()
        board({ ATROCITY, HEAL }, { LIB })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        Phases._action_activate("player1", "jr")
        decline_necrophage()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", decision = State.pending_decision }) or {}) do
            if o.kind == "skill" and o.skill == "Graft" then
                row = o
            end
        end
        assert.is_table(row, "a Graft row")
        local t = tostring(row.text)
        assert.truthy(t:find("can graft now (hand: Epitaph Librarian; discard: Preserved Atrocity)", 1, true), t)
    end)
end)

-- =========================================================================
-- Playtest fix round (2026-12-09, the hand-played Mad Jonru game).
describe("S216 PT -- playtest fixes", function()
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

    it("PT-A. Essence Binder's echo has a chat line and a log line naming the ability, after the kill", function()
        card_unit("gf", "player1", { 0, 1, 0 }, GRAFTER)
        card_unit("v", "player2", { 0, 1, 1.5 }, RAIDER, 1)
        activate("gf")
        State.players.player1.echo = 5
        die(20)
        Actions.perform_attack("gf", "v", "melee", function() end)
        assert.is_nil(State.units.v, "the fixture's defeat landed: " .. chat())
        assert.are.equal(7, State.players.player1.echo, "Essence Binder 2")
        local line = nil
        for _, s in ipairs(said) do
            if s:find("Essence Binder", 1, true) then
                line = s
            end
        end
        assert.is_string(line, chat())
        assert.truthy(line:find("Chimer Fleshgrafter", 1, true), line)
        assert.truthy(line:find(RAIDER, 1, true), line)
        assert.truthy(line:find("gains 2 echo", 1, true), line)
        local log = table.concat(GameLog.lines(30), "\n")
        assert.truthy(log:find("Essence Binder: Chimer Fleshgrafter -- Red gains 2 Echo", 1, true), log)
    end)

    it("PT-C. Graft never offers a passive that cannot act on the ally's action; one that can stays", function()
        local function keys(name)
            local out = {}
            for _, u in ipairs(APSkills.graft_uses(name)) do
                out[u.key] = true
            end
            return out
        end
        assert.is_nil(keys(GRAFTER)["skill:Essence Binder"], "during this unit's activation")
        assert.is_nil(keys(LEECH)["skill:Mind Drain"], "an enemy's activation")
        assert.is_nil(keys(ATROCITY)["skill:Drained"], "deployment only")
        assert.is_true(keys(HYBRID)["skill:Invigorated"], "a stat passive acts on the action")
        assert.is_true(keys(GRAFTER)["stat:pow"], "the stats stay")
        for name in pairs(APSkills.GRAFT_INERT_PASSIVES) do
            assert.is_table(SKILL_DB[name], "a real skill name: " .. name)
            assert.is_nil(APSkills.DEFINITIONS[name], "an AP ability is the action, never inert: " .. name)
        end
    end)

    -- Review fix round (REV76 item 5): the census pinned whole -- a name dropped or added goes red.
    it("PT-C2. the inert passives are exactly the census; Dash is not offered, Spell Strike still is", function()
        local names = {}
        for name, v in pairs(APSkills.GRAFT_INERT_PASSIVES) do
            assert.is_true(v, name)
            names[#names + 1] = name
        end
        table.sort(names)
        assert.are.same({
            "Bestow Regeneration",
            "Command Beast",
            "Dash",
            "Decaying",
            "Dire",
            "Drained",
            "Draining Presence",
            "Empower Spell",
            "Essence Binder",
            "Frenzied",
            "Mind Drain",
            "Necrophage",
            "Noxious Fumes",
            "Rally",
            "Reclaim Spell",
            "Regeneration",
            "Single Minded",
            "Stance",
            "Syphon",
            "Undertaker",
            "Unleash",
            "Witchcraft",
        }, names)
        local function keys(name)
            local out = {}
            for _, u in ipairs(APSkills.graft_uses(name)) do
                out[u.key] = u.kind
            end
            return out
        end
        assert.is_nil(keys(RAIDER)["skill:Dash"], "Dash: during this unit's activation")
        -- passives that act on the ally's action stay offered
        assert.are.equal("passive", keys("Conclave Artillerist")["skill:Spell Strike"], "Spell Strike")
        assert.are.equal("passive", keys("Anga Ravager")["skill:Relentless"], "Relentless")
        assert.are.equal("passive", keys(COLLECTOR)["skill:Echoing"], "Echoing")
        assert.are.equal("passive", keys(HYBRID)["skill:Invigorated"], "Invigorated")
    end)

    it(
        "PT-D. two wounded allies: Salvage the Flesh's pick resolves at the banish, before the granted action",
        function()
            board({ ATROCITY })
            State.players.player1.legacy_card = "Malwat Cauldron"
            EffectRegistry.register_legacy("player1", "Malwat Cauldron")
            State.units.jr.health = 10
            State.units.cl.health = 3
            door()
            walk("discard", ATROCITY, "stat:pow", "cl")
            assert.are.equal("ability_choice", pending_type(), chat())
            assert.are.equal("Salvage the Flesh", State.pending_decision.context.source)
            assert.are.same({ ATROCITY }, State.players.player1.banish)
            local graft_at, salvage_at = nil, nil
            for i, s in ipairs(said) do
                if s:find("[Graft]", 1, true) and not graft_at then
                    graft_at = i
                end
            end
            State.resolve_decision({ key = "cl" })
            assert.are.equal(5, State.units.cl.health, "the heal landed before the action")
            for i, s in ipairs(said) do
                if s:find("Salvage the Flesh", 1, true) and not salvage_at then
                    salvage_at = i
                end
            end
            assert.is_true(graft_at ~= nil and salvage_at ~= nil and graft_at < salvage_at, chat())
            assert.are.equal("action_granted_attack_target", pending_type(), chat())
            State.resolve_decision("decline")
            assert.are.equal("action_choose_action", pending_type(), "back to Jonru's menu: " .. chat())
        end
    )

    -- Review fix (REV76 item 2): the grant entry was written only once the Salvage pick resolved, so a reload AT the
    -- pick had no open Graft entry and Flow's sweep said nothing about the lost action.
    it(
        "PT-D3. a reload at Salvage the Flesh's pick: the default heal lands, the lost Graft action is said once",
        function()
            local store, n = {}, 0
            local function deep(v)
                if type(v) ~= "table" then
                    return v
                end
                local out = {}
                for k, x in pairs(v) do
                    out[k] = deep(x)
                end
                return out
            end
            stub(_G.JSON, "encode", function(v)
                n = n + 1
                store["S216#" .. n] = deep(v)
                return "S216#" .. n
            end)
            stub(_G.JSON, "decode", function(key)
                return store[key] and deep(store[key]) or nil
            end)
            board({ ATROCITY })
            State.players.player1.legacy_card = "Malwat Cauldron"
            EffectRegistry.register_legacy("player1", "Malwat Cauldron")
            State.units.jr.health = 10
            State.units.cl.health = 3
            door()
            walk("discard", ATROCITY, "stat:pow", "cl")
            assert.are.equal("ability_choice", pending_type(), chat())
            assert.are.equal("Salvage the Flesh", State.pending_decision.context.source)
            local default = State.pending_decision.context.default
            local before = State.units[default].health
            local saved = onSave()
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State.init()
            said = {}
            onLoad(saved)
            assert.are.equal(before + 2, State.units[default].health, "the pick's default heal: " .. chat())
            local lost = 0
            for _, s in ipairs(said) do
                if s:find("Graft action", 1, true) then
                    lost = lost + 1
                    assert.truthy(s:find("Reloaded: Red's Graft action grant was abandoned.", 1, true), s)
                end
            end
            assert.are.equal(1, lost, "the lost action is said once: " .. chat())
            assert.are_not.equal("action_granted_attack_target", pending_type(), "no granted action after the reload")
            assert.are.equal(3, Combat.effective_stat("cl", "pow_hit"), "no POW lease left on the ally")
        end
    )

    -- Review (REV76 "D inline"): the Salvage pick answered inline (an auto-resolver) -- salvage_then runs the grant
    -- at once.
    it("PT-D4. Salvage's pick answered inline (auto-resolver): the granted action still follows", function()
        board({ ATROCITY })
        State.players.player1.legacy_card = "Malwat Cauldron"
        EffectRegistry.register_legacy("player1", "Malwat Cauldron")
        State.units.jr.health = 10
        State.units.cl.health = 3
        door()
        -- walk up to the ally pick by hand, then let the auto-resolver answer the Salvage pick inline
        assert.are.equal("action_select_spell_slot_mode", pending_type(), chat())
        State.resolve_decision({ card_name = "discard" })
        State.resolve_decision({ card_name = ATROCITY })
        State.resolve_decision({ card_name = "stat:pow" })
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if d.type == "ability_choice" then
                return { key = "cl" }
            end
            State._decision_auto_resolver = nil
            return nil
        end
        local ok, err = pcall(State.resolve_decision, { target_id = "cl" })
        assert(ok, err)
        assert.are.equal(5, State.units.cl.health, chat())
        assert.are.equal("ability_choice", seen[1])
        assert.are.equal("action_granted_attack_target", seen[2], table.concat(seen, ",") .. " | " .. chat())
    end)

    it("PT-D2. one wounded ally: healed at once, then the granted action (unchanged)", function()
        board({ ATROCITY })
        State.players.player1.legacy_card = "Malwat Cauldron"
        EffectRegistry.register_legacy("player1", "Malwat Cauldron")
        State.units.cl.health = 3
        door()
        walk("discard", ATROCITY, "stat:pow", "cl")
        assert.are.equal(5, State.units.cl.health)
        assert.are.equal("action_granted_attack_target", pending_type(), chat())
    end)
end)
