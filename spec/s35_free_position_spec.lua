-- S35 Stage D1 -- the FREE position variant (`kind="position", free=true`):
-- no anchor unit, no standee. The engine spawns a neutral TARGET MARKER at the
-- battlefield centre and the answering seat drags THAT to the destination.
-- A VARIANT FLAG on the existing position kind, deliberately not a new kind:
-- same decision type (`action_select_spell_slot_position`), same ui chain arm,
-- same Cancel row, same is_pos_pick gate in main.lua -- so the s30 drop-cover
-- guard and the s33 BUILT_SLOT_KINDS source scan (both keyed on
-- `slot.kind ==` strings) are untouched by construction.
--
-- WHAT IS UNDER TEST, per D1 design item + the Stage D fix round:
--   * the raise: a free slot raises the position prompt with NO prior unit
--     slot (the anchored path aborts "No unit to drag" there), armed
--     marker-before-raise, holder = { marker, prior_mode } carrying the
--     marker OBJECT REFERENCE and NO unit_id (fix round F1: never a guid --
--     a template clone's spawn-time getGUID() reports its SOURCE's guid),
--     decision player_key = asker(slot) -- the asker refusal is RELAXED for
--     free slots only, which is what routes Mind Harvest's "your opponent
--     must deploy it" position slot to the other seat.
--   * the marker lifecycle: spawned before set_pending_decision (template
--     clone with a BlockSquare fallback in SEPARATE pcalls, seat tint,
--     unlocked, named MALEDICTION_TARGET_MARKER), destroyed BY REFERENCE on
--     EVERY exit -- accept, decline, refused destination, position_filter
--     throw, refused render -- with the two re-raise paths respawning it.
--   * the give-up terminal (fix round MH-1, ruled): a slot BOTH mandatory
--     AND free that exhausts the bounded re-raise FORFEITS to the default
--     destination {0,1,0} instead of aborting -- the staller loses placement
--     choice, not the caster the cast.
--   * the default battlefield-bounds clause: refused BEFORE the card's own
--     position_filter, amber line, bounded re-raise.
--   * main.lua's door: matches the marker by its reserved NAME (after the
--     TTS " <digits>" duplicate-suffix strip, Bridge's convention) + mode +
--     decision type + not-a-registered-unit -- never by guid (F1); seat-gated
--     when State.hot_seat == false, mirroring _prompt_owner_ok's fall-open
--     arms (fix round F2). A stray standee snaps back and cannot answer; a
--     leaked pair's marker drop does nothing.
--   * the scripted path: an auto-resolver answering { destination } resolves
--     the walk with ZERO spawn calls (the D1 contract's pin).
--   * the onLoad sweep: any object named MALEDICTION_TARGET_MARKER is
--     destroyed on load -- the leaked-marker insurance.
--
-- ⚠️ KNOWN LIMITATION (session ruling, S35 Stage D): a RELOAD while a free
-- position decision is live loses the decision (pending_decision is never
-- serialized) and the onLoad sweep destroys the orphaned marker. The seat
-- re-casts; nothing was spent (the walk does no engine work until the last
-- slot resolves). This file pins the sweep half only.
--
-- HOW TESTS DRIVE IT. `Phases._walk_target_slots` directly with synthetic
-- defs (the s34_position_slot_spec pattern -- the walk branch is under test,
-- not any shipped card), answered through State.resolve_decision; the door
-- tests answer by dropping a mock object on the REAL onObjectDrop, the way a
-- seat does (the s34_position_drop_spec pattern). The MH-1 forfeit describe
-- drives the SHIPPED Mind Harvest def through the real cast door
-- (Phases._action_spell), the s35_d2_defs_spec pattern.
--
-- 🔴 THE CLONE MOCK MODELS MEASURED TTS BEHAVIOUR (fix round F1): a fresh
-- clone's getGUID() initially reports the SOURCE object's guid -- TTS
-- reassigns colliding guids asynchronously, frames later (bridge.lua's spawn
-- contract; 160 of 552 save objects share guids). The pre-fix mock handed
-- clones fresh guids, modelling the OPPOSITE world, which is why busted was
-- structurally blind to the guid-capture blocker.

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
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
-- Stub Setup before main loads (main.lua calls Setup.init_ui).
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 free position slot (D1)", function()
    ---Every printToAll message, in order.
    local said
    ---Which walk terminal ran, in order: "targets" / "cancel" / "refused".
    local log
    ---The answers array on_targets received, or nil while none has.
    local got_answers
    ---Every UI.setAttribute call, in order ({id, attr, val}).
    local ui_calls

    ---guid -> live mock object (markers, plus anything a test registers).
    ---_G.getObjectFromGUID resolves through this registry, so a destroyed
    ---marker really is gone to the engine. A template CLONE is deliberately
    ---NOT registered under its (colliding) spawn-time guid -- the source owns
    ---that registry slot, exactly as in TTS.
    local objects
    ---Every spawnObject params table, in order.
    local spawned
    ---Every template.clone params table, in order.
    local cloned
    ---Every guid destroyObject received (via getGUID at destroy time), in order.
    local destroyed
    ---Every OBJECT destroyObject received, in order -- the identity view.
    ---Under guid collision the string view is ambiguous (clone and source
    ---answer the same guid); identity is what the F1 pins assert on.
    local destroyed_objs
    local next_marker

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---The LAST setAttribute value written to (id, attr), or nil.
    ---@param id string
    ---@param attr string
    ---@return string|nil
    local function last_attr(id, attr)
        for i = #ui_calls, 1, -1 do
            local c = ui_calls[i]
            if c.id == id and c.attr == attr then
                return c.val
            end
        end
        return nil
    end

    ---A mock marker object. Name / tint / lock live ON the object -- identity,
    ---not a guid-keyed side table, because a clone's guid COLLIDES with its
    ---source's and a side table would blur the two. getGUID reads the mutable
    ---`guid` field so a test can model TTS's asynchronous reassignment.
    ---getPosition answers the SPAWN point until a door test rebinds it.
    ---@param guid string
    ---@param pos table|nil
    ---@param register boolean|nil put it in the guid registry (fallback
    ---       spawns do; clones must NOT -- the source owns the slot)
    ---@return table obj
    local function make_marker_obj(guid, pos, register)
        local obj
        obj = _tts_mock.make_object({
            guid = guid,
            type = "BlockSquare",
            getGUID = function()
                return obj.guid
            end,
            getPosition = function()
                return pos or { x = 0, y = 1, z = 0 }
            end,
            getName = function()
                return obj.name
            end,
            setName = function(n)
                obj.name = n
            end,
            setColorTint = function(c)
                obj.tint = c
            end,
            setLock = function(v)
                obj.locked = v
            end,
        })
        if register then
            objects[guid] = obj
        end
        return obj
    end

    ---Model TTS's asynchronous collision reassignment: frames after the
    ---clone, the object answers a FRESH guid and the registry resolves it.
    ---@param obj table
    ---@param fresh string
    local function reassign_guid(obj, fresh)
        obj.guid = fresh
        objects[fresh] = obj
    end

    ---Install the deployment-flag template in the registry. Its clone mock
    ---models MEASURED TTS behaviour (see the file header): the fresh clone
    ---initially reports the SOURCE's guid.
    ---@return table template
    ---@return string tguid
    local function install_template()
        local tguid = Config.GUIDS.deployment_flag_template
        local template
        template = _tts_mock.make_object({
            guid = tguid,
            type = "Custom_Model",
            clone = function(params)
                table.insert(cloned, params)
                return make_marker_obj(tguid, params and params.position, false)
            end,
        })
        objects[tguid] = template
        return template, tguid
    end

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
        Terrain.reset()
        Placement.reset()
        -- The placement state machine runs BEFORE the phase dispatch in
        -- onObjectDrop and swallows drops while it is live. Every scenario
        -- here is post-setup.
        State.placement.stage = "done"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said, log, ui_calls = {}, {}, {}
        got_answers = nil
        objects, spawned, cloned, destroyed, destroyed_objs = {}, {}, {}, {}, {}
        next_marker = 0
        -- _tts_mock snapshots the _G surface, so none of these can leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- S193 (online fix 2.4): online, a door's refusal line goes to the acting
        -- seat only (Bridge.tell -> printToColor); it is still one line said.
        _G.printToColor = function(msg)
            table.insert(said, msg)
        end
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        -- The marker plumbing. No template at Config.GUIDS.
        -- deployment_flag_template by default, so the engine takes the
        -- BlockSquare fallback; the clone tests register one.
        _G.spawnObject = function(params)
            table.insert(spawned, params)
            next_marker = next_marker + 1
            return make_marker_obj("marker_" .. next_marker, params and params.position, true)
        end
        _G.getObjectFromGUID = function(guid)
            return objects[guid]
        end
        _G.destroyObject = function(obj)
            table.insert(destroyed, (obj and obj.getGUID and obj.getGUID()) or "?")
            table.insert(destroyed_objs, obj)
            -- Remove by IDENTITY, never by guid: under collision a guid
            -- lookup would evict the SOURCE when the clone dies.
            for g, o in pairs(objects) do
                if o == obj then
                    objects[g] = nil
                end
            end
        end
        -- Units here are logical-only, so the button painters would silently
        -- drop every entry. The walk's routing is under test, not the button
        -- layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge._card_owners = {}
        Bridge._pending_spell_drop = nil
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---The walk's three terminals, logged so every test can assert WHICH ran.
    ---@return table
    local function walk_opts()
        return {
            -- S273: these drive the walk with no cast door (nothing is paid), so an
            -- opponent-answered slot is asked in the walk, not held for after a payment.
            no_defer = true,
            on_targets = function(t)
                got_answers = t
                table.insert(log, "targets")
            end,
            on_cancel = function()
                table.insert(log, "cancel")
            end,
            on_refused = function()
                table.insert(log, "refused")
            end,
        }
    end

    ---A single-slot free-position def.
    ---@param extra? table merged over the slot
    ---@return table def
    local function free_def(extra)
        local slot = { kind = "position", free = true, prompt = "Probe -- drag the marker to the destination" }
        for k, v in pairs(extra or {}) do
            slot[k] = v
        end
        return { target_slots = { slot } }
    end

    ---@param def table
    local function walk(def)
        Phases._walk_target_slots("player1", "Probe", def, walk_opts())
    end

    -- ============================================================
    -- 1. The raise. A free slot needs NO prior unit slot -- the exact
    --    shape the anchored branch aborts with "No unit to drag".
    -- ============================================================

    describe("the raise", function()
        it("raises the position prompt with no prior unit slot, marker armed before the raise", function()
            walk(free_def())

            assert.are.same({}, log, "the walk must not reach a terminal; saw: " .. table.concat(said, " | "))
            assert.is_false(said_anything_about("No unit to drag"), "the anchored abort fired on a free slot")
            assert.is_not_nil(State.pending_decision, "no decision was raised")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.is_true(State.pending_decision.context.free == true, "the renderer keys on context.free")
            assert.is_nil(State.pending_decision.context.unit_id, "a free slot has no anchor to name")
            assert.are.equal("spell_pick_position", Phases._action_mode, "the drop mode must be armed")
            local pending = Phases._pending_position_spell
            assert.is_not_nil(pending, "the holder must be armed before the raise")
            assert.is_nil(pending.unit_id, "the holder carries NO unit_id -- the door keys on the reserved name")
            assert.is_nil(pending.marker_guid, "F1: no guid is EVER held -- a clone's spawn-time guid is its SOURCE's")
            assert.are.equal(objects.marker_1, pending.marker, "the holder stores the marker OBJECT REFERENCE")
        end)

        it("names, tints and unlocks the marker: MALEDICTION_TARGET_MARKER, the answering seat's colour", function()
            walk(free_def())

            assert.are.equal(1, #spawned, "exactly one marker spawn")
            local mk = Phases._pending_position_spell.marker
            assert.are.equal("MALEDICTION_TARGET_MARKER", mk.name, "the door and the sweep key on this name")
            assert.is_not_nil(mk.tint, "the marker must carry the answering seat's tint")
            assert.is_false(mk.locked, "setLock(false): a locked marker cannot be dragged, which is the affordance")
        end)

        it("the tint follows the ANSWERING seat: red for player1, blue for player2", function()
            -- S35 verifier X3/X8: is_not_nil above passes under ANY tint, so
            -- both a constant red and an INVERTED pair (player2 red, player1
            -- blue) were fully green. On an opponent-routed slot the tint is
            -- the only thing on the table saying whose marker it is, so pin
            -- the mapping, not merely its presence.
            walk(free_def())
            local caster_tint = Phases._pending_position_spell.marker.tint
            State.resolve_decision("cancel")

            Phases._walk_target_slots("player1", "Probe", free_def({ answered_by = "opponent" }), walk_opts())
            local opponent_tint = Phases._pending_position_spell.marker.tint

            assert.is_true(
                caster_tint.r > caster_tint.b,
                "player1 answers on a RED marker: " .. tostring(caster_tint.r)
            )
            assert.is_true(
                opponent_tint.b > opponent_tint.r,
                "player2 answers on a BLUE marker: " .. tostring(opponent_tint.b)
            )
        end)

        it("spawns the marker at the battlefield centre", function()
            walk(free_def())

            local pos = spawned[1] and spawned[1].position
            assert.is_not_nil(pos, "the fallback spawn must name a position")
            assert.are.equal(0, pos[1] or pos.x)
            assert.are.equal(0, pos[3] or pos.z)
        end)

        it("clones the template at the CENTRE, renamed, unlocked -- no fallback double-spawn", function()
            install_template()

            walk(free_def())

            assert.are.equal(1, #cloned, "the template clone is the preferred marker source")
            assert.are.equal(0, #spawned, "the fallback must not ALSO spawn")
            -- D1-QM-1: the clone-path position was unpinned; the template
            -- parks off-table at posX -158.5, so a clone at the template's
            -- own position is an INVISIBLE marker -- the Cancel-less
            -- soft-lock made invisible.
            local pos = cloned[1] and cloned[1].position
            assert.is_not_nil(pos, "the clone params must name a position")
            assert.are.equal(0, pos[1] or pos.x, "cloned at the battlefield centre, not the template's park")
            assert.are.equal(0, pos[3] or pos.z)
            local mk = Phases._pending_position_spell.marker
            assert.are.equal("MALEDICTION_TARGET_MARKER", mk.name, "the clone is renamed too")
            -- D1-L4: the template parks locked; an inherited lock is the
            -- same soft-lock shape.
            assert.is_false(mk.locked, "setLock(false) must run on the clone path")
        end)

        it("a THROWING clone still reaches the BlockSquare fallback (separate pcalls, D1-L3)", function()
            local tguid = Config.GUIDS.deployment_flag_template
            objects[tguid] = _tts_mock.make_object({
                guid = tguid,
                clone = function()
                    error("simulated clone throw")
                end,
            })

            walk(free_def())

            assert.are.equal(1, #spawned, "the fallback is the RECOVERY path; a clone throw must not skip it")
            local mk = Phases._pending_position_spell.marker
            assert.is_not_nil(mk, "the walk must still get a marker")
            assert.are.equal("MALEDICTION_TARGET_MARKER", mk.name)
        end)

        it("a clone that cannot take the reserved NAME is torn down by reference; the fallback replaces it", function()
            -- D1-QM-4: the name is the door key -- a nameless marker is a
            -- live object the door can never match. It must not stay on the
            -- table.
            local tguid = Config.GUIDS.deployment_flag_template
            local bad_clone
            objects[tguid] = _tts_mock.make_object({
                guid = tguid,
                clone = function(params)
                    table.insert(cloned, params)
                    bad_clone = make_marker_obj(tguid, params and params.position, false)
                    bad_clone.setName = function()
                        error("simulated setName fault")
                    end
                    return bad_clone
                end,
            })

            walk(free_def())

            assert.are.equal(1, #spawned, "the fallback must replace the nameless clone")
            assert.are.equal(bad_clone, destroyed_objs[1], "the half-initialised clone is destroyed BY REFERENCE")
            assert.are.equal("MALEDICTION_TARGET_MARKER", Phases._pending_position_spell.marker.name)
        end)

        it("BOTH spawn paths failing says so out loud instead of raising an affordance-less prompt", function()
            -- D1-QM-4: pre-fix, every spawn-failure variant was silent, so a
            -- compelled slot with no marker read as an engine freeze.
            _G.spawnObject = function()
                error("simulated spawn refusal")
            end

            walk(free_def())

            assert.is_not_nil(State.pending_decision, "the decision still raises -- scripting remains the exit")
            assert.is_nil(Phases._pending_position_spell.marker, "no marker could be produced")
            assert.is_true(
                said_anything_about("Could not spawn the target marker"),
                "the failure must be loud; saw: " .. table.concat(said, " | ")
            )
        end)

        it("REGRESSION: an anchored (non-free) position slot still aborts without a prior unit slot", function()
            walk({ target_slots = { { kind = "position", prompt = "Probe -- drag it" } } })

            assert.are.same({ "cancel" }, log)
            assert.is_true(said_anything_about("No unit to drag"), "the anchored refusal must be untouched")
            assert.are.equal(0, #spawned, "the anchored path must never spawn a marker")
        end)
    end)

    -- ============================================================
    -- 1c. F1 (the Stage D fix round's blocker): the clone-guid collision.
    --     Measured TTS behaviour -- a fresh clone's getGUID() reports the
    --     SOURCE's guid until TTS reassigns it frames later -- so a guid
    --     captured at spawn time addresses the TEMPLATE, and a guid-keyed
    --     door never matches the real marker. The holder must carry the
    --     OBJECT REFERENCE; the door must match the reserved NAME.
    -- ============================================================

    describe("the clone-guid collision (F1)", function()
        it("teardown destroys the CLONE by reference -- never the template whose guid it initially reports", function()
            local template, tguid = install_template()

            walk(free_def())

            assert.are.equal(1, #cloned, "fixture: the clone path must be taken")
            local mk = Phases._pending_position_spell.marker
            assert.are.equal(tguid, mk.getGUID(), "fixture honesty: the fresh clone reports the SOURCE guid")

            State.resolve_decision({ destination = { 3, 1, 4 } })

            assert.are.same({ "targets" }, log)
            assert.are.equal(1, #destroyed_objs, "exactly one object destroyed")
            assert.are.equal(mk, destroyed_objs[1], "the CLONE, by identity -- a guid lookup resolves the source")
            assert.are.equal(template, objects[tguid], "the mod's own deploy-zone template must survive")
        end)

        it("the door matches by NAME: a clone whose guid TTS later reassigns still answers the slot", function()
            install_template()

            walk(free_def())

            local mk = Phases._pending_position_spell.marker
            reassign_guid(mk, "reassigned_after_spawn")
            mk.getPosition = function()
                return { x = 4.25, y = 1, z = 6.5 }
            end

            onObjectDrop("Red", mk)

            assert.are.same({ "targets" }, log, "a spawn-time guid key can never match a reassigned marker")
            assert.are.same({ 4.25, 1, 6.5 }, got_answers[1])
            assert.are.same({ mk }, destroyed_objs, "and teardown still finds it, by reference")
        end)

        it("the door strips the TTS ' <digits>' duplicate suffix the way Bridge does", function()
            walk(free_def())

            local mk = Phases._pending_position_spell.marker
            mk.name = "MALEDICTION_TARGET_MARKER 2"
            mk.getPosition = function()
                return { x = 1, y = 1, z = 2 }
            end

            onObjectDrop("Red", mk)

            assert.are.same({ "targets" }, log, "a suffixed duplicate name is still the marker")
            assert.are.same({ 1, 1, 2 }, got_answers[1])
        end)
    end)

    -- ============================================================
    -- 1b. The Mind Harvest slot-2 shape: opponent-routed, mandatory,
    --     fn-skip when answers[1] == "". The asker refusal is relaxed
    --     for free slots ONLY.
    -- ============================================================

    describe("the opponent-routed mandatory free slot (Mind Harvest's shape)", function()
        ---Slot 1: a caster-declinable card_name pick contributing "" on
        ---decline; slot 2: the opponent's compelled deploy point, skipped
        ---outright when slot 1 contributed nothing.
        ---@return table def
        local function mh_shape_def()
            return {
                target_slots = {
                    {
                        kind = "card_name",
                        source = "discard",
                        decline_skips = true,
                        skip_value = "",
                        prompt = "Probe -- take which card?",
                    },
                    {
                        kind = "position",
                        free = true,
                        answered_by = "opponent",
                        mandatory = true,
                        skip = function(answers)
                            return answers[1] == ""
                        end,
                        prompt = "Probe -- opponent: drag the marker to the deploy point",
                    },
                },
            }
        end

        it("routes the position prompt to the OPPONENT's seat, compelled, free", function()
            State.players.player1.discard = { "Unmake" }
            walk(mh_shape_def())
            assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)

            State.resolve_decision({ card_name = "Unmake" })

            assert.are.same({}, log, "the walk must not abort; saw: " .. table.concat(said, " | "))
            assert.is_false(
                said_anything_about("cannot be answered by another seat"),
                "the asker refusal must RELAX for free slots"
            )
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "the opponent answers this slot")
            assert.is_true(State.pending_decision.context.mandatory == true, "no Cancel: the deploy is compelled")
            assert.is_true(State.pending_decision.context.free == true)
            assert.are.equal(objects.marker_1, Phases._pending_position_spell.marker)
        end)

        it("fn-skip: a declined slot 1 skips the deploy slot outright -- no prompt, no marker", function()
            State.players.player1.discard = { "Unmake" }
            walk(mh_shape_def())
            assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)

            -- The card-pick panel's decline is the LITERAL string "decline"
            -- (F3-4: on a decline_skips slot only that exact envelope may
            -- skip; garbage re-raises).
            State.resolve_decision("decline")

            assert.are.same({ "targets" }, log, "decline_skips continues the walk to its end")
            assert.are.same({ "" }, got_answers, "slot 1 contributes its placeholder; slot 2 contributes nothing")
            assert.are.equal(0, #spawned, "a skipped free slot must not spawn a marker")
            assert.is_nil(Phases._action_mode, "no mode pair may be armed by a skipped slot")
        end)

        it("REGRESSION: an anchored position slot still refuses answered_by by name", function()
            State.add_test_unit({ unit_id = "a1", owner = "player1" })
            walk({
                target_slots = {
                    { kind = "unit", filter = "allies", prompt = "Probe -- an ally" },
                    { kind = "position", answered_by = "opponent", prompt = "Probe -- drag it" },
                },
            })
            State.resolve_decision({ target_id = "a1" })

            assert.are.same({ "cancel" }, log)
            assert.is_true(
                said_anything_about("cannot be answered by another seat"),
                "the anchored refusal must survive the relaxation"
            )
        end)
    end)

    -- ============================================================
    -- 2. The marker lifecycle. Destroyed on EVERY exit; the two re-raise
    --    paths respawn it.
    -- ============================================================

    describe("the marker lifecycle", function()
        it("accept destroys the marker and clears the pair", function()
            walk(free_def())

            State.resolve_decision({ destination = { 3, 1, 4 } })

            assert.are.same({ "targets" }, log)
            assert.are.same({ 3, 1, 4 }, got_answers[1])
            assert.are.same({ "marker_1" }, destroyed, "the drag is an ANSWER: nothing after accept owns the marker")
            assert.is_nil(objects.marker_1, "really gone, not just recorded")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("a plain decline destroys the marker and cancels the walk", function()
            walk(free_def())

            State.resolve_decision("cancel")

            assert.are.same({ "cancel" }, log)
            assert.are.same({ "marker_1" }, destroyed)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("a compelled decline re-raises with a FRESH marker, bounded; the give-up FORFEITS to the centre", function()
            walk(free_def({ mandatory = true }))

            State.resolve_decision("cancel")
            assert.is_not_nil(State.pending_decision, "a compelled decline must re-raise")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal(objects.marker_2, Phases._pending_position_spell.marker, "the re-raise respawns")

            State.resolve_decision("cancel")
            State.resolve_decision("cancel")
            State.resolve_decision("cancel")

            -- MH-1 (ruled): abort(nil) here handed the compelled seat a
            -- stall-veto over the whole cast. The give-up now COMMITS the
            -- default destination -- the staller loses placement choice.
            assert.are.same({ "targets" }, log, "the give-up must ACCEPT, not annul the cast")
            assert.are.same({ 0, 1, 0 }, got_answers[1], "at the forfeit default: the battlefield centre")
            assert.is_true(said_anything_about("still declined after"), "the bounded give-up must still speak")
            assert.is_true(said_anything_about("forfeiting the placement"), "and say what happens instead of a lie")
            assert.is_true(said_anything_about("gave up placement"), "one loud line names the forfeit")
            assert.are.equal(4, #spawned, "one spawn per raise: the initial one plus three bounded re-raises")
            assert.are.same({ "marker_1", "marker_2", "marker_3", "marker_4" }, destroyed, "every marker torn down")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("a position_filter THROW destroys the marker and aborts with its own message", function()
            walk(free_def({
                position_filter = function()
                    error("author typo")
                end,
            }))

            State.resolve_decision({ destination = { 1, 1, 1 } })

            assert.are.same({ "cancel" }, log)
            assert.is_true(said_anything_about("Could not validate the destination for Probe"))
            assert.are.same({ "marker_1" }, destroyed)
            assert.is_nil(Phases._action_mode)
        end)

        it("a refused destination destroys the marker, re-raises with a fresh one, then accepts", function()
            walk(free_def({
                position_filter = function(dest)
                    if (dest[1] or dest.x) > 5 then
                        return false, "Probe: too far out"
                    end
                    return true
                end,
            }))

            State.resolve_decision({ destination = { 9, 1, 0 } })

            assert.is_true(said_anything_about("Probe: too far out"), "the filter's own amber line must print")
            assert.is_not_nil(State.pending_decision, "a refused destination re-raises the slot")
            assert.are.equal(objects.marker_2, Phases._pending_position_spell.marker)

            State.resolve_decision({ destination = { 2, 1, 0 } })

            assert.are.same({ "targets" }, log)
            assert.are.same({ 2, 1, 0 }, got_answers[1])
            assert.are.same({ "marker_1", "marker_2" }, destroyed)
        end)

        it("a REFUSED RENDER destroys the marker, clears the pair and reaches on_refused", function()
            -- Fail the render of exactly this decision type, the way the
            -- CLR/NRE class does in TTS: State.set_pending_decision pcalls
            -- this hook, and a throw clears the slot and fires the decision's
            -- own on_refused.
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_position" then
                    error("simulated render fault")
                end
            end

            walk(free_def())

            assert.are.same({ "refused" }, log)
            assert.are.same({ "marker_1" }, destroyed, "a refused render must not leak the marker")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("prior_mode: the accept exit RESTORES the pre-walk mode, never nils it (D1-L2)", function()
            -- S34 fix [10]: every test that walks with _action_mode nil makes
            -- "restore" and "nil" indistinguishable -- the S27 class of
            -- revertable-with-green fix. The sentinel is what makes hard-nil
            -- observable.
            Phases._action_mode = "sentinel_prior_mode"

            walk(free_def())
            assert.are.equal("spell_pick_position", Phases._action_mode, "the pick mode must be armed meanwhile")

            State.resolve_decision({ destination = { 3, 1, 4 } })

            assert.are.same({ "targets" }, log)
            assert.are.equal("sentinel_prior_mode", Phases._action_mode, "restore, don't nil (S34 fix [10])")
        end)

        it("prior_mode: the refused-render exit restores it too (D1-L2)", function()
            Phases._action_mode = "sentinel_prior_mode"
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_position" then
                    error("simulated render fault")
                end
            end

            walk(free_def())

            assert.are.same({ "refused" }, log)
            assert.are.equal("sentinel_prior_mode", Phases._action_mode, "restore, don't nil (S34 fix [10])")
        end)
    end)

    -- ============================================================
    -- 3. The default battlefield-bounds clause. BEFORE the card's own
    --    position_filter, amber line, bounded re-raise.
    -- ============================================================

    describe("the battlefield-bounds clause", function()
        it("refuses an off-table point with an amber line BEFORE the card's filter, and re-raises", function()
            local filter_calls = 0
            walk(free_def({
                position_filter = function()
                    filter_calls = filter_calls + 1
                    return true
                end,
            }))

            State.resolve_decision({ destination = { 20, 1, 0 } })

            assert.is_true(said_anything_about("not on the battlefield"), "the bounds refusal must speak")
            assert.are.equal(0, filter_calls, "table physics belongs to the engine: the card's filter never ran")
            assert.is_not_nil(State.pending_decision, "the slot re-raises")
            assert.are.equal(objects.marker_2, Phases._pending_position_spell.marker)

            State.resolve_decision({ destination = { 2, 1, 0 } })

            assert.are.equal(1, filter_calls, "an on-table point reaches the card's filter")
            assert.are.same({ "targets" }, log)
        end)

        it("honours the placement auto-correct tolerance at the rim", function()
            walk(free_def())
            State.resolve_decision({ destination = { 15.4, 1, 0 } })
            assert.are.same({ "targets" }, log, "max_x + tolerance - 0.1 must be accepted")

            log, got_answers = {}, nil
            walk(free_def())
            State.resolve_decision({ destination = { 15.6, 1, 0 } })
            assert.are.same({}, log, "max_x + tolerance + 0.1 must be refused")
            assert.is_true(said_anything_about("not on the battlefield"))
            assert.is_not_nil(State.pending_decision)
            State.resolve_decision("cancel")
        end)

        it("reads NAMED-key destinations too: {x=,z=} is bounded the same as {[1],[3]}", function()
            -- S35 verifier X7: the clause reads `tonumber(dest.x or dest[1])`,
            -- but every bounds spec passed the ARRAY form, so dropping the
            -- named-key half was fully green -- and a named-key point would
            -- then read as nil, i.e. "off-table by definition", refusing a
            -- perfectly legal destination. TTS's own getPosition() returns the
            -- named shape, so this is the form the physical door produces.
            walk(free_def())
            State.resolve_decision({ destination = { x = 2, y = 1, z = 2 } })
            assert.are.same({ "targets" }, log, "an on-table NAMED-key point must be accepted")
            assert.are.same({ { x = 2, y = 1, z = 2 } }, got_answers)

            log, got_answers = {}, nil
            walk(free_def())
            State.resolve_decision({ destination = { x = 40, y = 1, z = 0 } })
            assert.are.same({}, log, "and an off-table one still refused")
            assert.is_true(said_anything_about("not on the battlefield"))
            State.resolve_decision("cancel")
        end)

        it("a malformed destination (not a table) is refused as off-table, not a crash", function()
            walk(free_def())

            State.resolve_decision({ destination = true })

            assert.is_true(said_anything_about("not on the battlefield"))
            assert.is_not_nil(State.pending_decision, "the slot must re-raise, not freeze")
            State.resolve_decision("cancel")
        end)
    end)

    -- ============================================================
    -- 4. The door. The marker's own drop answers the slot through the
    --    REAL onObjectDrop; nothing else can.
    -- ============================================================

    describe("the drop door", function()
        it("dropping the MARKER resolves the slot with the drop point", function()
            walk(free_def())
            local mk = Phases._pending_position_spell.marker
            assert.is_not_nil(mk, "fixture: the marker must be live")
            mk.getPosition = function()
                return { x = 4.25, y = 1, z = 6.5 }
            end

            onObjectDrop("Red", mk)

            assert.are.same({ "targets" }, log, "the walk must finish off the drop")
            assert.are.same(
                { 4.25, 1, 6.5 },
                got_answers[1],
                "the destination is the {x, y, z} ARRAY the door builds from getPosition()"
            )
            assert.are.same({ "marker_1" }, destroyed)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("a stray standee snaps back and does NOT answer the free slot", function()
            walk(free_def())
            State.add_test_unit({ unit_id = "b1", owner = "player1", guid = "guid_b1", position = { 5, 1, 5 } })
            local moves = {}
            local standee = _tts_mock.make_object({
                guid = "guid_b1",
                type = "Generic",
                getPosition = function()
                    return { x = 7, y = 1, z = 7 }
                end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
            })

            onObjectDrop("Red", standee)

            assert.are.same({}, log, "no walk terminal may run off a stray drag")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("spell_pick_position", Phases._action_mode, "the mode must stay armed")
            assert.are.equal(1, #moves, "the stray must be snapped back")
            assert.are.equal(State.units.b1.position, moves[1], "to its own logical position")
        end)

        it("a registry-backed non-unit, non-marker object cannot answer a live free pick (D1-L1)", function()
            -- The door-key kill test: degrading the name key to a presence
            -- check let ANY non-unit object dropped during a live pick
            -- resolve the compelled slot with its own position.
            walk(free_def())
            local intruder = _tts_mock.make_object({
                guid = "intruder_1",
                type = "BlockSquare",
                getName = function()
                    return "Loyal Screen"
                end,
                getPosition = function()
                    return { x = 9, y = 1, z = 9 }
                end,
            })
            objects.intruder_1 = intruder

            onObjectDrop("Red", intruder)

            assert.are.same({}, log, "no walk terminal may run off an intruder drop")
            assert.is_not_nil(State.pending_decision, "the decision must survive")
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("spell_pick_position", Phases._action_mode, "the mode stays armed")
            assert.are.same({}, destroyed, "nothing may be destroyed")
        end)

        it("the ACTIVE unit's standee, nicknamed like the marker, still cannot answer the slot", function()
            -- The door's third key: `not Bridge.find_unit_by_guid(guid)`.
            -- Measured in the fix round's mutation pass, and it took two
            -- goes to build a test that could kill it, which is the finding:
            -- for MOST standees the clause is unreachable, because
            -- _enforce_placement_lock consumes any registered unit that is
            -- not the active unit / granted ally / position anchor before
            -- onObjectDrop ever reaches this door. The ACTIVE unit is the
            -- one that gets through (main.lua's `act.unit_id == uid`
            -- permit) -- and the caster always HAS one, since a cast happens
            -- inside an activation. So: rename the caster's own standee to
            -- the reserved name, drop it during the live pick, and the name
            -- key alone would resolve the compelled slot with wherever the
            -- caster happened to put their unit. It must fall through to the
            -- anchored branch and snap home like any stray instead.
            walk(free_def())
            State.add_test_unit({ unit_id = "b1", owner = "player1", guid = "guid_b1", position = { 5, 1, 5 } })
            -- Seeded directly: begin_activation would raise its own decision
            -- over the live pick. The activation is the precondition under
            -- test, not the thing under test.
            State.current_activation = { unit_id = "b1" }
            local moves = {}
            local impostor = _tts_mock.make_object({
                guid = "guid_b1",
                type = "Generic",
                getName = function()
                    return "MALEDICTION_TARGET_MARKER"
                end,
                getPosition = function()
                    return { x = 7, y = 1, z = 7 }
                end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
            })

            onObjectDrop("Red", impostor)

            assert.are.same({}, log, "a renamed standee must not answer the free slot")
            assert.is_not_nil(State.pending_decision, "the decision must survive")
            assert.are.equal("spell_pick_position", Phases._action_mode, "the mode stays armed")
            assert.are.same({}, destroyed, "nothing may be destroyed")
            assert.are.equal(1, #moves, "it is a standee, so the anchored branch snaps it back")
            assert.are.equal(State.units.b1.position, moves[1], "to its own logical position")
        end)

        it("a LEAKED pair's marker drop resolves nothing (no live position decision)", function()
            -- The pair can outlive its decision (a depth-cap give-up, a
            -- mid-walk displacement). The door requires mode AND type AND
            -- the marker name, so a leaked marker's drop self-disarms.
            local mk = make_marker_obj("marker_9", nil, true)
            mk.name = "MALEDICTION_TARGET_MARKER"
            Phases._action_mode = "spell_pick_position"
            Phases._pending_position_spell = { marker = mk }
            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }

            onObjectDrop("Red", mk)

            assert.is_nil(resolved, "a leaked marker must not consume an unrelated decision")
            assert.is_not_nil(State.pending_decision, "the unrelated prompt must survive")
            assert.are.same({}, destroyed, "the door does not own teardown; the onLoad sweep does")
        end)

        it("a leaked pair with NO decision pending: the marker drop does nothing at all", function()
            -- D1-QM-3 (adjudicated): this pins the DISPATCHER's own
            -- `if not d then return end` gate, not the door key -- the drop
            -- returns before _handle_action_unit_drop is ever called. Kept
            -- as the cheapest pin that a decision-less drop is inert.
            local mk = make_marker_obj("marker_9", nil, true)
            mk.name = "MALEDICTION_TARGET_MARKER"
            Phases._action_mode = "spell_pick_position"
            Phases._pending_position_spell = { marker = mk }
            State.pending_decision = nil

            onObjectDrop("Red", mk)

            assert.are.same({}, log)
            assert.are.same({}, destroyed)
        end)
    end)

    -- ============================================================
    -- 4b. The seat gate (fix round F2). D1 created the engine's first
    --     drag-answered decision ROUTED to the other seat, and the drag is
    --     a compelled slot's ONLY affordance -- so in online play the door
    --     must enforce the routing the way every HUD click channel does,
    --     mirroring _prompt_owner_ok's fall-open arms exactly.
    -- ============================================================

    describe("the marker door's seat gate (F2)", function()
        ---Replace the mock Player (every colour unseated) with one where
        ---every colour is SEATED -- the online two-humans table.
        local function install_seated_players()
            _G.Player = setmetatable({
                getPlayers = function()
                    return {}
                end,
                getAvailableColors = function()
                    return { "White", "Red", "Blue" }
                end,
                getSpectators = function()
                    return {}
                end,
            }, {
                __index = function(_, color)
                    return {
                        color = color,
                        steam_name = "Test_" .. color,
                        seated = true,
                        broadcast = function() end,
                        print = function() end,
                    }
                end,
            })
        end

        it("online: a wrong-seat drop is IGNORED -- snapped home, one amber line, decision intact", function()
            install_seated_players()
            State.hot_seat = false

            walk(free_def()) -- player_key = player1 -> Red owns the answer
            local mk = Phases._pending_position_spell.marker
            local moves = {}
            mk.setPositionSmooth = function(p)
                table.insert(moves, p)
            end
            mk.getPosition = function()
                return { x = 3, y = 1, z = 3 }
            end

            onObjectDrop("Blue", mk)

            assert.are.same({}, log, "a wrong-seat drag must not answer the slot")
            assert.is_not_nil(State.pending_decision, "the decision survives")
            assert.are.equal("spell_pick_position", Phases._action_mode, "the mode stays armed")
            assert.are.same({}, destroyed, "nothing torn down")
            assert.are.equal(1, #moves, "the marker snaps back to the centre")
            assert.are.same({ 0, 1, 0 }, moves[1])
            assert.is_true(said_anything_about("Red"), "the amber line names the seat owed the answer")

            onObjectDrop("Red", mk)

            assert.are.same({ "targets" }, log, "the RIGHT seat still answers")
            assert.are.same({ 3, 1, 3 }, got_answers[1])
        end)

        it("hot-seat: any colour answers -- the fall-open regression", function()
            install_seated_players()
            -- State.init() forces hot_seat = true; a seat gate here would
            -- break the single-human table (_prompt_owner_ok's first arm).

            walk(free_def())
            local mk = Phases._pending_position_spell.marker

            onObjectDrop("Blue", mk)

            assert.are.same({ "targets" }, log, "hot-seat play must fall open")
        end)

        it("online with the owner's colour UNSEATED: falls open (the _prompt_owner_ok mirror)", function()
            -- The default mock Player answers seated = false for every
            -- colour -- the bot-opponent / disconnect shape. Tightening this
            -- arm deadlocks the prompt for everyone; disclosure, not
            -- enforcement, is what the fall-open owes (S31 ruling).
            State.hot_seat = false

            walk(free_def())
            local mk = Phases._pending_position_spell.marker

            onObjectDrop("Blue", mk)

            assert.are.same({ "targets" }, log, "an unattributable owner must not strand the decision")
        end)
    end)

    -- ============================================================
    -- 5. The scripted path. An auto-resolver answering { destination }
    --    resolves the walk headless with ZERO spawn calls (the D1
    --    contract's pin) -- and therefore zero teardowns too.
    -- ============================================================

    describe("the scripted path", function()
        it("resolves { destination } with zero spawn calls and zero clones", function()
            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_slot_position" then
                    return { destination = { 3, 1, 4 } }
                end
            end

            walk(free_def())

            assert.are.same({ "targets" }, log)
            assert.are.same({ 3, 1, 4 }, got_answers[1])
            assert.are.equal(0, #spawned, "a scripted resolve must spawn nothing")
            assert.are.equal(0, #cloned)
            assert.are.same({}, destroyed)
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)
    end)

    -- ============================================================
    -- 6. The renderer. context.free swaps the drag instruction: there is
    --    no anchor unit to name, the marker is the thing to drag.
    -- ============================================================

    describe("the renderer", function()
        it("context.free renders 'drag the target marker to the destination'", function()
            UI_Decision.show({
                type = "action_select_spell_slot_position",
                player_key = "player1",
                context = { card_name = "Probe", prompt = "Probe", free = true },
            })

            local text = last_attr("enginePromptText", "text")
            assert.is_not_nil(text, "nothing was painted")
            assert.truthy(
                text:find("drag the target marker to the destination", 1, true),
                "the free instruction must name the marker: " .. text
            )
            assert.is_nil(text:find("the unit", 1, true), "no anchor fallback may leak into a free prompt: " .. text)
        end)

        it("a compelled free slot paints no Cancel", function()
            UI_Decision.show({
                type = "action_select_spell_slot_position",
                player_key = "player2",
                context = { card_name = "Probe", prompt = "Probe", free = true, mandatory = true },
            })

            assert.are.equal("false", last_attr("enginePromptBtn1", "active"), "a compelled slot may not be declined")
        end)
    end)

    -- ============================================================
    -- 7. The onLoad sweep. Leaked-marker insurance: a reload kills the
    --    pending decision (never serialized), so any surviving marker is
    --    an orphan by construction.
    -- ============================================================

    describe("the onLoad sweep", function()
        it("destroys every object named MALEDICTION_TARGET_MARKER and nothing else", function()
            local stale = _tts_mock.make_object({
                guid = "stale_marker",
                getName = function()
                    return "MALEDICTION_TARGET_MARKER"
                end,
            })
            local innocent = _tts_mock.make_object({
                guid = "innocent_1",
                getName = function()
                    return "Loyal Screen"
                end,
            })
            _G.getAllObjects = function()
                return { stale, innocent }
            end

            onLoad("")

            local hit = {}
            for _, g in ipairs(destroyed) do
                hit[g] = true
            end
            assert.is_true(hit.stale_marker == true, "the stale marker must be swept on load")
            assert.is_nil(hit.innocent_1, "the sweep must key on the marker NAME only")
        end)
    end)

    -- ============================================================
    -- 8. MH-1 (the fix round's ruled major): the SHIPPED Mind Harvest def
    --    driven through the real cast door. The compelled opponent slot's
    --    bounded give-up must FORFEIT to the default destination, not
    --    abort -- pre-fix, four declines annulled the whole cast at zero
    --    cost AFTER the announced hand-browse was consumed.
    -- ============================================================

    describe("the compelled give-up forfeits (MH-1, shipped Mind Harvest def)", function()
        before_each(function()
            State.initiative = "player1"
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.players.player1.echo = 30
            State.players.player2.echo = 30
            -- A fixture unit card with a known echo cost (CARD_DB is
            -- snapshot/restored by _tts_mock).
            CARD_DB["D1Fix Steal Unit"] = { card_type = "unit", rank = "basic", echo_cost = 5, skills = {} }
            local caster = State.add_test_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
            Actions.begin_activation(caster)
            -- S321 (owner ruling 2026-12-26): Mind Harvest deploys by the normal deploy rules, so the deploying
            -- seat (player2) needs a zone for any point to be legal in round 1.
            State.round = 1
            State.deployment_zone = { player1 = 4, player2 = 1 }
        end)

        it("opponent decline-spam reaches the give-up: the steal DEPLOYS at the centre, cast not annulled", function()
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "D1Fix Steal Unit" }

            Phases._action_spell("player1", "Mind Harvest", nil)

            assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
            State.resolve_decision({ card_name = "D1Fix Steal Unit" })

            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "the OPPONENT must deploy it")

            -- The stall: the initial raise plus three bounded re-raises,
            -- each declined -- four refused answers reach the cap.
            State.resolve_decision("cancel")
            State.resolve_decision("cancel")
            State.resolve_decision("cancel")
            State.resolve_decision("cancel")

            local found = nil
            for _, u in pairs(State.units) do
                if u.card_name == "D1Fix Steal Unit" then
                    found = u
                end
            end
            assert.is_not_nil(found, "the steal must still deploy -- the staller cannot veto the cast")
            -- S321: the centre is no deploy point under the normal deploy rules: the legal point nearest it
            local fx, _, fz = Movement.xyz(found.position)
            assert.is_true(
                fx > 8 and fz > 8,
                "at the forfeit default: a legal deploy point: in player2's zone (corner 15, 15)"
            )
            assert.are.equal("player2", found.owner, "under the opponent's control, as printed")
            assert.are.same({}, State.players.player2.hand, "the card left the opponent's hand")
            assert.are.equal(33, State.players.player1.echo, "30 - 2 (spell) + 5 (unit): charged AND resolved")
            assert.is_true(said_anything_about("gave up placement"), "the forfeit must be loud")
            local in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Mind Harvest" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard, "the cast resolved -- Mind Harvest reached the caster's discard")
        end)

        it("opponent OFF-BATTLEFIELD spam reaches the same give-up (the bounds arm)", function()
            -- MH-1 completeness: the decline arm was not the only give-up
            -- terminal. Dropping the marker in the void is exactly as cheap
            -- as declining -- and on a compelled slot it is the SHAPE the
            -- HUD leaves open, since a mandatory prompt paints no Cancel and
            -- the drag is the only affordance. If the bounds terminal still
            -- aborted, the stall-veto would simply move channels.
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "D1Fix Steal Unit" }

            Phases._action_spell("player1", "Mind Harvest", nil)
            State.resolve_decision({ card_name = "D1Fix Steal Unit" })

            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "the OPPONENT must deploy it")

            -- Four answers, every one of them off the table: the engine's own
            -- bounds clause refuses each, and the fourth exhausts the shared
            -- cap the decline arm meets.
            for _ = 1, 4 do
                State.resolve_decision({ destination = { 99, 1, 99 } })
            end

            assert.is_true(said_anything_about("not on the battlefield"), "each answer was refused by bounds")
            local found = nil
            for _, u in pairs(State.units) do
                if u.card_name == "D1Fix Steal Unit" then
                    found = u
                end
            end
            assert.is_not_nil(found, "the steal must still deploy -- off-table spam is not a veto either")
            -- S321: the legal deploy point nearest the centre (the centre is not one), NOT the point refused
            local fx, _, fz = Movement.xyz(found.position)
            assert.is_true(
                fx > 8 and fz > 8,
                "at the forfeit default, NOT the point that was refused: in player2's zone (corner 15, 15)"
            )
            assert.are.equal("player2", found.owner, "under the opponent's control, as printed")
            assert.are.same({}, State.players.player2.hand, "the card left the opponent's hand")
            assert.are.equal(33, State.players.player1.echo, "30 - 2 (spell) + 5 (unit): charged AND resolved")
            assert.is_true(said_anything_about("still refused after"), "the bounded give-up must still speak")
            assert.is_true(said_anything_about("gave up placement"), "one loud line names the forfeit")
            local in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Mind Harvest" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard, "the cast resolved -- Mind Harvest reached the caster's discard")
        end)
    end)

    -- ============================================================
    -- 8b. MH-1 completeness at the WALK level. The free branch has THREE
    --     give-up terminals -- decline, bounds refusal, position_filter
    --     refusal -- and a compelled slot must forfeit on all three or the
    --     stall-veto just moves to whichever one still aborts.
    --
    --     ⚠️ The filter arm is driven SYNTHETICALLY on purpose: no shipped
    --     free position slot authors a position_filter today (Mind Harvest,
    --     Dimension Breach and Cataclysmic Blast all leave the point to the
    --     engine's bounds clause), so there is no shipped def that can reach
    --     it. Synthetic is the only honest driver here, not a shortcut.
    -- ============================================================

    describe("the compelled give-up forfeits on every terminal (MH-1)", function()
        it("the BOUNDS arm forfeits to the centre instead of aborting", function()
            walk(free_def({ mandatory = true }))

            for _ = 1, 4 do
                State.resolve_decision({ destination = { 99, 1, 99 } })
            end

            assert.are.same({ "targets" }, log, "the give-up must ACCEPT, not annul the cast")
            assert.are.same({ 0, 1, 0 }, got_answers[1], "at the forfeit default: the battlefield centre")
            assert.is_true(said_anything_about("not on the battlefield"))
            assert.is_true(said_anything_about("still refused after"), "the bounded give-up must still speak")
            assert.is_true(said_anything_about("forfeiting the placement"), "and not claim a cancel that will not come")
            assert.is_true(said_anything_about("gave up placement"), "one loud line names the forfeit")
            assert.are.same({ "marker_1", "marker_2", "marker_3", "marker_4" }, destroyed, "every marker torn down")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("the POSITION_FILTER arm forfeits to the centre instead of aborting", function()
            local filter_calls = 0
            walk(free_def({
                mandatory = true,
                position_filter = function(dest)
                    -- S321: the forfeit now asks the filter for a legal point near the centre (none here, so it
                    -- commits the centre anyway); only the four answers at (2.5, 2.5) are counted.
                    if dest and dest[1] == 2.5 and dest[3] == 2.5 then
                        filter_calls = filter_calls + 1
                    end
                    return false, "Probe: never legal"
                end,
            }))

            for _ = 1, 4 do
                State.resolve_decision({ destination = { 2.5, 1, 2.5 } })
            end

            assert.are.equal(4, filter_calls, "fixture: every answer was on-table and reached the card's filter")
            assert.are.same({ "targets" }, log, "the give-up must ACCEPT, not annul the cast")
            -- The forfeit commits {0,1,0} when the filter takes no point at
            -- all (S321: it looks for the legal point nearest the centre
            -- first): the default is the engine's answer to a seat that will
            -- not answer, and re-refusing it would restore the veto this fix
            -- closes.
            assert.are.same({ 0, 1, 0 }, got_answers[1], "at the forfeit default, filter or no filter")
            assert.is_true(said_anything_about("Probe: never legal"), "the filter's own amber line must print")
            assert.is_true(said_anything_about("still refused after"), "the bounded give-up must still speak")
            assert.is_true(said_anything_about("gave up placement"), "one loud line names the forfeit")
            assert.are.same({ "marker_1", "marker_2", "marker_3", "marker_4" }, destroyed, "every marker torn down")
            assert.is_nil(Phases._action_mode)
            assert.is_nil(Phases._pending_position_spell)
        end)

        it("REGRESSION: a NON-compelled slot still aborts on each of the two refusal terminals", function()
            -- The forfeit is guarded on `compelled` exactly as the decline
            -- arm is: an ordinary free slot that keeps being answered off
            -- the table still cancels the cast, and must not silently deploy
            -- anything at the centre.
            walk(free_def())
            for _ = 1, 4 do
                State.resolve_decision({ destination = { 99, 1, 99 } })
            end
            assert.are.same({ "cancel" }, log, "an optional free slot still aborts on bounds give-up")
            assert.is_nil(got_answers, "nothing may be accepted on the caster's own behalf")

            log, got_answers, destroyed = {}, nil, {}
            walk(free_def({
                position_filter = function()
                    return false, "Probe: never legal"
                end,
            }))
            for _ = 1, 4 do
                State.resolve_decision({ destination = { 2, 1, 2 } })
            end
            assert.are.same({ "cancel" }, log, "and on the position_filter give-up")
            assert.is_nil(got_answers)
            assert.is_false(said_anything_about("gave up placement"), "no forfeit line on a non-compelled slot")
        end)
    end)
end)
