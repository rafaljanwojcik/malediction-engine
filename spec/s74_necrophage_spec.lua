-- S74 (register D-2): NECROPHAGE (Barrow Defiler, the griza precon).
--
-- Printed (SKILL_DB): "Whenever this unit activates, you may banish a unit from
-- any discard pile. This unit gains all the abilities of the banished unit
-- until the end of its activation."
--
-- Zero engine code before S74 (it sat in EffectRegistry.UNIMPLEMENTED_SKILLS).
-- The owner rulings, settled:
--   N1  "abilities" = the banished card's printed SKILLS, never its stats.
--   N2  each copied skill keeps its printed level.
--   N3  copied activation-START triggers do not fire this activation (the
--       moment has passed; Necrophage itself fires at that moment).
--   N4  a copied skill with no engine code is copied and inert.
--   N5  a copied Necrophage is inert this activation; Undertaker etc. work.
--   N6  same-name skills do not stack (G34): has_skill is the max.
--   N7  candidates: every card in ANY discard whose CARD_DB card_type is
--       "unit" or "seeker"; the banish goes to that card OWNER's banish pile,
--       logically and physically.
--   N8  copied AP skills are usable this activation through the skill menu.
--   N9  "you may": a `necrophage` pick at the Defiler owner's seat, at
--       activation start, with Decline; a bot is never asked; no candidates,
--       no prompt.
--   N10 the grant ends with the activation on every route (G37), survives a
--       reload mid-activation as an activation-effect record; a reload AT the
--       prompt is Flow class B -- nothing banished.
--
-- Real CARD_DB units throughout (Barrow Defiler, Spirit Shaman, Muq'Tovor,
-- Thaumite Mercenary, Siro, Hand of Law, Boneclaw Raider); every activation goes through the real
-- doors (Phases._action_activate, the production async arm, unless an example
-- says it drives the bare sync arm).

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
require("effects.mystic_reverberation")
require("effects.necrophage")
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

local DEFILER = "Barrow Defiler"
local SHAMAN = "Spirit Shaman" -- Battle Cry 1, Heal 2
local MUQ = "Muq'Tovor, Bodybreaker" -- Regeneration 3, Rend 5
local THAUMITE = "Thaumite Mercenary" -- Expertise 1, Arcane Precision 1 (both have code since S75)
-- S76 AMENDED: Siro's Fervor and Soul Tithe got code in S76 (D-3 batch 2), so
-- N4's inert-copy fixture moved to Mashr -- its ONE printed skill, Convoke
-- Fallen, was still declared (measured S76: of the five carriers of a still-
-- declared name -- Liastrum Accumulator, Irynia and Aratan, Mashr, Gilded
-- Sentries, Discordant Voice -- only Mashr's printed skills are ALL declared).
-- S77 AMENDED: Convoke Fallen got code in S77 (D-3 batch 3, effects/convoke.lua)
-- and batch 3 empties the declaration, so no real row can carry the fixture any
-- more. N4 now RE-DECLARES Mashr's printed name dead for its own example only
-- (the s56 `declare_fixture_dead` pattern), restored afterwards.
local MASHR = "Mashr" -- Convoke Fallen 1: N4's inert-copy fixture (declared dead per example)
local RAIDER = "Boneclaw Raider"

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

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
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

---Every raise (set + enqueue) during `fn`, by type.
local function raises_during(fn)
    local seen = {}
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_enqueue(entry, ...)
    end
    local ok, err = pcall(fn)
    State.set_pending_decision = real_set
    State.enqueue_decision = real_enqueue
    assert(ok, err)
    return seen
end

local function has_value(list, v)
    for _, x in ipairs(list) do
        if x == v then
            return true
        end
    end
    return false
end

---Granted (granted_by) entries on a unit whose marker is Necrophage's.
local function copies_on(uid)
    local out = {}
    local u = State.units[uid]
    for _, s in ipairs((u and u.skills) or {}) do
        if type(s) == "table" and type(s.granted_by) == "string" and s.granted_by:find(":necrophage:", 1, true) then
            table.insert(out, s.name .. " " .. tostring(s.level))
        end
    end
    table.sort(out)
    return out
end

local function necrophage_records()
    local n = 0
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if type(r) == "table" and r.kind == "necrophage" then
            n = n + 1
        end
    end
    return n
end

---Registry effects (live handlers' owners) Necrophage granted.
local function necrophage_effects()
    local n = 0
    for sid in pairs(EffectRegistry._effects) do
        if sid:find(":necrophage:", 1, true) then
            n = n + 1
        end
    end
    return n
end

---Red's Defiler "bd" (14 HP), a Red ally "al" (Boneclaw, 4 HP) 2" away, a Blue
---Boneclaw "en" far off. Discards: Red {Muq'Tovor, Healing Light}, Blue
---{Spirit Shaman, Thaumite Mercenary}.
local function board(opts)
    opts = opts or {}
    card_unit("bd", "player1", { 0, 1, 0 }, DEFILER, opts.defiler_health)
    card_unit("al", "player1", { 2, 1, 0 }, RAIDER, 4)
    card_unit("en", "player2", { 20, 1, 20 }, RAIDER)
    State.players.player1.discard = opts.p1_discard or { MUQ, "Healing Light" }
    State.players.player2.discard = opts.p2_discard or { SHAMAN, THAUMITE }
    State.players.player1.banish = {}
    State.players.player2.banish = {}
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

---The production seat door: Phases._action_activate (the async arm).
local function activate_door(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Phases._action_activate(u.owner, uid)
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.name)
    end
    return out
end

local banish_calls
local real_banish_mirror = Bridge.move_card_from_discard_to_banish
local saved_print = nil

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    banish_calls = {}
    Bridge.move_card_from_discard_to_banish = function(pk, name)
        table.insert(banish_calls, { pk = pk, name = name, banish_len = #State.players[pk].banish })
        return true
    end
end)

after_each(function()
    State.set_bot_driving(false)
    Bridge.move_card_from_discard_to_banish = real_banish_mirror
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S74 Necrophage -- the registry", function()
    it("R1. is implemented: out of UNIMPLEMENTED_SKILLS, read as implemented", function()
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Necrophage"])
        assert.is_true(EffectRegistry.is_skill_implemented("Necrophage"))
    end)

    -- The LOST_WHAT half ("Necrophage banish") is asserted by L2's real reload:
    -- flow.lua keeps the table local.
    it("R2. the decision type is Flow class B", function()
        assert.are.equal("B", Flow.CLASS.necrophage)
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- N9: the offer at activation start", function()
    it("D1. the seat door raises `necrophage` at the Defiler owner's seat, before the menu", function()
        board()
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal("bd", State.pending_decision.context.unit_id)
        -- N7: units and seekers from BOTH discards, the spell excluded.
        local names = entry_names()
        assert.are.same({
            Necrophage.key("player1", MUQ),
            Necrophage.key("player2", SHAMAN),
            Necrophage.key("player2", THAUMITE),
        }, names)
        for _, e in ipairs(State.pending_decision.context.entries) do
            assert.is_string(e.label)
            assert.is_nil(e.label:find("Red", 1, true), "the seat is named by the badge only: " .. e.label)
        end
        assert.is_true(State.current_activation ~= nil and State.current_activation.unit_id == "bd")
    end)

    it("D2. Decline banishes nothing, grants nothing, and the action menu follows", function()
        board()
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        State.resolve_decision("decline")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.same({ MUQ, "Healing Light" }, State.players.player1.discard)
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
        assert.are.same({}, State.players.player2.banish)
        assert.are.same({}, copies_on("bd"))
        assert.are.equal(0, necrophage_records())
        assert.are.same({}, banish_calls)
    end)

    it("D3. no unit in any discard: no prompt -- the menu comes straight up", function()
        board({ p1_discard = { "Healing Light" }, p2_discard = {} })
        local seen = raises_during(function()
            activate_door("bd")
        end)
        assert.is_false(has_value(seen, "necrophage"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("D4 (FLIPPED S92). a bot seat is asked; its decline banishes nothing", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        local seen = raises_during(function()
            activate_door("bd")
        end)
        -- catches: the necrophage bot gate back
        assert.is_true(has_value(seen, "necrophage"))
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
        assert.are.same({}, copies_on("bd"))
    end)

    it("D4u (undriven). a bot seat is never asked and declines: nothing banished, the menu raised", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        local seen = raises_during(function()
            activate_door("bd")
        end)
        assert.is_false(has_value(seen, "necrophage"))
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
        assert.are.same({}, copies_on("bd"))
    end)

    it("D5. a unit without Necrophage raises nothing", function()
        board()
        local seen = raises_during(function()
            activate_door("al")
        end)
        assert.is_false(has_value(seen, "necrophage"))
    end)

    it("D6. Blue's Defiler is asked at BLUE's seat", function()
        board()
        card_unit("bd2", "player2", { -20, 1, -20 }, DEFILER)
        activate_door("bd2")
        assert.are.equal("necrophage", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
    end)

    it("D7. the bare sync arm (Actions.begin_activation, no continuation) also asks, and chains to the menu", function()
        board()
        Actions.begin_activation("bd")
        assert.are.equal("necrophage", pending_type())
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"))
        assert.are.equal("action_choose_action", pending_type(), "the sync arm chains back to the menu")
    end)

    it("D8. the activation dying under the queued offer drops it without a commit", function()
        board()
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        -- the callback re-checks the activation: a pick after it ended is a decline
        State.current_activation = nil
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
        assert.are.same({}, copies_on("bd"))
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- N1 / N2 / N7: the banish and the copy", function()
    it(
        "C1. an opponent's card: banished to ITS OWNER's pile (logical + physical); skills copied at printed level",
        function()
            board()
            local stats_before = {}
            for k, v in pairs(State.units.bd.stats) do
                stats_before[k] = v
            end
            local hp, mhp = State.units.bd.health, State.units.bd.max_health
            activate_door("bd")
            State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
            -- N7 logical
            assert.are.equal(0, count_in(State.players.player2.discard, SHAMAN))
            assert.are.same({ SHAMAN }, State.players.player2.banish)
            assert.are.same({}, State.players.player1.banish, "never the Defiler owner's pile")
            -- N7 physical: the owner's pile, mirrored AFTER the logical insert
            assert.are.same({ { pk = "player2", name = SHAMAN, banish_len = 1 } }, banish_calls)
            -- N1 / N2
            assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"))
            assert.are.equal(1, EffectRegistry.has_skill("bd", "Battle Cry"))
            assert.are.same({ "Battle Cry 1", "Heal 2" }, copies_on("bd"))
            assert.are.same(stats_before, State.units.bd.stats, "N1: no stat is copied")
            assert.are.equal(hp, State.units.bd.health)
            assert.are.equal(mhp, State.units.bd.max_health)
            assert.are.equal(1, necrophage_records())
            assert.are.equal("action_choose_action", pending_type())
        end
    )

    it("C2. its own discard: the Defiler owner's banish pile", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player1", MUQ) })
        assert.are.same({ "Healing Light" }, State.players.player1.discard)
        assert.are.same({ MUQ }, State.players.player1.banish)
        assert.are.same({ { pk = "player1", name = MUQ, banish_len = 1 } }, banish_calls)
        assert.are.equal(3, EffectRegistry.has_skill("bd", "Regeneration"))
        assert.are.equal(5, EffectRegistry.has_skill("bd", "Rend"))
    end)

    it("C3. one copy of a duplicated card leaves; the other stays", function()
        board({ p1_discard = {}, p2_discard = { SHAMAN, SHAMAN } })
        activate_door("bd")
        assert.are.equal(1, #entry_names(), "a name is offered once per pile")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({ SHAMAN }, State.players.player2.discard)
        assert.are.same({ SHAMAN }, State.players.player2.banish)
    end)

    it("C4. junk, a bare card name, or a key not offered: a decline", function()
        for _, answer in ipairs({
            { card_name = "garbage" },
            { card_name = SHAMAN },
            { card_name = Necrophage.key("player1", SHAMAN) },
            { card_name = Necrophage.key("player2", "Healing Light") },
            {},
        }) do
            reset_all()
            banish_calls = {}
            board({ p1_discard = { MUQ, "Healing Light" }, p2_discard = { SHAMAN, "Healing Light" } })
            activate_door("bd")
            State.resolve_decision(answer)
            assert.are.same({ SHAMAN, "Healing Light" }, State.players.player2.discard)
            assert.are.same({ MUQ, "Healing Light" }, State.players.player1.discard)
            assert.are.same({}, copies_on("bd"))
            assert.are.same({}, banish_calls)
            assert.are.equal("action_choose_action", pending_type())
        end
    end)

    it("C5. a card that left the discard between the offer and the pick: a decline", function()
        board()
        activate_door("bd")
        State.players.player2.discard = { THAUMITE }
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({}, State.players.player2.banish)
        assert.are.same({}, copies_on("bd"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("C6. a seeker card in a discard is a candidate (card_type seeker)", function()
        board({ p1_discard = {}, p2_discard = { "Griza, Lingering Wound" } })
        assert.are.equal("seeker", CARD_DB["Griza, Lingering Wound"].card_type, "fixture")
        activate_door("bd")
        assert.are.same({ Necrophage.key("player2", "Griza, Lingering Wound") }, entry_names())
    end)

    it("C7. one chat line names the banished card and the skills gained", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        local hit = nil
        for _, l in ipairs(lines) do
            if l:find("[Necrophage]", 1, true) then
                hit = l
            end
        end
        assert.is_not_nil(hit, table.concat(lines, " | "))
        assert.is_truthy(hit:find(SHAMAN, 1, true))
        assert.is_truthy(hit:find("Heal 2", 1, true))
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- N3 / N4 / N5 / N6: what the copy does", function()
    it("N3. a copied activation-START trigger (Regeneration 3) does not fire this activation", function()
        board({ defiler_health = 6 })
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player1", MUQ) })
        assert.are.equal(3, EffectRegistry.has_skill("bd", "Regeneration"), "the copy is held")
        assert.are.equal(6, State.units.bd.health, "but its activation-start moment has passed")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("N3b. control: Muq'Tovor's PRINTED Regeneration does fire at its own activation start", function()
        board()
        card_unit("mq", "player1", { -10, 1, 0 }, MUQ, 6)
        activate_door("mq")
        assert.is_true(State.units.mq.health > 6, "the fixture's trigger is live")
    end)

    it("N4. unimplemented copied skills are held, inert, and nothing throws or refuses", function()
        -- S75: the fixture was Thaumite Mercenary until its Arcane Precision and
        -- Expertise got code. S76: then Siro, until its Fervor and Soul Tithe got
        -- code. S76-S77: Mashr, until Convoke Fallen got code. Now Mashr with its
        -- printed name RE-DECLARED dead for this example (what the grant loop
        -- keys off -- the declaration, never the code), restored after it on
        -- every exit (pcall), so the shape stays the audited one on a real row.
        local names = {}
        for _, s in ipairs(CARD_DB[MASHR].skills) do
            table.insert(names, s.name)
        end
        assert.are.same({ "Convoke Fallen" }, names, "fixture drift: Mashr prints exactly Convoke Fallen")
        local saved = {}
        for _, sn in ipairs(names) do
            saved[sn] = EffectRegistry.UNIMPLEMENTED_SKILLS[sn] or false
            EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = true
        end
        local ok, err = pcall(function()
            board({ p2_discard = { SHAMAN, MASHR } })
            activate_door("bd")
            State.resolve_decision({ card_name = Necrophage.key("player2", MASHR) })
            assert.are.same({ "Convoke Fallen 1" }, copies_on("bd"))
            assert.are.equal(1, EffectRegistry.has_skill("bd", "Convoke Fallen"))
            assert.are.equal("action_choose_action", pending_type())
            State.resolve_decision({ action = "end" })
            assert.are.same({}, copies_on("bd"))
        end)
        for sn, v in pairs(saved) do
            EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = v or nil
        end
        assert(ok, err)
    end)

    it("N5 / N6. a banished Barrow Defiler: its Necrophage is inert, its Undertaker does not stack", function()
        board({ p1_discard = {}, p2_discard = { DEFILER } })
        -- count ENQUEUES only (a promote re-enters set_pending_decision)
        local offers = 0
        local real_enqueue = State.enqueue_decision
        State.enqueue_decision = function(entry, ...)
            if type(entry) == "table" and entry.type == "necrophage" then
                offers = offers + 1
            end
            return real_enqueue(entry, ...)
        end
        local ok, err = pcall(function()
            activate_door("bd")
            State.resolve_decision({ card_name = Necrophage.key("player2", DEFILER) })
        end)
        State.enqueue_decision = real_enqueue
        assert(ok, err)
        assert.are.equal(1, offers, "N5: the copied Necrophage does not offer again this activation")
        assert.are.same({ "Necrophage 1", "Undertaker 2" }, copies_on("bd"))
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Undertaker"), "N6: the max (2), never 2 + 2")
        assert.are.equal("action_choose_action", pending_type())
        State.resolve_decision({ action = "end" })
        -- the printed skills survive the ungrant
        assert.are.equal(1, EffectRegistry.has_skill("bd", "Necrophage"))
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Undertaker"))
        assert.are.equal(2, #State.units.bd.skills)
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- N8: a copied AP skill is usable this activation", function()
    it("A1. Heal 2 from a banished Spirit Shaman is in the menu and heals through the skill picker", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.equal("action_choose_action", pending_type())
        local offered = false
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            if s.skill_name == "Heal" then
                offered = true
                assert.are.equal(2, s.level)
            end
        end
        assert.is_true(offered, "Heal is offered in the skill menu")
        local ap = State.current_activation.ap
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        assert.are.equal("action_select_skill_target", pending_type())
        State.resolve_decision({ target_id = "al" })
        assert.are.equal(6, State.units.al.health, "4 + Heal 2")
        assert.are.equal(ap - 1, State.current_activation.ap)
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- N10: the grant ends with the activation", function()
    it("E1. the normal end (the menu's End): copies, effects, handlers and the record are gone", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.equal(2, necrophage_effects())
        State.resolve_decision({ action = "end" })
        assert.is_nil(State.current_activation)
        assert.are.same({}, copies_on("bd"))
        assert.is_false(EffectRegistry.has_skill("bd", "Heal"))
        assert.is_false(EffectRegistry.has_skill("bd", "Battle Cry"))
        assert.are.equal(0, necrophage_effects())
        assert.are.equal(0, necrophage_records())
        -- the printed skills stay
        assert.are.equal(1, EffectRegistry.has_skill("bd", "Necrophage"))
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Undertaker"))
        -- the banish is permanent
        assert.are.same({ SHAMAN }, State.players.player2.banish)
    end)

    it("E2. the active Defiler dies: the activation ends without on_activation_end, the record goes too", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player1", MUQ) })
        assert.are.equal(1, necrophage_records())
        State.pending_decision = nil
        State.units.bd.health = 0
        Combat.process_defeat("bd")
        assert.is_nil(State.units.bd)
        assert.is_nil(State.current_activation)
        assert.are.equal(0, necrophage_records())
        assert.are.equal(0, necrophage_effects())
        for _, sid in ipairs(Spells._activation_effects) do
            assert.is_nil(sid:find("necrophage", 1, true), "listed sid left behind: " .. sid)
        end
    end)

    it("E3. a copy never survives into the NEXT activation", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        State.resolve_decision({ action = "end" })
        State.pending_decision = nil
        State.units.bd.exhausted = false
        State.players.player2.discard = {}
        State.players.player1.discard = {}
        activate_door("bd")
        assert.is_false(EffectRegistry.has_skill("bd", "Heal"))
    end)
end)

-- =========================================================================
-- The onSave -> onLoad round trip through main.lua's real wiring (the s68 S3
-- shape): a JSON stand-in that rejects nothing JSON can carry and deep-copies.
describe("S74 Necrophage -- N10: reloads (main.lua's onLoad order)", function()
    local store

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

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S74JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    ---What a fresh VM does not have, then onLoad(saved).
    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        -- main.lua's onLoad wires the HUD hook; the spec answers decisions directly
        State._on_pending_decision = nil
        return saved
    end

    it("L1. a reload mid-activation keeps the copy; the activation's end still removes it", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.equal("action_choose_action", pending_type())
        round_trip()
        assert.are.equal("bd", State.current_activation and State.current_activation.unit_id)
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"), "the grant rebuilt from unit.skills")
        assert.are.equal(1, necrophage_records(), "the record came back")
        assert.are.same({ SHAMAN }, State.players.player2.banish)
        assert.are.equal("action_choose_action", pending_type())
        State.resolve_decision({ action = "end" })
        assert.are.same({}, copies_on("bd"), "the rebuilt record ungranted at the end")
        assert.are.equal(0, necrophage_effects())
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Undertaker"))
    end)

    it("L2. a reload AT the prompt (class B): nothing banished, the menu re-derived, one notice", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        board()
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        round_trip()
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
        assert.are.same({}, State.players.player2.banish)
        assert.are.same({}, copies_on("bd"))
        assert.are.equal(0, necrophage_records())
        assert.are.equal("action_choose_action", pending_type())
        local hit = nil
        for _, l in ipairs(lines) do
            if l:find("was abandoned", 1, true) then
                hit = l
            end
        end
        assert.are.equal("Reloaded: Red's Necrophage banish was abandoned.", hit)
    end)

    it("L4. a save carrying the record but NO live activation: the abandon hook ungrants on load", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        State.pending_decision = nil
        -- the gap shape: the slot cleared without on_activation_end / the
        -- abandon (a save written between the two)
        State.current_activation = nil
        assert.are.equal(1, necrophage_records(), "fixture: the record rides the save")
        round_trip()
        assert.are.same({}, copies_on("bd"), "abandoned: the copies are ungranted")
        assert.is_false(EffectRegistry.has_skill("bd", "Heal"))
        assert.are.equal(0, necrophage_records())
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Undertaker"), "the printed skill stays")
    end)

    it("L3. a save taken after the activation ended carries no copy", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        State.resolve_decision({ action = "end" })
        State.pending_decision = nil
        round_trip()
        assert.are.same({}, copies_on("bd"))
        assert.is_false(EffectRegistry.has_skill("bd", "Heal"))
    end)
end)

-- =========================================================================
describe("S74 Necrophage -- the HUD prompt", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local function real_decision()
        board()
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        return State.pending_decision
    end

    it("U1. the real raise renders: the title names the skill, Decline on btn1, one entry per candidate", function()
        local d = real_decision()
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("NECROPHAGE", 1, true), t)
        assert.is_nil(t:find("Red", 1, true), "the badge names the seat, never the sentence: " .. t)
        assert.is_nil(t:find("player1", 1, true), t)
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.are.equal("false", actives.enginePromptBtn2, "one button only")
        assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find(MUQ, 1, true))
    end)

    it("U2. btn1 resolves exactly 'decline'", function()
        local d = real_decision()
        local resolved = nil
        local cb = d.callback
        d.callback = function(c)
            resolved = c
            return cb(c)
        end
        UI_Decision.show(d)
        onDecisionBtn1({ color = "Red" })
        assert.are.equal("decline", resolved)
        assert.are.same({}, copies_on("bd"))
    end)

    it("U3. a slot click resolves the entry's key and commits that card", function()
        local d = real_decision()
        UI_Decision.show(d)
        onSwiftReactionBtn2Click()
        assert.are.same({ SHAMAN }, State.players.player2.banish)
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"))
    end)

    it("U4. renders from an empty context (the in-TTS render sweep)", function()
        assert.is_true(UI_Decision.show({ type = "necrophage", player_key = "player1", context = {} }))
        assert.is_truthy((texts.enginePromptText or ""):find("NECROPHAGE", 1, true))
        assert.are.equal("Decline", texts.enginePromptBtn1)
    end)
end)
