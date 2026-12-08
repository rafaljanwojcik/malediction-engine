-- S78 F1 (D-3 batch 4 fix round): the review findings on the twelve pack
-- spells, each with an example that goes red when its fix is reverted.
--
--   F-1  Liastrum Transmuter + Liastrum Decimation (ruling LD-c): the door
--        that prices before the walk charges for the X actually chosen.
--   F-2  Landshift redraws the husk claim halos after the re-lock.
--   F-3  Soul Mimicry vs Great Shield's in-place Shield Wall bump.
--   F-4  Bridge.move_card_from_discard_to_hand (moved out of pack_spells_b).
--   G-x  the cover gaps the revC mutation log named.
--
-- Every fixture unit is built from its REAL CARD_DB row.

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.soul_mimicry")
require("effects.convoke")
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

local LD = "Liastrum Decimation"
local RAIDER = "Boneclaw Raider" -- elite, 12 HP
local ACCUM = "Liastrum Accumulator" -- basic, Spell Focus 1 + Catalyst 2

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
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
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local unit = State.units[uid]
    State.activation_order = {
        last_player = (unit.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Actions.begin_activation(uid)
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

local function has_value(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local lines
local real = {}

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    lines = {}
    real.print = _G.printToAll
    real.prompt_action = Phases._prompt_action
    Phases._prompt_action = function() end
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = real.print
    Phases._prompt_action = real.prompt_action
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
-- F-1: Liastrum Transmuter + Liastrum Decimation (ruling LD-c)
-- =========================================================================
describe("S78 F1 -- F-1: the Transmuter charges for the X chosen (LD-c)", function()
    ---Red's active "c" at the origin, Blue's "e" (the LD target) 10" east and
    ---"dead" (the unit the trigger says Red defeated) far off. LD in hand.
    local function transmute(echo, with_accum)
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        if with_accum then
            card_unit("acc", "player1", { 7, 1, 0 }, ACCUM)
        end
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        card_unit("dead", "player2", { -20, 1, -20 }, RAIDER)
        Engagement.update()
        activate("c")
        State.players.player1.echo = echo
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, LD)
        Events.fire("on_unit_defeated", { unit_id = "dead", owner = "player2", killer_owner = "player1" })
    end

    ---Pick LD at the Transmuter prompt, then the enemy.
    local function pick_ld()
        assert.are.equal("liastrum_transmuter", pending_type())
        assert.is_true(has_value(State.pending_decision.context.playable, LD), "fixture: LD offered")
        State.resolve_decision({ card_name = LD })
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ targets = { "e" } })
        assert.are.equal("action_select_spell_slot_number", pending_type())
    end

    it("F1-0. an LD in hand no longer blanks the scan: LD and the swift behind it are both offered", function()
        table.insert(State.players.player1.hand, "Enforce Balance")
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        State.players.player2.hand = { "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames", "Twin Flames" }
        transmute(10)
        -- catches: math.max(echo, CARD_DB "X", ...) threw inside find_playable's
        -- one pcall -- nothing offered at all
        assert.are.equal("liastrum_transmuter", pending_type())
        local playable = State.pending_decision.context.playable
        assert.is_true(has_value(playable, LD))
        assert.is_true(has_value(playable, "Enforce Balance"))
    end)

    it("F1-1. echo 3: the X slot runs to the DISCOUNTED maximum, 1..5", function()
        transmute(3)
        pick_ld()
        -- catches: the X slot max priced at full cost (1..3)
        assert.are.same({ 1, 2, 3, 4, 5 }, option_values())
    end)

    it("F1-2. echo 10, X = 4: charged 4 - 2 = 2, deals 4", function()
        transmute(10)
        pick_ld()
        State.resolve_decision({ card_name = 4 })
        -- catches (LD-c): the door priced X = 1 before the walk -> 0 charged
        assert.are.equal(8, State.players.player1.echo)
        assert.are.equal(8, State.units.e.health)
        assert.is_true(has_value(State.players.player1.discard, LD))
    end)

    it("F1-3. echo 3, X = 5 (the top of the discounted range): charged 3, deals 5", function()
        transmute(3)
        pick_ld()
        State.resolve_decision({ card_name = 5 })
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(7, State.units.e.health)
    end)

    it("F1-4. X = 2: the -2 floors the price at 0", function()
        transmute(10)
        pick_ld()
        State.resolve_decision({ card_name = 2 })
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(10, State.units.e.health)
    end)

    it("F1-5. the Catalyst is offered on the discounted price OF THE CHOSEN X", function()
        transmute(10, true)
        pick_ld()
        State.resolve_decision({ card_name = 6 })
        -- catches: offer_catalyst quoted the pre-walk X = 1 price (0 -> no offer)
        assert.are.equal("catalyst", pending_type())
        assert.are.equal(4, State.pending_decision.context.cost)
        State.resolve_decision({ exhaust = false })
        assert.are.equal(6, State.players.player1.echo)
        assert.are.equal(4, State.units.e.health, "X = 6 deals 8")
    end)

    it("F1-6. no legal X: the choice is refused BEFORE the once-per-activation use is spent", function()
        transmute(10)
        local saved = PackSpellsA.ld_max_x
        PackSpellsA.ld_max_x = function()
            return 0
        end
        local ok, err = pcall(function()
            State.resolve_decision({ card_name = LD })
        end)
        PackSpellsA.ld_max_x = saved
        assert.is_true(ok, tostring(err))
        -- catches: _liastrum_used set before the X range was checked
        assert.is_nil(State.current_activation._liastrum_used)
        assert.are_not.equal("action_select_spell_slot_number", pending_type())
        assert.are.equal(10, State.players.player1.echo)
        assert.is_true(has_value(State.players.player1.hand, LD))
    end)

    it("F1-7. ld_max_x with a discount: echo 3, discount 2 -> 5; the free flag is untouched", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        activate("c")
        State.players.player1.echo = 3
        State.current_activation._free_next_spell = "player1"
        assert.are.equal(5, PackSpellsA.ld_max_x("player1", 2))
        assert.are.equal(3, PackSpellsA.ld_max_x("player1"))
        assert.are.equal("player1", State.current_activation._free_next_spell)
    end)
end)

-- =========================================================================
-- F-2: Landshift redraws the husk claim halos
-- =========================================================================

---Red "u1" declares the round's first activation (initiative player1);
---husks h1 at the origin and h2 far off.
local function ls_board()
    card_unit("u1", "player1", { -10, 1, -10 }, RAIDER)
    card_unit("u2", "player2", { 10, 1, 10 }, RAIDER)
    State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
    State.add_test_husk({ husk_id = "h2", position = { 0, 1, 12 } })
    State.initiative = "player1"
    State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
end

local function give(pk, card, echo)
    table.insert(State.players[pk].hand, card)
    State.players[pk].echo = echo or 10
end

local function declare(uid)
    local got = "not delivered"
    Actions.begin_activation(uid, function(r)
        got = r
    end)
    return function()
        return got
    end
end

describe("S78 F1 -- F-2: Landshift redraws the husk claim halos", function()
    it("F2-1. the halos are redrawn once the moved husk is re-locked", function()
        ls_board()
        State.husks.h1.guid = "husk_obj"
        local calls = {}
        local obj = {
            setLock = function(v)
                table.insert(calls, "lock:" .. tostring(v))
            end,
            setPositionSmooth = function()
                table.insert(calls, "move")
            end,
            getBoundsNormalized = function()
                return { size = { x = 0.8, y = 0.1, z = 0.8 } }
            end,
        }
        local real_get = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g)
            if g == "husk_obj" then
                return obj
            end
            return real_get and real_get(g) or nil
        end
        local real_refresh = Placement._refresh_contested_halos
        Placement._refresh_contested_halos = function()
            table.insert(calls, "halos")
        end
        give("player2", "Landshift")
        declare("u1")
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 2, 1, 2 } } })
        Placement._refresh_contested_halos = real_refresh
        _G.getObjectFromGUID = real_get
        assert.are.same({ 2, 1, 2 }, State.husks.h1.position, "fixture: the husk moved")
        -- catches (F-2): no halo redraw after a Landshift
        assert.are.same({ "lock:false", "move", "lock:true", "halos" }, calls)
    end)
end)

-- =========================================================================
-- F-3: Soul Mimicry vs Great Shield's in-place Shield Wall bump
-- =========================================================================
describe("S78 F1 -- F-3: Soul Mimicry keeps the Great Shield's +1 the Shield's", function()
    local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1 (printed)
    local SHAMAN = "Spirit Shaman" -- Battle Cry 1, Heal 2

    local function sw_record(uid)
        for _, s in ipairs(State.units[uid].skills or {}) do
            if type(s) == "table" and s.name == "Shield Wall" and not s.granted_by then
                return s
            end
        end
        return nil
    end

    ---Red: Knight "kn" (Great Shield equipped: printed Shield Wall 1 -> 2) and
    ---Shaman "sh" 2" away; the Shaman is active and casts on the Knight.
    local function mimic()
        card_unit("kn", "player1", { 0, 1, 0 }, KNIGHT)
        card_unit("sh", "player1", { 2, 1, 0 }, SHAMAN)
        card_unit("en", "player2", { 12, 1, 12 }, RAIDER)
        Engagement.update()
        assert.is_true(EffectRegistry.equip_attachment("kn", "Great Shield", nil, { reason = "play" }))
        assert.are.equal(2, EffectRegistry.has_skill("kn", "Shield Wall"), "fixture: the bump")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        assert.is_true(Actions.begin_activation("sh").valid)
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 10
        local r = Spells.play_spell("player1", "Soul Mimicry", { "kn", "sh" })
        assert.is_true(r.valid, tostring(r.reason))
    end

    it("F3-1. during the mimicry the Shield's own Shield Wall 1 stays (the item's skill, SM-b)", function()
        mimic()
        -- catches (F-3): the bumped printed entry stashed whole -> no Shield Wall
        assert.are.equal(1, EffectRegistry.has_skill("kn", "Shield Wall"))
        assert.is_false(EffectRegistry.has_skill("kn", "Protection"), "the printed skills are suppressed")
        assert.are.equal(2, EffectRegistry.has_skill("kn", "Heal"))
    end)

    it("F3-2. Shield still equipped at the end: Shield Wall 2 again, marked, one copy", function()
        mimic()
        Actions.end_activation()
        assert.are.equal(2, EffectRegistry.has_skill("kn", "Shield Wall"))
        local rec = sw_record("kn")
        assert.is_table(rec)
        assert.are.equal(2, rec.level)
        assert.is_true(rec.great_shield_bumped == true)
        local n = 0
        for _, s in ipairs(State.units.kn.skills) do
            if type(s) == "table" and s.name == "Shield Wall" then
                n = n + 1
            end
        end
        -- catches: the stand-in grant left beside the re-bumped printed entry
        assert.are.equal(1, n)
        -- and a later unequip lowers it back to the printed 1
        EffectRegistry.unequip_attachment("kn", "Great Shield")
        assert.are.equal(1, EffectRegistry.has_skill("kn", "Shield Wall"))
    end)

    it("F3-3. Shield unequipped mid-mimicry: the restore brings back the PRINTED Shield Wall 1, no leak", function()
        mimic()
        EffectRegistry.unequip_attachment("kn", "Great Shield")
        assert.is_false(EffectRegistry.has_skill("kn", "Shield Wall"), "the Shield's skill left with it")
        Actions.end_activation()
        -- catches (F-3): Shield Wall 2 leaked permanently
        assert.are.equal(1, EffectRegistry.has_skill("kn", "Shield Wall"))
        local rec = sw_record("kn")
        assert.are.equal(1, rec.level)
        assert.is_nil(rec.great_shield_bumped)
    end)
end)

-- =========================================================================
-- F-4: Bridge.move_card_from_discard_to_hand
-- =========================================================================
describe("S78 F1 -- F-4: Bridge.move_card_from_discard_to_hand", function()
    local HAND_POS = {
        player1 = { x = 0, y = 1, z = -28 },
        player2 = { x = 0, y = 1, z = 28 },
    }
    local world
    local real_get, real_all

    before_each(function()
        world = {}
        real_get = _G.getObjectFromGUID
        real_all = _G.getAllObjects
        local zones = {}
        for pk, pos in pairs(HAND_POS) do
            zones[Bridge._hand_zone_guids[pk]] = _tts_mock.make_object({
                guid = Bridge._hand_zone_guids[pk],
                getPosition = function()
                    return pos
                end,
            })
        end
        _G.getObjectFromGUID = function(g)
            return zones[g]
        end
        _G.getAllObjects = function()
            return world
        end
    end)

    after_each(function()
        _G.getObjectFromGUID = real_get
        _G.getAllObjects = real_all
    end)

    ---A loose Card on `pk`'s discard pile; `moves` records where it is sent.
    local function pile_card(pk, guid, opts)
        local anchor = Bridge.pile_anchor(pk, "discard")
        local moves = {}
        local card = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            _card_id = opts.card_id,
            getPosition = function()
                return { x = anchor[1], y = anchor[2], z = anchor[3] }
            end,
            getName = function()
                return opts.name or ""
            end,
            setPositionSmooth = function(p)
                table.insert(moves, p)
            end,
        })
        table.insert(world, card)
        return card, moves
    end

    ---A merged pile (a Deck) on `pk`'s discard; the take spy hands its callback
    ---a fresh card whose moves are recorded.
    local function pile_deck(pk, rows)
        local anchor = Bridge.pile_anchor(pk, "discard")
        local takes, moves = {}, {}
        local deck = _tts_mock.make_object({
            guid = "pile_deck_" .. pk,
            type = "Deck",
            _contained_objects = rows,
            getPosition = function()
                return { x = anchor[1], y = anchor[2], z = anchor[3] }
            end,
            takeObject = function(args)
                table.insert(takes, args)
                local taken = _tts_mock.make_object({
                    guid = args.guid or "?",
                    setPositionSmooth = function(p)
                        table.insert(moves, p)
                    end,
                })
                if args.callback_function then
                    args.callback_function(taken)
                end
                return taken
            end,
        })
        table.insert(world, deck)
        return takes, moves
    end

    local function landed_in(moves, pk)
        local p = moves[#moves]
        return p ~= nil and p.x == HAND_POS[pk].x and p.z == HAND_POS[pk].z
    end

    it("F4-1. a loose Card named by CardID (an empty name, the relic case) lands in the hand", function()
        local _, moves = pile_card("player1", "gs1", { card_id = 3100 })
        -- catches: the CardID mapping dropped (an empty name never matches)
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", "Great Shield"))
        assert.is_true(landed_in(moves, "player1"))
        assert.are.equal("player1", Bridge._card_owners.gs1)
    end)

    it("F4-2. a loose Card with no CardID is named by its Nickname", function()
        local _, moves = pile_card("player1", "b1", { name = "Barter" })
        -- catches: the getName / getNickname fallback dropped
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", "Barter"))
        assert.is_true(landed_in(moves, "player1"))
    end)

    it("F4-3. player2's card goes to player2's hand, from player2's pile", function()
        pile_card("player1", "p1b", { name = "Barter" })
        local _, moves2 = pile_card("player2", "p2b", { name = "Barter" })
        assert.is_true(Bridge.move_card_from_discard_to_hand("player2", "Barter"))
        -- catches: the wrong seat's hand zone (or the wrong seat's pile)
        assert.is_true(landed_in(moves2, "player2"))
        assert.are.equal("player2", Bridge._card_owners.p2b)
        assert.is_nil(Bridge._card_owners.p1b)
    end)

    it("F4-4. a merged pile: the matching row is taken BY ITS GUID and placed in the hand", function()
        local takes, moves = pile_deck("player2", {
            { GUID = "r1", CardID = 3100 },
            { GUID = "r2", Nickname = "Barter" },
            { GUID = "r3", Nickname = "Healing Light" },
        })
        -- catches: the Deck branch removed (false), or a take by index 0
        assert.is_true(Bridge.move_card_from_discard_to_hand("player2", "Healing Light"))
        assert.are.equal(1, #takes)
        assert.are.equal("r3", takes[1].guid)
        assert.is_nil(takes[1].index)
        assert.is_true(landed_in(moves, "player2"))
        assert.are.equal("player2", Bridge._card_owners.r3)
    end)

    it("F4-5. a merged pile row named by CardID (no Nickname)", function()
        local takes = pile_deck("player1", {
            { GUID = "r2", Nickname = "Barter" },
            { GUID = "r1", CardID = 3100 },
        })
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", "Great Shield"))
        assert.are.equal("r1", takes[1].guid)
    end)

    it("F4-6. `guid` picks one copy of two", function()
        local takes = pile_deck("player1", {
            { GUID = "b1", Nickname = "Barter" },
            { GUID = "b2", Nickname = "Barter" },
        })
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", "Barter", "b2"))
        assert.are.equal("b2", takes[1].guid)
    end)

    it("F4-7. a pile without the card: false; an empty pile: nil; never throws", function()
        assert.is_nil(Bridge.move_card_from_discard_to_hand("player1", "Barter"))
        pile_card("player1", "x1", { name = "Healing Light" })
        assert.is_false(Bridge.move_card_from_discard_to_hand("player1", "Barter"))
        assert.is_false(Bridge.move_card_from_discard_to_hand(nil, "Barter"))
        _G.getAllObjects = function()
            error("boom")
        end
        assert.is_nil(Bridge.move_card_from_discard_to_hand("player1", "Barter"))
    end)

    it("F4-8. Salvage's wrapper delegates to the bridge mover", function()
        local seen = nil
        local saved = Bridge.move_card_from_discard_to_hand
        Bridge.move_card_from_discard_to_hand = function(pk, name)
            seen = { pk, name }
            return true
        end
        local r = PackSpellsB._move_discard_card_to_hand("player2", "Barter")
        Bridge.move_card_from_discard_to_hand = saved
        assert.is_true(r)
        assert.are.same({ "player2", "Barter" }, seen)
    end)
end)

-- =========================================================================
-- G-1 .. G-7: the cover gaps the revC mutation log named
-- =========================================================================
local CROSSBOW = "Citadel Crossbowman" -- basic unit, 3
local HEAL = "Healing Light" -- basic channel, 2
local BARTER = "Barter" -- basic channel, 1
local HA = "Horrific Archery"

---Red's caster "c" (a Crossbowman, activated), Blue's "e" (a Raider).
local function pack_board()
    card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
    card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Actions.begin_activation("c")
end

local function cast(name, targets, echo)
    table.insert(State.players.player1.hand, name)
    State.players.player1.echo = echo or 20
    local box = {}
    Spells.play_spell("player1", name, targets or {}, function(r)
        box.result = r
    end)
    return box
end

---Displace the pending decision with an unrelated raise (the clobber the
---refuse_on_clobber raisers opt into).
local function clobber()
    State.set_pending_decision({
        type = "spec_clobber",
        player_key = "player1",
        context = {},
        callback = function() end,
    })
end

local function count_in(list, card)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == card then
            n = n + 1
        end
    end
    return n
end

local function deck_of(n)
    local out = {}
    for _ = 1, n do
        table.insert(out, HEAL)
    end
    return out
end

describe("S78 F1 -- G-1: Salvage's mill mirror", function()
    it("G1-1. the mill is mirrored off the CASTER's deck, each card to the DISCARD", function()
        pack_board()
        State.players.player1.deck = { HEAL, BARTER, CROSSBOW }
        local seen = nil
        local saved = Phases.mirror_deck_takes_no_shuffle
        Phases.mirror_deck_takes_no_shuffle = function(pk, takes, cb)
            seen = { pk = pk, takes = takes }
            cb({ { ok = true }, { ok = true } })
        end
        cast("Salvage")
        Phases.mirror_deck_takes_no_shuffle = saved
        assert.is_table(seen, "fixture: the mirror ran")
        -- catches (B51): the mirror run against the opponent's deck
        assert.are.equal("player1", seen.pk)
        assert.are.equal(2, #seen.takes)
        assert.are.same({ name = HEAL, dest = "discard" }, seen.takes[1])
        -- catches (B46): the milled card mirrored into the hand
        assert.are.same({ name = BARTER, dest = "discard" }, seen.takes[2])
    end)
end)

describe("S78 F1 -- G-2: Horrific Archery on an ally", function()
    it("G2-1. the picker offers an ALLY, and the ally takes 2 and gets +6 RNG", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 3, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        Engagement.update()
        activate("c")
        table.insert(State.players.player1.hand, HA)
        State.players.player1.echo = 10
        Phases._action_spell("player1", HA, {})
        assert.are.equal("action_select_spell_target", pending_type())
        local ids = {}
        for _, t in ipairs(State.pending_decision.context.valid_targets or {}) do
            ids[t.unit_id] = true
        end
        -- catches (A44): the def narrowed to enemies
        assert.is_true(ids.a == true, "an ally is a legal answer")
        State.resolve_decision({ targets = { "a" } })
        assert.are.equal(10, State.units.a.health)
        assert.are.equal(6, Combat.effective_stat("a", "rng"))
    end)
end)

describe("S78 F1 -- G-3: the on_refused / refuse_on_clobber routes", function()
    it("G3-1. Salvage: a displaced pick still settles the cast (nothing returned)", function()
        pack_board()
        State.players.player1.deck = {}
        State.players.player1.discard = { BARTER }
        local box = cast("Salvage")
        assert.are.equal("salvage_pick", pending_type())
        clobber()
        -- catches (B34 refuse_on_clobber off, B35 on_refused not finishing)
        assert.is_table(box.result, "the cast settled")
        assert.is_true(box.result.valid)
        assert.are.equal(0, count_in(State.players.player1.hand, BARTER))
    end)

    it("G3-2. Demand Confession's discard pick displaced: the first listed is still discarded", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { CROSSBOW, BARTER }
        cast("Demand Confession")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("demand_confession_discard", pending_type(), "fixture: no cost-2 card, two names")
        clobber()
        -- catches (B65): the refusal discarding nothing
        assert.are.same({ CROSSBOW }, State.players.player2.hand)
        assert.are.equal(1, count_in(State.players.player2.discard, BARTER))
    end)

    it("G3-3. Demand Confession's answer displaced: counts as a refusal to reveal -- the caster looks", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("demand_confession_answer", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
        clobber()
        -- catches (B72): the refusal ending the spell with no look
        assert.are.same({}, State.players.player2.hand)
        assert.are.equal(1, count_in(State.players.player2.discard, HEAL))
    end)

    it("G3-4. Triumvirate Liturgy's refresh pick displaced: the first listed is still refreshed", function()
        pack_board()
        card_unit("a", "player1", { 2, 1, 0 }, CROSSBOW)
        State.units.a.exhausted = true
        State.players.player2.deck = deck_of(3)
        cast("Triumvirate Liturgy", { "draw" })
        assert.are.equal("triumvirate_refresh", pending_type())
        clobber()
        -- catches (B91): the refusal skipping the refresh
        assert.is_false(State.units.a.exhausted)
        assert.are.equal(2, #State.players.player2.hand, "the chain went on to the opponent's draw")
    end)

    it("G3-5. Choice of Malady displaced: the caster draws, the target is NOT exhausted", function()
        pack_board()
        State.players.player1.deck = deck_of(3)
        cast("Choice of Malady", { "e" })
        assert.are.equal("choice_of_malady", pending_type())
        clobber()
        -- catches (B119): the refusal exhausting the target instead
        assert.is_falsy(State.units.e.exhausted)
        assert.are.equal(3, count_in(State.players.player1.hand, HEAL))
    end)
end)

describe("S78 F1 -- G-5: the HUD Activated mark (TL refresh, CM exhaust)", function()
    local marks, real_set, real_get

    before_each(function()
        marks = {}
        real_set = HudCompat.set_activated
        real_get = _G.getObjectFromGUID
        HudCompat.set_activated = function(obj, v)
            table.insert(marks, { guid = obj.guid, v = v })
        end
        _G.getObjectFromGUID = function(g)
            return { guid = g }
        end
    end)

    after_each(function()
        HudCompat.set_activated = real_set
        _G.getObjectFromGUID = real_get
    end)

    it("G5-1. Triumvirate Liturgy's refresh clears the mark", function()
        pack_board()
        card_unit("a", "player1", { 2, 1, 0 }, CROSSBOW)
        State.units.a.exhausted = true
        State.units.a.guid = "g_a"
        State.players.player2.deck = deck_of(3)
        cast("Triumvirate Liturgy", { "draw" })
        marks = {}
        State.resolve_decision({ card_name = "a" })
        assert.is_false(State.units.a.exhausted)
        -- catches (B07 always true, B08 no HUD call)
        assert.are.same({ { guid = "g_a", v = false } }, marks)
    end)

    it("G5-2. Choice of Malady's exhaust sets the mark", function()
        pack_board()
        State.units.e.guid = "g_e"
        cast("Choice of Malady", { "e" })
        marks = {}
        State.resolve_decision({ exhaust = true })
        assert.is_true(State.units.e.exhausted)
        -- catches (B08): no HUD call
        assert.are.same({ { guid = "g_e", v = true } }, marks)
    end)
end)

describe("S78 F1 -- G-6: Demand Confession's physical discard", function()
    it("G6-1. the OPPONENT's card is discarded physically, from the opponent's hand", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { BARTER }
        local calls = {}
        local saved = Bridge.discard_hand_card_by_name
        Bridge.discard_hand_card_by_name = function(pk, name)
            table.insert(calls, { pk, name })
        end
        cast("Demand Confession")
        State.resolve_decision({ card_name = HEAL })
        Bridge.discard_hand_card_by_name = saved
        assert.are.same({}, State.players.player2.hand, "fixture: discarded logically")
        -- catches (B60 wrong seat, B61 no physical discard)
        assert.are.same({ { "player2", BARTER } }, calls)
    end)
end)

describe("S78 F1 -- G-7: the card-pick panels answer their OWN decision type", function()
    local saved_set

    before_each(function()
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function() end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    ---Render the pending decision, then click card slot 1.
    local function render_and_click_slot1()
        assert.is_true(UI_Decision.show(State.pending_decision))
        onSwiftReactionBtn1Click()
    end

    it("G7-1. Demand Confession's reveal: slot 1 reveals that card (U17)", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { BARTER }
        cast("Demand Confession")
        assert.are.equal("demand_confession_reveal", pending_type())
        render_and_click_slot1()
        assert.are.same({}, State.players.player2.hand, "the reveal went on to the look and the discard")
    end)

    it("G7-2. Demand Confession's answer: slot 1 reveals the matching card (U18)", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { HEAL }
        cast("Demand Confession")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("demand_confession_answer", pending_type())
        render_and_click_slot1()
        assert.is_nil(pending_type())
        assert.are.same({ HEAL }, State.players.player2.hand, "revealed: nothing discarded")
    end)

    it("G7-3. Demand Confession's discard: slot 1 discards that card (U14)", function()
        pack_board()
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { CROSSBOW, BARTER }
        cast("Demand Confession")
        State.resolve_decision({ card_name = HEAL })
        assert.are.equal("demand_confession_discard", pending_type())
        render_and_click_slot1()
        assert.are.same({ CROSSBOW }, State.players.player2.hand)
    end)

    it("G7-4. Triumvirate Liturgy's refresh: slot 1 refreshes that ally (U15)", function()
        pack_board()
        card_unit("a", "player1", { 2, 1, 0 }, CROSSBOW)
        State.units.a.exhausted = true
        State.players.player2.deck = deck_of(3)
        cast("Triumvirate Liturgy", { "draw" })
        assert.are.equal("triumvirate_refresh", pending_type())
        render_and_click_slot1()
        assert.is_false(State.units.a.exhausted)
    end)
end)

describe("S78 F1 -- G-4: Landshift's chain re-check stays inside its pass (LS-c)", function()
    it("G4-1. pass 2's Landshift does not re-ask the non-initiative seat (W30)", function()
        ls_board()
        give("player1", "Landshift")
        give("player2", "Landshift")
        local got = declare("u1")
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision(nil) -- the printed seat passes
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { -3, 1, 2 } } })
        assert.are.same({ -3, 1, 2 }, State.husks.h1.position, "fixture: pass 2's Landshift resolved")
        -- catches (W30): the re-check re-wrapping and asking player2 again
        assert.is_nil(State.pending_decision)
        assert.is_true(got().valid)
    end)

    it("G4-2. pass 1's Landshift does not make the initiative seat answer twice (W32)", function()
        ls_board()
        give("player1", "Landshift")
        give("player2", "Landshift")
        local got = declare("u1")
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 4, 1, 3 } } })
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision(nil) -- the initiative seat passes
        -- catches (W32): the re-check of pass 1 re-wrapping -> player1 asked again
        assert.is_nil(State.pending_decision)
        assert.is_true(got().valid)
    end)
end)
