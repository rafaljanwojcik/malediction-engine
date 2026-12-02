-- S69 fix round, fixer A (adjudication ADJ-4, -5, -7 Last Wail hunk, -8, -10,
-- -12, plus the owner's ruling on "got wrong 8": Entrap the Mind's control
-- returns when the caster's activation ends by ANY route, not only through
-- Actions.end_activation's on_activation_end).
--
-- Fixtures follow spec/s69_activation_effects_spec.lua (the same reset, the
-- same onSave -> fresh VM -> onLoad round trip).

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
    Legacies.reset()
    State.current_phase = "action"
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    _tts_mock.restore()
end)

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

local function u(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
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

local function begin(id)
    local seat = State.units[id].owner
    State.activation_order = {
        last_player = seat == "player1" and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = seat
    Actions.begin_activation(id)
    assert.is_table(State.current_activation, "fixture: activation began")
end

---How many live handlers (any event) carry `sid`.
local function handlers(sid)
    local n = 0
    for _, list in pairs(Events._handlers) do
        for _, e in ipairs(list) do
            if e.source_id == sid then
                n = n + 1
            end
        end
    end
    return n
end

---The owners of every live handler under `sid`, sorted.
local function owners(sid)
    local out = {}
    for _, list in pairs(Events._handlers) do
        for _, e in ipairs(list) do
            if e.source_id == sid then
                table.insert(out, tostring(e.owner))
            end
        end
    end
    table.sort(out)
    return out
end

---Every seat the unit's registry effects and their Events handlers carry.
local function seats(uid)
    local out = {}
    for _, sid in ipairs(EffectRegistry._by_unit[uid] or {}) do
        out[EffectRegistry._effects[sid].owner] = true
        for _, o in ipairs(owners(sid)) do
            out[o] = true
        end
    end
    local keys = {}
    for k, _ in pairs(out) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    return keys
end

local function records()
    return State.activation_spell_effects
end

local function cast(player_key, card, targets)
    table.insert(State.players[player_key].hand, card)
    State.players[player_key].echo = 20
    local r = Spells.play_spell(player_key, card, targets)
    assert.is_true(r and r.valid, "fixture: cast " .. card .. " -> " .. tostring(r and r.reason))
end

local function entrap_entry(uid)
    for _, ga in ipairs((State.current_activation or {}).granted_actions or {}) do
        if ga.unit_id == uid and ga.action == "ap_action" then
            return ga
        end
    end
    return nil
end

local TEMPEST_P1 = "legacy:tempest_scepter:player1"
local TEMPEST_P2 = "legacy:tempest_scepter:player2"
local TRAPJAW_E = "E:att:Trapjaw Chain:trap_passive"

-- =========================================================================
-- ADJ-12: Events.set_owner, copy-on-write
-- =========================================================================
describe("S69 fix A -- ADJ-12: Events.set_owner", function()
    local function fn_a() end
    local function fn_b() end

    local function entry(ev, sid)
        for _, e in ipairs(Events._handlers[ev] or {}) do
            if e.source_id == sid then
                return e
            end
        end
        return nil
    end

    it("replaces each entry under the source with a copy carrying the new owner; every other field kept", function()
        Events.on(
            "s69fa_x",
            fn_a,
            { source_id = "src", owner = "player2", priority = 2, description = "D", unit_id = "U" }
        )
        Events.on("s69fa_y", fn_b, { source_id = "src", owner = "player2" })
        Events.on("s69fa_x", fn_b, { source_id = "other", owner = "player2" })
        local before_x = entry("s69fa_x", "src")
        local before_y = entry("s69fa_y", "src")
        Events.set_owner("src", "player1")
        local after_x = entry("s69fa_x", "src")
        assert.are.equal("player1", after_x.owner)
        assert.are.equal("player1", entry("s69fa_y", "src").owner, "every event the source is on")
        assert.is_false(rawequal(before_x, after_x), "a COPY: the old entry table is not mutated")
        assert.are.equal("player2", before_x.owner, "the old table keeps its owner")
        assert.are.equal("player2", before_y.owner)
        assert.are.equal(before_x.seq, after_x.seq, "seq kept: the registration order does not move")
        assert.are.equal(fn_a, after_x.fn)
        assert.are.equal(2, after_x.priority)
        assert.are.equal("D", after_x.description)
        assert.are.equal("U", after_x.unit_id)
        assert.are.equal("src", after_x.source_id)
        assert.are.equal("player2", entry("s69fa_x", "other").owner, "another source is untouched")
        assert.are.equal(2, #Events._handlers.s69fa_x, "nothing added or removed")
    end)

    it("a snapshot taken before keeps the old owner (Events.snapshot's shared-entry invariant)", function()
        Events.on("s69fa_x", fn_a, { source_id = "src", owner = "player2" })
        local snap = Events.snapshot()
        Events.set_owner("src", "player1")
        assert.are.equal("player1", entry("s69fa_x", "src").owner)
        Events.restore(snap)
        assert.are.equal("player2", entry("s69fa_x", "src").owner)
    end)

    it("an unknown source is a no-op", function()
        Events.on("s69fa_x", fn_a, { source_id = "src", owner = "player2" })
        assert.has_no.errors(function()
            Events.set_owner("nobody", "player1")
        end)
        assert.are.equal("player2", entry("s69fa_x", "src").owner)
    end)
end)

-- =========================================================================
-- ADJ-8: a second rehydrate in one VM must not heal a Max Health unit
-- =========================================================================
describe("S69 fix A -- ADJ-8: rehydrate_after_load leaves health alone on a repeat", function()
    local function mh(max_health, health)
        State.add_test_unit({
            unit_id = "mh",
            owner = "player1",
            position = { 0, 1, 0 },
            skills = { { name = "Max Health", level = 5, granted_by = "g1", granted_type = "attachment" } },
            attachments = {},
            stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 },
            max_health = max_health,
            health = health,
        })
        EffectRegistry.reset()
    end

    it("a damaged Max Health unit (8/15): two rehydrates leave it 8/15", function()
        mh(15, 8)
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(8, State.units.mh.health)
        assert.are.equal(15, State.units.mh.max_health)
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(8, State.units.mh.health, "the second rehydrate healed the unit")
        assert.are.equal(15, State.units.mh.max_health)
    end)

    it("an undamaged-but-below-cap unit (12/15) stays 12 across a double rehydrate", function()
        mh(15, 12)
        EffectRegistry.rehydrate_after_load()
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(12, State.units.mh.health)
        assert.are.equal(15, State.units.mh.max_health)
    end)

    it("a single load still applies a bonus the save's max_health lacks (10, 8 -> 15, 13)", function()
        mh(10, 8)
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(15, State.units.mh.max_health)
        assert.are.equal(13, State.units.mh.health)
    end)

    it("the suppressor is reset even when the deregister throws, and the error still surfaces", function()
        mh(15, 8)
        local real = EffectRegistry.deregister_unit
        local thrown = false
        EffectRegistry.deregister_unit = function(uid)
            if not thrown then
                thrown = true
                error("boom")
            end
            return real(uid)
        end
        local ok = pcall(EffectRegistry.rehydrate_after_load)
        EffectRegistry.deregister_unit = real
        assert.is_false(ok, "the deregister's error propagates")
        assert.is_false(EffectRegistry._suppress_max_health_sync == true, "flag left set")
        -- And a later sync really runs: a fresh registration adds the bonus.
        State.units.mh.max_health = 10
        EffectRegistry.register_unit_skills("mh")
        assert.are.equal(15, State.units.mh.max_health)
    end)
end)

-- =========================================================================
-- Round trips: ADJ-4, ADJ-5, ADJ-10 and the Entrap abandon
-- =========================================================================
describe("S69 fix A -- Entrap / relic / reload", function()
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
            local key = "S69FIXAJSON#" .. n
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
        State.initiative = "player1"
        State.active_player = "player1"
        Flow._record = nil
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        Flow._record = nil
        State._on_pending_decision = nil
        State._decision_auto_resolver = nil
    end)

    local function fresh_vm()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Legacies.reset()
        Spells._activation_effects = {}
        State._on_pending_decision = nil
        State.init()
    end

    local function round_trip()
        local saved = onSave()
        fresh_vm()
        onLoad(saved)
        return saved
    end

    local function end_activation()
        State.pending_decision = nil
        State._decision_queue = {}
        Actions.end_activation()
    end

    -- ---------------------------------------------------------------------
    -- ADJ-4: relic-keyed Legacies handlers follow the controller
    -- ---------------------------------------------------------------------
    describe("ADJ-4: a controlled unit's relic legacy is armed for the seat that controls it", function()
        local function seed_tempest()
            u("C", "player1", { card_name = "Thundersteps" })
            u("E", "player2", { position = { 3, 1, 0 }, card_name = "Arcane Sentinel" })
            assert.is_true(EffectRegistry.equip_attachment("E", "Tempest Scepter", nil, { reason = "play" }))
            begin("C")
            assert.are.equal(0, handlers(TEMPEST_P1), "fixture: no P1 Scepter handler")
            assert.are.equal(1, handlers(TEMPEST_P2), "fixture: the equip armed P2's")
        end

        it("live: the flip arms the controller's handler; the restore leaves the owner's armed", function()
            seed_tempest()
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
            assert.are.equal(1, handlers(TEMPEST_P1), "controlled: the Scepter answers to its controller")
            assert.are.equal(1, handlers(TEMPEST_P2), "the owner's seat-wide handler is kept")
            end_activation()
            assert.are.equal("player2", State.units.E.owner)
            assert.are.equal(1, handlers(TEMPEST_P2), "returned: the owner's handler is still armed")
            assert.are.equal(1, handlers(TEMPEST_P1), "never doubled")
        end)

        it("reload mid-control: after the restore the OWNER's Scepter is armed", function()
            seed_tempest()
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
            round_trip()
            assert.are.equal("player1", State.units.E.owner, "fixture: control kept over the reload")
            assert.are.equal(1, handlers(TEMPEST_P1))
            end_activation()
            assert.are.equal("player2", State.units.E.owner)
            assert.are.equal(1, handlers(TEMPEST_P2), "the restore re-armed the true owner's handler")
        end)

        it("_ensure_relic_legacies is idempotent per (seat, relic)", function()
            seed_tempest()
            EffectRegistry._ensure_relic_legacies("E")
            EffectRegistry._ensure_relic_legacies("E")
            assert.are.equal(1, handlers(TEMPEST_P2))
            assert.has_no.errors(function()
                EffectRegistry._ensure_relic_legacies("nobody")
            end)
        end)

        it("rehydrate_after_load still arms a loaded relic's handler (the factored path)", function()
            seed_tempest()
            round_trip()
            assert.are.equal(1, handlers(TEMPEST_P2))
        end)
    end)

    -- ---------------------------------------------------------------------
    -- ADJ-10: the re-seat's Trapjaw re-arm
    -- ---------------------------------------------------------------------
    it("ADJ-10: Trapjaw Chain's pull handler follows the controller at the flip and back at the restore", function()
        u("C", "player1", { card_name = "Thundersteps" })
        u("E", "player2", { position = { 3, 1, 0 }, card_name = "Arcane Sentinel" })
        assert.is_true(EffectRegistry.equip_attachment("E", "Trapjaw Chain", nil, { reason = "play" }))
        assert.are.same({ "player2" }, owners(TRAPJAW_E), "fixture: armed under the bearer's seat")
        begin("C")
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
        assert.are.same({ "player1" }, owners(TRAPJAW_E), "controlled: the controller's seat")
        end_activation()
        assert.are.same({ "player2" }, owners(TRAPJAW_E), "returned: the owner's seat, still one handler")
    end)

    -- ---------------------------------------------------------------------
    -- ADJ-5: the old-save Soul Tethering settle stamps the HOLDER
    -- ---------------------------------------------------------------------
    it("ADJ-5: an old-save tether copy on an ally the opponent controls is armed for the holder", function()
        -- P1 holds Soul Tethering; a copy granted to P1's own Fallen ally came
        -- back permanent from a pre-S69 save. Now P2, in its own activation,
        -- controls that ally with Entrap the Mind -- so `owner` reads
        -- player2, and only `_entrapped_true_owner` names the holder.
        u("D", "player2", { card_name = "Thundersteps" })
        u("ally", "player1", { position = { 4, 1, 0 }, card_name = "Disgraced Kinship" })
        EffectRegistry.grant_skill("ally", {
            source_id = "ally:soul_tether:Phasing",
            skill_name = "Phasing",
            level = 1,
            source_type = "legacy",
            owner = "player1",
        })
        begin("D")
        assert.is_true(Legacies.resolve_entrap_the_mind("player2", "ally"))
        local data = JSON.decode(onSave())
        data.activation_spell_effects = nil -- a save written before S69
        local saved = JSON.encode(data)
        fresh_vm()
        onLoad(saved)
        assert.are.equal("player2", State.units.ally.owner, "fixture: control survived the reload")
        assert.are.equal(1, #records(), "the settle armed a record")
        local rec = records()[1]
        assert.are.equal("soul_tethering", rec.kind)
        assert.are.equal("player1", rec.data.owner, "the holder, not the controller")
        assert.are.same({ "player1" }, owners(rec.sid), "the ungrant trigger is the holder's")
    end)

    -- ---------------------------------------------------------------------
    -- "got wrong 8" (owner ruling FIX): Legacies.restore_entrap_on_abandon
    -- ---------------------------------------------------------------------
    describe("Legacies.restore_entrap_on_abandon", function()
        local function seed_entrap()
            u("C", "player1", { card_name = "Thundersteps" })
            State.add_test_unit({
                unit_id = "E",
                owner = "player2",
                position = { 3, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                attachments = {},
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 },
                max_health = 10,
                card_name = "Arcane Sentinel",
            })
            EffectRegistry.register_unit_skills("E")
            begin("C")
        end

        it(
            "hands a controlled unit back at once: owner, marker, listeners, effects' seat, the grant's budget",
            function()
                seed_entrap()
                assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
                local entry = entrap_entry("E")
                assert.are.equal(2, entry.ap_budget, "fixture")
                -- The caster's activation ends without on_activation_end
                -- (State.end_activation_if_active's shape).
                State.current_activation = nil
                Legacies.restore_entrap_on_abandon()
                assert.are.equal("player2", State.units.E.owner)
                assert.is_nil(State.units.E._entrapped_true_owner)
                assert.are.equal(0, handlers("legacy:entrap_the_mind:E"), "both restore listeners off")
                assert.are.same({ "player2" }, seats("E"))
                assert.are.equal(0, entry.ap_budget, "the grant can hand no AP to the owner")
            end
        )

        it("is idempotent and a no-op with nothing controlled", function()
            seed_entrap()
            assert.has_no.errors(function()
                Legacies.restore_entrap_on_abandon()
            end)
            assert.are.equal("player2", State.units.E.owner)
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
            State.current_activation = nil
            Legacies.restore_entrap_on_abandon()
            Legacies.restore_entrap_on_abandon()
            assert.are.equal("player2", State.units.E.owner)
        end)

        it("a marker with no armed restore (module state lost) is still handed back", function()
            seed_entrap()
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
            Events.off("legacy:entrap_the_mind:E")
            Legacies.reset()
            State.current_activation = nil
            Legacies.restore_entrap_on_abandon()
            assert.are.equal("player2", State.units.E.owner)
            assert.is_nil(State.units.E._entrapped_true_owner)
            assert.are.equal(0, handlers("legacy:entrap_the_mind:E"))
        end)

        it("mid-granted-action: the caster's activation ending does not hand the remaining AP to the owner", function()
            seed_entrap()
            u("F", "player2", { position = { 4.5, 1, 0 } })
            local done = 0
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E", function()
                done = done + 1
            end))
            local d = State.pending_decision
            assert.are.equal("action_granted_ap_choose", d and d.type, "fixture: E's granted prompt")
            assert.are.equal("player1", d.player_key, "fixture: the controller drives E")
            local target = d.context.targets and d.context.targets[1]
            assert.is_not_nil(target, "fixture: E has an attack target")
            -- The granted action's resolution ends the CASTER's activation
            -- (a reaction kills C mid-resolution), the end_activation_if_active
            -- route: no on_activation_end, then the abandon hooks.
            local real = Actions.execute_granted_ap_action
            Actions.execute_granted_ap_action = function(_uid, _kind, _opts, cb)
                State.current_activation = nil
                Legacies.restore_entrap_on_abandon()
                cb({ valid = true })
            end
            local ok, err = pcall(State.resolve_decision, {
                target_id = type(target) == "table" and (target.unit_id or target.target_id or target.id) or target,
                attack_type = "melee",
            })
            Actions.execute_granted_ap_action = real
            assert.is_true(ok, tostring(err))
            assert.are.equal("player2", State.units.E.owner)
            local p = State.pending_decision
            assert.is_false(
                p ~= nil and p.type == "action_granted_ap_choose",
                "a second round of E's grant was raised -- for " .. tostring(p and p.player_key)
            )
            assert.are.equal(1, done, "the grant closed and its continuation ran once")
        end)

        it(
            "Last Wail: the parent dying during the spirit's sub-activation ends its records and returns control",
            function()
                Legacies.register("player1", "Last Wail")
                u("attacker", "player2", { card_name = "Thundersteps" })
                u("T", "player2", { position = { 6, 1, 0 } })
                u("E", "player1", { position = { 3, 1, 0 }, card_name = "Arcane Sentinel" })
                u("spirit", "player1", { position = { 9, 1, 0 }, card_name = "Armored Revenant" })
                begin("attacker")
                cast("player2", "Forced March", { "T" })
                assert.are.equal(1, #records(), "fixture: the parent's record")
                assert.is_true(Legacies.resolve_entrap_the_mind("player2", "E"))
                local saved_run = Phases._run_granted_ap_action
                Phases._run_granted_ap_action = function(_entry, continue)
                    -- The spirit's parting shot kills its own attacker while the
                    -- sub-activation is live (legacies_spec Fix round 1, Finding 1).
                    State.units.attacker = nil
                    continue()
                end
                State._decision_auto_resolver = function(dd)
                    if dd.type == "last_wail" then
                        return { last_wail = true }
                    end
                    return nil
                end
                local ok, err = pcall(Combat.apply_damage, "spirit", 99, {}, function() end)
                Phases._run_granted_ap_action = saved_run
                assert.is_true(ok, tostring(err))
                assert.is_nil(State.current_activation, "fixture: the parent-died branch")
                assert.are.same({}, State.activation_spell_effects, "the dead parent's records ended with it")
                assert.are.equal(5, Combat.effective_stat("T", "spd"), "Forced March no longer applies")
                assert.are.equal("player1", State.units.E.owner, "control returned to the true owner")
                assert.is_nil(State.units.E._entrapped_true_owner)
            end
        )
    end)
end)
