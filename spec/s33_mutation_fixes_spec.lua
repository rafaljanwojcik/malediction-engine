-- S33 — what the mutation round found.
--
-- 110 mutations against eight independent full-tree sandboxes, every one of them
-- reproducing the 4903/0 baseline first. 37 left the suite green. Most of those
-- are honest — a one-shot latch that no reachable path re-enters has nothing to
-- cover, and a probe proved it: replacing all six latches' silent `return` with
-- `error("LATCH FIRED")` produced zero fires across 4903 tests. These are the
-- ones that were NOT honest.
--
-- M1  🔴 The R2 attacker guard has no cover, AND the spec written for it is
--     VACUOUS. `spec/s33_review_fixes_spec.lua`'s R2 test drove a RANGED attack
--     with `State.add_test_unit`'s default `rng = 0`, so `perform_attack`
--     refused with "no ranged capability" before `attack_declared` ever fired.
--     The test then asserted `valid == false` — which the refusal satisfies. It
--     passed while never reaching the line it names. MEASURED: `windows=[]`.
--
-- M2  🔴 `State.note_decision_gave_up` RECURSES WITHOUT BOUND, and the comment
--     added in the S33 review round claims the opposite ("that loop has no
--     fuel"). MEASURED on the shipped tree: an `on_decision_gave_up` handler
--     that raises a decision carrying `refuse_on_clobber` and no `on_refused`
--     re-entered **191 times** before the probe's own counter cut it off.
--     Nothing errors — `pcall` returns ok — it just spins. The R4 test that was
--     supposed to cover this raised two decisions with NO `refuse_on_clobber`,
--     so the handler fired ZERO times and `fires <= 1` passed trivially.
--
-- M3  🔴 Price of Devotion writes a PLAYER-SUPPLIED number straight into an
--     ally's health. `targets[3]` arrives in the decision payload, and the
--     resolver wrote it to `saved.health` with no validation. The in-code
--     comment called the line "dead"; deleting it is indeed green, but writing
--     `saved.health = 1` instead turns two specs red — so it is a LIVE write,
--     not an unreached one. Not reachable by clicking (the walk fills the slot
--     from the trigger context) and squarely reachable by a driver, a replay or
--     Stage 3's bot, which is this project's stated bar.
--
-- M4  Two cheap ones: the `displaced ~= decision_data` identity guard had no
--     cover, and the register's own contents assertion did not name `context`.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 mutation-round fixes", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
    end)

    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- =========================================================
    -- M1 — the attacker guard, reached for real this time
    -- =========================================================
    describe("M1 the attack_declared window is actually reached", function()
        ---Build a ranged attacker that can genuinely shoot. `State.add_test_unit`
        ---defaults to `rng = 0`, which is the stationary sentinel — a ranged
        ---attack by such a unit is refused with "no ranged capability" long
        ---before any timing window fires.
        local function setup_ranged()
            local uid = make_unit({
                unit_id = "a",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 20, spd = 4, def = 3, hp = 5 },
            })
            make_unit({ unit_id = "d", owner = "player2", position = { 6, 1, 0 }, health = 20, max_health = 20 })
            -- S65 (CA-14): off the attacker's line to the original target -- units screen LoS now
            make_unit({ unit_id = "redirect", owner = "player2", position = { 8, 1, 3 }, health = 20, max_health = 20 })
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation(uid)
            return uid
        end

        it("PRECONDITION: the window fires at all for this fixture", function()
            -- 🔴 THE ASSERTION THE ORIGINAL R2 TEST WAS MISSING. Without it the
            -- test is satisfied by an attack that was refused before it began,
            -- which is exactly how it passed against a deleted guard.
            local calls = {}
            local original = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(...)
                table.insert(calls, (select(1, ...)))
                return original(...)
            end
            setup_ranged()
            Combat._die_override = 20
            Actions.perform_attack("a", "d", "ranged", function() end)
            SpellsSwift.check_timing_window = original

            local saw = false
            for _, w in ipairs(calls) do
                if w == "attack_declared" then
                    saw = true
                end
            end
            assert.is_true(saw, "attack_declared never fired; windows = " .. table.concat(calls, ","))
        end)

        it("cancels rather than throwing when the attacker dies during the window", function()
            setup_ranged()
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20
            Combat._die_override = 20

            local offered = false
            State._on_pending_decision = function(d)
                if d.type == "swift_reaction" then
                    offered = true
                    -- The responder's reaction chain removes the attacker.
                    State.units.a = nil
                end
            end

            local result = "not delivered"
            local ok, err = pcall(function()
                Actions.perform_attack("a", "d", "ranged", function(r)
                    result = r
                end)
                if State.pending_decision then
                    State.resolve_decision(nil)
                end
            end)

            assert.is_true(offered, "the window never reached the responder, so the guard was never crossed")
            assert.is_true(ok, "perform_attack threw on the far side of the window: " .. tostring(err))
            assert.is_table(result, "the attack callback never ran, so the turn is frozen")
            assert.is_true(result.cancelled == true, "an attack by a removed unit was resolved")
            assert.are.equal("attacker no longer exists", result.reason)
        end)
    end)

    -- =========================================================
    -- M2 — the give-up alarm must not recurse
    -- =========================================================
    describe("M2 note_decision_gave_up re-entrancy", function()
        ---The ONLY shape that fires the "clobbered" alarm: an entry that opted
        ---into `refuse_on_clobber` and carries no `on_refused` to call.
        local function alarming(t)
            return { type = t, refuse_on_clobber = true, callback = function() end }
        end

        it("fires at all for this shape (precondition the old test lacked)", function()
            local fires = 0
            Events.on("on_decision_gave_up", function()
                fires = fires + 1
            end, { source_id = "s33_m2_probe" })
            State.set_pending_decision(alarming("lonely"))
            State.set_pending_decision({ type = "incoming", callback = function() end })
            Events.off("s33_m2_probe")
            assert.are.equal(1, fires, "the alarm did not fire, so any recursion assertion below would be vacuous")
        end)

        it("does not recurse when the handler raises another alarming decision", function()
            -- MEASURED before the fix: 191 re-entries and still climbing, with
            -- nothing thrown and nothing printed — `pcall` returns ok, the engine
            -- simply spins. The bound has to live in the alarm itself, because
            -- the handler is arbitrary effect code.
            local fires = 0
            Events.on("on_decision_gave_up", function()
                fires = fires + 1
                if fires < 500 then
                    State.set_pending_decision(alarming("reentrant" .. fires))
                end
            end, { source_id = "s33_m2_probe" })

            -- 🔴 THE DISPLACING ENTRY MUST ITSELF BE ALARMING, or the chain
            -- stops after one hop and the test is vacuous in a new way. The
            -- alarm fires when an ALARMING entry is displaced; so to recurse,
            -- each raise the handler makes must land on top of another alarming
            -- entry. Starting the chain with a plain `{type="incoming"}` (as the
            -- first draft of this test did) fires exactly once and proves
            -- nothing.
            local ok = pcall(function()
                State.set_pending_decision(alarming("lonely"))
                State.set_pending_decision(alarming("incoming"))
            end)
            Events.off("s33_m2_probe")

            assert.is_true(ok, "the alarm recursed until something gave out")
            assert.is_true(fires <= 2, "the alarm re-entered itself " .. fires .. " times; it must be bounded")
        end)

        it("still reports the give-up after a re-entrant handler has been suppressed", function()
            Events.on("on_decision_gave_up", function()
                State.set_pending_decision(alarming("reentrant"))
            end, { source_id = "s33_m2_probe" })
            State._decision_gave_up = nil
            State.set_pending_decision(alarming("lonely"))
            State.set_pending_decision(alarming("incoming"))
            Events.off("s33_m2_probe")
            assert.is_not_nil(State._decision_gave_up, "suppressing the recursion must not suppress the signal")
        end)
    end)

    -- =========================================================
    -- M3 — Price of Devotion must not trust the payload
    -- =========================================================
    describe("M3 Price of Devotion's health write", function()
        local function setup_pod(pre_health)
            make_unit({
                unit_id = "v",
                owner = "player1",
                health = pre_health,
                max_health = 20,
                position = { 0, 1, 0 },
            })
            make_unit({ unit_id = "friend", owner = "player1", health = 5, max_health = 5, position = { 1, 1, 0 } })
        end

        it("prefers the engine's pre-damage health over a hostile payload value", function()
            -- `targets[3]` arrives in the decision payload. A driver, a replay or
            -- Stage 3's bot can put anything there. The engine already carries
            -- the true value in the same trigger context the resolver receives.
            setup_pod(4)
            local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
            resolver(nil, { "v", "friend", 9999 }, "player1", { target_id = "v", pre_damage_health = 4, amount = 9 })

            assert.is_not_nil(State.units.v, "the saved ally was lost")
            assert.is_true(
                State.units.v.health <= 20,
                "a payload number was written straight into health: " .. tostring(State.units.v.health)
            )
            assert.are.equal(9, State.units.v.health, "expected the TRUE pre-damage health (4) plus the printed +5")
        end)

        it("never exceeds max_health even when the context and the heal agree", function()
            setup_pod(18)
            local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
            resolver(nil, { "v", "friend", 18 }, "player1", { target_id = "v", pre_damage_health = 18, amount = 30 })
            assert.is_true(
                State.units.v.health <= State.units.v.max_health,
                "health ran over max: " .. tostring(State.units.v.health)
            )
        end)

        it("never exposes an over-max restore to the heal pipeline (S35 verifier MX4)", function()
            -- The direct write's own clamp is shadowed at the FINAL value by
            -- Combat.recover_health's min(max, ...) — the sibling spec above
            -- passes with the write's clamp deleted. The clamp's real
            -- observable is the seam between the two lines: on_heal_amount
            -- pipeline handlers (Empower Healing, Martyr's Vexillum gates)
            -- read the unit's health mid-pipeline. Pin it there.
            --
            -- S72 (review lens A MAJOR-1): the restore write is GONE -- the lethal
            -- window never writes the damage, so the unit is already at its
            -- pre-damage value, and the write's one real effect was to rewind a
            -- Soul Sacrifice payment made during the window. The pipeline now
            -- sees the unit's ACTUAL health (the pod's 4), never the context's
            -- number -- which closes MX4's class entirely: no value from the
            -- payload or the context reaches health at all.
            setup_pod(4)
            local seen
            Events.on("on_heal_amount", function(p)
                if p.unit_id == "v" then
                    seen = State.units.v.health
                end
            end, { source_id = "spec:mx4_probe" })
            local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
            resolver(nil, { "v", "friend", 9999 }, "player1", { target_id = "v", pre_damage_health = 9999, amount = 9 })
            Events.off("spec:mx4_probe")
            assert.are.equal(4, seen, "a context number reached health before the heal pipeline: " .. tostring(seen))
            assert.are.equal(9, State.units.v.health, "the actual 4 plus the printed +5")
        end)

        it("still works when no trigger context is supplied, falling back to the slot", function()
            -- The engine-filled slot remains the fallback, so a 3-parameter
            -- caller (or a future emitter that passes no context) is unchanged.
            setup_pod(4)
            local resolver = SpellsSwift._swift_resolvers["price_of_devotion"]
            resolver(nil, { "v", "friend", 4 }, "player1", nil)
            assert.are.equal(9, State.units.v.health)
        end)
    end)

    -- =========================================================
    -- M4 — the two cheap ones
    -- =========================================================
    describe("M4 small uncovered guards", function()
        it("does not refuse a decision when the SAME table is re-slotted", function()
            -- `displaced ~= decision_data`. Without it, re-raising a live entry
            -- fires that entry's own on_refused while it sits in the slot.
            local refused = 0
            local entry = {
                type = "swift_reaction",
                refuse_on_clobber = true,
                on_refused = function()
                    refused = refused + 1
                end,
                callback = function() end,
            }
            State.set_pending_decision(entry)
            State.set_pending_decision(entry)
            assert.are.equal(0, refused, "re-slotting a live decision refused it")
            assert.are.equal(entry, State.pending_decision)
        end)

        it("names EVERY kind the walk implements in the register", function()
            -- The register's own contents assertion did not include `context`,
            -- so it would not have noticed the next addition either. Derived from
            -- the walk rather than restated, which is what makes it a set
            -- relationship instead of a list of literals.
            local implemented = {}
            local fh = io.open("lua/phases.lua", "r")
            assert.is_not_nil(fh, "could not read lua/phases.lua")
            local src = fh:read("*a")
            fh:close()
            for kind in src:gmatch('slot%.kind == "([%w_]+)"') do
                implemented[kind] = true
            end
            assert.is_true(next(implemented) ~= nil, "found no slot kinds at all — the scan is broken")
            for kind in pairs(implemented) do
                assert.is_true(
                    SpellsSwift.BUILT_SLOT_KINDS[kind] == true,
                    "the walk implements '"
                        .. kind
                        .. "' but SpellsSwift.BUILT_SLOT_KINDS does not list it, so a def using it is suppressed"
                )
            end
            for kind in pairs(SpellsSwift.BUILT_SLOT_KINDS) do
                assert.is_true(
                    implemented[kind] == true,
                    "BUILT_SLOT_KINDS lists '" .. kind .. "' but the walk no longer implements it"
                )
            end
        end)
    end)
end)
