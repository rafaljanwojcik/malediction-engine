-- S74 fix round FN: the Necrophage review findings (lens 1 + lens 2), each
-- pinned red-first.
--
--   F1  a bot seat's Necrophage is not QUEUED at all (lens 1 MINOR 1): a
--       queued no-op is still a captured section 14.4 trigger and forced a
--       `concurrent_trigger_side` prompt on the human (Call the Fallen's rule,
--       S66 m9: do not queue when run would only call done()).
--   F2  game over runs the activation-effect abandon hooks (lens 1 MINOR 2):
--       State.close_flow_for_game_over used to empty the record list without
--       them, so a Necrophage / Soul Tethering copy stayed on the unit for good.
--   F3  a physical banish that finds no card says so, naming it (lens 1 INFO 6).
--   F7  a COPIED Frenzied does not compel a charge this activation (delegated
--       owner ruling, the N3 reading: the compulsion is snapshotted at
--       activation start, before the grant).
--   P-* lens 2's cover-gap probes, lifted as asserting examples; each is red
--       under the mutation named in its title (scratchpad revN2_tools/muts.py).
--
-- Real CARD_DB rows, the real seat door (Phases._action_activate) throughout.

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
local THAUMITE = "Thaumite Mercenary"
local RAIDER = "Boneclaw Raider"
local PENITENT = "Revalis Penitent" -- Noxious Fumes 2: an enemy within 6" activates -> 2 damage
local GOREHORN = "Paxos Gorehorn" -- Frenzied 1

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
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

---Red's Defiler "bd", a Red ally "al" 2" away, a Blue Boneclaw "en" far off.
---Discards: Red {Muq'Tovor, Healing Light}, Blue {Spirit Shaman, Thaumite}.
local function board(opts)
    opts = opts or {}
    card_unit("bd", "player1", { 0, 1, 0 }, DEFILER)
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

local function entry_labels()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.label)
    end
    return out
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

---Granted entries on a unit whose granted_by carries `mark`.
local function copies_on(uid, mark)
    local out = {}
    local u = State.units[uid]
    for _, s in ipairs((u and u.skills) or {}) do
        if type(s) == "table" and type(s.granted_by) == "string" and s.granted_by:find(mark, 1, true) then
            table.insert(out, s.name .. " " .. tostring(s.level))
        end
    end
    table.sort(out)
    return out
end

---Registry effects (live handlers' owners) whose source id carries `mark`.
local function effects_marked(mark)
    local n = 0
    for sid in pairs(EffectRegistry._effects) do
        if tostring(sid):find(mark, 1, true) then
            n = n + 1
        end
    end
    return n
end

local real_banish_mirror = Bridge.move_card_from_discard_to_banish
local saved_print = nil

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    Bridge.move_card_from_discard_to_banish = function()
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
    State.game_result = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S74 FN -- F1: a bot seat's Necrophage is never a trigger", function()
    it(
        "F1a (FLIPPED S92). a BOT Defiler beside a Blue Noxious Fumes: the bot's Necrophage is a real trigger",
        function()
            State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
            -- S92 (M5-ctl-3) FLIPPED: the bot is asked now, so its queued
            -- Necrophage is a trigger with a real choice, not the S74 no-op --
            -- the side-order question for the human (initiative) is the rules'
            -- own section 14.4 order between two real triggers.
            board()
            card_unit("rp", "player2", { 3, 1, 3 }, PENITENT)
            Engagement.update()
            State.bot_players = { player1 = true }
            State.initiative = "player2"
            local seen = raises_during(function()
                activate_door("bd")
            end)
            assert.is_true(has_value(seen, "concurrent_trigger_side"), "raised: " .. table.concat(seen, ","))
            -- The human orders the sides (nil: the default), then the bot's own
            -- Necrophage is asked at its seat; it declines here.
            local saw = false
            for _ = 1, 6 do
                local d = State.pending_decision
                if not d then
                    break
                end
                if d.type == "necrophage" then
                    saw = true
                    assert.are.equal("player1", d.player_key)
                    State.resolve_decision("decline")
                else
                    State.resolve_decision(nil)
                end
            end
            -- catches: the necrophage bot gate back
            assert.is_true(saw, "the bot's Necrophage is asked")
            assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard, "nothing banished")
            assert.are.equal(12, State.units.bd.health, "the Fumes still struck (14 - 2)")
        end
    )

    it(
        "F1au (undriven). (Q17) a BOT Defiler beside a Blue Noxious Fumes: no side-order prompt for the human",
        function()
            -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
            -- it, so the engine keeps the old gate -- the original pin, kept.
            board()
            card_unit("rp", "player2", { 3, 1, 3 }, PENITENT)
            Engagement.update()
            State.bot_players = { player1 = true }
            State.initiative = "player2"
            local seen = raises_during(function()
                activate_door("bd")
            end)
            assert.is_false(has_value(seen, "concurrent_trigger_side"), "raised: " .. table.concat(seen, ","))
            assert.is_false(has_value(seen, "necrophage"), "a bot is never asked")
            assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard, "nothing banished")
            assert.are.equal(12, State.units.bd.health, "the Fumes still struck (14 - 2)")
        end
    )

    it("F1b. (Q17b control) the same board with NO candidate in any discard reads the same", function()
        board({ p1_discard = {}, p2_discard = {} })
        card_unit("rp", "player2", { 3, 1, 3 }, PENITENT)
        Engagement.update()
        State.bot_players = { player1 = true }
        State.initiative = "player2"
        local seen = raises_during(function()
            activate_door("bd")
        end)
        assert.is_false(has_value(seen, "concurrent_trigger_side"), "raised: " .. table.concat(seen, ","))
        assert.is_false(has_value(seen, "necrophage"))
    end)

    it("F1c (FLIPPED S92). the listener queues one thunk for a bot seat and one for a human (unit pin)", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: a bot is asked, so its thunk is no no-op.
        board()
        State.current_activation = { unit_id = "bd" }
        State.bot_players = { player1 = true }
        local conts = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        -- catches: the necrophage bot gate back
        assert.are.equal(1, #conts, "a bot seat's trigger is queued")
        conts = {}
        State.bot_players = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        assert.are.equal(1, #conts, "a human seat is queued exactly one thunk")
        State.current_activation = nil
    end)

    it("F1cu (undriven). the listener queues NOTHING for a bot seat, and one thunk for a human (unit pin)", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.current_activation = { unit_id = "bd" }
        State.bot_players = { player1 = true }
        local conts = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        assert.are.equal(0, #conts, "a bot seat's no-op must not be queued")
        State.bot_players = {}
        Necrophage._on_activation_start("player1", { unit_id = "bd", continuations = conts })
        assert.are.equal(1, #conts, "a human seat is queued exactly one thunk")
        State.current_activation = nil
    end)
end)

-- =========================================================================
describe("S74 FN -- F2: game over runs the abandon hooks", function()
    it("F2a. (Q4) game over mid-activation removes a Necrophage copy, its effects and its record", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({ "Battle Cry 1", "Heal 2" }, copies_on("bd", ":necrophage:"), "fixture: the copy landed")
        State.close_flow_for_game_over()
        assert.are.same({}, copies_on("bd", ":necrophage:"))
        assert.is_false(EffectRegistry.has_skill("bd", "Heal"))
        assert.are.equal(0, effects_marked(":necrophage:"))
        assert.are.same({}, State.activation_spell_effects)
        for _, s in ipairs(Spells._activation_effects) do
            assert.is_nil(tostring(s):find(":necrophage:", 1, true), "VM list still names " .. tostring(s))
        end
        assert.is_nil(State.current_activation)
    end)

    it("F2b. game over mid-activation removes a Soul Tethering copy (its commit's grant + record)", function()
        board()
        card_unit("mq", "player1", { -6, 1, 0 }, MUQ)
        State.current_activation = { unit_id = "al" }
        -- The two calls Soul Tethering's commit makes (effects/legacies.lua).
        local temp_source = "al:soul_tether:Rend"
        EffectRegistry.grant_skill("al", {
            source_id = temp_source,
            skill_name = "Rend",
            level = 5,
            source_type = "legacy",
            owner = "player1",
        })
        assert.is_table(Spells.arm_activation_effect("soul_tethering", {
            target_id = "al",
            temp_source = temp_source,
            owner = "player1",
        }))
        assert.are.same({ "Rend 5" }, copies_on("al", ":soul_tether:"), "fixture: the copy landed")
        State.close_flow_for_game_over()
        assert.are.same({}, copies_on("al", ":soul_tether:"))
        assert.is_false(EffectRegistry.has_skill("al", "Rend"))
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("F2c. a throwing abandon cannot stop game over closing the flow", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        local real = Spells.abandon_activation_effects
        Spells.abandon_activation_effects = function()
            error("boom (spec)")
        end
        local ok, err = pcall(State.close_flow_for_game_over)
        Spells.abandon_activation_effects = real
        assert(ok, err)
        assert.is_nil(State.current_activation)
        assert.is_nil(State.pending_decision)
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("F2d. a re-entrant game over (an abandon hook ending the game again) runs the abandon once", function()
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        local real = Spells.abandon_activation_effects
        local real_hook = Spells._effect_abandon.necrophage
        local calls = 0
        Spells.abandon_activation_effects = function()
            calls = calls + 1
            return real()
        end
        -- The hook ends the game again from inside the abandon loop.
        Spells._effect_abandon.necrophage = function(rec)
            State.close_flow_for_game_over()
            return real_hook(rec)
        end
        local ok, err = pcall(State.close_flow_for_game_over)
        Spells.abandon_activation_effects = real
        Spells._effect_abandon.necrophage = real_hook
        assert(ok, err)
        assert.are.equal(1, calls)
        assert.are.same({}, copies_on("bd", ":necrophage:"))
    end)
end)

-- =========================================================================
describe("S74 FN -- F3: the physical banish miss is said", function()
    it("F3. the mirror returns false: one warning line names the card", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        Bridge.move_card_from_discard_to_banish = function()
            return false
        end
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        local warnings = 0
        for _, l in ipairs(lines) do
            if l:find("[Necrophage]", 1, true) and l:find("physical", 1, true) then
                warnings = warnings + 1
                assert.is_truthy(l:find(SHAMAN, 1, true), "the warning names the card: " .. l)
            end
        end
        assert.are.equal(1, warnings)
        assert.are.same({ SHAMAN }, State.players.player2.banish, "the logical banish stands")
    end)

    it("F3b. control: a mirror that returns true says nothing about the physical card", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("physical", 1, true), l)
        end
    end)
end)

-- =========================================================================
describe("S74 FN -- F7: a copied Frenzied (the N3 reading)", function()
    it("F7. (Q7) a copied Frenzied is held but compels no charge this activation", function()
        board({ p1_discard = { GOREHORN }, p2_discard = {} })
        State.units.en.position = { 0, 1, 8 }
        Engagement.update()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player1", GOREHORN) })
        assert.is_truthy(EffectRegistry.has_skill("bd", "Frenzied"), "the copy is held")
        assert.is_false(Engagement.is_engaged("bd"), "fixture: not engaged")
        assert.is_true(Movement.can_charge_any("bd"), "fixture: a charge IS available, so only the timing spares it")
        assert.is_false(State.current_activation.frenzied_must_charge, "snapshotted at activation start")
        assert.is_false(Actions.frenzied_charge_required("bd"))
    end)
end)

-- =========================================================================
describe("S74 FN -- lens 2's cover gaps (each red under its mutation)", function()
    it("P-N04. the same unit name in BOTH discards is offered once per pile, and the owner rides the pick", function()
        board({ p1_discard = { SHAMAN }, p2_discard = { SHAMAN } })
        activate_door("bd")
        assert.are.equal("necrophage", pending_type())
        assert.are.same({ Necrophage.key("player1", SHAMAN), Necrophage.key("player2", SHAMAN) }, entry_names())
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({ SHAMAN }, State.players.player1.discard, "Red's copy stays")
        assert.are.same({}, State.players.player2.discard)
        assert.are.same({ SHAMAN }, State.players.player2.banish)
        assert.are.same({}, State.players.player1.banish)
    end)

    it("P-N06. the label names whose discard from the ASKED seat's view (both seats)", function()
        board()
        activate_door("bd")
        assert.are.same({
            MUQ .. " (your discard)",
            SHAMAN .. " (opponent's discard)",
            THAUMITE .. " (opponent's discard)",
        }, entry_labels())
        State.resolve_decision("decline")
        State.pending_decision = nil
        Actions.end_activation()
        State.pending_decision = nil
        card_unit("bd2", "player2", { -20, 1, -20 }, DEFILER)
        activate_door("bd2")
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.same({
            MUQ .. " (opponent's discard)",
            SHAMAN .. " (your discard)",
            THAUMITE .. " (your discard)",
        }, entry_labels())
    end)

    it("P-N10. exactly ONE copy leaves a discard holding non-adjacent duplicates", function()
        board({ p1_discard = {}, p2_discard = { SHAMAN, THAUMITE, SHAMAN } })
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        assert.are.same({ THAUMITE, SHAMAN }, State.players.player2.discard)
        assert.are.same({ SHAMAN }, State.players.player2.banish)
    end)

    it("P-N25. the bot test reads the ASKED seat: Red a bot does not silence Blue's Defiler", function()
        board()
        State.bot_players = { player1 = true }
        card_unit("bd2", "player2", { -20, 1, -20 }, DEFILER)
        activate_door("bd2")
        assert.are.equal("necrophage", pending_type())
        assert.are.equal("player2", State.pending_decision.player_key)
    end)

    it("P-N02c. swift, attachment, relic and legacy cards in a discard are never offered", function()
        local others = {}
        for _, ty in ipairs({ "swift", "attachment", "relic", "legacy" }) do
            local pick = nil
            for name, c in pairs(CARD_DB) do
                if type(c) == "table" and c.card_type == ty and (pick == nil or name < pick) then
                    pick = name
                end
            end
            assert(pick, "fixture drift: no " .. ty .. " card")
            table.insert(others, pick)
        end
        board({ p1_discard = others, p2_discard = { SHAMAN } })
        activate_door("bd")
        assert.are.same({ Necrophage.key("player2", SHAMAN) }, entry_names())
    end)

    it(
        "P-N33/N36. Necrophage is a 14.4 trigger: against an enemy Noxious Fumes it is ordered, labelled 'Necrophage'",
        function()
            board()
            card_unit("pen", "player2", { -4, 1, 0 }, PENITENT)
            Engagement.update()
            activate_door("bd")
            assert.are.equal("concurrent_trigger_side", pending_type(), "two seats' triggers: the side prompt first")
            assert.are.equal("player1", State.pending_decision.player_key)
            local mine = nil
            for _, side in ipairs(State.pending_decision.context.sides or {}) do
                if side.player_key == "player1" then
                    mine = side.labels
                end
            end
            local text = type(mine) == "table" and table.concat(mine, " | ") or tostring(mine)
            assert.are.equal("Necrophage", text)
        end
    )

    it("P-N34. Blue's Defiler's trigger lands in BLUE's bucket against Red's Fumes", function()
        board()
        card_unit("bd2", "player2", { -20, 1, -20 }, DEFILER)
        card_unit("pen", "player1", { -24, 1, -20 }, PENITENT)
        Engagement.update()
        State.initiative = "player1"
        activate_door("bd2")
        assert.are.equal("concurrent_trigger_side", pending_type(), "two seats: a side prompt, not one seat's order")
        local blue = nil
        for _, side in ipairs(State.pending_decision.context.sides or {}) do
            if side.player_key == "player2" then
                blue = side.labels
            end
        end
        local text = type(blue) == "table" and table.concat(blue, " | ") or tostring(blue)
        assert.are.equal("Necrophage", text)
    end)

    it("P-N18. a copied skill's effect is owned by the Defiler's controller (Blue)", function()
        board()
        card_unit("bd2", "player2", { -20, 1, -20 }, DEFILER)
        activate_door("bd2")
        State.resolve_decision({ card_name = Necrophage.key("player1", MUQ) })
        local eff = EffectRegistry._effects[Necrophage.source_id("bd2", "Rend")]
        assert.is_table(eff, "the copied Rend is registered")
        assert.are.equal("player2", eff.owner)
    end)

    it("P-N56. a Defiler killed by an earlier-ordered Noxious Fumes is never asked", function()
        board()
        State.units.bd.health = 2
        card_unit("pen", "player2", { -4, 1, 0 }, PENITENT)
        Engagement.update()
        local raised = {}
        local real_enqueue = State.enqueue_decision
        State.enqueue_decision = function(entry, ...)
            table.insert(raised, type(entry) == "table" and entry.type or "?")
            return real_enqueue(entry, ...)
        end
        local ok, err = pcall(function()
            activate_door("bd")
            assert.are.equal("concurrent_trigger_side", pending_type())
            -- Blue's Fumes first: 2 damage kills the 2-HP Defiler before its thunk
            State.resolve_decision({ player_key = "player2" })
        end)
        State.enqueue_decision = real_enqueue
        assert(ok, err)
        assert.is_nil(State.units.bd, "fixture: the Fumes killed the Defiler")
        for _, t in ipairs(raised) do
            assert.are_not.equal("necrophage", t, "a dead Defiler was offered Necrophage")
        end
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
    end)

    it("P-N49. the real raise paints the panel title BANISH A UNIT and the whose-discard labels", function()
        local texts = {}
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
        local ok, err = pcall(function()
            board()
            activate_door("bd")
            assert.is_true(UI_Decision.show(State.pending_decision))
        end)
        _G.UI.setAttribute = saved_set
        assert(ok, err)
        assert.are.equal("BANISH A UNIT", texts.engineSwiftReactionTitle)
        assert.are.equal(MUQ .. " (your discard)", texts.engineSwiftReactionBtn1)
    end)

    it("P-N28. an offer the HUD cannot render is refused: the drain still finishes and the menu comes up", function()
        board()
        State._on_pending_decision = function(d)
            if d.type == "necrophage" then
                error("unrenderable (probe)")
            end
            return true
        end
        activate_door("bd")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.same({ SHAMAN, THAUMITE }, State.players.player2.discard)
    end)
end)
