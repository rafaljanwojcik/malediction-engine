-- S78 (D-3 batch 4, builder P3): SOUL MIMICRY and LANDSHIFT, the two
-- reinforcement-pack spells that were data-only S34 stubs.
--
-- Soul Mimicry (channel 3): "Choose an ally. Until the end of the activation,
-- it has the abilities of another ally within 6 inches instead of its own."
--   SM-a slot 1 an owned ally (a Seeker allowed), slot 2 ANOTHER owned ally
--        rim-to-rim within 6" of it; SM-b skills only -- the first ally's own
--        PRINTED skills are suppressed, it has the second's printed skills at
--        their levels, item-granted skills stay, everything restores at the
--        activation's end; SM-c no partner within 6" = not offerable.
-- Landshift (swift 3): "As a player declares the first player to activate a
-- unit on that round, choose a husk. Place the chosen husk anywhere within 6
-- inches of its current position ignoring obstacles."
--   LS-a the `first_activator_declared` window, either seat; LS-b any husk, a
--        free-position destination: centre travel <= 6", no path test, a final
--        spot with room for the base (Movement.place_point_ok).
--
-- Real CARD_DB rows: Akhenzan Shieldmage (Protection 1, Resistance 1), Spirit
-- Shaman (Battle Cry 1, Heal 2), Boneclaw Raider (Dash 1, Nimble 1), Kar-Mamok
-- (a seeker: Mystic Reverberation 1, Shielded 2), Winged Sandals (Flying 1,
-- Speed 2).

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
require("effects.soul_mimicry")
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

local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1, Resistance 1
local SHAMAN = "Spirit Shaman" -- Battle Cry 1, Heal 2 (Heal is an AP skill)
local RAIDER = "Boneclaw Raider" -- Dash 1, Nimble 1
local KAR = "Kar-Mamok" -- seeker: Mystic Reverberation 1, Shielded 2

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
    Phases._pending_position_spell = nil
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

local function skill_names(uid)
    local out = {}
    for _, s in ipairs(State.units[uid].skills or {}) do
        table.insert(out, (type(s) == "table" and s.name or s) .. " " .. tostring(type(s) == "table" and s.level or 1))
    end
    return out
end

local function mimicry_records()
    local n = 0
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if type(r) == "table" and r.kind == "soul_mimicry" then
            n = n + 1
        end
    end
    return n
end

local function mimicry_effects()
    local n = 0
    for sid in pairs(EffectRegistry._effects) do
        if sid:find(":soul_mimicry:", 1, true) then
            n = n + 1
        end
    end
    return n
end

local function contains(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

---Red: Shieldmage "sm" (the caster's active unit) at the origin, Shaman "sh"
---2" away, Raider "rd" 3" the other side. Blue: a Raider far off.
local function board()
    card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
    card_unit("sh", "player1", { 2, 1, 0 }, SHAMAN)
    card_unit("rd", "player1", { -3, 1, 0 }, RAIDER)
    card_unit("en", "player2", { 12, 1, 12 }, RAIDER)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

local function activate(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function cast(t1, t2, echo)
    table.insert(State.players.player1.hand, "Soul Mimicry")
    State.players.player1.echo = echo or 10
    return Spells.play_spell("player1", "Soul Mimicry", { t1, t2 })
end

---Damage `uid` takes from a 3-point hit, health restored after.
local function damage_taken(uid)
    local u = State.units[uid]
    local before = u.health
    Combat.apply_damage(uid, 3, { source = "spell" })
    local taken = before - u.health
    u.health = before
    return taken
end

local saved_print = nil
local said

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

local function said_matching(pattern)
    for _, m in ipairs(said) do
        if m:find(pattern) then
            return true
        end
    end
    return false
end

-- =========================================================================
describe("S78 P3 Soul Mimicry -- the definition", function()
    it("D1. overwrites the S34 stub: two owned-ally unit slots, positional, Mystic Reverberation refuses it", function()
        local def = Spells.DEFINITIONS["Soul Mimicry"]
        assert.are.equal("soul_mimicry", def.effect)
        assert.are.equal(3, def.echo_cost)
        assert.are.equal(2, #def.target_slots)
        assert.are.equal("unit", def.target_slots[1].kind)
        assert.are.equal("unit", def.target_slots[2].kind)
        assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.soul_mimicry)
        assert.are.equal("refused", MysticReverberation.CLASS["Soul Mimicry"])
    end)
end)

-- =========================================================================
describe("S78 P3 Soul Mimicry -- SM-b: suppression and the copy", function()
    it("S1. the first ally's own printed skills stop answering has_skill and their handler stops firing", function()
        board()
        activate("sm")
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
        assert.are.equal(2, damage_taken("sm"), "control: Resistance 1 takes 1 off a 3")

        local r = cast("sm", "sh")
        assert.is_true(r.valid)

        assert.is_false(EffectRegistry.has_skill("sm", "Resistance"))
        assert.is_false(EffectRegistry.has_skill("sm", "Protection"))
        assert.is_nil(EffectRegistry._effects["sm:Resistance"], "the printed effect is deregistered")
        assert.are.equal(3, damage_taken("sm"), "the Resistance handler no longer fires")
        assert.are.equal(1, mimicry_records())
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("S2. the copied AP skill works (Heal 2 from the Shaman), and the copied Battle Cry answers", function()
        board()
        activate("sm")
        cast("sm", "sh")
        assert.are.equal(2, EffectRegistry.has_skill("sm", "Heal"))
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Battle Cry"))
        assert.is_true(APSkills.can_use_skill("sm", "Heal").valid)
        State.units.rd.health = 1
        local res
        APSkills.use_skill("sm", "Heal", { "rd" }, function(x)
            res = x
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal(3, State.units.rd.health, "healed by the copied Heal 2")
    end)

    it("S3. a copied PASSIVE with a handler works (the Raider gets the Shieldmage's Resistance 1)", function()
        board()
        activate("sm")
        assert.are.equal(3, damage_taken("rd"))
        cast("rd", "sm")
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Resistance"))
        assert.is_false(EffectRegistry.has_skill("rd", "Nimble"), "the Raider's own Nimble is suppressed")
        assert.is_false(EffectRegistry.has_skill("rd", "Dash"))
        assert.are.equal(2, damage_taken("rd"), "the copied Resistance reduces the hit")
        -- The source keeps its own.
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
    end)

    it("S4. a skill an attachment grants stays (Winged Sandals' Flying on the Raider)", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("rd", "Winged Sandals", nil, { reason = "play" }))
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Flying"))
        activate("sm")
        cast("rd", "sh")
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Flying"), "the item's Flying stays")
        assert.are.equal(2, EffectRegistry.has_skill("rd", "Speed"), "and its Speed")
        assert.is_false(EffectRegistry.has_skill("rd", "Nimble"))
        assert.are.equal(2, EffectRegistry.has_skill("rd", "Heal"))
    end)

    it("S5. the stats are unchanged", function()
        board()
        activate("sm")
        local before = {}
        for k, v in pairs(State.units.rd.stats) do
            before[k] = v
        end
        cast("rd", "sh")
        assert.are.same(before, State.units.rd.stats)
    end)
end)

-- =========================================================================
describe("S78 P3 Soul Mimicry -- the restore", function()
    it("R1. at the activation's end: own skills back in their order, copies gone, the handler fires again", function()
        board()
        local order = skill_names("sm")
        activate("sm")
        cast("sm", "sh")
        Actions.end_activation()
        assert.are.same(order, skill_names("sm"))
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Protection"))
        assert.is_false(EffectRegistry.has_skill("sm", "Heal"))
        assert.is_false(EffectRegistry.has_skill("sm", "Battle Cry"))
        assert.are.equal(0, mimicry_effects())
        assert.are.equal(0, mimicry_records())
        assert.are.equal(2, damage_taken("sm"), "Resistance's handler is live again")
    end)

    it("R2. on a route with no on_activation_end (State.end_activation_if_active) and at game over", function()
        board()
        activate("sm")
        cast("rd", "sh")
        State.end_activation_if_active("sm", State.units.sm)
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Nimble"))
        assert.is_false(EffectRegistry.has_skill("rd", "Heal"))
        assert.are.equal(0, mimicry_effects())

        activate("sh")
        cast("rd", "sm")
        assert.is_false(EffectRegistry.has_skill("rd", "Nimble"))
        State.close_flow_for_game_over()
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Nimble"))
        assert.is_false(EffectRegistry.has_skill("rd", "Resistance"))
    end)

    it("R3. a recast on the same ally replaces the first cast; the end restores the ORIGINAL skills", function()
        board()
        local order = skill_names("rd")
        activate("sm")
        assert.is_true(cast("rd", "sh").valid)
        -- One channel per activation: the second cast stands in for a second
        -- channel door (Dual Spell / Rippling Potential clear this the same way).
        State.current_activation.channel_played = false
        assert.is_true(cast("rd", "sm").valid)
        assert.is_false(EffectRegistry.has_skill("rd", "Heal"), "the first copy is gone")
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Resistance"))
        assert.are.equal(1, mimicry_records())
        Actions.end_activation()
        assert.are.same(order, skill_names("rd"))
        assert.are.equal(0, mimicry_effects())
    end)

    it("R4. an item-granted skill is untouched by the restore (no duplicate, no loss)", function()
        board()
        EffectRegistry.equip_attachment("rd", "Winged Sandals", nil, { reason = "play" })
        local order = skill_names("rd")
        activate("sm")
        cast("rd", "sh")
        Actions.end_activation()
        assert.are.same(order, skill_names("rd"))
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Flying"))
    end)
end)

-- =========================================================================
describe("S78 P3 Soul Mimicry -- SM-a / SM-c: the 6 inch boundary and the slots", function()
    ---Place `uid` on the +x axis so its rim is `rim` inches from the origin unit's.
    local function at_rim(uid, anchor, rim)
        local ra = Movement.base_radius_of(State.units[anchor])
        local ru = Movement.base_radius_of(State.units[uid])
        State.units[uid].position = { ra + ru + rim, 1, 0 }
    end

    it("B1. slot 2 accepts an ally exactly 6 inches rim-to-rim away and refuses one just past it", function()
        card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("sh", "player1", { 0, 1, 0 }, SHAMAN)
        at_rim("sh", "sm", 6)
        assert.is_true(Spells.slot_accepts("Soul Mimicry", "player1", 2, "sh", { "sm" }))
        at_rim("sh", "sm", 6.05)
        assert.is_false(Spells.slot_accepts("Soul Mimicry", "player1", 2, "sh", { "sm" }))
    end)

    it("B2. slot 2 refuses the same ally and an enemy", function()
        board()
        assert.is_false(Spells.slot_accepts("Soul Mimicry", "player1", 2, "sm", { "sm" }))
        State.units.en.position = { 1.5, 1, 1.5 }
        assert.is_false(Spells.slot_accepts("Soul Mimicry", "player1", 2, "en", { "sm" }))
    end)

    it(
        "B3. SM-c: an ally with no other ally within 6 inches is no slot-1 answer; with none at all, no offer",
        function()
            card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
            card_unit("sh", "player1", { 0, 1, 0 }, SHAMAN)
            at_rim("sh", "sm", 6.05)
            card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
            assert.is_false(Spells.slot_accepts("Soul Mimicry", "player1", 1, "sm", {}))
            local def = Spells.DEFINITIONS["Soul Mimicry"]
            assert.is_false(Phases._slot_has_candidates("player1", def, def.target_slots[1]))
            at_rim("sh", "sm", 6)
            assert.is_true(Phases._slot_has_candidates("player1", def, def.target_slots[1]))
        end
    )

    it("B4. SM-c at the seat door: the walk refuses before any echo is spent", function()
        card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("sh", "player1", { 10, 1, 0 }, SHAMAN)
        activate("sm")
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 10
        local def = Spells.DEFINITIONS["Soul Mimicry"]
        local cancelled, got = false, nil
        Phases._walk_target_slots("player1", "Soul Mimicry", def, {
            on_targets = function(t)
                got = t
            end,
            on_cancel = function()
                cancelled = true
            end,
        })
        assert.is_true(cancelled)
        assert.is_nil(got)
        assert.are.equal(10, State.players.player1.echo)
        assert.is_true(contains(State.players.player1.hand, "Soul Mimicry"))
    end)

    it("B5. the seat walk: slot 1 paints only allies with a partner, slot 2 only that ally's partners", function()
        board()
        State.units.rd.position = { -12, 1, 0 } -- nobody within 6"
        activate("sm")
        local def = Spells.DEFINITIONS["Soul Mimicry"]
        local got = nil
        Phases._walk_target_slots("player1", "Soul Mimicry", def, {
            on_targets = function(t)
                got = t
            end,
            on_cancel = function() end,
        })
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        local ids = {}
        for _, v in ipairs(State.pending_decision.context.valid_targets) do
            table.insert(ids, v.unit_id or v)
        end
        table.sort(ids)
        assert.are.same({ "sh", "sm" }, ids)
        State.resolve_decision({ targets = { "sm" } })
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        ids = {}
        for _, v in ipairs(State.pending_decision.context.valid_targets) do
            table.insert(ids, v.unit_id or v)
        end
        assert.are.same({ "sh" }, ids)
        State.resolve_decision({ targets = { "sh" } })
        assert.are.same({ "sm", "sh" }, got)
    end)

    it("B6. a Seeker is a legal slot-1 answer (no restriction is printed)", function()
        card_unit("km", "player1", { 0, 1, 0 }, KAR)
        card_unit("sh", "player1", { 2, 1, 0 }, SHAMAN)
        assert.is_true(Spells.slot_accepts("Soul Mimicry", "player1", 1, "km", {}))
        activate("sh")
        cast("km", "sh")
        assert.is_false(EffectRegistry.has_skill("km", "Mystic Reverberation"))
        assert.are.equal(2, EffectRegistry.has_skill("km", "Heal"))
    end)

    it("B7. the resolver re-checks: a scripted pair out of range changes nothing", function()
        card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("sh", "player1", { 0, 1, 0 }, SHAMAN)
        at_rim("sh", "sm", 6.05)
        activate("sm")
        cast("sm", "sh")
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
        assert.is_false(EffectRegistry.has_skill("sm", "Heal"))
        assert.are.equal(0, mimicry_records())
        assert.is_true(said_matching("%[Soul Mimicry%]"))
    end)

    it("B8. outside an activation it cannot be cast at all (the channel door)", function()
        board()
        table.insert(State.players.player1.hand, "Soul Mimicry")
        State.players.player1.echo = 10
        local r = Spells.play_spell("player1", "Soul Mimicry", { "sm", "sh" })
        assert.is_false(r.valid)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
        -- And the effect itself refuses with no activation to end it (a
        -- record armed here could only be abandoned on the next reload).
        local ok = SoulMimicry.apply("sm", "sh", "player1")
        assert.is_false(ok)
        assert.are.equal(0, mimicry_records())
        assert.are.equal(1, EffectRegistry.has_skill("sm", "Resistance"))
    end)
end)

-- =========================================================================
describe("S78 P3 Soul Mimicry -- reload mid-activation (main.lua's onLoad order)", function()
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
            local key = "S78P3JSON#" .. n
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
        State._on_pending_decision = nil
        return saved
    end

    it("L1. the suppression and the copy survive; the activation's end still restores exactly", function()
        board()
        local order = skill_names("rd")
        activate("sm")
        cast("rd", "sh")
        round_trip()
        assert.are.equal("sm", State.current_activation and State.current_activation.unit_id)
        assert.is_false(EffectRegistry.has_skill("rd", "Nimble"), "still suppressed after the reload")
        assert.are.equal(2, EffectRegistry.has_skill("rd", "Heal"), "the copy rebuilt from unit.skills")
        assert.are.equal(1, mimicry_records())
        Actions.end_activation()
        assert.are.same(order, skill_names("rd"))
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Nimble"))
        assert.is_false(EffectRegistry.has_skill("rd", "Heal"))
        assert.are.equal(0, mimicry_effects())
    end)

    it(
        "L3. a legacy's bump on a printed skill (Fevered Surge) is the legacy's: kept as Spell Strike 1, restored once",
        function()
            card_unit("ar", "player1", { 0, 1, 0 }, "Conclave Artillerist") -- Pinpoint 1, Spell Strike 1
            card_unit("sh", "player1", { 2, 1, 0 }, SHAMAN)
            State.players.player1.legacy_card = "Liena, Who Dreams"
            EffectRegistry.register_legacy("player1", "Liena, Who Dreams")
            assert.are.equal(2, EffectRegistry.has_skill("ar", "Spell Strike"), "printed 1 + the legacy's bump")
            local order = skill_names("ar")
            activate("sh")
            cast("ar", "sh")
            assert.are.equal(1, EffectRegistry.has_skill("ar", "Spell Strike"), "the legacy's part stays")
            assert.is_false(EffectRegistry.has_skill("ar", "Pinpoint"))
            round_trip()
            assert.are.equal(1, EffectRegistry.has_skill("ar", "Spell Strike"), "no second stand-in after the reload")
            Actions.end_activation()
            assert.are.same(order, skill_names("ar"))
            assert.are.equal(2, EffectRegistry.has_skill("ar", "Spell Strike"))
        end
    )

    it("L2. a save with the record but no live activation restores on load", function()
        board()
        local order = skill_names("rd")
        activate("sm")
        cast("rd", "sh")
        State.current_activation = nil -- a gap save that kept the record
        round_trip()
        assert.are.same(order, skill_names("rd"))
        assert.are.equal(1, EffectRegistry.has_skill("rd", "Nimble"))
        assert.are.equal(0, mimicry_records())
    end)
end)

-- =========================================================================
-- LANDSHIFT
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

describe("S78 P3 Landshift -- the definition and the window (LS-a)", function()
    it("W1. overwrites the S34 stub: a first_activator_declared reaction for any seat; MR no_unit", function()
        local def = Spells.DEFINITIONS["Landshift"]
        assert.are.equal("landshift", def.effect)
        assert.are.equal("first_activator_declared", def.timing.window)
        assert.is_true(def.timing.any_seat)
        assert.is_true(SpellsSwift.is_reaction_only("Landshift"))
        assert.are.equal("no_unit", MysticReverberation.CLASS["Landshift"])
    end)

    it("W2. not castable outside the window (during an ordinary activation)", function()
        ls_board()
        State.activation_order.last_player = "player2"
        Actions.begin_activation("u1")
        give("player1", "Landshift")
        local r = Spells.play_spell("player1", "Landshift", { "h1", { 3, 1, 0 } })
        assert.is_false(r.valid)
        assert.are.equal(10, State.players.player1.echo)
        assert.are.same({ 0, 1, 0 }, State.husks.h1.position)
    end)

    it("W3. the non-initiative seat is offered it at the declaration; a scripted answer moves the husk", function()
        ls_board()
        give("player2", "Landshift")
        local got = declare("u1")
        assert.are.equal("swift_reaction", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.is_true(contains(State.pending_decision.context.available_swifts, "Landshift"))
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 4, 1, 3 } } })
        assert.are.same({ 4, 1, 3 }, State.husks.h1.position)
        assert.are.equal(7, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.discard, "Landshift"))
        assert.is_true(got().valid, "the declared activation proceeds")
        assert.is_true(State.units.u1.exhausted)
    end)

    it("W4. the INITIATIVE seat is asked too (the any-seat pass), after the printed responder", function()
        ls_board()
        give("player1", "Landshift")
        local got = declare("u1")
        assert.are.equal("swift_reaction", State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.same({ "Landshift" }, State.pending_decision.context.available_swifts)
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { -3, 1, 2 } } })
        assert.are.same({ -3, 1, 2 }, State.husks.h1.position)
        assert.are.equal(7, State.players.player1.echo)
        assert.is_true(got().valid)
    end)

    it("W5. both seats hold one: the non-initiative seat first, then the initiative seat", function()
        ls_board()
        give("player1", "Landshift")
        give("player2", "Landshift")
        local got = declare("u1")
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision(nil) -- pass
        assert.are.equal("swift_reaction", State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key)
        State.resolve_decision(nil)
        assert.is_true(got().valid)
        assert.are.same({ 0, 1, 0 }, State.husks.h1.position)
    end)

    it("W6. Seize the Initiative is never offered to the initiative seat; a seize skips the second pass", function()
        ls_board()
        give("player1", "Seize the Initiative")
        local got = declare("u1")
        assert.is_nil(State.pending_decision, "nothing to offer either seat")
        assert.is_true(got().valid)

        reset_all()
        ls_board()
        give("player2", "Seize the Initiative")
        give("player1", "Landshift")
        got = declare("u1")
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ card_name = "Seize the Initiative" })
        assert.is_true(got().seized)
        assert.is_nil(State.pending_decision, "the seized declaration asks nobody else")
    end)

    it("W7. not offered once the round's first activation has happened, nor with no husk on the table", function()
        ls_board()
        give("player1", "Landshift")
        State.activation_order.last_player = "player2"
        local got = declare("u1")
        assert.is_nil(State.pending_decision)
        assert.is_true(got().valid)

        reset_all()
        card_unit("u1", "player1", { -10, 1, -10 }, RAIDER)
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        give("player1", "Landshift")
        give("player2", "Landshift")
        got = declare("u1")
        assert.is_nil(State.pending_decision, "no husk: never offered")
        assert.is_true(got().valid)
    end)
end)

describe("S78 P3 Landshift -- LS-b: the destination", function()
    it("P1. centre travel exactly 6 inches is legal; just past it is refused", function()
        ls_board()
        assert.is_true(SpellsSwift.landshift_destination_ok("h1", { 6, 1, 0 }))
        assert.is_false(SpellsSwift.landshift_destination_ok("h1", { 6.05, 1, 0 }))
        local d = 6 / math.sqrt(2)
        assert.is_true(SpellsSwift.landshift_destination_ok("h1", { d, 1, d }))
    end)

    it("P2. the final spot needs room: not on a unit, not on another husk, not off the battlefield", function()
        ls_board()
        card_unit("blk", "player1", { 3, 1, 0 }, RAIDER)
        local ok, why = SpellsSwift.landshift_destination_ok("h1", { 3, 1, 0 })
        assert.is_false(ok)
        assert.matches("no room", why)
        State.add_test_husk({ husk_id = "h3", position = { 0, 1, 4 } })
        assert.is_false(SpellsSwift.landshift_destination_ok("h1", { 0, 1, 4.5 }))
        State.husks.h1.position = { 13, 1, 0 }
        assert.is_false(SpellsSwift.landshift_destination_ok("h1", { 14.9, 1, 0 }), "the base overhangs the edge")
        -- Its own current spot is room enough (it vacates it).
        assert.is_true(SpellsSwift.landshift_destination_ok("h1", { 13, 1, 0 }))
    end)

    it("P3. 'ignoring obstacles': a unit standing on the straight line does not block the move", function()
        ls_board()
        card_unit("mid", "player1", { 3, 1, 0 }, RAIDER)
        assert.is_true(SpellsSwift.landshift_destination_ok("h1", { 6, 1, 0 }))
    end)

    it("P4. an illegal final spot is refused at resolution: echo paid, the husk stays, one line", function()
        ls_board()
        card_unit("blk", "player1", { 3, 1, 0 }, RAIDER)
        give("player2", "Landshift")
        declare("u1")
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 3, 1, 0 } } })
        assert.are.same({ 0, 1, 0 }, State.husks.h1.position)
        assert.is_true(said_matching("the husk stays where it is"))
    end)

    it("P5. the seat path: husk pick, then the free marker; a refused drop re-prompts, a legal one moves it", function()
        ls_board()
        give("player2", "Landshift")
        local got = declare("u1")
        State.resolve_decision({ card_name = "Landshift" })
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        local values = {}
        for _, o in ipairs(State.pending_decision.context.options) do
            table.insert(values, o.value)
        end
        assert.are.same({ "h1", "h2" }, values)
        State.resolve_decision({ card_name = "h1" })
        assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
        assert.is_true(State.pending_decision.context.free)
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ destination = { 7, 1, 0 } }) -- 7" away: refused
        assert.are.equal("action_select_spell_slot_position", State.pending_decision.type, "re-prompted")
        assert.are.equal(10, State.players.player2.echo, "nothing charged yet")
        State.resolve_decision({ destination = { 5, 1, 0 } })
        assert.are.same({ 5, 1, 0 }, State.husks.h1.position)
        assert.are.equal(7, State.players.player2.echo)
        assert.is_true(got().valid)
    end)

    it("P6. the physical husk moves the way placement moves one (unlock, smooth move, height kept)", function()
        ls_board()
        State.husks.h1.guid = "husk_obj"
        local calls = {}
        local obj = {
            setLock = function(v)
                table.insert(calls, "lock:" .. tostring(v))
            end,
            setPositionSmooth = function(p)
                table.insert(calls, string.format("move:%s,%s,%s", p[1], p[2], p[3]))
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
        give("player2", "Landshift")
        declare("u1")
        State.resolve_decision({ card_name = "Landshift", targets = { "h1", { 2, 5, 2 } } })
        assert.are.same({ 2, 1, 2 }, State.husks.h1.position, "the husk keeps its height")
        assert.are.equal("lock:false", calls[1])
        assert.are.equal("move:2,1,2", calls[2])
    end)

    it("P8. every prompt on the seat path renders through the existing panels (HUD text, husk labels)", function()
        ls_board()
        give("player2", "Landshift")
        local texts = {}
        local real_set = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val, ...)
            if attr == "text" then
                table.insert(texts, tostring(val))
            end
            return real_set(id, attr, val, ...)
        end
        local function shown(needle)
            for _, t in ipairs(texts) do
                if t:find(needle, 1, true) then
                    return true
                end
            end
            return false
        end
        declare("u1")
        assert.is_true(UI_Decision.show(State.pending_decision), "swift_reaction renders")
        assert.is_true(shown("Landshift"))
        State.resolve_decision({ card_name = "Landshift" })
        assert.is_true(UI_Decision.show(State.pending_decision), "the husk pick renders")
        assert.is_true(shown("Landshift -- which husk?"))
        assert.is_true(shown("Husk 1"))
        State.resolve_decision({ card_name = "h1" })
        assert.is_true(UI_Decision.show(State.pending_decision), "the free position slot renders")
        assert.is_true(shown("drag the target marker to the destination"))
        _G.UI.setAttribute = real_set
    end)

    it("P7. the husk pick lists every husk in id order, labelled by its nearest unit", function()
        ls_board()
        local opts = SpellsSwift.landshift_husk_options()
        assert.are.equal(2, #opts)
        assert.are.equal("h1", opts[1].value)
        assert.matches("Boneclaw Raider", opts[1].label)
    end)
end)
