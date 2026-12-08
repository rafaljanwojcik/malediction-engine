-- S78 independent verifier: examples closing the regression-cover gaps the
-- verifier's own wrong-value mutation runs found over the D-3 batch 4 diff
-- (the twelve reinforcement-pack spells). Each example names the mutation id
-- it kills (ver_mutations.txt in the S78 scratchpad). Real CARD_DB rows
-- throughout; casts go through the real door (Spells.play_spell).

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
require("effects.soul_mimicry")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.necrophage")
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
local TC = "Twisted Charity"
local RL = "Raptor's Lift"
local CT = "Crackling Trap"
local RAIDER = "Boneclaw Raider" -- elite unit, 12 HP
local CROSSBOW = "Citadel Crossbowman" -- basic unit, 3
local BARTER = "Barter" -- basic channel, 1
local HEAL = "Healing Light" -- basic channel, 2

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
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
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

local function give(pk, card_name, echo)
    table.insert(State.players[pk].hand, card_name)
    State.players[pk].echo = echo
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function count_in(list, v)
    local n = 0
    for _, x in ipairs(list or {}) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

local lines
local real = {}

local function said(fragment)
    for _, l in ipairs(lines) do
        if l:find(fragment, 1, true) then
            return l
        end
    end
    return nil
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    lines = {}
    real.print = _G.printToAll
    real.seq = Combat.apply_damage_seq
    real.heal = Combat.recover_health
    real.mirror = Phases.mirror_deck_takes_no_shuffle
    real.offer = PackSpellsB._salvage_offer
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = real.print
    Combat.apply_damage_seq = real.seq
    Combat.recover_health = real.heal
    Phases.mirror_deck_takes_no_shuffle = real.mirror
    PackSpellsB._salvage_offer = real.offer
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

---Red's caster "c" (a Raider) at the origin, active; Blue's "e" 10" away.
local function duel(echo)
    card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
    Engagement.update()
    activate("c")
    State.players.player1.echo = echo or 10
end

-- =========================================================================
describe("S78 verifier -- Liastrum Decimation", function()
    it("V-LD1. echo exactly 1: the X range is 1..1, not empty (A08)", function()
        duel(1)
        assert.are.equal(1, PackSpellsA.ld_max_x("player1"))
    end)

    it("V-LD5. with a 2-echo discount and NO echo, X = 1 and X = 2 are free: the range is 1..2 (V002)", function()
        duel(0)
        assert.are.equal(2, PackSpellsA.ld_max_x("player1", 2))
    end)

    it("V-LD2. the damage is dealt as SPELL damage (A20)", function()
        duel(10)
        local seen = nil
        Combat.apply_damage_seq = function(list, dmg, ctx, opts, done)
            seen = ctx
            return real.seq(list, dmg, ctx, opts, done)
        end
        give("player1", LD, 10)
        assert.is_true(Spells.play_spell("player1", LD, { "e", 3 }).valid)
        assert.is_table(seen)
        assert.are.equal("spell", seen.source)
    end)

    it("V-LD3. the resolver OWNS done: the cast settles only when the damage chain does (A19)", function()
        duel(10)
        local held = nil
        Combat.apply_damage_seq = function(_list, _dmg, _ctx, _opts, done)
            held = done
        end
        give("player1", LD, 10)
        local settled = false
        Spells.play_spell("player1", LD, { "e", 3 }, function()
            settled = true
        end)
        assert.is_function(held, "fixture: the damage chain was entered")
        assert.is_false(settled, "the cast must wait for the damage chain")
        held()
        assert.is_true(settled)
    end)

    it("V-LD4. a cast naming no legal X refuses through the CALLBACK too (S12)", function()
        duel(10)
        give("player1", LD, 10)
        local got = nil
        Spells.play_spell("player1", LD, { "e" }, function(r)
            got = r
        end)
        assert.is_table(got, "the continuation is told")
        assert.is_false(got.valid)
        assert.matches("X must be", got.reason)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Twisted Charity", function()
    it("V-TC1. the heal goes through the heal path as a SPELL heal (A39)", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a", "player1", { 3, 1, 0 }, RAIDER, 9)
        activate("c")
        local seen = nil
        Combat.recover_health = function(uid, amount, ctx)
            seen = ctx
            return real.heal(uid, amount, ctx)
        end
        give("player1", TC, 10)
        assert.is_true(Spells.play_spell("player1", TC, { "a" }).valid)
        assert.is_table(seen)
        assert.are.equal("spell", seen.source)
        assert.are.equal(12, State.units.a.health)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Crackling Trap", function()
    it("V-CT1. the resolver OWNS done: the cast settles only when the damage chain does (A101)", function()
        card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        State.add_test_husk({ husk_id = "husk_1", position = { 10, 1, 1.5 } })
        activate("c")
        local held = nil
        Combat.apply_damage_seq = function(_list, _dmg, _ctx, _opts, done)
            held = done
        end
        give("player1", CT, 10)
        local settled = false
        Spells.play_spell("player1", CT, { "husk_1", "e" }, function()
            settled = true
        end)
        assert.is_function(held, "fixture: the damage chain was entered")
        assert.is_false(settled)
        held()
        assert.is_true(settled)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Landshift", function()
    it("V-LS1. a husk bound to a standee is measured by the standee's base, not the constant (W01)", function()
        local husk = { guid = "hg1", base_radius = 1.5, position = { 0, 1, 0 } }
        assert.are.equal(1.5, SpellsSwift.husk_radius(husk))
        assert.are.equal(Placement.HUSK_BASE_RADIUS, SpellsSwift.husk_radius({ position = { 0, 1, 0 } }))
    end)

    it("V-LS2. the moved husk keeps a height that is not 1 (W37)", function()
        card_unit("u1", "player1", { -10, 1, -10 }, RAIDER)
        card_unit("u2", "player2", { 10, 1, 10 }, RAIDER)
        State.add_test_husk({ husk_id = "h1", position = { 0, 1.7, 0 } })
        State.initiative = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        give("player2", "Landshift", 10)
        Actions.begin_activation("u1", function() end)
        assert.are.equal("swift_reaction", pending_type())
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 2, 5, 2 } } })
        assert.are.same({ 2, 1.7, 2 }, State.husks.h1.position)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Salvage", function()
    local function board()
        card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        activate("c")
    end

    it("V-SV1. a take the mirror FAILED is neither announced nor evented (B42)", function()
        board()
        State.players.player1.deck = { HEAL, BARTER, CROSSBOW }
        Phases.mirror_deck_takes_no_shuffle = function(_pk, _takes, cb)
            cb({ { ok = false, reason = "spec" }, { ok = true } })
        end
        local seen = {}
        Events.on("on_card_discarded", function(d)
            if d.source == "salvage" then
                seen[#seen + 1] = d.card_name
            end
        end, { source_id = "spec_s78_verifier_mill" })
        give("player1", "Salvage", 10)
        Spells.play_spell("player1", "Salvage", {})
        assert.are.same({ BARTER }, seen)
        assert.is_truthy(said("discards the top card of their deck: " .. BARTER))
        assert.is_nil(said(HEAL .. ", "))
    end)

    it("V-SV2. a mill body that throws still settles the cast (B48)", function()
        board()
        State.players.player1.deck = { HEAL, BARTER }
        Phases.mirror_deck_takes_no_shuffle = function(_pk, _takes, cb)
            cb({ { ok = true }, { ok = true } })
        end
        PackSpellsB._salvage_offer = function()
            error("spec: the offer throws")
        end
        give("player1", "Salvage", 10)
        local settled = false
        Spells.play_spell("player1", "Salvage", {}, function()
            settled = true
        end)
        assert.is_true(settled)
        assert.are.equal(1, count_in(State.players.player1.discard, "Salvage"))
    end)
end)

-- =========================================================================
describe("S78 verifier -- Demand Confession", function()
    it("V-DC1. a cast copy NOT taken from the hand (a nested cast) leaves the hand copy on offer (B52)", function()
        State.players.player1.hand = { "Demand Confession", HEAL }
        table.insert(Spells._open_tails, { card_name = "Demand Confession", player_key = "player1", from_hand = false })
        assert.are.same({ "Demand Confession", HEAL }, PackSpellsB.reveal_options("player1"))
        Spells._open_tails = {}
    end)

    it("V-DC2. ANOTHER seat's open Demand Confession does not hide this seat's copy (B54)", function()
        State.players.player1.hand = { "Demand Confession", HEAL }
        table.insert(Spells._open_tails, { card_name = "Demand Confession", player_key = "player2", from_hand = true })
        assert.are.same({ "Demand Confession", HEAL }, PackSpellsB.reveal_options("player1"))
        Spells._open_tails = {}
    end)

    it("V-DC3. a scripted reveal of a card not held reveals nothing (B76)", function()
        card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        activate("c")
        State.players.player1.hand = { HEAL }
        State.players.player2.hand = { BARTER, HEAL }
        give("player1", "Demand Confession", 10)
        Spells.play_spell("player1", "Demand Confession", {})
        assert.are.equal("demand_confession_reveal", pending_type())
        State.resolve_decision({ card_name = "Nope" })
        assert.is_truthy(said("reveals nothing -- no effect"))
        assert.is_nil(pending_type())
        assert.are.same({ BARTER, HEAL }, State.players.player2.hand)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Triumvirate Liturgy order (TL-a)", function()
    local function board()
        card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
        card_unit("a", "player1", { 4, 1, 0 }, CROSSBOW)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        activate("c") -- "c" is exhausted from here on (activation start)
        State.units.a.exhausted = true
        State.players.player1.deck = { HEAL, BARTER, CROSSBOW }
        State.players.player2.deck = { HEAL, BARTER, CROSSBOW }
    end

    it("V-TL1. the caster DRAWS before the refresh prompt (B82)", function()
        board()
        give("player1", "Triumvirate Liturgy", 10)
        Spells.play_spell("player1", "Triumvirate Liturgy", { "echo" })
        assert.are.equal("triumvirate_refresh", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal(1, #State.players.player1.deck, "the two cards were drawn first")
    end)

    it("V-TL2. the caster's echo comes AFTER the refresh (B83)", function()
        board()
        give("player1", "Triumvirate Liturgy", 10)
        Spells.play_spell("player1", "Triumvirate Liturgy", { "draw" })
        assert.are.equal("triumvirate_refresh", pending_type())
        assert.are.equal(5, State.players.player1.echo, "paid 5, not yet gained 5")
        State.resolve_decision({ card_name = "a" })
        assert.are.equal(10, State.players.player1.echo)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Choice of Malady", function()
    it("V-CM1. a target exhausted before the owner answers 'Exhaust' means the caster draws (B115)", function()
        card_unit("c", "player1", { 0, 1, 0 }, CROSSBOW)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        activate("c")
        State.players.player1.deck = { HEAL, BARTER, CROSSBOW, HEAL }
        give("player1", "Choice of Malady", 10)
        Spells.play_spell("player1", "Choice of Malady", { "e" })
        assert.are.equal("choice_of_malady", pending_type())
        State.units.e.exhausted = true
        State.resolve_decision({ exhaust = true })
        assert.are.equal(1, #State.players.player1.deck, "the caster drew three")
        assert.is_truthy(said("does not exhaust"))
    end)
end)

-- =========================================================================
describe("S78 verifier -- Soul Mimicry", function()
    it("V-SM1. a scripted pair of the OPPONENT's units changes nothing (SM17)", function()
        card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("e1", "player2", { 10, 1, 0 }, RAIDER)
        card_unit("e2", "player2", { 12, 1, 0 }, CROSSBOW)
        activate("c")
        local before = #State.units.e1.skills
        local ok = SoulMimicry.apply("e1", "e2", "player1")
        assert.is_false(ok)
        assert.are.equal(before, #State.units.e1.skills)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Raptor's Lift", function()
    ---SEEDED (said so): a granted Dual Spell on the caster -- the engine's one
    ---route to a second channel in one activation -- so two live buffs coexist.
    local function dual(uid)
        EffectRegistry.grant_skill(uid, {
            source_id = "spec:s78v:dual",
            skill_name = "Dual Spell",
            level = 1,
            source_type = "legacy",
            owner = State.units[uid].owner,
        })
    end

    it("V-RL2. its +3 SPD is its OWN buff: it stacks with Forced March's +3 (A57)", function()
        duel(10)
        card_unit("a", "player1", { -4, 1, 0 }, RAIDER)
        dual("c")
        give("player1", "Forced March", 10)
        assert.is_true(Spells.play_spell("player1", "Forced March", { "a" }).valid)
        assert.are.equal(9, Combat.effective_stat("a", "spd"), "fixture: Forced March's +3")
        give("player1", RL, 10)
        assert.is_true(Spells.play_spell("player1", RL, { "a" }).valid)
        assert.are.equal(12, Combat.effective_stat("a", "spd"))
    end)
end)

-- =========================================================================
describe("S78 verifier -- Ymirian Rage", function()
    it("V-YR1. a unit mid-defeat after the damage keeps its relic (no swap) (A76)", function()
        duel(10)
        assert.is_true(EffectRegistry.equip_attachment("e", "Guardian's Aegis", nil, { reason = "play" }))
        State.relic_deck = { "Reaper's Edge" }
        Combat.apply_damage_seq = function(list, _dmg, _ctx, _opts, done)
            State.units[list[1]]._defeating = true
            done()
        end
        give("player1", "Ymirian Rage", 10)
        Spells.play_spell("player1", "Ymirian Rage", { "e", "Guardian's Aegis" })
        assert.are.same({ "Reaper's Edge" }, State.relic_deck)
        assert.are.equal(1, count_in(State.units.e.attachments, "Guardian's Aegis"))
    end)
end)

-- =========================================================================
describe("S78 verifier -- Bridge.move_card_from_discard_to_hand", function()
    local saved = {}
    before_each(function()
        saved.hits = Bridge.card_objects_at_anchor
        saved.place = Bridge._place_card_obj_in_hand
    end)
    after_each(function()
        Bridge.card_objects_at_anchor = saved.hits
        Bridge._place_card_obj_in_hand = saved.place
    end)

    it("V-BR1. a merged pile whose own NAME is the card's is searched row by row, never placed whole (B10)", function()
        local takes, placed = {}, {}
        local deck = {
            getName = function()
                return BARTER
            end,
            getData = function()
                return { ContainedObjects = { { GUID = "b1", Nickname = BARTER } } }
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            takeObject = function(args)
                table.insert(takes, args)
                local taken = {
                    getGUID = function()
                        return args.guid
                    end,
                }
                args.callback_function(taken)
                return taken
            end,
        }
        Bridge.card_objects_at_anchor = function()
            return { { type = "Deck", obj = deck } }
        end
        Bridge._place_card_obj_in_hand = function(_pk, obj)
            table.insert(placed, obj)
            return true
        end
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", BARTER))
        assert.are.equal(1, #takes)
        assert.are.equal("b1", takes[1].guid)
        assert.are.equal(1, #placed)
        assert.are_not.equal(deck, placed[1], "the pile itself never goes to the hand")
    end)

    it("V-BR2. a loose card whose placement FAILS reports false (B12)", function()
        local card = {
            getName = function()
                return BARTER
            end,
            getGUID = function()
                return "c1"
            end,
        }
        Bridge.card_objects_at_anchor = function()
            return { { type = "Card", obj = card } }
        end
        Bridge._place_card_obj_in_hand = function()
            return false
        end
        assert.is_false(Bridge.move_card_from_discard_to_hand("player1", BARTER))
    end)
end)

-- =========================================================================
describe("S78 verifier -- Bridge mover: one specific loose copy", function()
    local saved = {}
    before_each(function()
        saved.hits = Bridge.card_objects_at_anchor
        saved.place = Bridge._place_card_obj_in_hand
    end)
    after_each(function()
        Bridge.card_objects_at_anchor = saved.hits
        Bridge._place_card_obj_in_hand = saved.place
    end)

    it("V-BR3. `guid` picks that loose copy of two (V196)", function()
        local function loose(g)
            return {
                getName = function()
                    return BARTER
                end,
                getGUID = function()
                    return g
                end,
            }
        end
        local c1, c2 = loose("c1"), loose("c2")
        Bridge.card_objects_at_anchor = function()
            return { { type = "Card", obj = c1 }, { type = "Card", obj = c2 } }
        end
        local placed = nil
        Bridge._place_card_obj_in_hand = function(_pk, obj)
            placed = obj
            return true
        end
        assert.is_true(Bridge.move_card_from_discard_to_hand("player1", BARTER, "c2"))
        assert.are.equal(c2, placed)
    end)
end)

-- =========================================================================
describe("S78 verifier -- the pick labels", function()
    it("V-CT2. Crackling Trap's husk button names the units standing in range (V059)", function()
        card_unit("c", "player1", { -10, 1, 0 }, CROSSBOW)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        State.add_test_husk({ husk_id = "husk_1", position = { 10, 1, 1.5 } })
        local opts = Spells.DEFINITIONS[CT].target_slots[1].options()
        assert.are.equal(1, #opts)
        assert.are.equal("husk_1", opts[1].value)
        assert.is_truthy(opts[1].label:find(RAIDER, 1, true), opts[1].label)
        assert.is_nil(opts[1].label:find(CROSSBOW, 1, true), opts[1].label)
    end)

    it("V-LS3. Landshift's husk button names the NEAREST unit (V177)", function()
        card_unit("near", "player1", { 2, 1, 0 }, CROSSBOW)
        card_unit("far", "player2", { 15, 1, 0 }, RAIDER)
        State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
        local opts = SpellsSwift.landshift_husk_options()
        assert.are.equal(1, #opts)
        assert.is_truthy(opts[1].label:find(CROSSBOW, 1, true), opts[1].label)
        assert.is_nil(opts[1].label:find(RAIDER, 1, true), opts[1].label)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Landshift moves the physical husk to the drop point", function()
    it("V-LS4. x and z are not swapped on the table (V180)", function()
        card_unit("u1", "player1", { -10, 1, -10 }, RAIDER)
        card_unit("u2", "player2", { 10, 1, 10 }, RAIDER)
        State.add_test_husk({ husk_id = "h1", guid = "husk_obj", position = { 0, 1, 0 } })
        State.initiative = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        local moves = {}
        local obj = {
            setLock = function() end,
            setPositionSmooth = function(p)
                table.insert(moves, p)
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
        give("player2", "Landshift", 10)
        Actions.begin_activation("u1", function() end)
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 2, 1, 3 } } })
        _G.getObjectFromGUID = real_get
        assert.are.same({ 2, 1, 3 }, State.husks.h1.position)
        assert.are.equal(1, #moves)
        assert.are.same({ 2, 1, 3 }, moves[1])
    end)
end)

-- =========================================================================
describe("S78 verifier -- Demand Confession's HUD prompts", function()
    local texts, saved_set
    before_each(function()
        texts = {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
    end)
    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    it("V-UI1. the reveal is OPTIONAL: its panel keeps a Decline button (V153)", function()
        assert.is_true(UI_Decision.show({
            type = "demand_confession_reveal",
            player_key = "player1",
            context = { card_name = "Demand Confession", entries = { { label = HEAL .. " (cost 2)", name = HEAL } } },
        }))
        assert.are.equal("Decline", texts.enginePromptBtn1)
    end)

    it("V-UI2. the answer prompt quotes the revealed card's COST (V155)", function()
        assert.is_true(UI_Decision.show({
            type = "demand_confession_answer",
            player_key = "player2",
            context = {
                card_name = "Demand Confession",
                revealed = HEAL,
                cost = 2,
                entries = { { label = BARTER .. " (cost 2)", name = BARTER } },
            },
        }))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("(cost 2)", 1, true), t)
        assert.is_nil(t:find("cost " .. HEAL, 1, true), t)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Liastrum Transmuter's no-legal-X refusal", function()
    it("V-LT1. the refusal still hands the defeat pipeline back (its continuation's done) (V170)", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
        card_unit("dead", "player2", { -20, 1, -20 }, RAIDER)
        Engagement.update()
        activate("c")
        State.players.player1.echo = 10
        Legacies._register_liastrum_transmuter("player1")
        table.insert(State.players.player1.hand, LD)
        local data = { unit_id = "dead", owner = "player2", killer_owner = "player1", continuations = {} }
        Events.fire("on_unit_defeated", data)
        assert.are.equal(1, #data.continuations, "fixture: the Transmuter queued its continuation")
        local done = 0
        data.continuations[1](function()
            done = done + 1
        end)
        assert.are.equal("liastrum_transmuter", pending_type())
        local saved = PackSpellsA.ld_max_x
        PackSpellsA.ld_max_x = function()
            return 0
        end
        State.resolve_decision({ card_name = LD })
        PackSpellsA.ld_max_x = saved
        assert.are.equal(1, done)
        assert.is_nil(State.current_activation._liastrum_used)
    end)
end)

-- =========================================================================
describe("S78 verifier -- Soul Mimicry's over-slot shed, physically (SM-e)", function()
    local saved = {}
    before_each(function()
        saved.move = Bridge.move_attachment_card_to_discard
        saved.reflow = EffectRegistry.reflow_attachment_cards
    end)
    after_each(function()
        Bridge.move_attachment_card_to_discard = saved.move
        EffectRegistry.reflow_attachment_cards = saved.reflow
    end)

    ---SEEDED (said so): a Raider takes two items under a granted Man-at-Arms,
    ---which is then taken away -- the state a mimicry's restore leaves.
    local function over_slot()
        card_unit("r", "player1", { 0, 1, 0 }, RAIDER)
        EffectRegistry.grant_skill("r", {
            source_id = "spec:s78v:maa",
            skill_name = "Man-at-Arms",
            level = 1,
            source_type = "legacy",
            owner = "player1",
        })
        assert.is_true(EffectRegistry.equip_attachment("r", "Amulet of Vigor", "g_amulet", { reason = "play" }))
        assert.is_true(EffectRegistry.equip_attachment("r", "Great Shield", "g_shield", { reason = "play" }))
        EffectRegistry.ungrant_skill("r", "spec:s78v:maa")
    end

    it("V-SE1. the shed card is moved BY ITS GUID, then the survivors reflow (V228, V229)", function()
        over_slot()
        local moved, reflows = {}, 0
        Bridge.move_attachment_card_to_discard = function(pk, name, _anchor, guid)
            table.insert(moved, { pk = pk, name = name, guid = guid })
            return true
        end
        EffectRegistry.reflow_attachment_cards = function()
            reflows = reflows + 1
        end
        assert.are.equal(1, SoulMimicry.shed_excess_items("r"))
        assert.are.same({ { pk = "player1", name = "Great Shield", guid = "g_shield" } }, moved)
        assert.are.equal(1, reflows)
    end)

    it("V-SE2. a physical move that FAILED does not reflow (V229, V230)", function()
        over_slot()
        local reflows = 0
        Bridge.move_attachment_card_to_discard = function()
            return false
        end
        EffectRegistry.reflow_attachment_cards = function()
            reflows = reflows + 1
        end
        assert.are.equal(1, SoulMimicry.shed_excess_items("r"))
        assert.are.equal(0, reflows)
        assert.are.same({ "Amulet of Vigor" }, State.units.r.attachments)
    end)
end)
