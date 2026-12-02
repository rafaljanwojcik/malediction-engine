-- S69 / D-23 (Trapjaw half) -- Trapjaw Chain's pull-damage handler survives a
-- save/load and is torn down when the chain comes off.
--
-- Until S69 `EffectRegistry.equip_attachment` registered the handler as a bare
-- `Events.on` closure under `<prefix>trap_passive`. It is not a `grant_skill`
-- entry, so nothing serialized could rebuild it: `rehydrate_after_load` replays
-- `unit.skills`, legacies, relic `Legacies._handlers` and Knockback -- never
-- this. A reloaded bearer had no pull damage. And `unequip_attachment` never
-- `Events.off`'d the id, so the handler outlived the chain.
--
-- The arm is now one function (`EffectRegistry._arm_trapjaw`), idempotent,
-- reading the bearer from `State.units` at FIRE time; equip and rehydrate both
-- call it, unequip takes it off, and a bearer that is gone or no longer
-- carries the chain (combat's defeat sweep removes the unit without an
-- unequip) makes the handler take itself off.
--
-- Uses the REAL CARD_DB row (relic, Pull 6 / Range 6): Trapjaw Chain is a
-- RELIC, so one unit can never carry two (relic slot full) -- example E pins
-- that and tests two BEARERS instead.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local CHAIN = "Trapjaw Chain"
local SOURCE = "bearer:att:Trapjaw Chain:trap_passive"

local function unit(id, owner, pos)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = pos,
        max_health = 20,
        health = 20,
    })
    return id
end

---Every live on_move_resolved entry registered under `source`.
local function handlers_under(source)
    local n = 0
    for _, e in ipairs(Events._handlers.on_move_resolved or {}) do
        if e.source_id == source then
            n = n + 1
        end
    end
    return n
end

---The forced-pull payload Movement.force_pull fires (the sync shape: no
---`continuations`, register D-5), as the existing Trapjaw specs fire it.
---Since S69 S2b the Pull skill names its puller and the emitter says whether
---the two were engaged before the slide; default: pulled BY "bearer", from
---out of engagement.
local function pull(victim_id, puller_id)
    Engagement.update()
    Events.fire("on_move_resolved", {
        unit_id = victim_id,
        destination = State.units[victim_id].position,
        forced = true,
        force_type = "pull",
        puller_id = puller_id or "bearer",
        was_engaged_with_puller = false,
    })
end

---A save/load round trip in one VM: serialize, wipe State, Events and the
---registry the way a script reload wipes them, deserialize, rehydrate.
local function reload()
    local saved = State.serialize()
    State.init()
    Events.reset()
    EffectRegistry.reset()
    State.deserialize(saved)
    State.current_phase = "action"
    EffectRegistry.rehydrate_after_load()
end

describe("S69 Trapjaw Chain: reload and unequip", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        State.initiative = "player1"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("enemy", "player2", { 1.6, 1, 0 })
        unit("ally", "player1", { -1.6, 1, 0 })
    end)

    it("fixture: the enemy is engaged with the bearer", function()
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("enemy", "bearer"))
    end)

    it("A. equip -> a pull that ends engaged deals 3 (unchanged)", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        assert.are.equal(1, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("A2. an ally pulled next to the bearer takes nothing (the owner check, unchanged)", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        State.units.ally.position = { 1.6, 1, 0.1 }
        State.units.enemy.position = { 30, 1, 0 }
        pull("ally")
        assert.are.equal(20, State.units.ally.health)
    end)

    it("B. unequip -> the handler is gone and a pull deals nothing", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        assert.is_true(EffectRegistry.unequip_attachment("bearer", CHAIN, nil, { reason = "transfer" }))
        assert.are.equal(0, handlers_under(SOURCE), "unequip took the handler off")
        assert.is_nil(Events._handlers_by_source[SOURCE])
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health)
    end)

    it("B2. re-equip after an unequip -> exactly one handler, 3 damage once", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        assert.is_true(EffectRegistry.unequip_attachment("bearer", CHAIN, nil, { reason = "transfer" }))
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "transfer" }))
        assert.are.equal(1, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("C. equip -> save/load -> rehydrate -> the pull still deals 3", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        reload()
        assert.are.same({ CHAIN }, State.units.bearer.attachments, "fixture: the relic rode the save")
        assert.are.equal(1, handlers_under(SOURCE), "rehydrate re-armed the handler under the same id")
        pull("enemy")
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("C2. the rehydrated handler is owned by the bearer's seat (S66 G3, A9b after a reload)", function()
        unit("b2", "player2", { 10, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("b2", CHAIN, nil, { reason = "play" }))
        reload()
        local entry = nil
        for _, e in ipairs(Events._handlers.on_move_resolved or {}) do
            if e.source_id == "b2:att:Trapjaw Chain:trap_passive" then
                entry = e
            end
        end
        assert.is_truthy(entry)
        assert.are.equal("player2", entry.owner)
        assert.are.equal(3, entry.priority)
    end)

    it("C3. after a reload, unequip still takes the rehydrated handler off", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        reload()
        assert.is_true(EffectRegistry.unequip_attachment("bearer", CHAIN, nil, { reason = "transfer" }))
        assert.are.equal(0, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health)
    end)

    it("C4. a unit with no chain arms nothing on rehydrate", function()
        reload()
        assert.are.equal(0, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health)
    end)

    it("D. a double rehydrate leaves ONE handler and deals 3 once", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        reload()
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(1, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("D2. a rehydrate on a live game (equip, no wipe) does not double the handler", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(1, handlers_under(SOURCE))
        pull("enemy")
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("E. a relic: a second chain on one unit is refused, two bearers hold independent handlers", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        local ok, why = EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" })
        assert.is_false(ok)
        assert.are.equal("relic slot full", why)
        unit("bearer2", "player1", { 3.2, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("bearer2", CHAIN, nil, { reason = "play" }))
        reload()
        assert.are.equal(1, handlers_under(SOURCE))
        assert.are.equal(1, handlers_under("bearer2:att:Trapjaw Chain:trap_passive"))
        -- enemy at 1.6 is engaged with BOTH bearers; each chain bites only on
        -- its OWN bearer's pull (S2b: "pulled by it").
        pull("enemy", "bearer")
        assert.are.equal(17, State.units.enemy.health)
        pull("enemy", "bearer2")
        assert.are.equal(14, State.units.enemy.health)
        -- take one off: the other keeps biting.
        assert.is_true(EffectRegistry.unequip_attachment("bearer", CHAIN, nil, { reason = "transfer" }))
        assert.are.equal(0, handlers_under(SOURCE))
        assert.are.equal(1, handlers_under("bearer2:att:Trapjaw Chain:trap_passive"))
        pull("enemy", "bearer")
        assert.are.equal(14, State.units.enemy.health)
        pull("enemy", "bearer2")
        assert.are.equal(11, State.units.enemy.health)
    end)

    it("F. the bearer is read from State.units at fire time, not a captured table", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        -- A deserialize replaces every unit TABLE. Same id, a fresh table whose
        -- seat is now player2 (an Entrap flip carried through a save): the
        -- player2 unit is no longer an enemy, the player1 ally now is.
        local fresh = {}
        for k, v in pairs(State.units.bearer) do
            fresh[k] = v
        end
        fresh.owner = "player2"
        State.units.bearer = fresh
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health, "a same-seat unit is not an enemy")
        State.units.enemy.position = { 30, 1, 0 }
        State.units.ally.position = { 1.6, 1, 0.1 }
        pull("ally")
        assert.are.equal(17, State.units.ally.health, "the old seat's unit is the enemy now")
    end)

    it("G. a bearer removed WITHOUT an unequip (combat's defeat sweep) -> no damage, handler gone", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        -- combat.lua _after_defeat_window: State.units[id] = nil; Events.off(id);
        -- Engagement.update() -- no unequip_attachment on that path.
        State.units.bearer = nil
        Events.off("bearer")
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health)
        assert.are.equal(0, handlers_under(SOURCE), "the orphaned handler took itself off")
    end)

    it("G2. a bearer whose chain left the list without an unequip -> no damage, handler gone", function()
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        State.units.bearer.attachments = {}
        pull("enemy")
        assert.are.equal(20, State.units.enemy.health)
        assert.are.equal(0, handlers_under(SOURCE))
    end)
end)

-- S69 S2b -- the card's two words the handler used to ignore. "Whenever an
-- enemy BECOMES engaged with this unit by being pulled BY IT":
--   * BY IT -- `Movement.force_pull` takes `opts.puller_id` and puts it on the
--     on_move_resolved payload; the Pull skill (templates.lua `_do_pull_prompt`,
--     the only production pull) passes its bearer. No puller id -> no damage.
--   * BECOMES -- the emitter reads `Movement.is_nearby(pulled, puller)` BEFORE
--     the slide writes the position and ships it as `was_engaged_with_puller`;
--     an enemy already engaged with the bearer takes nothing.
describe("S69 S2b Trapjaw Chain: pulled BY IT, BECOMES engaged", function()
    local fired = nil

    before_each(function()
        State.init()
        State.current_phase = "action"
        State.initiative = "player1"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        -- The real prompt raises a pull_decision; accept the full distance.
        _G.UI_Decision = _G.UI_Decision or {}
        _G.UI_Decision.show_pull_prompt = function(opts)
            opts.on_resolve(opts.max_inches)
        end
        fired = {}
        Events.on("on_move_resolved", function(data)
            table.insert(fired, data)
        end, { source_id = "spy", priority = 1 })
    end)

    ---A ranged hit by `attacker_id` on `target_id`, drained the way
    ---Actions.perform_attack drains it (templates_spec's fire_and_drain).
    local function ranged_hit(attacker_id, target_id)
        local ev = {
            attacker_id = attacker_id,
            target_id = target_id,
            attack_type = "ranged",
            result = { result_type = "hit", damage = 1, is_critical = false },
            defeated = false,
            retaliators = {},
            continuations = {},
        }
        Events.fire("on_attack_resolved", ev)
        for _, cont in ipairs(ev.continuations) do
            cont(function() end)
        end
    end

    it("M1. force_pull carries the puller id and whether the two were engaged BEFORE the slide", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("far", "player2", { 5, 1, 0 })
        local res = Movement.force_pull("far", State.units.bearer.position, 6, 1.75, { puller_id = "bearer" })
        assert.is_true(res.moved)
        assert.are.equal(1, #fired)
        assert.are.equal("bearer", fired[1].puller_id)
        assert.is_false(fired[1].was_engaged_with_puller)
        assert.is_true(Engagement.is_engaged_with("far", "bearer"), "fixture: the pull ends engaged")

        unit("near", "player2", { 0, 1, 2.4 }) -- rim 0.9: already engaged
        fired = {}
        res = Movement.force_pull("near", State.units.bearer.position, 6, 1.75, { puller_id = "bearer" })
        assert.is_true(res.moved, "fixture: the pull still slides 0.65")
        assert.is_true(fired[1].was_engaged_with_puller)
    end)

    it("M2. force_pull without opts fires no puller id (every pre-S69 call shape)", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("far", "player2", { 5, 1, 0 })
        Movement.force_pull("far", State.units.bearer.position, 6, 1.75)
        assert.is_nil(fired[1].puller_id)
        assert.is_nil(fired[1].was_engaged_with_puller)
    end)

    it("P1. the bearer's own Pull (the chain's Pull 6) -> the enemy becomes engaged -> 3", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("enemy", "player2", { 5, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        Engagement.update()
        ranged_hit("bearer", "enemy")
        assert.is_true(Engagement.is_engaged_with("enemy", "bearer"), "fixture: the pull ended engaged")
        assert.are.equal("bearer", fired[1].puller_id)
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("P2. ANOTHER unit's Pull drags the enemy into the bearer's engagement -> no Trapjaw damage", function()
        unit("bearer", "player1", { 0, 1, 0 })
        State.add_test_unit({
            unit_id = "hook",
            owner = "player1",
            position = { 2, 1, 0 },
            max_health = 20,
            health = 20,
            skills = { { name = "Pull", level = 6 } },
        })
        EffectRegistry.register_unit_skills("hook")
        unit("enemy", "player2", { 1, 1, 6 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("enemy", "bearer"), "fixture: not engaged before")
        ranged_hit("hook", "enemy")
        assert.are.equal(1, #fired, "fixture: the hook pull fired")
        assert.are.equal("hook", fired[1].puller_id)
        assert.is_true(Engagement.is_engaged_with("enemy", "bearer"), "fixture: it ends engaged with the bearer")
        assert.are.equal(20, State.units.enemy.health, "pulled by the hook, not BY IT")
    end)

    it("P3. a pull with no puller id -> no damage", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("enemy", "player2", { 5, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        Movement.force_pull("enemy", State.units.bearer.position, 6, 1.75)
        assert.is_true(Engagement.is_engaged_with("enemy", "bearer"), "fixture: ended engaged")
        assert.are.equal(20, State.units.enemy.health)
    end)

    it("P4. the bearer pulls an enemy that was ALREADY engaged with it -> no damage (not BECOMES)", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("enemy", "player2", { 0, 1, 2.4 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("enemy", "bearer"), "fixture: engaged before")
        ranged_hit("bearer", "enemy")
        assert.are.equal(1, #fired, "fixture: the pull slid")
        assert.are.equal(20, State.units.enemy.health)
    end)

    it("P5. the payload's was_engaged_with_puller decides: true -> 0, false -> 3", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("enemy", "player2", { 1.6, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        Engagement.update()
        local function ev(was)
            Events.fire("on_move_resolved", {
                unit_id = "enemy",
                forced = true,
                force_type = "pull",
                puller_id = "bearer",
                was_engaged_with_puller = was,
            })
        end
        ev(true)
        assert.are.equal(20, State.units.enemy.health)
        ev(false)
        assert.are.equal(17, State.units.enemy.health)
    end)

    it("K1. combat's defeat removes the Trapjaw handler itself (no wait for the next move)", function()
        unit("bearer", "player1", { 0, 1, 0 })
        unit("killer", "player2", { 10, 1, 0 })
        assert.is_true(EffectRegistry.equip_attachment("bearer", CHAIN, nil, { reason = "play" }))
        assert.are.equal(1, handlers_under(SOURCE))
        State.units.bearer.health = 0
        local done = false
        Combat.process_defeat("bearer", "killer", function()
            done = true
        end)
        assert.is_true(done, "fixture: the defeat completed")
        assert.is_nil(State.units.bearer, "fixture: the bearer left State")
        assert.are.equal(0, handlers_under(SOURCE), "the defeat took the handler off")
        assert.is_nil(Events._handlers_by_source[SOURCE])
    end)
end)
