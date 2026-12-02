-- S130 -- the owner-approved builds of 2026-11-15 that S128 ran out of budget for
-- (docs/reference/faq_july2026_engine_check.md section 1c). Authority: card text >
-- the official rulebook / FAQ (docs/reference/faq_july2026.md) > the owner's
-- rulings ("FAQ is above my rulings", owner 2026-11-15) > older recorded rulings.
-- One `describe` per item; every unit and item is a REAL CARD_DB row; each
-- describe quotes the entry it pins (document + page).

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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble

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
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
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
    Actions.begin_activation(uid)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip " .. item .. ": " .. tostring(why))
end

-- ===========================================================================
local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, ACC 4, POW 5/3, a Spirit
local REVENANT_SPIRIT = "Armored Revenant" -- a Spirit
local HORNED_HELMET = "Horned Helmet" -- attachment: Knockback 4, Power 1
local SCOUNDRELS_BLADE = "Scoundrel's Blade" -- attachment: Swarm 1, Accuracy 2

describe("S130 SM -- SPIRIT MASTER: the master's attachment abilities pass on, the Spirit's do not", function()
    -- July 2026 FAQ p31, SPIRIT MASTER: "If a unit equipped with attachments that
    -- grant abilities performs its Spirit Master ability making another Spirit
    -- ally attack, does that Spirit ally gain the abilities granted by the
    -- attachments? A: Yes. Follow-up Question: If a unit performs its Spirit
    -- Master ability making another Spirit ally attack, and that Spirit ally is
    -- equipped with attachments that grant abilities, does that Spirit ally gain
    -- the abilities granted by the attachments? A: No."
    local knockbacks
    local function board(master_item, spirit_item, roll)
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT_SPIRIT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.card_has_subtype(REVENANT_SPIRIT, "Spirit"), "fixture: a Spirit")
        if master_item then
            equip("M", master_item)
        end
        if spirit_item then
            equip("P", spirit_item)
        end
        activate("M")
        die(roll)
        knockbacks = {}
        State._decision_auto_resolver = function(d)
            if d.type == "knockback_decision" then
                table.insert(knockbacks, d)
                return 0
            end
            return nil
        end
    end

    it("SM1. the MASTER's Horned Helmet: the Spirit's hit offers Knockback", function()
        board(HORNED_HELMET, nil, 15)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(1, #knockbacks, chat())
        -- Power 1 from the master's helmet rides the master's POW: 5 + 1.
        assert.are.equal(12 - 6, State.units.A.health, chat())
        -- the loan ends with the attack
        assert.is_false(EffectRegistry.has_skill("P", "Knockback"))
    end)

    it("SM2. the SPIRIT's own Horned Helmet: no Knockback, and it is back afterwards", function()
        board(nil, HORNED_HELMET, 15)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(0, #knockbacks, chat())
        assert.are.equal(4, EffectRegistry.has_skill("P", "Knockback"))
    end)

    it("SM3. the SPIRIT's own Scoundrel's Blade: its Accuracy 2 does not stack on the master's ACC", function()
        -- d7 + Griza's ACC 4 = 11 < DEF 12: a graze for 3. With the blade's +2 it
        -- would read 13, a hit for 5.
        board(nil, SCOUNDRELS_BLADE, 7)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 3, State.units.A.health, chat())
        assert.are.equal(2, EffectRegistry.has_skill("P", "Accuracy"))
    end)
end)

-- ===========================================================================
local GAUNTLETS = "Feral Gauntlets" -- attachment, elite
local GOREDRINKER = "Goredrinker Axe" -- attachment, basic

describe("S130 BT -- BARTER: the return is a choice, of any item the caster owns in play", function()
    -- Card text (CARD_DB["Barter"]): "Search your deck for an item and reveal it.
    -- You may return an item you own in play of the same rank or higher to your
    -- deck. If you do, play the revealed item without spending echo and equip it
    -- to any ally you own. Shuffle your deck."
    -- July 2026 FAQ p16, BARTER: "If I do not return an item to my hand (either
    -- by not having items on the battlefield or by choosing not to), do I
    -- reshuffle the revealed item into my deck? A: Yes."
    local function board()
        card_unit("c1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("a2", "player1", { 3, 1, 0 }, RAIDER)
        equip("c1", GAUNTLETS)
        activate("c1")
        State.players.player1.echo = 10
        State.players.player1.deck = { "Other", HORNED_HELMET, GOREDRINKER }
        State.players.player1.hand = { "Barter" }
    end
    local function in_deck(name)
        for _, c in ipairs(State.players.player1.deck) do
            if c == name then
                return true
            end
        end
        return false
    end

    it("BT1. return nothing: the revealed item stays in the deck, nothing is equipped", function()
        board()
        Spells.play_spell("player1", "Barter", { HORNED_HELMET, "none" })
        assert.is_true(in_deck(HORNED_HELMET), chat())
        assert.are.same({ GAUNTLETS }, State.units.c1.attachments)
        assert.are.same({}, State.units.a2.attachments)
        assert.is_truthy(chat():find("shuffled back", 1, true), chat())
    end)

    it("BT2. return the CASTER's Gauntlets and equip a DIFFERENT ally", function()
        board()
        Spells.play_spell("player1", "Barter", { HORNED_HELMET, "c1|" .. GAUNTLETS, "a2" })
        assert.are.same({}, State.units.c1.attachments, chat())
        assert.are.same({ HORNED_HELMET }, State.units.a2.attachments, chat())
        assert.is_true(in_deck(GAUNTLETS))
        assert.is_false(in_deck(HORNED_HELMET))
    end)

    it("BT3. a lower-rank return is refused: nothing moves", function()
        board()
        equip("a2", GOREDRINKER)
        State.players.player1.deck = { "Other", HORNED_HELMET }
        Spells.play_spell("player1", "Barter", { HORNED_HELMET, "a2|" .. GOREDRINKER, "a2" })
        assert.are.same({ GOREDRINKER }, State.units.a2.attachments)
        assert.is_true(in_deck(HORNED_HELMET))
    end)

    it("BT4. the human seat is asked: 'none' first, then each allowed return; 'none' skips the ally", function()
        board()
        Phases._action_spell("player1", "Barter", nil)
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        State.resolve_decision({ card_name = HORNED_HELMET })
        assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
        local values = {}
        for _, o in ipairs(State.pending_decision.context.options or {}) do
            table.insert(values, type(o) == "table" and o.value or o)
        end
        assert.are.same({ "none", "c1|" .. GAUNTLETS }, values)
        State.resolve_decision({ card_name = "none" })
        assert.is_true(in_deck(HORNED_HELMET), chat())
        assert.are.same({ GAUNTLETS }, State.units.c1.attachments)
        assert.are.equal(9, State.players.player1.echo)
    end)

    it("BT5. the human seat returns the Gauntlets and picks the ally", function()
        board()
        Phases._action_spell("player1", "Barter", nil)
        State.resolve_decision({ card_name = HORNED_HELMET })
        State.resolve_decision({ card_name = "c1|" .. GAUNTLETS })
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "a2" })
        assert.are.same({ HORNED_HELMET }, State.units.a2.attachments, chat())
        assert.are.same({}, State.units.c1.attachments)
    end)
end)

-- ===========================================================================
local SKIRMISHER = "Twinblades Skirmisher" -- Hit and Run, Onslaught; ACC 2, POW 3/2

describe("S130 HR -- HIT AND RUN: an immediate free move per defeat", function()
    -- SKILL_DB["Hit and Run"]: "Whenever this unit defeats an enemy, it may
    -- perform a free move." July 2026 FAQ p34, ONSLAUGHT + HIT AND RUN: "If a
    -- unit that is using Onslaught defeats an enemy on their first or second
    -- attack, can they perform a move from Hit and Run before performing their
    -- next Onslaught attack? A: Yes."
    it("HR1. Onslaught: the move is offered after the killing attack, before the next attack", function()
        card_unit("S", "player1", { 0, 1, 0 }, SKIRMISHER)
        card_unit("A1", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("A2", "player2", { -1.6, 1, 0 }, RAIDER)
        assert.is_truthy(EffectRegistry.has_skill("S", "Hit and Run"), "fixture: printed Hit and Run")
        activate("S")
        die(15) -- 15 + 2 vs DEF 12: a hit for 3
        local done = false
        APSkills.use_skill("S", "Onslaught", { "A1", "A2" }, function()
            done = true
        end)
        assert.is_nil(State.units.A1, "the first attack killed")
        assert.are.equal("action_granted_move", State.pending_decision and State.pending_decision.type, chat())
        assert.are.equal("S", State.pending_decision.context.unit_id)
        assert.are.equal(12, State.units.A2.health, "the second attack waits for the move")
        State.resolve_decision("decline")
        assert.are.equal(12 - 3, State.units.A2.health, chat())
        assert.is_true(done)
        assert.is_not_true(State.current_activation and State.current_activation.free_move, "never banked")
    end)

    it("HR2. a plain attack kill: offered at once, not banked for later", function()
        card_unit("S", "player1", { 0, 1, 0 }, SKIRMISHER)
        card_unit("A1", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        activate("S")
        die(15)
        local cb = false
        Actions.perform_attack("S", "A1", "melee", function()
            cb = true
        end)
        assert.are.equal("action_granted_move", State.pending_decision and State.pending_decision.type, chat())
        assert.is_false(cb, "the attack finishes after the move is answered")
        State.resolve_decision("decline")
        assert.is_true(cb)
        assert.is_not_true(State.current_activation.free_move)
    end)
end)
