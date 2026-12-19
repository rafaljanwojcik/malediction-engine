-- S268 item 5: a Spirit defeated by a FORCED move (a push / pull onto a
-- Hazardous piece, Trapjaw Chain's bite) is offered Last Wail before it is
-- removed. Before S268 every forced move fired on_move_resolved with no
-- continuations channel, so the Hazardous tick and Trapjaw took their
-- synchronous 2-arg defeat and Last Wail was never asked.
--
-- Real cards: Cabra Mauler (Knockback 4), Momentum Weaver (Pull 5) with Trapjaw
-- Chain, Athan, Prime Decimator (Repelled 4) carrying Umberland Lantern (a
-- Spirit), Noxious Fleshgardens (Hazardous 3), Tragedy of Greed (a Spirit),
-- Mashr (not a Spirit).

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
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MAULER = "Cabra Mauler"
local WEAVER = "Momentum Weaver"
local ATHAN = "Athan, Prime Decimator"
local GREED = "Tragedy of Greed"
local MASHR = "Mashr"
local GARDENS = "Noxious Fleshgardens"

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    Phases.reset_reprompt_bounds()
    Actions._saved_activation = nil
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = 15
    Combat._die_override_persist = true
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    _G.printToAll = function() end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    Legacies._last_wail_active = false
    _tts_mock.restore()
end)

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

local function last_wail_seat(pk)
    State.players[pk].legacy_card = "Last Wail"
    EffectRegistry.register_legacy(pk, "Last Wail")
end

---Noxious Fleshgardens' Hazardous 3, a square of half-size `half` (the real
---register_terrain door; its tall regions left out).
local function gardens(cx, cz, half)
    local row = CARD_DB[GARDENS]
    Terrain.register_terrain({
        guid = "haz",
        card_name = GARDENS,
        position = { cx, 0, cz },
        radius = half,
        regions = {},
        skills = row.skills,
    })
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

---Answer every prompt: Last Wail `answer`, the granted action ends at once,
---every push / pull at full distance (`push_none`: no push).
local function auto(answer, opts)
    opts = opts or {}
    local rec = { wails = 0, seen_on_board = {} }
    State._decision_auto_resolver = function(d)
        if d.type == "last_wail" then
            rec.wails = rec.wails + 1
            rec.seen_on_board[d.context.unit_id] = State.units[d.context.unit_id] ~= nil
            return { last_wail = answer }
        end
        if d.type == "action_granted_ap_choose" then
            rec.granted = (rec.granted or 0) + 1
            return "end_granted"
        end
        if d.type == "knockback_decision" then
            return { distance = opts.knockback or (d.context and d.context.max_inches) or 0 }
        end
        if d.type == "pull_decision" then
            return { distance = (d.context and d.context.max_inches) or 0 }
        end
        if d.type == "retaliation_offer" then
            return { retaliate = false }
        end
        return nil
    end
    return rec
end

local function defeats_of(uid)
    local n = { count = 0 }
    Events.on("on_unit_defeated", function(p)
        if p.unit_id == uid then
            n.count = n.count + 1
        end
    end, { source_id = "spec:s268fm:" .. uid })
    return n
end

---Blue's Cabra Mauler `mx` (active) hits Red's `sp` and pushes it onto the
---Gardens; `sp` has 3 health, so the Hazardous tick kills it.
local function knockback_board(card)
    last_wail_seat("player1")
    card_unit("mx", "player2", { 0, 1, 0 }, MAULER)
    card_unit("sp", "player1", { 1.6, 1, 0 }, card, 3)
    gardens(7.6, 0, 5)
    activate("mx")
end

describe("S268 item 5 -- Last Wail through a forced move", function()
    it(
        "K1. Knockback onto a Hazardous piece: the Spirit is offered Last Wail; the attack goes on only after",
        function()
            knockback_board(GREED)
            local rec = auto(true)
            local sp_defeats = defeats_of("sp")
            local m2 = State.players.player2.mastery or 0
            local lethal_source = nil
            Events.on("on_lethal_damage", function(p)
                if p.target_id == "sp" and lethal_source == nil then
                    lethal_source = p.context and p.context.source or "?"
                end
            end, { source_id = "spec:s268fm:lethal", priority = 9 })
            local calls, gone_at_callback = 0, nil
            Actions.perform_attack("mx", "sp", "melee", function()
                calls = calls + 1
                gone_at_callback = State.units.sp == nil
            end)
            assert.are.equal("terrain", lethal_source, "PRECONDITION: the Hazardous tick killed it, before the hit")
            assert.are.equal(1, rec.wails, "Last Wail asked once")
            assert.is_true(rec.seen_on_board.sp, "asked before the spirit is removed")
            assert.are.equal(1, rec.granted, "the spirit acted")
            assert.is_nil(State.units.sp)
            assert.are.equal(1, sp_defeats.count)
            assert.are.equal(1, calls, "the attack's continuation ran once")
            assert.is_true(gone_at_callback, "... after the defeat completed")
            assert.are.equal(Combat.defeat_mastery(GREED), (State.players.player2.mastery or 0) - m2, "scored once")
            assert.are.equal("mx", State.current_activation and State.current_activation.unit_id, "Blue's activation")
            assert.is_false(Legacies._last_wail_active)
        end
    )

    it("K2. control: a non-Spirit pushed onto it is defeated, never asked", function()
        knockback_board(MASHR)
        local rec = auto(true)
        local d = defeats_of("sp")
        local calls = 0
        Actions.perform_attack("mx", "sp", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(0, rec.wails)
        assert.is_nil(State.units.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, calls)
    end)

    it("K3. control: no push chosen -- the Spirit only takes the hit, no tick, no offer", function()
        knockback_board(GREED)
        State.units.sp.health = 8
        local rec = auto(true, { knockback = 0 })
        Actions.perform_attack("mx", "sp", "melee", function() end)
        assert.are.equal(0, rec.wails)
        assert.is_not_nil(State.units.sp)
    end)

    it("T1. a Trapjaw pull: the Spirit bitten to death is offered Last Wail", function()
        last_wail_seat("player1")
        card_unit("wv", "player2", { 0, 1, 0 }, WEAVER)
        assert.is_true(EffectRegistry.equip_attachment("wv", "Trapjaw Chain") ~= false, "fixture: Trapjaw equips")
        card_unit("sp", "player1", { 7, 1, 0 }, GREED, 5)
        activate("wv")
        local rec = auto(true, { knockback = 0 })
        local d = defeats_of("sp")
        local calls, gone_at_callback = 0, nil
        Actions.perform_attack("wv", "sp", "ranged", function()
            calls = calls + 1
            gone_at_callback = State.units.sp == nil
        end)
        assert.are.equal(1, rec.wails, "Last Wail asked once")
        assert.is_true(rec.seen_on_board.sp)
        assert.is_nil(State.units.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, calls)
        assert.is_true(gone_at_callback)
    end)

    it("P1. Telekinesis places an enemy Spirit on the Gardens: offered before the cast completes", function()
        last_wail_seat("player2")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("sp", "player2", { 0, 1, 0 }, GREED, 3)
        gardens(4, 0, 1.5)
        activate("rc")
        local rec = auto(true)
        local d = defeats_of("sp")
        table.insert(State.players.player1.hand, "Telekinesis")
        State.players.player1.echo = 20
        local done, gone_at_done = 0, nil
        Spells.play_spell("player1", "Telekinesis", { "sp", { 4, 1, 0 } }, function()
            done = done + 1
            gone_at_done = State.units.sp == nil
        end)
        assert.are.equal(1, rec.wails)
        assert.is_true(rec.seen_on_board.sp)
        assert.is_nil(State.units.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, done, "the cast completes once")
        assert.is_true(gone_at_done, "after the defeat")
    end)

    it("H1. Heartstab Blast pushes a surviving Spirit onto the Gardens: offered before the cast completes", function()
        last_wail_seat("player2")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player2", { 1.6, 1, 0 }, GREED, 4)
        gardens(4.6, 0, 1.5)
        activate("rc")
        local rec = auto(true)
        local d = defeats_of("sp")
        table.insert(State.players.player1.hand, "Heartstab Blast")
        State.players.player1.echo = 20
        local done, gone_at_done = 0, nil
        Spells.play_spell("player1", "Heartstab Blast", { "al" }, function()
            done = done + 1
            gone_at_done = State.units.sp == nil
        end)
        assert.are.equal(1, rec.wails, "the 3 damage left it at 1; the landing tick killed it")
        assert.is_nil(State.units.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, done)
        assert.is_true(gone_at_done)
    end)

    it("P2. Amblis Transposition swaps a Spirit onto the Gardens: offered before the cast completes", function()
        last_wail_seat("player2")
        card_unit("rc", "player1", { -10, 1, 0 }, MASHR)
        card_unit("sp", "player2", { 0, 1, 0 }, GREED, 3)
        card_unit("mo", "player1", { 6, 1, 0 }, MASHR)
        gardens(6, 0, 1.5)
        activate("rc")
        local rec = auto(true)
        local d = defeats_of("sp")
        table.insert(State.players.player1.hand, "Amblis Transposition")
        State.players.player1.echo = 20
        local done, gone_at_done = 0, nil
        Spells.play_spell("player1", "Amblis Transposition", { "sp", "mo" }, function()
            done = done + 1
            gone_at_done = State.units.sp == nil
        end)
        assert.are.equal(1, rec.wails)
        assert.is_nil(State.units.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, done)
        assert.is_true(gone_at_done)
    end)

    ---Run `fn(cb)` and return { calls, gone } for `uid`: how often the door's
    ---callback ran and whether `uid` was gone by then.
    local function through(uid, fn)
        local out = { calls = 0 }
        fn(function(r)
            out.res = r
            out.calls = out.calls + 1
            out.gone = State.units[uid] == nil
        end)
        return out
    end

    it("TD1. Thunderous Devastation's push onto the Gardens: offered before the attack goes on", function()
        last_wail_seat("player2")
        card_unit("T", "player1", { 0, 1, 0 }, MASHR)
        card_unit("sp", "player2", { 1.6, 1, 0 }, GREED, 5)
        gardens(4.6, 0, 1)
        activate("T")
        local rec = auto(true)
        local d = defeats_of("sp")
        State.players.player1.echo = 10
        table.insert(State.players.player1.hand, "Thunderous Devastation")
        assert.is_true(Spells.play_spell("player1", "Thunderous Devastation", { "T" }).valid, "fixture: cast")
        local out = through("sp", function(cb)
            Actions.perform_attack("T", "sp", "melee", cb)
        end)
        assert.are.equal(1, rec.wails)
        assert.is_true(rec.seen_on_board.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, out.calls)
        assert.is_true(out.gone, "the attack's tail after the defeat")
    end)

    it("TR1. Tremor pushes a surviving Spirit onto the Gardens: offered before the skill completes", function()
        last_wail_seat("player1")
        card_unit("pm", "player2", { 0, 1, 0 }, "Anga Pummeler")
        card_unit("sp", "player1", { 1.6, 1, 0 }, GREED, 3)
        gardens(4.6, 0, 1.5)
        activate("pm")
        local rec = auto(true)
        local d = defeats_of("sp")
        local out = through("sp", function(cb)
            APSkills.use_skill("pm", "Tremor", {}, cb)
        end)
        assert.are.equal(1, rec.wails, "2 damage left it at 1; the landing tick killed it")
        assert.is_true(rec.seen_on_board.sp)
        assert.are.equal(1, d.count)
        assert.are.equal(1, out.calls)
        assert.is_true(out.gone)
        assert.are.equal("pm", State.current_activation and State.current_activation.unit_id)
    end)

    it("TR2. Tremor pushes one at a time: the first victim's defeat and offer complete before the next push", function()
        last_wail_seat("player1")
        card_unit("pm", "player2", { 0, 1, 0 }, "Anga Pummeler")
        -- Equal distances: the tie goes by id, "a_sp" first.
        card_unit("a_sp", "player1", { 1.6, 1, 0 }, GREED, 3)
        card_unit("b_mx", "player1", { -1.6, 1, 0 }, MASHR)
        gardens(4.6, 0, 1.5)
        activate("pm")
        local rec = auto(true)
        local b_x_at_wail = nil
        local real = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            if d.type == "last_wail" then
                b_x_at_wail = State.units.b_mx and State.units.b_mx.position[1]
            end
            return real(d)
        end
        local out = through("a_sp", function(cb)
            APSkills.use_skill("pm", "Tremor", {}, cb)
        end)
        assert.are.equal(1, rec.wails)
        assert.is_true(
            math.abs((b_x_at_wail or 0) - -1.6) < 1e-6,
            "b not yet pushed when a was offered: " .. tostring(b_x_at_wail)
        )
        assert.is_true(State.units.b_mx.position[1] < -1.6 - 1, "then b is pushed")
        assert.are.equal(1, out.calls)
        assert.is_true(out.gone)
    end)

    it("RL1. Relocate onto the Gardens: the bearer (a Spirit) is offered first; the blast still lands after", function()
        last_wail_seat("player1")
        card_unit("bh", "player1", { 0, 1, 0 }, "Behemoth Khuyakine", 2)
        -- Behemoth has Clumsy (no Umberland Lantern): the field the Lantern writes.
        State.units.bh.spirit_type = true
        card_unit("en", "player2", { 7.6, 1, 0 }, MASHR)
        gardens(6, 0, 1.2)
        activate("bh")
        local rec = auto(true)
        local d = defeats_of("bh")
        local en0 = State.units.en.health
        local out = through("bh", function(cb)
            APSkills.use_skill("bh", "Relocate", { { 6, 1, 0 } }, cb)
        end)
        assert.are.equal(1, rec.wails)
        assert.is_true(rec.seen_on_board.bh)
        assert.are.equal(1, d.count)
        assert.are.equal(1, out.calls)
        assert.is_true(out.gone)
        assert.is_true(State.units.en.health < en0, "the blast's damage still landed")
    end)

    -- (Teleport's only source is Umbral Cloak, which also grants Flying -- immune to
    -- Hazardous -- so no real card dies on a Teleport landing; the conversion is
    -- covered by the shared teleport_unit payload, P1.) Spellbound Devourer is
    -- unique: the Lantern makes it a Spirit WITHOUT Flying (elite or lower only).
    it("SS1. Swap Spellbound: the Spellbound Spirit swapped onto the Gardens is offered first", function()
        last_wail_seat("player1")
        card_unit("na", "player1", { 0, 1, 0 }, "Nariev, Master of the Grotesque")
        card_unit("ux", "player1", { 4, 1, 0 }, "Spellbound Devourer", 2)
        assert.is_true(EffectRegistry.equip_attachment("ux", "Umberland Lantern") ~= false, "fixture: the Lantern")
        activate("na")
        gardens(0, 0, 1.2)
        local rec = auto(true)
        local d = defeats_of("ux")
        local out = through("ux", function(cb)
            APSkills.use_skill("na", "Swap Spellbound", { "ux" }, cb)
        end)
        assert.is_true(
            out.res and out.res.valid,
            "PRECONDITION: the swap accepted: " .. tostring(out.res and out.res.reason)
        )
        assert.are.equal(1, rec.wails)
        assert.is_true(rec.seen_on_board.ux)
        assert.are.equal(1, d.count)
        assert.are.equal(1, out.calls)
        assert.is_true(out.gone)
    end)

    it(
        "A1. the ACTIVE unit, a Spirit, Repelled onto the Gardens: offered, defeated once, the activation ends",
        function()
            last_wail_seat("player1")
            card_unit("at", "player1", { 0, 1, 0 }, ATHAN, 2)
            assert.is_true(EffectRegistry.equip_attachment("at", "Umberland Lantern") ~= false, "fixture: the Lantern")
            assert.is_true(State.units.at.spirit_type == true, "fixture: a Spirit through the Lantern")
            card_unit("tg", "player2", { -8, 1, 0 }, MASHR)
            gardens(6.2, 0, 4.5)
            activate("at")
            local rec = auto(true)
            local d = defeats_of("at")
            local calls, gone_at_callback = 0, nil
            Actions.perform_attack("at", "tg", "ranged", function()
                calls = calls + 1
                gone_at_callback = State.units.at == nil
            end)
            assert.are.equal(1, rec.wails, "Last Wail asked once")
            assert.is_true(rec.seen_on_board.at)
            assert.is_nil(State.units.at)
            assert.are.equal(1, d.count, "defeated once")
            assert.are.equal(1, calls, "one hand-off from the attack")
            assert.is_true(gone_at_callback, "the attack's tail runs after the defeat")
            assert.is_nil(State.current_activation, "its activation ended with it")
            assert.is_false(Legacies._last_wail_active)
        end
    )
end)
