-- S71 Stage 3 / register D-22: on_activation_start IS A DRAINING, ORDERED EMITTER
-- (game_rules.md section 14.4).
--
-- WHAT WAS WRONG. Actions.begin_activation fired on_activation_start through a
-- bare Events.fire, and every handler on it acted INLINE: Regeneration healed,
-- Decaying / Noxious Fumes / Dire / Hazardous dealt damage through the 3-arg
-- Combat.apply_damage (so Protection, the Vexillum absorb and the
-- damage_about_to_be_dealt swift window could never answer it), and Relentless
-- Surge / Soul Tethering promoted their prompt into the slot DURING the fire
-- and chained back by raising the action menu themselves. No order was ever
-- offered: Regeneration + Fumes on a 2-HP unit lived or died by registration
-- order.
--
-- WHAT THIS PINS. On the async arm (Phases._action_activate's continuation)
-- the emitter seeds payload.continuations, fires through Events.fire_ordered
-- and drains the list before the tail; the owned triggers QUEUE and are
-- ordered (side prompt / order prompt), the unowned Hazardous tick queues
-- after them; Surge and Soul Tethering run as thunks whose chain-back is the
-- drain's done(), and the action menu is raised ONCE, by the tail. The sync
-- arm (a bare begin_activation, a direct Events.fire) is byte-for-byte as it
-- was.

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
require("main")

local PRISTINE_EVENTS = Events.snapshot()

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local saved = {}
local menus, handoffs = 0, 0

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved.prompt_action = Phases._prompt_action
    saved.after_activation = Phases._action_after_activation
    saved.enqueue = State.enqueue_decision
    saved.apply_damage = Combat.apply_damage
    saved.recover_health = Combat.recover_health
    menus, handoffs = 0, 0
    Phases._prompt_action = function()
        menus = menus + 1
    end
    Phases._action_after_activation = function()
        handoffs = handoffs + 1
    end
end)

after_each(function()
    Phases._prompt_action = saved.prompt_action
    Phases._action_after_activation = saved.after_activation
    State.enqueue_decision = saved.enqueue
    Combat.apply_damage = saved.apply_damage
    Combat.recover_health = saved.recover_health
    if saved.tether_db then
        _G.CARD_DB["Fallen Grunt"], _G.CARD_DB["Fallen Target"] = saved.grunt, saved.target
        saved.tether_db = nil
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    _tts_mock.restore()
end)

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    for k, v in pairs(opts.stats or {}) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
        card_name = opts.card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Drive the REAL door: Phases._action_activate, with the activation order
---set the way `activation()` in the s66 spec sets it.
local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Phases._action_activate(owner, uid)
end

---Record every decision that reaches the slot (no auto-resolver: the prompts
---sit pending and the test answers them with State.resolve_decision).
local function record()
    local raised = {}
    State._on_pending_decision = function(d)
        table.insert(raised, d)
    end
    return raised
end

local function types_of(raised)
    local out = {}
    for _, d in ipairs(raised) do
        table.insert(out, d.type)
    end
    return table.concat(out, ",")
end

local function side_labels(entry, pk)
    for _, s in ipairs(entry.context.sides) do
        if s.player_key == pk then
            return table.concat(s.labels, " | ")
        end
    end
    return nil
end

local function option_labels(entry)
    local out = {}
    for _, o in ipairs(entry.context.options) do
        table.insert(out, o.label)
    end
    table.sort(out)
    return table.concat(out, " | ")
end

---The answer to a concurrent_trigger_order prompt that picks the option
---whose label starts with `prefix`.
local function pick(entry, prefix)
    for _, o in ipairs(entry.context.options) do
        if o.label:sub(1, #prefix) == prefix then
            return { card_name = o.value }
        end
    end
    error("no option starting with " .. prefix .. " in " .. option_labels(entry))
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function read_source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

local function count(hay, needle)
    local n, i = 0, 1
    while true do
        local a, b = string.find(hay, needle, i, true)
        if not a then
            return n
        end
        n = n + 1
        i = b + 1
    end
end

---V (player2, the activating seat) with Regeneration; E (player1) with
---Noxious Fumes 2 within 6".
local function regen_vs_fumes(hp, max_hp, regen)
    unit("V", "player2", {
        skills = { { name = "Regeneration", level = regen or 2 } },
        health = hp,
        max_health = max_hp or 10,
        card_name = "Victim",
    })
    unit("E", "player1", {
        position = { 2, 1, 0 },
        skills = { { name = "Noxious Fumes", level = 2 } },
        card_name = "Emitter",
    })
end

---Hold the slot with a plain blocker the first time a decision of `kind` is
---enqueued, so that entry waits in the queue (its revalidate then runs only
---when the blocker resolves).
local function block_first(kind)
    local orig = State.enqueue_decision
    local blocked = false
    State.enqueue_decision = function(entry)
        if not blocked and type(entry) == "table" and entry.type == kind then
            blocked = true
            State.set_pending_decision({ type = "zz_blocker", callback = function() end })
        end
        return orig(entry)
    end
end

---An unowned priority-4 spy that appends ONE sentinel thunk after the owned
---block, so an example can see that the drain actually FINISHED (rather than
---stranding on a thunk that never called done) and how many menus were up
---when it ran. A `_prompt_action` chain-back raises its menu WITHOUT the
---sentinel ever running; the tail's menu always comes after it.
local function sentinel()
    local log = { runs = 0, menus_at = nil, handoffs_at = nil }
    Events.on("on_activation_start", function(data)
        if type(data.continuations) == "table" then
            table.insert(data.continuations, function(done)
                log.runs = log.runs + 1
                log.menus_at = menus
                log.handoffs_at = handoffs
                done()
            end)
        end
    end, { source_id = "s71g3_sentinel", priority = 4 })
    return log
end

describe("S71 Stage 3: on_activation_start drains and orders its triggers", function()
    -- =====================================================================
    describe("the emitter", function()
        it("S1. fence: one fire_ordered, one labelled drain, no bare fire", function()
            local src = read_source("lua/actions.lua")
            assert.are.equal(0, count(src, 'Events.fire("on_activation_start"'), "no bare fire is left")
            assert.are.equal(1, count(src, 'Events.fire_ordered("on_activation_start"'))
            assert.are.equal(1, count(src, '"on_activation_start")'), "one drain carries the label")
            assert.is_truthy(
                src:find('drain_continuations%(payload%.continuations, on_windows_closed, "on_activation_start"%)'),
                "the drain's terminal is the tail"
            )
        end)

        it("S2. the sync arm is unchanged: a bare begin_activation answers inline with no table", function()
            unit("V", "player1", {
                skills = { { name = "Regeneration", level = 2 }, { name = "Decaying", level = 1 } },
                health = 5,
            })
            local seen_tables = {}
            Events.on("on_activation_start", function(data)
                table.insert(seen_tables, data.continuations == nil and "nil" or "table")
            end, { source_id = "s71s3_spy", priority = 4 })
            local concurrent = 0
            State._decision_auto_resolver = function(entry)
                if entry.type == "concurrent_trigger_side" or entry.type == "concurrent_trigger_order" then
                    concurrent = concurrent + 1
                end
                return {}
            end
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            local res = Actions.begin_activation("V")
            assert.is_truthy(res)
            assert.is_true(res.valid)
            assert.are.equal("nil", table.concat(seen_tables, ","))
            assert.are.equal(0, concurrent)
            assert.are.equal(6, State.units.V.health, "5 + 2 - 1, inline")
            State.units.V.health = 3
            Events.fire("on_activation_start", { unit_id = "V" })
            assert.are.equal(4, State.units.V.health, "a direct fire still acts during the fire")
        end)
    end)

    -- =====================================================================
    describe("Regeneration vs Noxious Fumes (two seats)", function()
        it("S3. the ONLY prompt is concurrent_trigger_side at the initiative seat; no menu yet", function()
            regen_vs_fumes(2)
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", types_of(raised))
            local side = raised[1]
            assert.are.equal("player1", side.player_key)
            assert.are.equal("on_activation_start", side.context.event)
            assert.are.equal("Regeneration — Victim", side_labels(side, "player2"))
            assert.are.equal("Noxious Fumes — Emitter", side_labels(side, "player1"))
            assert.are.equal(0, menus)
            assert.are.equal(0, handoffs)
            assert.are.equal(2, State.units.V.health, "nothing resolved before the answer")
        end)

        it("S4. theirs first (player2): healed to 4, then -2; one menu, no hand-off", function()
            regen_vs_fumes(2)
            record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", pending_type())
            State.resolve_decision({ player_key = "player2" })
            assert.are.equal(2, State.units.V.health)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
            assert.is_nil(State.pending_decision)
        end)

        it("S5. mine first (player1): Fumes kills V; one hand-off, no menu", function()
            regen_vs_fumes(2)
            local raised = record()
            activate("V")
            State.resolve_decision({ player_key = "player1" })
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
            assert.are.equal("concurrent_trigger_side", types_of(raised), "no action_choose_action was raised")
        end)

        it("S5b. a nil answer keeps the default order (initiative seat first)", function()
            regen_vs_fumes(2)
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", types_of(raised))
            State.resolve_decision(nil)
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        it("S6. initiative at player2: the side prompt lands at player2", function()
            State.initiative = "player2"
            regen_vs_fumes(2)
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", types_of(raised))
            assert.are.equal("player2", raised[1].player_key)
            assert.are.equal("Regeneration — Victim", side_labels(raised[1], "player2"))
            State.resolve_decision({ player_key = "player1" })
            assert.is_nil(State.units.V, "the other seat first: Fumes kills before the heal")
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        it("S9. a bot initiative seat: no prompt, sorted order, one menu", function()
            State.bot_players.player1 = true
            -- at max 3: Fumes first (the initiative seat) 3 -> 1 -> 3; Regen first 3 -> 3 -> 1
            regen_vs_fumes(3, 3)
            local raised = record()
            activate("V")
            assert.are.equal("", types_of(raised))
            assert.are.equal(3, State.units.V.health, "sorted: the initiative seat's Fumes first")
            assert.are.equal(1, menus)
        end)

        it("S19. a level-0 Regeneration queues nothing: no pointless side prompt (the C8 rule)", function()
            regen_vs_fumes(4, 10, 0)
            local raised = record()
            activate("V")
            assert.are.equal("", types_of(raised), "only Fumes queued: one trigger, no prompt")
            assert.are.equal(2, State.units.V.health)
            assert.are.equal(1, menus)
        end)

        it("S19b. a level-0 Noxious Fumes queues nothing either (the aura arm)", function()
            unit("V", "player2", {
                skills = { { name = "Regeneration", level = 2 } },
                health = 4,
                card_name = "Victim",
            })
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 0 } },
                card_name = "Emitter",
            })
            local raised = record()
            activate("V")
            assert.are.equal("", types_of(raised))
            assert.are.equal(6, State.units.V.health)
            assert.are.equal(1, menus)
        end)

        it("S10. a refused side prompt: default order, the drain finishes, one menu", function()
            regen_vs_fumes(3, 3)
            local refused = 0
            State.enqueue_decision = function(entry)
                refused = refused + 1
                entry.on_refused()
            end
            activate("V")
            assert.are.equal(1, refused)
            assert.are.equal(3, State.units.V.health)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
        end)
    end)

    -- =====================================================================
    describe("one seat: the order prompt", function()
        local function regen_decaying()
            -- 1 HP; Regeneration 2 first -> 3 -> 2; Decaying 1 first -> 0
            unit("V", "player2", {
                skills = { { name = "Regeneration", level = 2 }, { name = "Decaying", level = 1 } },
                health = 1,
                card_name = "Victim",
            })
        end

        it("S7. one concurrent_trigger_order at the owner naming both; Regeneration first survives", function()
            regen_decaying()
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_order", types_of(raised))
            assert.are.equal("player2", raised[1].player_key)
            assert.are.equal("on_activation_start", raised[1].context.event)
            assert.are.equal("Decaying — Victim | Regeneration — Victim", option_labels(raised[1]))
            assert.are.equal(0, menus)
            State.resolve_decision(pick(raised[1], "Regeneration"))
            assert.are.equal(2, State.units.V.health)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
        end)

        it("S7b/S12. Decaying first kills V; Regeneration's thunk no-ops; one hand-off, empty queue", function()
            regen_decaying()
            local raised = record()
            local errors = {}
            _G.printToAll = function(msg)
                if tostring(msg):find("failed", 1, true) then
                    table.insert(errors, tostring(msg))
                end
            end
            activate("V")
            State.resolve_decision(pick(raised[1], "Decaying"))
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
            assert.are.equal(0, #State._decision_queue)
            assert.is_nil(State.pending_decision)
            assert.are.same({}, errors)
        end)

        it(
            "S8. Fumes from two emitters: one order prompt, 4 damage, the second-ordered emitter is the killer",
            function()
                unit("V", "player2", { health = 4, card_name = "Victim" })
                unit("A", "player1", {
                    position = { 2, 1, 0 },
                    skills = { { name = "Noxious Fumes", level = 2 } },
                    card_name = "Emitter A",
                })
                unit("B", "player1", {
                    position = { -2, 1, 0 },
                    skills = { { name = "Noxious Fumes", level = 2 } },
                    card_name = "Emitter B",
                })
                local killers = {}
                Events.on("on_unit_defeated", function(data)
                    table.insert(killers, tostring(data.killer_id))
                end, { source_id = "s71s3_defeat_spy", priority = 4 })
                local raised = record()
                activate("V")
                assert.are.equal("concurrent_trigger_order", types_of(raised))
                assert.are.equal("player1", raised[1].player_key)
                assert.are.equal("Noxious Fumes — Emitter A | Noxious Fumes — Emitter B", option_labels(raised[1]))
                State.resolve_decision(pick(raised[1], "Noxious Fumes — Emitter B"))
                assert.is_nil(State.units.V, "2 + 2 = 4 damage")
                assert.are.equal("A", table.concat(killers, ","), "the emitter ordered SECOND dealt the lethal tick")
                assert.are.equal(1, handoffs)
            end
        )
    end)

    -- =====================================================================
    describe("the damage is answerable now", function()
        local function fumes_with_protection(hp, persist)
            unit("V", "player2", {
                health = hp,
                skills = persist and { { name = "Persist", level = 1 } } or {},
                card_name = "Victim",
            })
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            if not persist then
                unit("P", "player2", {
                    position = { -2, 1, 0 },
                    skills = { { name = "Protection", level = 1 } },
                    card_name = "Protector",
                })
            end
        end

        it("S11. Protection: damage_absorb at V's owner before any menu; absorb -> V survives", function()
            fumes_with_protection(2)
            local raised = record()
            activate("V")
            assert.are.equal("damage_absorb", types_of(raised))
            assert.are.equal("player2", raised[1].player_key)
            assert.are.equal(0, menus)
            State.resolve_decision({ absorb = true })
            assert.are.equal(2, State.units.V.health)
            assert.are.equal(8, State.units.P.health)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
        end)

        it("S11. Protection declined -> V defeated, one hand-off", function()
            fumes_with_protection(2)
            record()
            activate("V")
            assert.are.equal("damage_absorb", pending_type())
            State.resolve_decision({ absorb = false })
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        it("S11b. V's own Persist is never offered (V is exhausted at activation start)", function()
            fumes_with_protection(2, true)
            local raised = record()
            activate("V")
            assert.are.equal("", types_of(raised))
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
        end)

        -- Review C (Stage 3) #8: Andravon's Protection is now reachable against
        -- activation-start damage (the 3-arg apply_damage with on_complete
        -- opens the damage_about_to_be_dealt pipeline it listens on). Correct by
        -- the card text; pinned so the new door is a known one.
        it(
            "S11c. Andravon's Protection is offered against Fumes damage at activation start; discard -> V survives",
            function()
                unit("V", "player2", { health = 2, card_name = "Victim" })
                unit("E", "player1", {
                    position = { 2, 1, 0 },
                    skills = { { name = "Noxious Fumes", level = 2 } },
                    card_name = "Emitter",
                })
                Legacies._register_andravons_protection("player2")
                State.players.player2.hand = { "Card1" }
                local raised = record()
                activate("V")
                assert.are.equal("andravons_protection", types_of(raised))
                assert.are.equal("player2", raised[1].player_key)
                assert.are.equal(2, raised[1].context.prevent, "min(3, the 2 Fumes damage)")
                assert.are.equal(0, menus)
                State.resolve_decision({ card_name = "Card1" })
                assert.are.equal(2, State.units.V.health, "the whole hit prevented")
                assert.are.equal(0, #State.players.player2.hand, "the card was discarded")
                assert.are.equal(1, menus)
                assert.are.equal(0, handoffs)
            end
        )
    end)

    -- =====================================================================
    describe("Hazardous (unowned) resolves last", function()
        local function hazard_piece()
            Terrain.register_terrain({
                guid = "haz",
                card_name = "Noxious Test",
                position = { 0, 0, 0 },
                radius = 1.0,
                regions = {},
                skills = { { name = "Hazardous", level = 3 } },
            })
        end

        local function spy_effects()
            local log = {}
            Combat.apply_damage = function(target_id, amount, context, on_complete)
                table.insert(log, "dmg:" .. tostring(context and context.source or "aura") .. ":" .. amount)
                return saved.apply_damage(target_id, amount, context, on_complete)
            end
            Combat.recover_health = function(unit_id, amount, context)
                table.insert(log, "heal:" .. amount)
                return saved.recover_health(unit_id, amount, context)
            end
            return log
        end

        it("S13. direct fire_ordered: the hazard thunk is the LAST entry, after the order step", function()
            hazard_piece()
            regen_vs_fumes(5)
            State.current_activation = { unit_id = "V", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local log = spy_effects()
            local payload = { unit_id = "V", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal("", table.concat(log, ","), "nothing acted during the fire")
            assert.are.equal(2, #payload.continuations, "the order step + the hazard tick")
            payload.continuations[#payload.continuations](function() end)
            assert.are.equal("dmg:terrain:3", table.concat(log, ","))
        end)

        it("S13. through the activation the tick lands after both owned triggers, in either order", function()
            for _, first in ipairs({ "player2", "player1" }) do
                reset_all()
                menus, handoffs = 0, 0
                hazard_piece()
                regen_vs_fumes(5)
                local log = spy_effects()
                record()
                activate("V")
                assert.are.equal("concurrent_trigger_side", pending_type())
                State.resolve_decision({ player_key = first })
                local want = first == "player2" and "heal:2,dmg:aura:2,dmg:terrain:3"
                    or "dmg:aura:2,heal:2,dmg:terrain:3"
                assert.are.equal(want, table.concat(log, ","), first .. " first")
                assert.are.equal(2, State.units.V.health)
                assert.are.equal(1, menus)
                Combat.apply_damage = saved.apply_damage
                Combat.recover_health = saved.recover_health
            end
        end)
    end)

    -- =====================================================================
    describe("Martyr's Vexillum aura", function()
        local function vexillum(regen)
            Legacies.register("player1", "Martyr's Vexillum")
            unit("Ally", "player1", {
                health = 4,
                skills = regen and { { name = "Regeneration", level = 1 } } or {},
                card_name = "Ally",
            })
            unit("Bearer", "player1", { position = { 1.5, 1, 0 }, card_name = "Bearer" })
            State.units.Bearer.attachments = { "Martyr's Vexillum" }
        end

        -- Owner's reading, 2026-12-12 (player report): the BEARER regenerates, and only
        -- while another ally is within 3 inches. Its neighbours get nothing from the relic.
        it("S14. an ally beside the bearer queues nothing and heals nothing", function()
            vexillum(false)
            State.current_activation = { unit_id = "Ally", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "Ally", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal(0, #payload.continuations)
            assert.are.equal(4, State.units.Ally.health)
        end)

        it("S14. Regeneration on the activating ally beside a bearer: its own heal only, no order prompt", function()
            vexillum(true)
            local raised = record()
            activate("Ally")
            assert.are.equal("", types_of(raised))
            assert.are.equal(5, State.units.Ally.health, "4 + 1")
        end)

        local function bearer_regen(ally_at)
            Legacies.register("player1", "Martyr's Vexillum")
            unit("Ally", "player1", { position = ally_at, card_name = "Ally" })
            unit("Bearer", "player1", { health = 4, position = { 0, 1, 0 }, card_name = "Bearer" })
            EffectRegistry.equip_attachment("Bearer", "Martyr's Vexillum")
            State.current_activation = { unit_id = "Bearer", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "Bearer", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            local queued = #payload.continuations
            Events.drain_continuations(payload.continuations, function() end)
            return queued
        end

        it("S14b. the bearer heals 2 at its activation start with another ally within 3 inches", function()
            assert.are.equal(1, bearer_regen({ 1.5, 1, 0 }))
            assert.are.equal(6, State.units.Bearer.health)
        end)

        it("S14b. with no other ally within 3 inches the bearer's Regeneration is not even queued", function()
            assert.are.equal(0, bearer_regen({ 9, 1, 0 }))
            assert.are.equal(4, State.units.Bearer.health)
        end)

        it("S14b. the bearer's PRINTED Regeneration still heals with no ally near (review finding)", function()
            Legacies.register("player1", "Martyr's Vexillum")
            unit("Bearer", "player1", {
                health = 4,
                position = { 0, 1, 0 },
                card_name = "Bearer",
                skills = { { name = "Regeneration", level = 3 } },
            })
            EffectRegistry.register_unit_skills("Bearer")
            EffectRegistry.equip_attachment("Bearer", "Martyr's Vexillum")
            State.current_activation = { unit_id = "Bearer", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "Bearer", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            Events.drain_continuations(payload.continuations, function() end)
            assert.are.equal(7, State.units.Bearer.health, "4 + its own 3; the relic's 2 is off")
        end)

        it("S14b. an enemy within 3 inches does not switch it on", function()
            unit("Foe", "player2", { position = { 1.5, 1, 1 }, card_name = "Foe" })
            assert.are.equal(0, bearer_regen({ 9, 1, 0 }))
        end)
    end)

    -- =====================================================================
    it("S15. the flags stay inline: Dash / Single Minded / Draining Presence / Runefold queue nothing", function()
        unit("V", "player1", {
            skills = { { name = "Dash", level = 1 }, { name = "Single Minded", level = 1 } },
        })
        unit("D", "player2", {
            position = { 1, 1, 0 },
            skills = { { name = "Draining Presence", level = 1 } },
        })
        Legacies.register("player1", "Runefold Acquisition")
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("V", "D"), "fixture: the two are engaged")
        State.current_activation = { unit_id = "V", ap = 2, hazardous_applied = {}, skill_usage = {} }
        local payload = { unit_id = "V", continuations = {} }
        Events.fire_ordered("on_activation_start", payload)
        assert.are.equal(0, #payload.continuations)
        local act = State.current_activation
        assert.is_true(act.dash_available)
        assert.is_true(act.single_minded)
        assert.is_true(act._runefold_available)
        assert.are.equal(1, act.ap, "Draining Presence capped the AP during the fire")
    end)

    -- =====================================================================
    describe("Relentless Surge as a thunk", function()
        local function surge(opts)
            opts = opts or {}
            Legacies.register("player2", "Relentless Surge")
            State.players.player2.hand = opts.hand or { "Some Card" }
            State.players.player2.echo = 10
            unit("V", "player2", { health = opts.hp or 2, card_name = "Victim" })
            if not opts.alone then
                unit("E", "player1", {
                    position = { 2, 1, 0 },
                    skills = { { name = "Noxious Fumes", level = 2 } },
                    card_name = "Emitter",
                })
                unit("P", "player2", {
                    position = { -2, 1, 0 },
                    skills = { { name = "Protection", level = 1 } },
                    card_name = "Protector",
                })
            end
        end

        it("S16. Surge first: the prompts surface one at a time; one menu at the end", function()
            surge()
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", pending_type())
            assert.are.equal("Relentless Surge", side_labels(raised[1], "player2"))
            State.resolve_decision({ player_key = "player2" })
            assert.are.equal("relentless_surge", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision(nil) -- decline
            assert.are.equal("damage_absorb", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision({ absorb = true })
            assert.are.equal("concurrent_trigger_side,relentless_surge,damage_absorb", types_of(raised))
            assert.are.equal(2, State.units.V.health)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
            assert.is_nil(State._decision_gave_up)
            assert.are.equal(0, #State._decision_queue)
            assert.is_nil(State.pending_decision)
        end)

        it("S16. Fumes first: the absorb prompt, then Surge; one menu at the end", function()
            surge()
            local raised = record()
            activate("V")
            State.resolve_decision({ player_key = "player1" })
            assert.are.equal("damage_absorb", pending_type())
            State.resolve_decision({ absorb = true })
            assert.are.equal("relentless_surge", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision(nil)
            assert.are.equal("concurrent_trigger_side,damage_absorb,relentless_surge", types_of(raised))
            assert.are.equal(1, menus)
            assert.is_nil(State._decision_gave_up)
            assert.are.equal(0, #State._decision_queue)
        end)

        it(
            "S16b. with a damage_about_to_be_dealt swift in the activating seat's hand: one menu, nothing stranded",
            function()
                surge({ hand = { "Ward of Valcaris" } })
                local raised = record()
                activate("V")
                State.resolve_decision({ player_key = "player1" })
                assert.are.equal("swift_reaction", pending_type(), "the window answers the Fumes damage")
                assert.are.equal("player2", State.pending_decision.player_key)
                assert.are.equal("damage_about_to_be_dealt", State.pending_decision.context.window_type)
                State.resolve_decision(nil) -- pass
                assert.are.equal("damage_absorb", pending_type())
                State.resolve_decision({ absorb = true })
                assert.are.equal("relentless_surge", pending_type())
                State.resolve_decision(nil)
                assert.are.equal(
                    "concurrent_trigger_side,swift_reaction,damage_absorb,relentless_surge",
                    types_of(raised)
                )
                assert.are.equal(1, menus)
                assert.are.equal(0, handoffs)
                assert.is_nil(State._decision_gave_up)
                assert.are.equal(0, #State._decision_queue)
                assert.is_nil(State.pending_decision)
            end
        )

        -- ⚠️ SYNTHETIC STATE (S71 Stage 3 gap round, review lens B W2): nothing
        -- a card does can hold the slot while a thunk's prompt waits inside the
        -- start drain (every earlier prompt has resolved before `done`), so the
        -- blocker and the hand-written `current_activation` stand in for a
        -- revalidate-time drop that is (near-)unreachable from cards. It pins
        -- the revalidate's thunk-arm `fin()` (mutation S4). The REACHABLE dead
        -- activation -- an earlier thunk's kill -- hits the thunk's run-time
        -- gate instead and is pinned by S20 below.
        it("S16c. Surge's revalidate refusing inside the drain still finishes it (one menu)", function()
            surge({ alone = true, hp = 5 })
            local sent = sentinel()
            block_first("relentless_surge")
            record()
            activate("V")
            assert.are.equal("zz_blocker", pending_type())
            assert.are.equal(1, #State._decision_queue, "Surge waits behind the blocker")
            -- the activation moved on to another unit while Surge waited
            State.current_activation = { unit_id = "other", ap = 2, hazardous_applied = {}, skill_usage = {} }
            State.resolve_decision(nil)
            assert.are.equal(1, sent.runs, "the drain finished: the thunk after Surge's ran")
            assert.are.equal(0, sent.menus_at, "no menu before the drain finished")
            assert.are.equal(1, menus, "the single menu is the tail's")
            assert.are.equal(0, #State._decision_queue)
            assert.is_nil(State.pending_decision)
        end)

        it("S16d. a Surge move runs inside the drain and the menu still comes once, after it", function()
            surge({ alone = true, hp = 5 })
            local sent = sentinel()
            local moves, inches, menus_at_move = 0, nil, nil
            local saved_move = Phases._prompt_granted_move
            -- record, never assert, in here: the stub runs inside
            -- State.resolve_decision's pcall, which would swallow a failure
            Phases._prompt_granted_move = function(entry, continue)
                moves = moves + 1
                inches = entry.max_inches
                menus_at_move = menus
                continue()
            end
            record()
            activate("V")
            assert.are.equal(0, menus, "no menu while the Surge prompt is up")
            State.resolve_decision({ card_name = "Some Card" })
            Phases._prompt_granted_move = saved_move
            assert.are.equal(1, moves)
            assert.are.equal(3, inches)
            assert.are.equal(0, menus_at_move, "the menu waits for the move")
            assert.are.equal(1, sent.runs, "the drain finished: the thunk after Surge's ran")
            assert.are.equal(0, sent.menus_at, "no menu before the drain finished")
            assert.are.equal(1, menus, "the single menu is the tail's")
            assert.are.equal(0, #State.players.player2.hand)
        end)

        -- S71 Stage 3 gap round (review lens B, F2 / probe P-S3, credit: rev3-B):
        -- the REAL dead-activation route. Fumes first kills the Surge bearer;
        -- Surge's thunk then meets its run-time gate and must release the drain.
        it("S20. Fumes first kills the Surge bearer: Surge's gate releases the drain, one hand-off", function()
            surge({ alone = true })
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            local sent = sentinel()
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", pending_type())
            State.resolve_decision({ player_key = "player1" })
            assert.is_nil(State.units.V)
            assert.are.equal("concurrent_trigger_side", types_of(raised), "no Surge prompt for a dead bearer")
            assert.are.equal(1, sent.runs, "the drain finished: the thunk after Surge's ran")
            assert.are.equal(0, sent.handoffs_at)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
            assert.is_nil(State.pending_decision)
        end)

        -- F7: the gate's empty-hand term, reached for real -- Andravon's
        -- Protection discards the last card while Fumes resolves first.
        it("S20b. the hand emptied earlier in the drain (Andravon's discard): no Surge prompt, one menu", function()
            surge({ alone = true, hand = { "Card1" } })
            Legacies._register_andravons_protection("player2")
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            local sent = sentinel()
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", pending_type())
            State.resolve_decision({ player_key = "player1" })
            assert.are.equal("andravons_protection", pending_type())
            State.resolve_decision({ card_name = "Card1" })
            assert.are.equal(0, #State.players.player2.hand)
            assert.are.equal(2, State.units.V.health)
            assert.are.equal("concurrent_trigger_side,andravons_protection", types_of(raised))
            assert.are.equal(1, sent.runs)
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
            assert.is_nil(State.pending_decision)
        end)

        it("S20c. a bearer with an empty hand at fire time queues nothing", function()
            surge({ alone = true, hand = {} })
            State.current_activation = { unit_id = "V", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "V", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal(0, #payload.continuations)
            assert.is_nil(State.pending_decision)
        end)

        -- F6: the one-shot `fired` latch. No card reaches a double exit (the
        -- revalidate's fin returns false, so the callback never follows; the
        -- callback and on_refused are exclusive), so this is a DIRECT double
        -- call on the promoted entry's two exits. The next thunk must run once.
        it("S20d. Surge's chain-back is one-shot: a double exit runs the next thunk once", function()
            surge({ alone = true })
            State.current_activation = { unit_id = "V", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "V", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal(1, #payload.continuations)
            local next_runs, terminals = 0, 0
            table.insert(payload.continuations, function(done)
                next_runs = next_runs + 1
                done()
            end)
            Events.drain_continuations(payload.continuations, function()
                terminals = terminals + 1
            end)
            local entry = State.pending_decision
            assert.are.equal("relentless_surge", entry and entry.type)
            State.clear_pending_decision()
            entry.on_refused()
            entry.callback(nil)
            assert.are.equal(1, next_runs)
            assert.are.equal(1, terminals)
        end)
    end)

    -- =====================================================================
    describe("Soul Tethering as a thunk", function()
        local function tether()
            -- _G: busted runs a spec file in its own environment, so a bare
            -- `CARD_DB = ...` here would never reach the engine
            local CARD_DB = _G.CARD_DB
            saved.grunt, saved.target = CARD_DB["Fallen Grunt"], CARD_DB["Fallen Target"]
            saved.tether_db = true
            CARD_DB["Fallen Grunt"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = { { name = "Power", level = 2 }, { name = "Speed", level = 1 } },
            }
            CARD_DB["Fallen Target"] = {
                card_type = "unit",
                rank = "basic",
                faction = "Legion of the Fallen",
                subtypes = { "Fallen" },
                echo_cost = 2,
                skills = {},
            }
            Legacies.register("player1", "Soul Tethering")
            State.players.player1.hand = { "Fallen Grunt" }
            unit("ally1", "player1", { position = { 3, 1, 0 }, card_name = "Fallen Target" })
            unit("activator", "player1", { card_name = "Activator" })
        end

        it("S17. the three-step chain resolves inside the drain, then one menu, an empty queue", function()
            tether()
            record()
            activate("activator")
            assert.are.equal("soul_tethering", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision({ card_name = "Fallen Grunt" })
            assert.are.equal("soul_tethering_ally", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision({ card_name = "ally1" })
            assert.are.equal("soul_tethering_skill", pending_type())
            assert.are.equal(0, menus)
            State.resolve_decision({ skill_name = "Power" })
            assert.are.equal(2, EffectRegistry.has_skill("ally1", "Power"))
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
            assert.are.equal(0, #State._decision_queue)
            assert.is_nil(State.pending_decision)
        end)

        local steps = {
            { kind = "soul_tethering", answers = {} },
            { kind = "soul_tethering_ally", answers = { { card_name = "Fallen Grunt" } } },
            { kind = "soul_tethering_skill", answers = { { card_name = "Fallen Grunt" }, { card_name = "ally1" } } },
        }
        -- ⚠️ SYNTHETIC STATE (review lens B W2): the blocker and the
        -- hand-written `current_activation = nil` stand in for a revalidate-time
        -- drop no card reaches inside the start drain (see S16c). They pin each
        -- revalidate's thunk-arm `drop()` (mutation ST2). The reachable route --
        -- an earlier thunk kills the activator -- is S21 below.
        for _, step in ipairs(steps) do
            it("S17. a dead activation at the " .. step.kind .. " drop still finishes the drain", function()
                tether()
                block_first(step.kind)
                record()
                activate("activator")
                for _, a in ipairs(step.answers) do
                    State.resolve_decision(a)
                end
                assert.are.equal("zz_blocker", pending_type(), "the step waits behind the blocker")
                assert.are.equal(1, #State._decision_queue)
                State.current_activation = nil -- the activation ended while the step waited
                State.resolve_decision(nil)
                assert.are.equal(1, handoffs, "the drain finished: the tail handed off")
                assert.are.equal(0, menus)
                assert.are.equal(0, #State._decision_queue)
                assert.is_nil(State.pending_decision)
            end)
        end

        -- F3 / probe P-ST1 (credit: rev3-B): the REAL dead-activation route.
        it("S21. Fumes first kills the activator: Soul Tethering's gate releases the drain, one hand-off", function()
            tether()
            State.units.activator.health = 2
            unit("E", "player2", {
                position = { -2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            local sent = sentinel()
            local raised = record()
            -- S236 (owner's ruling 2026-12-10, deliberately changed): Soul Tethering is hand-gated, so no side
            -- question is asked (it would tell the hand); the default order puts the initiative side first, so
            -- player2 holds the initiative here and its Fumes resolves first, as the side answer used to choose
            State.initiative = "player2"
            activate("activator")
            assert.is_nil(State.units.activator)
            assert.are.equal("", types_of(raised), "no side question, and no tether prompt for a dead activator")
            assert.are.equal(1, sent.runs, "the drain finished: the thunk after Soul Tethering's ran")
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
            assert.is_nil(State.pending_decision)
        end)

        -- F5: Soul Tethering's order-prompt label.
        it("S21b. Soul Tethering + Regeneration on the activator: an order prompt labelled Soul Tethering", function()
            tether()
            State.units.activator.health = 5
            State.units.activator.skills = { { name = "Regeneration", level = 1 } }
            EffectRegistry.register_unit_skills("activator")
            local raised = record()
            activate("activator")
            assert.are.equal("concurrent_trigger_order", types_of(raised))
            assert.are.equal("Regeneration — Activator | Soul Tethering", option_labels(raised[1]))
            State.resolve_decision(pick(raised[1], "Regeneration"))
            assert.are.equal("soul_tethering", pending_type())
            assert.are.equal(6, State.units.activator.health)
        end)

        -- F6: the `_one_shot(done)` latch -- a direct double call on step 1's
        -- two exits (no card reaches one; see S20d). The next thunk runs once.
        it("S21c. Soul Tethering's chain-back is one-shot: a double exit runs the next thunk once", function()
            tether()
            State.current_activation = { unit_id = "activator", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "activator", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal(1, #payload.continuations)
            local next_runs, terminals = 0, 0
            table.insert(payload.continuations, function(done)
                next_runs = next_runs + 1
                done()
            end)
            Events.drain_continuations(payload.continuations, function()
                terminals = terminals + 1
            end)
            local entry = State.pending_decision
            assert.are.equal("soul_tethering", entry and entry.type)
            State.clear_pending_decision()
            entry.on_refused()
            entry.callback(nil)
            assert.are.equal(1, next_runs)
            assert.are.equal(1, terminals)
        end)
    end)

    -- =====================================================================
    describe("Bestow Regeneration (the aura heal) queues", function()
        local function bestow()
            unit("V", "player2", { health = 2, card_name = "Victim" })
            unit("B", "player2", {
                position = { -2, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 2 } },
                card_name = "Bestower",
            })
        end

        it("S22. one thunk under fire_ordered; the heal lands only when drained", function()
            bestow()
            State.current_activation = { unit_id = "V", ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = "V", continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            assert.are.equal(1, #payload.continuations)
            assert.are.equal(2, State.units.V.health, "not during the fire")
            Events.drain_continuations(payload.continuations, function() end)
            assert.are.equal(4, State.units.V.health)
        end)

        -- Player report, 2026-12-11: Regeneration 3 (a relic) + a Penitent's Regeneration 2 healed 5.
        -- The same ability twice: only the highest heals, and there is one trigger, so no order prompt.
        local function fire(uid)
            State.current_activation = { unit_id = uid, ap = 2, hazardous_applied = {}, skill_usage = {} }
            local payload = { unit_id = uid, continuations = {} }
            Events.fire_ordered("on_activation_start", payload)
            local n = #payload.continuations
            Events.drain_continuations(payload.continuations, function() end)
            return n
        end

        it("S22r1. own Regeneration 3 beside Bestow Regeneration 2: one trigger, heals 3", function()
            bestow()
            unit("R", "player2", { health = 1, card_name = "Regen", skills = { { name = "Regeneration", level = 3 } } })
            assert.are.equal(1, fire("R"))
            assert.are.equal(4, State.units.R.health)
        end)

        it("S22r2. own Regeneration 1 beside Bestow Regeneration 2: one trigger, heals 2", function()
            bestow()
            unit("R", "player2", { health = 1, card_name = "Regen", skills = { { name = "Regeneration", level = 1 } } })
            assert.are.equal(1, fire("R"))
            assert.are.equal(3, State.units.R.health)
        end)

        it("S22r3. equal levels: the unit's own heals, once", function()
            bestow()
            unit("R", "player2", { health = 1, card_name = "Regen", skills = { { name = "Regeneration", level = 2 } } })
            assert.are.equal(1, fire("R"))
            assert.are.equal(3, State.units.R.health)
        end)

        it("S22r4. two bestowers in range: one heal of 2", function()
            bestow()
            unit("B2", "player2", {
                position = { 2, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 2 } },
                card_name = "Bestower Two",
            })
            assert.are.equal(1, fire("V"))
            assert.are.equal(4, State.units.V.health)
        end)

        it("S22r5. a bestower out of range does not take the place of the unit's own", function()
            unit("B", "player2", {
                position = { -20, 1, 0 },
                skills = { { name = "Bestow Regeneration", level = 4 } },
                card_name = "Far Bestower",
            })
            unit("R", "player2", { health = 1, card_name = "Regen", skills = { { name = "Regeneration", level = 1 } } })
            assert.are.equal(1, fire("R"))
            assert.are.equal(2, State.units.R.health)
        end)

        -- F1 / probe P-T3 (credit: rev3-B)
        it("S22b. ordered against an enemy's Fumes: the side prompt; theirs first heals then burns", function()
            bestow()
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            local raised = record()
            activate("V")
            assert.are.equal("concurrent_trigger_side", types_of(raised))
            assert.are.equal("Bestow Regeneration — Bestower", side_labels(raised[1], "player2"))
            assert.are.equal(2, State.units.V.health, "nothing resolved before the answer")
            State.resolve_decision({ player_key = "player2" })
            assert.are.equal(2, State.units.V.health, "2 + 2 - 2")
            assert.are.equal(1, menus)
            assert.are.equal(0, handoffs)
        end)

        it("S22c. ordered against Fumes: mine first, Fumes kills V before the heal; one hand-off", function()
            bestow()
            unit("E", "player1", {
                position = { 2, 1, 0 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            record()
            activate("V")
            State.resolve_decision({ player_key = "player1" })
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        -- The S71 ruling: a Protection redirect that drops the heal's source to
        -- 0 before its thunk runs does not cancel the heal -- the trigger fired
        -- when the activation was declared (Death Throes' reading). B is both
        -- the Bestow Regeneration source and V's Protector, at 1 HP: it absorbs
        -- 1 (up to its HP), 1 overflows to V. (S110: the protector's defeat is
        -- now processed before the overflow lands; it used to stay at 0 HP.)
        it(
            "S22d. the Protector that is also the Bestow source drops to 0 absorbing Fumes; V is still healed",
            function()
                unit("V", "player2", { health = 2, card_name = "Victim" })
                unit("B", "player2", {
                    position = { -2, 1, 0 },
                    health = 1,
                    skills = { { name = "Bestow Regeneration", level = 2 }, { name = "Protection", level = 1 } },
                    card_name = "Bestower",
                })
                unit("E", "player1", {
                    position = { 2, 1, 0 },
                    skills = { { name = "Noxious Fumes", level = 2 } },
                    card_name = "Emitter",
                })
                local raised = record()
                activate("V")
                assert.are.equal("concurrent_trigger_side", types_of(raised))
                State.resolve_decision({ player_key = "player1" }) -- Fumes first
                assert.are.equal("concurrent_trigger_side,damage_absorb", types_of(raised))
                State.resolve_decision({ absorb = true })
                -- S110 amendment: the protector the redirect zeroed is now
                -- DEFEATED (Combat.settle_absorber_defeat); this used to pin it
                -- sitting on the board at 0 HP, the defect recorded above.
                assert.is_nil(State.units.B, "the Protector absorbed its last point and was defeated")
                assert.are.equal(3, State.units.V.health, "2 - the 1 overflow + the spent source's queued heal of 2")
                assert.are.equal(1, menus)
                assert.are.equal(0, handoffs)
            end
        )
    end)

    -- =====================================================================
    -- F4 (review lens B, probe P-T8, credit: rev3-B): `done` is threaded
    -- THROUGH the defeat. A Death Throes victim's AoE opens a neighbour's
    -- Protection prompt during process_defeat; the tail must wait for it.
    describe("the defeat's own prompts finish before the tail", function()
        local function neighbour_and_protector()
            unit("N", "player2", { position = { 2.5, 1, 0 }, health = 2, card_name = "Neighbour" })
            unit("P", "player2", {
                -- S103: Protection reaches a NEARBY ally (1", rim to rim; was
                -- 6"). 0.9" from N's rim, still 3.4" from V's -- outside the
                -- Death Throes 3" blast, which is what the old x = 8 kept.
                position = { 4.9, 1, 0 },
                skills = { { name = "Protection", level = 1 } },
                card_name = "Protector",
            })
        end

        it("S23. Decaying kills a Death Throes bearer: no hand-off while the Protection prompt is up", function()
            unit("V", "player2", {
                skills = { { name = "Decaying", level = 1 }, { name = "Death Throes", level = 3 } },
                health = 1,
                card_name = "Victim",
            })
            neighbour_and_protector()
            local raised = record()
            activate("V")
            assert.are.equal("damage_absorb", pending_type(), types_of(raised))
            assert.are.equal(0, handoffs, "the tail waits for the defeat's prompt")
            assert.is_truthy(State.units.V and State.units.V._defeating, "mid-defeat")
            assert.are.equal(0, menus)
            State.resolve_decision({ absorb = true })
            assert.are.equal(2, State.units.N.health)
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        it("S23b. Fumes kills a Death Throes bearer: no hand-off while the Protection prompt is up", function()
            unit("V", "player2", {
                skills = { { name = "Death Throes", level = 3 } },
                health = 2,
                card_name = "Victim",
            })
            unit("E", "player1", {
                position = { 0, 1, -5 },
                skills = { { name = "Noxious Fumes", level = 2 } },
                card_name = "Emitter",
            })
            neighbour_and_protector()
            local raised = record()
            activate("V")
            assert.are.equal("damage_absorb", pending_type(), types_of(raised))
            assert.are.equal(0, handoffs, "the tail waits for the defeat's prompt")
            assert.is_truthy(State.units.V and State.units.V._defeating, "mid-defeat")
            assert.are.equal(0, menus)
            State.resolve_decision({ absorb = true })
            assert.are.equal(2, State.units.N.health)
            assert.is_nil(State.units.V)
            assert.are.equal(1, handoffs)
            assert.are.equal(0, menus)
        end)

        -- Independent verifier (S71) G2: the third sibling. queue_hazard_tick's
        -- `process_defeat(unit_id, nil, done)` (terrain.lua) had no cover -- with
        -- the 2-arg call the defeat runs sync, Death Throes' AoE takes the sync
        -- arm and the neighbour's Protection is never offered. The move tick
        -- shares the line (pre-S71 on that path; S71 made it the start tick too).
        it(
            "S23d. the Hazardous tick kills a Death Throes bearer: no hand-off while the Protection prompt is up",
            function()
                Terrain.register_terrain({
                    guid = "haz",
                    card_name = "Noxious Test",
                    position = { 0, 0, 0 },
                    radius = 1.0,
                    regions = {},
                    skills = { { name = "Hazardous", level = 1 } },
                })
                unit("V", "player2", {
                    skills = { { name = "Death Throes", level = 3 } },
                    health = 1,
                    card_name = "Victim",
                })
                neighbour_and_protector()
                local raised = record()
                activate("V")
                assert.are.equal("damage_absorb", pending_type(), types_of(raised))
                assert.are.equal(0, handoffs, "the tail waits for the defeat's prompt")
                assert.is_truthy(State.units.V and State.units.V._defeating, "mid-defeat")
                assert.are.equal(0, menus)
                State.resolve_decision({ absorb = true })
                assert.are.equal(2, State.units.N.health)
                assert.is_nil(State.units.V)
                assert.are.equal(1, handoffs)
                assert.are.equal(0, menus)
            end
        )

        -- W3: the killer of an activation-start kill on Dire's (engaged) arm.
        it("S23c. Dire's kill carries the aura source as killer_id to on_unit_defeated", function()
            unit("V", "player2", { health = 2, card_name = "Victim" })
            unit("D", "player1", {
                position = { 1, 1, 0 },
                skills = { { name = "Dire", level = 2 } },
                card_name = "Dreadful",
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("V", "D"), "fixture: the two are engaged")
            local killers = {}
            Events.on("on_unit_defeated", function(data)
                table.insert(killers, tostring(data.killer_id))
            end, { source_id = "s71g3_defeat_spy", priority = 4 })
            record()
            activate("V")
            assert.is_nil(State.units.V)
            assert.are.equal("D", table.concat(killers, ","))
            assert.are.equal(1, handoffs)
        end)
    end)

    -- =====================================================================
    it("S18. fence: the defeated-on-start comment no longer says Decaying belongs to the opposing seat", function()
        local src = read_source("lua/phases.lua")
        assert.are.equal(0, count(src, "Decaying all belong to the OPPOSING"))
    end)
end)
