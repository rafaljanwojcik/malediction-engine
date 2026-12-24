-- S66 / critic row G3: CONCURRENT TRIGGERS (game_rules.md section 14.4).
--
-- WHAT WAS WRONG. Events.fire / fire_pipeline sorted a copy of the handlers
-- by priority and then "active player first" with Lua's UNSTABLE table.sort:
-- the rule names the INITIATIVE player, no choice was ever offered, legacy
-- handlers carried no owner at all (so a legacy sorted with terrain), unowned
-- handlers sorted with the non-active seat rather than last, equal keys had
-- no defined order, and rehydrate_after_load re-registered under `pairs`
-- hash order -- so two triggered abilities could legitimately resolve in a
-- different order before and after a reload.
--
-- THE RULE. "If triggered abilities / effects occur simultaneously: same
-- owner -> owner chooses resolution order; different owners -> initiative
-- player chooses WHICH PLAYER resolves ALL their effects first;
-- terrain / unowned effects -> always resolved last."
--
-- OWNER RULINGS (S66 plan mode). Stage A everywhere: priority -> the
-- initiative seat -> the other seat -> unowned -> registration sequence;
-- legacy handlers carry their owner (a Legacy card is owned). Stage B only on
-- the emitters that already wait for continuations (on_attack_resolved in
-- perform_attack / the free attack / Fang, on_unit_defeated): the triggers are
-- known only AFTER the handlers ran (a handler decides whether it fires), and
-- on those events every owned trigger QUEUES its work, so the choice orders
-- the queued work -- a side prompt to the initiative seat, then a full
-- one-pick-per-step order prompt per seat with two or more triggers.
--
-- WHAT THIS PINS.
--   A. Stage A: the order, its stability, the owners, the reload order, G8.
--   B. Stage B: Events.fire_ordered -- when a prompt is raised, to whom, what
--      the answers do, the defaults (refusal, junk, bots, one trigger), the
--      cancel semantics, the positions of everything not ordered, the
--      merged retaliators, the real attack emitter.
--   U. The two HUD prompts render from their contexts and from {}.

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

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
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

---A handler that records its label in `log` and queues `n` continuations
---that record "<label>.<i>" in `log` when drained.
local function queuer(event, label, owner, priority, n, log, extra)
    Events.on(event, function(payload)
        table.insert(log, label)
        for i = 1, n or 0 do
            table.insert(payload.continuations, function(done)
                table.insert(log, label .. "." .. i)
                done()
            end)
        end
        if extra then
            return extra(payload)
        end
    end, { source_id = "q_" .. label, owner = owner, priority = priority or 3, description = label })
end

local function drained(log)
    local out = {}
    for _, v in ipairs(log) do
        if v:find("%.") then
            table.insert(out, v)
        end
    end
    return table.concat(out, " ")
end

local function source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

---Every `Events.on(` call in `src` with its balanced argument text.
local function on_calls(src)
    local calls = {}
    local i = 1
    while true do
        local s = src:find("Events%.on%(", i)
        if not s then
            break
        end
        local depth, j = 0, s + #"Events.on"
        while j <= #src do
            local c = src:sub(j, j)
            if c == "(" then
                depth = depth + 1
            elseif c == ")" then
                depth = depth - 1
                if depth == 0 then
                    break
                end
            end
            j = j + 1
        end
        local text = src:sub(s, j)
        local line = select(2, src:sub(1, s):gsub("\n", "")) + 1
        table.insert(calls, { line = line, text = text })
        i = j + 1
    end
    return calls
end

describe("S66 G3 -- concurrent triggers", function()
    -- =====================================================================
    describe("A. Stage A: a defined order on every event", function()
        it(
            "A1. same priority: initiative seat, other seat, then unowned (nil and empty), in registration order",
            function()
                local log = {}
                local function h(label, owner)
                    Events.on("ev", function()
                        table.insert(log, label)
                    end, { source_id = label, owner = owner, priority = 3 })
                end
                h("other1", "player2")
                h("nil1", nil)
                h("init1", "player1")
                h("empty1", "")
                h("other2", "player2")
                h("init2", "player1")
                h("nil2", nil)
                Events.fire("ev")
                assert.are.equal("init1 init2 other1 other2 nil1 empty1 nil2", table.concat(log, " "))
            end
        )

        it("A2. the initiative seat, not the active player, goes first", function()
            local log = {}
            State.initiative = "player2"
            State.active_player = "player1"
            Events.on("ev", function()
                table.insert(log, "p1")
            end, { source_id = "p1", owner = "player1" })
            Events.on("ev", function()
                table.insert(log, "p2")
            end, { source_id = "p2", owner = "player2" })
            Events.fire("ev")
            assert.are.equal("p2 p1", table.concat(log, " "))
        end)

        it("A3. priority still comes first", function()
            local log = {}
            Events.on("ev", function()
                table.insert(log, "p1@3")
            end, { source_id = "a", owner = "player1", priority = 3 })
            Events.on("ev", function()
                table.insert(log, "p2@2")
            end, { source_id = "b", owner = "player2", priority = 2 })
            Events.on("ev", function()
                table.insert(log, "nil@1")
            end, { source_id = "c", priority = 1 })
            Events.fire("ev")
            assert.are.equal("nil@1 p2@2 p1@3", table.concat(log, " "))
        end)

        it("A4. twelve same-owner handlers run in registration order (the sort is stable by sequence)", function()
            local log = {}
            for i = 1, 12 do
                Events.on("ev", function()
                    table.insert(log, i)
                end, { source_id = "s" .. i, owner = "player1" })
            end
            Events.fire("ev")
            assert.are.equal("1 2 3 4 5 6 7 8 9 10 11 12", table.concat(log, " "))
            assert.is_number(Events._handlers.ev[1].seq)
            assert.is_true(Events._handlers.ev[12].seq > Events._handlers.ev[1].seq)
        end)

        it("A5. Events.off of a middle handler keeps the rest in order", function()
            local log = {}
            for i = 1, 5 do
                Events.on("ev", function()
                    table.insert(log, i)
                end, { source_id = "s" .. i, owner = "player1" })
            end
            Events.off("s3")
            Events.fire("ev")
            assert.are.equal("1 2 4 5", table.concat(log, " "))
        end)

        it("A6. snapshot / restore keeps the order", function()
            local log = {}
            for i = 1, 4 do
                Events.on("ev", function()
                    table.insert(log, i)
                end, { source_id = "s" .. i, owner = "player1" })
            end
            local snap = Events.snapshot()
            Events.reset()
            Events.restore(snap)
            Events.fire("ev")
            assert.are.equal("1 2 3 4", table.concat(log, " "))
        end)

        it("A7. fire_pipeline follows the same order", function()
            local log = {}
            Events.on("pipe", function()
                table.insert(log, "nil")
            end, { source_id = "a" })
            Events.on("pipe", function()
                table.insert(log, "p2")
            end, { source_id = "b", owner = "player2" })
            Events.on("pipe", function()
                table.insert(log, "p1")
            end, { source_id = "c", owner = "player1" })
            Events.fire_pipeline("pipe", { value = 0 })
            assert.are.equal("p1 p2 nil", table.concat(log, " "))
        end)

        it("A8. a legacy handler is OWNED by its player (Call the Fallen registered for player2)", function()
            Legacies._register_call_the_fallen("player2")
            local entry
            for _, e in ipairs(Events._handlers.on_unit_defeated or {}) do
                if e.source_id == "legacy:call_the_fallen:player2" then
                    entry = e
                end
            end
            assert.is_truthy(entry, "fixture: the handler registered")
            assert.are.equal("player2", entry.owner)
            assert.are.equal("Call the Fallen", entry.description)
        end)

        it("A9. fence: every legacy registration (legacies.lua and registry.lua) passes owner = player_key", function()
            local calls = on_calls(source("lua/effects/legacies.lua"))
            for _, c in ipairs(on_calls(source("lua/effects/registry.lua"))) do
                table.insert(calls, { line = "registry:" .. c.line, text = c.text })
            end
            local legacy, missing = 0, {}
            for _, c in ipairs(calls) do
                if c.text:find('source_id = "legacy:', 1, true) then
                    legacy = legacy + 1
                    if not c.text:find("owner = player_key", 1, true) then
                        table.insert(missing, tostring(c.line))
                    end
                end
            end
            -- S220: 27 -- the Everlasting Heart's on_lethal_damage registration is gone (its carrier is defeated by
            -- Combat.process_defeat).
            -- 2026-12-12: 25 -- Martyr's Vexillum registers no Regeneration handlers
            -- (Legacies.vexillum_regen_off).
            assert.is_true(legacy >= 25, "the scan found " .. legacy .. " legacy registrations")
            assert.are.equal("", table.concat(missing, ","), "legacy registrations without an owner at lines")
        end)

        it("A9b. Trapjaw Chain's trigger is owned by its bearer's seat (the verifier's 9c)", function()
            unit("B", "player2")
            assert.is_true(EffectRegistry.equip_attachment("B", "Trapjaw Chain", nil, { reason = "play" }))
            local entry
            for _, e in ipairs(Events._handlers.on_move_resolved or {}) do
                if e.source_id and e.source_id:find("trap_passive", 1, true) then
                    entry = e
                end
            end
            assert.is_truthy(entry, "fixture: the Trapjaw handler registered")
            assert.are.equal("player2", entry.owner)
        end)

        it("A9c. Thunderous Devastation's two handlers are owned by the caster (the verifier's 9d)", function()
            unit("C", "player2")
            unit("T", "player2", { position = { 2, 1, 0 } })
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            Actions.begin_activation("C")
            State.players.player2.hand = { "Thunderous Devastation" }
            State.players.player2.echo = 20
            local r = Spells.play_spell("player2", "Thunderous Devastation", { "T" })
            assert.is_true(r and r.valid, "fixture: cast " .. tostring(r and r.reason))
            local owners = {}
            for _, ev in ipairs({ "on_attack_result", "on_attack_resolved" }) do
                for _, e in ipairs(Events._handlers[ev] or {}) do
                    if e.description == "Thunderous Devastation" then
                        table.insert(owners, ev .. "=" .. tostring(e.owner))
                    end
                end
            end
            table.sort(owners)
            assert.are.equal("on_attack_resolved=player2 on_attack_result=player2", table.concat(owners, " "))
        end)

        it("A10. rehydrate_after_load registers units in sorted-id order, not hash order", function()
            unit("c", "player1")
            unit("a", "player2")
            unit("b", "player1")
            local order = {}
            EffectRegistry.register_unit_skills = function(uid)
                table.insert(order, uid)
            end
            EffectRegistry.rehydrate_after_load()
            assert.are.equal("a b c", table.concat(order, " "))
        end)

        it("A11. G8: State.initiative_player is gone -- no writer, no reader", function()
            State.init()
            assert.is_nil(State.initiative_player)
            assert.is_nil(source("lua/state.lua"):find("State.initiative_player", 1, true))
            assert.is_nil(source("lua/placement.lua"):find("State.initiative_player", 1, true))
        end)
    end)

    -- =====================================================================
    describe("B. Stage B: Events.fire_ordered", function()
        local seen

        local function auto(answers)
            seen = {}
            State._decision_auto_resolver = function(entry)
                table.insert(seen, entry)
                local a = answers and answers[entry.type]
                if type(a) == "function" then
                    return a(entry)
                end
                return a
            end
        end

        ---The prompts are raised when the DRAIN reaches the order step, not
        ---during the fire: fire, then drain, then look.
        local function fire_drain(payload, opts)
            local res = Events.fire_ordered("ev", payload, opts)
            Events.drain_continuations(payload.continuations, nil, "ev")
            return res
        end

        local function prompts(t)
            local n = 0
            for _, e in ipairs(seen or {}) do
                if e.type == t then
                    n = n + 1
                end
            end
            return n
        end

        it("B1. two seats' triggers -> ONE side prompt to the initiative seat; the other seat may go first", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            queuer("ev", "B", "player2", 3, 1, log)
            auto({ concurrent_trigger_side = "player2" })
            local payload = { continuations = {} }
            fire_drain(payload)
            assert.are.equal(1, prompts("concurrent_trigger_side"))
            local d = seen[1]
            assert.are.equal("player1", d.player_key, "the INITIATIVE seat chooses")
            assert.are.equal("player1", d.context.initiative_player)
            assert.are.equal("player2", d.context.other_player)
            assert.are.equal("ev", d.context.event)
            assert.are.equal(2, #d.context.sides)
            assert.are.equal("player1", d.context.sides[1].player_key)
            assert.are.equal("A", d.context.sides[1].labels[1])
            assert.are.equal("B", d.context.sides[2].labels[1])
            assert.are.equal("B.1 A.1", drained(log))
        end)

        it("B2. answering the initiative seat (or anything else) keeps the initiative side first", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            queuer("ev", "B", "player2", 3, 1, log)
            auto({ concurrent_trigger_side = "player1" })
            local payload = { continuations = {} }
            fire_drain(payload)
            assert.are.equal("A.1 B.1", drained(log))
            -- a table answer carries the seat in .player_key (the handlers hold
            -- THIS log table: clear it in place)
            while #log > 0 do
                table.remove(log)
            end
            auto({ concurrent_trigger_side = { player_key = "player2" } })
            payload = { continuations = {} }
            fire_drain(payload)
            assert.are.equal("B.1 A.1", drained(log))
        end)

        it(
            "B3. the initiative seat flipped: the other seat's prompt, the other seat's triggers first by default",
            function()
                State.initiative = "player2"
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player2", 3, 1, log)
                auto({ concurrent_trigger_side = "junk" })
                local payload = { continuations = {} }
                fire_drain(payload)
                assert.are.equal("player2", seen[1].player_key)
                assert.are.equal("B.1 A.1", drained(log))
            end
        )

        it(
            "B4. same owner x3 -> two order prompts to that owner; the picks define the order; the last follows",
            function()
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player1", 3, 1, log)
                queuer("ev", "C", "player1", 3, 1, log)
                local picks = { "C", "A" }
                local k = 0
                auto({
                    concurrent_trigger_order = function(entry)
                        k = k + 1
                        for _, o in ipairs(entry.context.options) do
                            if o.label == picks[k] then
                                return { card_name = o.value }
                            end
                        end
                        return "default"
                    end,
                })
                local payload = { continuations = {} }
                fire_drain(payload)
                assert.are.equal(0, prompts("concurrent_trigger_side"), "one seat: no side prompt")
                assert.are.equal(2, prompts("concurrent_trigger_order"))
                assert.are.equal("player1", seen[1].player_key)
                assert.are.equal(3, #seen[1].context.options)
                assert.are.equal(2, #seen[2].context.options, "the chosen trigger leaves the list")
                assert.are.equal(1, seen[1].context.step)
                assert.are.equal(2, seen[1].context.steps)
                assert.are.equal("C.1 A.1 B.1", drained(log))
            end
        )

        it(
            "B5. two triggers per seat: the side prompt, then an order prompt per seat in the chosen side order",
            function()
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player1", 3, 1, log)
                queuer("ev", "C", "player2", 3, 1, log)
                queuer("ev", "D", "player2", 3, 1, log)
                auto({
                    concurrent_trigger_side = "player2",
                    concurrent_trigger_order = function(entry)
                        -- pick the LAST option each time
                        local o = entry.context.options[#entry.context.options]
                        return { card_name = o.value }
                    end,
                })
                local payload = { continuations = {} }
                fire_drain(payload)
                assert.are.equal(1, prompts("concurrent_trigger_side"))
                assert.are.equal(2, prompts("concurrent_trigger_order"))
                assert.are.equal("player2", seen[2].player_key, "the side that goes first orders first")
                assert.are.equal("player1", seen[3].player_key)
                assert.are.equal("D.1 C.1 B.1 A.1", drained(log))
            end
        )

        it("B6. one trigger, or none: no prompt and the list is exactly what the handlers queued", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 2, log)
            queuer("ev", "Z", "player2", 3, 0, log)
            auto({})
            local payload = { continuations = {}, retaliators = {} }
            fire_drain(payload, {
                retaliate = function()
                    return function(done)
                        done()
                    end
                end,
            })
            assert.are.equal(0, #seen)
            assert.are.equal(2, #payload.continuations)
            assert.are.equal("A.1 A.2", drained(log))
            local empty = { continuations = {} }
            Events.fire_ordered("other_ev", empty)
            assert.are.equal(0, #empty.continuations)
        end)

        it("B7. a junk answer to either prompt gives the default order", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            queuer("ev", "B", "player1", 3, 1, log)
            queuer("ev", "C", "player2", 3, 1, log)
            auto({ concurrent_trigger_side = { persist = true }, concurrent_trigger_order = { persist = true } })
            local payload = { continuations = {} }
            fire_drain(payload)
            assert.are.equal("A.1 B.1 C.1", drained(log))
            assert.are.equal(1, prompts("concurrent_trigger_order"), "junk ends the ordering, no second ask")
        end)

        it("B8. a refused prompt gives the default order and the chain still finishes", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            queuer("ev", "B", "player2", 3, 1, log)
            local refused = 0
            State.enqueue_decision = function(entry)
                refused = refused + 1
                entry.on_refused()
            end
            local payload = { continuations = {} }
            Events.fire_ordered("ev", payload)
            local finished = false
            Events.drain_continuations(payload.continuations, function()
                finished = true
            end)
            assert.are.equal(1, refused)
            assert.is_true(finished)
            assert.are.equal("A.1 B.1", drained(log))
        end)

        it(
            "B8b. a refused ORDER prompt settles the rest in default order and the chain finishes (verifier 12i1)",
            function()
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player1", 3, 1, log)
                queuer("ev", "C", "player2", 3, 1, log)
                local refused = {}
                State.enqueue_decision = function(entry)
                    table.insert(refused, entry.type)
                    entry.on_refused()
                end
                local payload = { continuations = {} }
                Events.fire_ordered("ev", payload)
                local finished = false
                Events.drain_continuations(payload.continuations, function()
                    finished = true
                end)
                assert.are.equal("concurrent_trigger_side concurrent_trigger_order", table.concat(refused, " "))
                assert.is_true(finished)
                assert.are.equal("A.1 B.1 C.1", drained(log))
            end
        )

        it(
            "B8c. an owner of the empty string is UNOWNED: never captured, never offered, runs last (verifier 11d2)",
            function()
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "E", "", 3, 1, log)
                queuer("ev", "B", "player2", 3, 1, log)
                auto({ concurrent_trigger_side = "player2" })
                fire_drain({ continuations = {} })
                assert.are.equal(1, prompts("concurrent_trigger_side"))
                assert.are.equal(1, #seen[1].context.sides[1].labels)
                assert.are.equal(1, #seen[1].context.sides[2].labels, "the empty-owner handler is on neither side")
                assert.are.equal("B.1 A.1 E.1", drained(log))
            end
        )

        it(
            "B9. the order step sits where the block was: p1 / p2 handlers before, unowned and p4 after, in place",
            function()
                local log = {}
                queuer("ev", "pre", "player1", 2, 1, log)
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player2", 3, 1, log)
                queuer("ev", "T", nil, 3, 1, log)
                queuer("ev", "post", "player2", 4, 1, log)
                auto({ concurrent_trigger_side = "player2" })
                local payload = { continuations = {} }
                fire_drain(payload)
                assert.are.equal(
                    "pre A B T post",
                    table.concat({ log[1], log[2], log[3], log[4], log[5] }, " "),
                    "handlers ran in Stage A order"
                )
                assert.are.equal("pre.1 B.1 A.1 T.1 post.1", drained(log))
            end
        )

        it(
            "B10. a cancel stops later handlers; the triggers already queued are still ordered; the result is returned",
            function()
                local log = {}
                queuer("ev", "A", "player1", 3, 1, log)
                queuer("ev", "B", "player2", 3, 1, log, function()
                    return { cancelled = true }
                end)
                queuer("ev", "C", "player2", 3, 1, log)
                auto({ concurrent_trigger_side = "player2" })
                local payload = { continuations = {} }
                local res = fire_drain(payload)
                assert.is_true(res and res.cancelled)
                assert.are.equal("A B", table.concat({ log[1], log[2] }, " "))
                assert.are.equal("B.1 A.1", drained(log))
            end
        )

        it("B11. retaliators are merged into the ordered work through opts.retaliate", function()
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            Events.on("ev", function(payload)
                table.insert(log, "R")
                table.insert(payload.retaliators, "defender")
            end, { source_id = "ret", owner = "player2", priority = 3, description = "Counterattack" })
            auto({ concurrent_trigger_side = "player2" })
            local payload = { continuations = {}, retaliators = {} }
            fire_drain(payload, {
                retaliate = function(rid)
                    return function(done)
                        table.insert(log, "swing:" .. rid)
                        done()
                    end
                end,
            })
            assert.are.equal(0, #payload.retaliators, "the captured retaliator left the list the emitter drains first")
            assert.are.equal("Counterattack", seen[1].context.sides[2].labels[1])
            local out = {}
            for _, v in ipairs(log) do
                if v:find("%.") or v:find("swing") then
                    table.insert(out, v)
                end
            end
            assert.are.equal("swing:defender A.1", table.concat(out, " "))
        end)

        it("B12. a bot initiative seat is not asked; a bot owner is not asked to order", function()
            State.bot_players.player1 = true
            local log = {}
            queuer("ev", "A", "player1", 3, 1, log)
            queuer("ev", "B", "player1", 3, 1, log)
            queuer("ev", "C", "player2", 3, 1, log)
            auto({ concurrent_trigger_side = "player2" })
            local payload = { continuations = {} }
            fire_drain(payload)
            assert.are.equal(0, #seen)
            assert.are.equal("A.1 B.1 C.1", drained(log))
        end)

        it("B13. without a continuations table it is a plain fire", function()
            local log = {}
            Events.on("ev", function()
                table.insert(log, "A")
            end, { source_id = "a", owner = "player1" })
            Events.on("ev", function()
                table.insert(log, "B")
            end, { source_id = "b", owner = "player2" })
            auto({ concurrent_trigger_side = "player2" })
            Events.fire_ordered("ev", { unit_id = "x" })
            assert.are.equal("A B", table.concat(log, " "))
            assert.are.equal(0, #seen)
        end)

        it("B14. labels: description + the unit's card name; a handler without one is named by its source", function()
            unit("A", "player1", { card_name = "Thundersteps" })
            Events.on("ev", function(p)
                table.insert(p.continuations, function(done)
                    done()
                end)
            end, {
                source_id = "x1",
                owner = "player1",
                priority = 3,
                description = "Devastate",
                unit_id = "A",
            })
            Events.on("ev", function(p)
                table.insert(p.continuations, function(done)
                    done()
                end)
            end, { source_id = "legacy:something:player2", owner = "player2", priority = 3 })
            auto({ concurrent_trigger_side = "player1" })
            fire_drain({ continuations = {} })
            assert.are.equal("Devastate — Thundersteps", seen[1].context.sides[1].labels[1])
            assert.are.equal("legacy:something:player2", seen[1].context.sides[2].labels[1])
        end)
    end)

    -- =====================================================================
    describe("C. the real emitters", function()
        local function activation(uid)
            State.activation_order = {
                last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
                player1_done = false,
                player2_done = false,
            }
            Actions.begin_activation(uid)
        end

        local function devastate_vs_counterattack()
            -- attacker: initiative seat, Devastate 3, a crit does 4 + 2 = 6 (+ the
            -- crit's own figure); defender: Counterattack, 13 HP -- alive after the
            -- hit, dead to Devastate's 3 if it lands first.
            unit("T", "player1", {
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 5, pow = "7/3", def = 12 },
                max_health = 20,
                health = 20,
                card_name = "Thundersteps",
            })
            unit("A", "player2", {
                position = { 1, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 4, pow = "5/3", def = 16 },
                max_health = 20,
                health = 13,
                card_name = "Auric Evenhand",
            })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
        end

        -- S289 (December 2026 FAQ, ATTACK p12; owner): Devastate is part of the attack's damage
        -- (Templates.attack_riders), no longer an on_attack_resolved trigger ordered against Counterattack. Was: C1
        -- "the side prompt; attacker first kills first", C2 "defender first -> the retaliation swings, then Devastate
        -- kills".
        it("C1. perform_attack: Devastate rides the crit -- no side prompt; the defender dies to the attack", function()
            devastate_vs_counterattack()
            local seen = {}
            State._decision_auto_resolver = function(entry)
                table.insert(seen, entry)
                if entry.type == "concurrent_trigger_side" then
                    return "player1"
                end
                return {}
            end
            local done
            Actions.perform_attack("T", "A", "melee", function(res)
                done = res
            end)
            assert.is_truthy(done, "the attack callback ran")
            for _, e in ipairs(seen) do
                assert.are_not.equal("concurrent_trigger_side", e.type, "no side prompt")
            end
            assert.is_nil(State.units.A, "the crit with Devastate's 3 killed the defender")
            assert.are.equal(20, State.units.T.health, "no retaliation reached the attacker")
        end)

        it(
            "C2. perform_attack: a defender that survives the crit with Devastate counterattacks (no order asked)",
            function()
                devastate_vs_counterattack()
                State.units.A.health = 20
                local sides = 0
                State._decision_auto_resolver = function(entry)
                    if entry.type == "concurrent_trigger_side" then
                        sides = sides + 1
                        return "player2"
                    end
                    return {}
                end
                Actions.perform_attack("T", "A", "melee", function() end)
                assert.are.equal(0, sides)
                assert.is_true(State.units.T.health < 20, "the retaliation swung: attacker hp " .. State.units.T.health)
            end
        )

        it("C3. perform_attack with a single trigger raises no side prompt (control)", function()
            unit("T", "player1", {
                skills = { { name = "Devastate", level = 3 } },
                stats = { acc = 5, pow = "7/3", def = 12 },
                max_health = 20,
                health = 20,
            })
            unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 20, health = 20 })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
            local n = 0
            State._decision_auto_resolver = function(entry)
                if entry.type == "concurrent_trigger_side" or entry.type == "concurrent_trigger_order" then
                    n = n + 1
                end
                return {}
            end
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(0, n)
            assert.are.equal(7, State.units.A.health, "20 - 10 (crit) - 3 (Devastate)")
        end)

        it(
            "C4. on_unit_defeated: Death Throes (the dying seat) vs Call the Fallen (the killer): no side prompt",
            function()
                unit("K", "player1", { position = { 0, 1, 0 }, stats = { def = 16 } })
                unit("D", "player2", {
                    position = { 1, 1, 0 },
                    skills = { { name = "Death Throes", level = 2 } },
                    health = 1,
                    card_name = "Bomb",
                })
                Legacies._register_call_the_fallen("player1")
                -- Call the Fallen must find something: a basic Fallen card in the killer's deck
                State.players.player1.deck = { "Stitched Corpse" } -- a BASIC Fallen unit: a real match
                local seen = {}
                State._decision_auto_resolver = function(entry)
                    table.insert(seen, entry)
                    if entry.type == "concurrent_trigger_side" then
                        return "player2"
                    end
                    return "decline"
                end
                Combat.apply_damage("D", 5, { source = "test" }, function()
                    if State.units.D and Combat.check_defeat("D") then
                        Combat.process_defeat("D", "K", function() end)
                    end
                end)
                local side, ctf
                for _, e in ipairs(seen) do
                    if e.type == "concurrent_trigger_side" then
                        side = e
                    elseif e.type == "call_the_fallen" then
                        ctf = e
                    end
                end
                -- S236 (owner's ruling 2026-12-10, deliberately changed from "the side prompt was raised"): Call the
                -- Fallen is queued only when the deck holds a match (a hidden card), so the side question would tell
                -- it; with one side holding only hidden triggers no question is asked and the default order runs
                assert.is_nil(side, "no side prompt for a side whose only trigger is hidden")
                assert.is_truthy(ctf, "Call the Fallen still offered its search")
                assert.is_true(State.units.K.health < 10, "Death Throes landed")
            end
        )

        it(
            "C6. a 1-HP Recoil attacker (initiative seat) dies to its own Recoil; the merged Counterattack is skipped",
            function()
                -- the review's M1: before S66 retaliators always ran first; now the
                -- attacker's own trigger can kill it before the merged retaliation,
                -- and the thunk's attacker-alive gate is what stops a swing at a corpse
                unit("T", "player1", {
                    skills = { { name = "Recoil", level = 1 } },
                    stats = { acc = 5, pow = "7/3", def = 12 },
                    max_health = 20,
                    health = 1,
                })
                unit("A", "player2", {
                    position = { 1, 1, 0 },
                    skills = { { name = "Counterattack", level = 1 } },
                    stats = { acc = 4, pow = "5/3", def = 16 },
                    max_health = 20,
                    health = 20,
                })
                activation("T")
                Combat._die_override = 20
                Combat._die_override_persist = true
                local offers, swings = 0, 0
                Events.on("on_retaliation_resolved", function()
                    swings = swings + 1
                end, { source_id = "spy_ret" })
                State._decision_auto_resolver = function(entry)
                    if entry.type == "retaliation_offer" then
                        offers = offers + 1
                    end
                    return {}
                end
                local calls = 0
                Actions.perform_attack("T", "A", "melee", function()
                    calls = calls + 1
                end)
                assert.are.equal(1, calls)
                assert.is_nil(State.units.T, "Recoil killed the attacker")
                assert.are.equal(0, swings, "no retaliation against a dead attacker")
                assert.are.equal(0, offers)
            end
        )

        it("C7. Fang's retaliate thunk carries the attacker-alive guard too (source fence)", function()
            -- Fang of the Damned heals its bearer from the hit, so the
            -- dead-attacker case is unreachable through a real Fang attack;
            -- the guard is pinned by its text in both thunks
            local body = source("lua/actions.lua")
            local pat = "return function%(done%)\n%s+if not State%.units%[[%w_]+%] then\n%s+done%(%)\n%s+return\n%s+end"
                .. "\n%s+Combat%.resolve_retaliation%("
            local n = select(2, body:gsub(pat, ""))
            -- S71: + Actions.attack_resolved_opts, the shared thunk of the eight
            -- emitters converted under register D-22
            assert.are.equal(
                3,
                n,
                "all three retaliate thunks (perform_attack, Fang, attack_resolved_opts) gate on a live attacker"
            )
        end)

        it("C8. Call the Fallen does not QUEUE when the killer's deck holds no match (no no-op trigger)", function()
            -- the review's m9: a queued continuation counts as a trigger for the
            -- prompts, so a no-match Call the Fallen used to raise a side prompt
            -- naming a no-op
            Legacies._register_call_the_fallen("player1")
            State.players.player1.deck = { "Cabra Mauler" } -- no Fallen unit
            local payload = { unit_id = "D", owner = "player2", killer_owner = "player1", continuations = {} }
            Events.fire_ordered("on_unit_defeated", payload)
            assert.are.equal(0, #payload.continuations)
            State.players.player1.deck = { "Stitched Corpse" }
            payload = { unit_id = "D", owner = "player2", killer_owner = "player1", continuations = {} }
            Events.fire_ordered("on_unit_defeated", payload)
            assert.are.equal(1, #payload.continuations, "with a match it queues")
        end)

        it("C5. (S145) the free attack has no plain fire left; no bare fire of the two events is left", function()
            local body = source("lua/actions.lua")
            -- S75 F2: every emitter now also passes `also = Combat.OUTCOME_ALSO`
            -- (on_attack_outcome rides the same ordered fire), so the free
            -- attack's opts table carries `also` and NO `retaliate`.
            local plain = select(
                2,
                body:gsub(
                    'Events%.fire_ordered%("on_attack_resolved", attack_event, { also = Combat%.OUTCOME_ALSO }%)',
                    ""
                )
            )
            -- S145 AMENDED 1 -> 0 and merged 2 -> 2: SKILL_DB "Counterattack"
            -- "Whenever a hit is scored against this unit, it may retaliate
            -- after the damage resolves." names no attack kind, so the free
            -- attack now always fires with Actions.attack_resolved_opts (the
            -- S77 `provokes` shape, counted in s71 E20) -- no plain fire left.
            assert.are.equal(0, plain, "the free attack no longer fires WITHOUT a retaliate option")
            local merged = select(
                2,
                body:gsub(
                    'Events%.fire_ordered%("on_attack_resolved", attack_event, {\n'
                        .. "%s+also = Combat%.OUTCOME_ALSO,\n%s+retaliate = function",
                    ""
                )
            )
            assert.are.equal(2, merged, "perform_attack and Fang pass the retaliate option")
            -- S71 (register D-22): the granted-attack path that used to be the
            -- one bare fire now drains too (spec/s71_attack_emitters_spec.lua)
            local bare = select(2, body:gsub('Events%.fire%("on_attack_resolved"', ""))
            assert.are.equal(0, bare, "no bare on_attack_resolved fire is left in actions.lua")
            assert.is_nil(source("lua/combat.lua"):find('Events.fire("on_unit_defeated"', 1, true))
        end)
    end)

    -- =====================================================================
    describe("U. the HUD prompts", function()
        local texts

        local function spy()
            texts = {}
            _G.UI.setAttribute = function(id, attr, val)
                if attr == "text" then
                    texts[id] = val
                end
            end
        end

        it(
            "F1. fire_ordered tests `res ~= nil` BEFORE type(res) -- the MoonSharp void guard (the verifier's 11j)",
            function()
                local body = source("lua/events.lua")
                local i = body:find("function Events.fire_ordered(", 1, true)
                local j = body:find("\nend\n", i, true)
                local fo = body:sub(i, j)
                assert.is_truthy(fo:find('res ~= nil and type(res) == "table" and res.cancelled', 1, true))
                assert.is_nil(fo:find('if type(res) == "table"', 1, true))
            end
        )

        it(
            "U1. the side prompt renders for the initiative seat, names no colour or player number in the sentence",
            function()
                spy()
                local ok = UI_Decision.show({
                    type = "concurrent_trigger_side",
                    player_key = "player1",
                    context = {
                        event = "on_attack_resolved",
                        initiative_player = "player1",
                        other_player = "player2",
                        sides = {
                            { player_key = "player1", labels = { "Devastate — Thundersteps" } },
                            { player_key = "player2", labels = { "Counterattack — Auric Evenhand" } },
                        },
                    },
                })
                assert.is_true(ok)
                local t = texts.enginePromptText or ""
                assert.is_truthy(t:find("TRIGGERS", 1, true), t)
                assert.is_truthy(t:find("Devastate", 1, true))
                assert.is_truthy(t:find("Counterattack", 1, true))
                assert.is_nil(t:find("Red:", 1, true))
                assert.is_nil(t:find("Blue:", 1, true))
                assert.is_nil(t:find("Player 1", 1, true))
                assert.are.equal("Mine first", texts.enginePromptBtn1)
                -- measured live: a HUD button holds about ten characters
                assert.are.equal("Theirs first", texts.enginePromptBtn2)
                -- the buttons resolve the live seats: btn1 -> the initiative seat
                local resolved
                State.pending_decision = {
                    type = "concurrent_trigger_side",
                    player_key = "player1",
                    callback = function(c)
                        resolved = c
                    end,
                }
                onDecisionBtn2({ color = "Red" })
                assert.are.equal("player2", resolved)
            end
        )

        it(
            "U1b. with player2 on initiative the buttons are remapped: Mine first -> player2, Theirs -> player1",
            function()
                spy()
                State.initiative = "player2"
                assert.is_true(UI_Decision.show({
                    type = "concurrent_trigger_side",
                    player_key = "player2",
                    context = { event = "ev", initiative_player = "player2", other_player = "player1", sides = {} },
                }))
                local resolved
                State.pending_decision = {
                    type = "concurrent_trigger_side",
                    player_key = "player2",
                    callback = function(c)
                        resolved = c
                    end,
                }
                onDecisionBtn1({ color = "Blue" })
                assert.are.equal("player2", resolved, "Mine first is the initiative seat (the review's m1)")
                State.pending_decision = {
                    type = "concurrent_trigger_side",
                    player_key = "player2",
                    callback = function(c)
                        resolved = c
                    end,
                }
                onDecisionBtn2({ color = "Blue" })
                assert.are.equal("player1", resolved)
            end
        )

        it("U2. the order prompt renders a pick panel with one slot per trigger and a Default order button", function()
            spy()
            local ok = UI_Decision.show({
                type = "concurrent_trigger_order",
                player_key = "player2",
                context = {
                    event = "on_attack_resolved",
                    owner = "player2",
                    step = 1,
                    steps = 2,
                    options = {
                        { value = "k1", label = "Devastate — Thundersteps" },
                        { value = "k2", label = "Recoil — Thundersteps" },
                        { value = "k3", label = "Rend — Thundersteps" },
                    },
                },
            })
            assert.is_true(ok)
            local t = texts.enginePromptText or ""
            assert.is_truthy(t:find("TRIGGERS", 1, true), t)
            assert.is_truthy(t:find("1 of 2", 1, true), t)
            assert.is_nil(t:find("Player 2", 1, true), t)
            assert.is_nil(t:find("Blue:", 1, true), t)
            assert.are.equal("Default order", texts.enginePromptBtn1)
            local resolved
            State.pending_decision = {
                type = "concurrent_trigger_order",
                player_key = "player2",
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1({ color = "Blue" })
            assert.are.equal("default", resolved)
        end)

        it("U3. both prompts render from an empty context (the in-TTS render sweep's payload)", function()
            spy()
            assert.is_true(UI_Decision.show({ type = "concurrent_trigger_side", player_key = "player1", context = {} }))
            assert.is_true(
                UI_Decision.show({ type = "concurrent_trigger_order", player_key = "player1", context = {} })
            )
        end)
    end)
end)
