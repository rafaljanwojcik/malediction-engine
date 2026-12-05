-- S180: names amended only -- the drag machinery was generalised to Dimension Breach and Mind Harvest
-- (Spells._reinforcement_drag/_handoff -> _unit_drag/_unit_handoff, reinforcement_drag -> unit_drag, the tag
-- ';reinforce:pending' -> ';deploy:pending', still swept). Behaviour asserted here is unchanged.
-- S179 (owner request): Answer the Call is answered by dragging THE NEW UNIT'S
-- OWN STANDEE out of the caster's model tray, not the engaged ally's.
--
-- Driven the way a seat drives it: the real cast door (Phases._action_spell),
-- the card and ally slots answered through State.resolve_decision, the
-- position slot answered by dropping an object on the real onObjectDrop.
--
-- What is pinned:
--   A. the door accepts the chosen card's idle standee of the caster's tray
--      and nothing else (wrong card, the ally, an enemy, the other seat's
--      tray, a standee bound to a unit, the wrong seat dropping);
--   B. an accepted drop: the resolver claims EXACTLY that standee (even with a
--      parked duplicate in the tray) and the unit stands where it was dropped;
--   C. every other exit (refused drop, cancel, throw, refused render, a cast
--      that fails after the accept, a reload) puts the standee back in its
--      tray slot, hides the ring and restores the mode and holder;
--   D. the green ring: the deployment colour, width and radius (the ally's
--      own base, varied), in round 1 and later;
--   E. the fallback to the target marker when no idle standee exists;
--   F. a bot / scripted seat: none of it -- the old anchored answer exactly;
--   G. nothing new reaches the agent snapshot.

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
require("effects.legacies")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local GREEN = { 0.4, 1, 0.4, 0.5 }

-- S180 fix round (Q-A): every case below runs TWICE -- with the mock's
-- setPositionSmooth taking effect at once ("instant"), and TTS-like
-- ("delayed"): the call starts a glide, isSmoothMoving() answers true, and the
-- object only arrives when the spec runs `frames()` (a player's grab -- drop()
-- -- cancels the glide; an engine setPosition does NOT, the worst case).
for _, GLIDE in ipairs({ "instant", "delayed" }) do
    describe("S179 Answer the Call: drag the new unit's own standee [" .. GLIDE .. " glide]", function()
        local said, ui_calls, world, by_guid, lines_log

        local function said_anything_about(needle)
            for _, msg in ipairs(said) do
                if type(msg) == "string" and msg:find(needle, 1, true) then
                    return true
                end
            end
            return false
        end

        local function last_attr(id, attr)
            for i = #ui_calls, 1, -1 do
                local c = ui_calls[i]
                if c.id == id and c.attr == attr then
                    return c.val
                end
            end
            return nil
        end

        ---A table object the mock world lists. `rec` keeps where the engine put it.
        ---@return table obj, table rec
        local function place(guid, name, pos, notes, otype)
            local rec = { pos = { pos[1], pos[2], pos[3] }, notes = notes, moves = {}, smooth = {}, rot = {} }
            local function xyz(p)
                return { p.x or p[1], p.y or p[2], p.z or p[3] }
            end
            local o = _tts_mock.make_object({
                guid = guid,
                type = otype or "Generic",
                getName = function()
                    return name
                end,
                getGMNotes = function()
                    return rec.notes or ""
                end,
                setGMNotes = function(n)
                    rec.notes = n
                end,
                getPosition = function()
                    return { x = rec.pos[1], y = rec.pos[2], z = rec.pos[3] }
                end,
                setPosition = function(p)
                    table.insert(rec.moves, xyz(p))
                    rec.pos = xyz(p)
                end,
                setPositionSmooth = function(p)
                    table.insert(rec.smooth, xyz(p))
                    if GLIDE == "delayed" then
                        rec.gliding = xyz(p)
                    else
                        rec.pos = xyz(p)
                    end
                end,
                setRotation = function(r)
                    table.insert(rec.rot, r)
                end,
                setLock = function() end,
                isSmoothMoving = function()
                    return rec.gliding ~= nil
                end,
            })
            o._rec = rec
            table.insert(world, o)
            by_guid[guid] = o
            return o, rec
        end

        local function origin_note(x, y, z)
            return string.format("origin:%.3f,%.3f,%.3f", x, y, z)
        end

        ---Let the frames pass: every glide in flight arrives, then the Wait
        ---registrations re-check (the returning mark, a deferred claim).
        local function frames()
            for _, o in ipairs(world) do
                local r = o._rec
                if r and r.gliding then
                    r.pos = r.gliding
                    r.gliding = nil
                end
            end
            _tts_mock.wait_settle()
        end

        local function make_unit(opts)
            local uid = State.add_test_unit(opts or {})
            EffectRegistry.register_unit_skills(uid)
            return uid
        end

        local function activate_unit(unit_id)
            local unit = State.units[unit_id]
            State.activation_order = {
                last_player = (unit.owner == "player1") and "player2" or "player1",
                player1_done = false,
                player2_done = false,
            }
            Actions.begin_activation(unit_id)
        end

        local function deployed_revenant()
            for _, u in pairs(State.units) do
                if u.card_name == "Armored Revenant" then
                    return u
                end
            end
            return nil
        end

        ---The green reinforcement rings in the last vector-line push, as
        ---{ cx, cz, r, thickness }.
        local function green_rings()
            local out = {}
            local lines = lines_log[#lines_log] or {}
            for _, ln in ipairs(lines) do
                local c = ln.color
                if
                    type(c) == "table"
                    and c[1] == GREEN[1]
                    and c[2] == GREEN[2]
                    and c[3] == GREEN[3]
                    and c[4] == GREEN[4]
                then
                    local pts = ln.points
                    local n = #pts
                    local cx, cz = 0, 0
                    for i = 1, n - 1 do
                        cx = cx + pts[i][1]
                        cz = cz + pts[i][3]
                    end
                    cx, cz = cx / (n - 1), cz / (n - 1)
                    local dx, dz = pts[1][1] - cx, pts[1][3] - cz
                    table.insert(out, { cx = cx, cz = cz, r = math.sqrt(dx * dx + dz * dz), thickness = ln.thickness })
                end
            end
            return out
        end

        local ally, ally_obj, rev1, rev1_rec, rev2_rec

        before_each(function()
            State.init()
            State.current_phase = "action"
            State.round = 1
            State.players.player1.echo = 30
            State.players.player2.echo = 30
            Events.reset()
            EffectRegistry.reset()
            Engagement.reset()
            Combat.reset()
            Actions.reset()
            Spells.reset()
            SpellsSwift.reset()
            Terrain.reset()
            Placement.reset()
            State.placement.stage = "done"
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
            said, ui_calls, world, by_guid, lines_log = {}, {}, {}, {}, {}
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
            _G.getAllObjects = function()
                return world
            end
            _G.getObjectFromGUID = function(g)
                return by_guid[g]
            end
            _G.Global.setVectorLines = function(lines)
                table.insert(lines_log, lines)
            end
            Bridge.show_spell_target_buttons = function() end
            Bridge.clear_unit_buttons = function() end
            Bridge.take_card_to_deployed_area = function(_, _, _, cb)
                cb(false)
            end
            Bridge._base_radius_cache = {}
            Bridge._reinforcement_ring = nil
            Bridge.STANDEE_CLAIM_FLIGHT_S = 1.0

            -- The board: the caster activated at the origin, an ENGAGED ally at
            -- {10,1,0} with a real standee, the enemy it is engaged with.
            local caster = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(caster)
            ally = make_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 }, guid = "ally_g" })
            ally_obj = place("ally_g", "Test Unit", { 10, 1, 0 })
            make_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 }, guid = "enemy_g" })
            place("enemy_g", "Test Unit", { 10.5, 1, 0 })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(ally), "precondition: the ally is engaged")

            -- player1's tray: two Armored Revenants (parked), a Crossbowman.
            rev1, rev1_rec = place("rev_1", "Armored Revenant", { 16.5, 1.1, -17 }, origin_note(16.5, 1.1, -17))
            local _
            _, rev2_rec = place("rev_2", "Armored Revenant 2", { 19, 1.1, -17 }, origin_note(19, 1.1, -17))
            place("xbow_1", "Citadel Crossbowman", { 21.5, 1.1, -17 }, origin_note(21.5, 1.1, -17))
            -- player2's tray holds a Revenant too.
            place("rev_p2", "Armored Revenant", { -16.5, 1.1, 17 }, origin_note(-16.5, 1.1, 17))
        end)

        after_each(function()
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
            Spells._unit_drag = nil
            Spells._unit_handoff = nil
        end)

        local function walk_to_position()
            State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
            Phases._action_spell("player1", "Answer the Call", nil)
            State.resolve_decision({ card_name = "Armored Revenant" })
            State.resolve_decision({ target_id = ally })
            assert.is_not_nil(State.pending_decision)
            assert.are.equal(
                "action_select_spell_slot_position",
                State.pending_decision.type,
                "walk: " .. table.concat(said, " | ")
            )
        end

        -- The accept point used throughout, (7.8, 1, 0): the ally stands at
        -- (10, 1, 0) with the 0.75" fallback base (its mock standee has no bounds),
        -- the ring is at 1.75" from its centre, and a 0.75" base centred 2.2" away
        -- reaches 0.3" inside the ring without overlapping the ally (2.2 >= 1.5) --
        -- exactly what the HUD sentence asks (fix round P-B).
        local function drop(o, color, pos)
            o._rec.gliding = nil -- the player's hand took it
            if pos then
                o._rec.pos = { pos[1], pos[2], pos[3] }
            end
            onObjectDrop(color or "Red", o)
        end

        -- ============================================================
        -- A. arming, the prompt, and the door's match
        -- ============================================================

        describe("the prompt", function()
            it("arms a drag record for the chosen card and leaves the decision and holder as they were", function()
                walk_to_position()
                local d = State.pending_decision
                local rd = Spells.unit_drag(d)
                assert.is_not_nil(rd, "a human seat's prompt arms the drag")
                assert.are.equal("Armored Revenant", rd.card_name)
                assert.are.equal("player1", rd.pk)
                assert.are.equal(ally, rd.ally_id)
                assert.is_nil(rd.marker, "an idle standee exists: no marker")
                assert.are.equal(ally, d.context.unit_id, "context.unit_id stays the ally")
                local keys = {}
                for k in pairs(d.context) do
                    keys[#keys + 1] = k
                end
                table.sort(keys)
                assert.are.same({ "card_name", "check", "drag_goal", "prompt", "unit_id" }, keys)
                local hkeys = {}
                for k in pairs(Phases._pending_position_spell) do
                    hkeys[#hkeys + 1] = k
                end
                table.sort(hkeys)
                -- (prior_mode is nil here: no Shift/Charge toggle was armed)
                assert.are.same({ "unit_id" }, hkeys, "no new field on the shipped holder")
            end)

            it("the HUD names the new unit and the tray, once, with the ring around the ally", function()
                walk_to_position()
                UI_Decision.show(State.pending_decision)
                local text = last_attr("enginePromptText", "text")
                -- (fix round P-B: the ring is the deployment ring -- the new base
                -- must REACH it; the first wording said "within" it)
                assert.are.equal(
                    "Answer the Call — drag Armored Revenant from your tray next to Test Unit: "
                        .. "its base must reach inside the green ring",
                    text
                )
                local _, n = text:gsub("drag", "")
                assert.are.equal(1, n, "one drag instruction only")
                assert.is_nil(text:find("Red", 1, true), "the seat is the badge's, not the sentence's")
            end)
        end)

        describe("the door", function()
            it("accepts the chosen card's idle tray standee, deploys THAT standee where it was dropped", function()
                walk_to_position()
                drop(rev1, "Red", { 7.8, 1, 0 })
                local after = State.pending_decision
                assert.is_false(after ~= nil and after.type == "action_select_spell_slot_position", "the prompt closed")
                local u = deployed_revenant()
                assert.is_not_nil(u, "deployed")
                assert.are.equal("rev_1", u.guid, "the dragged standee became the unit")
                assert.is_near(7.8, u.position[1] or u.position.x, 1e-6)
                -- It stays where it was dropped: no flight (no lift), and no write
                -- anywhere but the drop point.
                for _, p in ipairs(rev1_rec.moves) do
                    assert.is_near(7.8, p[1], 1e-6)
                    assert.is_near(1, p[2], 1e-6)
                    assert.is_near(0, p[3], 1e-6)
                end
                assert.are.equal(0, #rev1_rec.smooth, "never sent home")
                assert.are.equal(0, #ally_obj._rec.moves + #ally_obj._rec.smooth, "the ally is not touched")
                assert.are.equal(0, #rev2_rec.moves + #rev2_rec.smooth, "the parked duplicate stays parked")
                assert.is_nil(Bridge._reinforcement_ring, "ring hidden on accept")
                assert.is_nil(Spells._unit_drag)
                assert.is_nil(Spells._unit_handoff, "consumed by the resolver")
                assert.is_nil(tostring(rev1_rec.notes):find("pending", 1, true), "the hand-off tag is cleared")
            end)

            it("claims the dropped model even if TTS still reports it held inside the drop", function()
                rev1.held_by_color = "Red"
                walk_to_position()
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.are.equal("rev_1", deployed_revenant().guid)
            end)

            it("accepts a suffixed duplicate too ('Armored Revenant 2')", function()
                walk_to_position()
                drop(by_guid.rev_2, "Red", { 7.8, 1, 0 })
                assert.are.equal("rev_2", deployed_revenant().guid)
            end)

            local function assert_still_open(msg)
                assert.is_not_nil(State.pending_decision, msg)
                assert.are.equal("action_select_spell_slot_position", State.pending_decision.type, msg)
                assert.is_nil(deployed_revenant(), msg)
                assert.is_not_nil(Spells._unit_drag, msg)
            end

            it("refuses a standee of another card: it goes home, the prompt stays", function()
                walk_to_position()
                local xbow = by_guid.xbow_1
                drop(xbow, "Red", { 7.8, 1, 0 })
                assert_still_open("a Crossbowman is not the chosen card")
                local last = xbow._rec.smooth[#xbow._rec.smooth]
                assert.is_not_nil(last, "sent home")
                assert.is_near(21.5, last[1], 1e-6)
                assert.is_false(said_anything_about("Armored Revenant"), "the chosen card is never named in chat")
            end)

            it("refuses the ally: it snaps back, the prompt stays", function()
                walk_to_position()
                drop(ally_obj, "Red", { 8, 1, 0 })
                assert_still_open("the ally is no longer the handle")
                local last = ally_obj._rec.smooth[#ally_obj._rec.smooth]
                assert.is_not_nil(last, "snapped back")
                assert.is_near(10, last[1], 1e-6)
            end)

            it("refuses an enemy standee", function()
                walk_to_position()
                drop(by_guid.enemy_g, "Red", { 8, 1, 0 })
                assert_still_open("an enemy standee answers nothing")
            end)

            it("ignores the other seat's tray standee of the same card", function()
                walk_to_position()
                local o = by_guid.rev_p2
                drop(o, "Red", { 7.8, 1, 0 })
                assert_still_open("player2's Revenant is not the caster's")
            end)

            it("refuses a standee bound to a unit (claimed) of the same card", function()
                make_unit({
                    unit_id = "old_rev",
                    owner = "player1",
                    card_name = "Armored Revenant",
                    position = { -5, 1, -5 },
                    guid = "rev_bound",
                })
                place("rev_bound", "Armored Revenant", { -5, 1, -5 }, origin_note(24, 1.1, -17))
                walk_to_position()
                drop(by_guid.rev_bound, "Red", { 7.8, 1, 0 })
                assert.is_not_nil(State.pending_decision)
                assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
                assert.are.equal("rev_bound", State.units.old_rev.guid)
                local n = 0
                for _, u in pairs(State.units) do
                    if u.card_name == "Armored Revenant" then
                        n = n + 1
                    end
                end
                assert.are.equal(1, n, "nothing deployed")
            end)

            it(
                "refuses a model of the card the engine holds as a husk / terrain piece (the claim registries)",
                function()
                    State.husk_tray = { rev_1 = true }
                    walk_to_position()
                    drop(rev1, "Red", { 7.8, 1, 0 })
                    assert_still_open("a registered husk-tray object is never the new unit's model")
                end
            )

            it("refuses the ally even when the ally is the ACTIVE unit (the lock lets it through)", function()
                walk_to_position()
                State.current_activation.unit_id = ally
                drop(ally_obj, "Red", { 7.8, 1, 0 })
                assert_still_open("the anchored branch itself refuses the ally under the drag")
                local last = ally_obj._rec.smooth[#ally_obj._rec.smooth]
                assert.is_not_nil(last, "snapped back")
                assert.is_near(10, last[1], 1e-6)
            end)

            it("ignores the wrong seat dropping the right standee (online): it goes home with a line", function()
                State.hot_seat = false
                State.players.player1.color = "Red"
                State.players.player2.color = "Blue"
                _G.Player = { Red = { seated = true }, Blue = { seated = true } }
                walk_to_position()
                drop(rev1, "Blue", { 7.8, 1, 0 })
                assert_still_open("Blue cannot answer Red's prompt")
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last, "sent home")
                assert.is_near(16.5, last[1], 1e-6)
                assert.is_true(said_anything_about("the drag was ignored"))
                assert.is_false(said_anything_about("Armored Revenant"))
            end)

            it("the placement lock no longer exempts the ally during this prompt", function()
                walk_to_position()
                -- dropped via the lock: the ally is snapped to its position and
                -- never reaches the resolving branch
                drop(ally_obj, "Red", { 7.8, 1, 0 })
                assert.is_nil(deployed_revenant())
            end)
        end)

        describe("the record's key", function()
            -- (fix round P-C: the match is by the decision table's identity; every
            -- other decision -- another anchor, seat or type -- is a different table)
            it("belongs to its own decision only", function()
                local function d(pk, uid, t)
                    return {
                        type = t or "action_select_spell_slot_position",
                        player_key = pk,
                        context = { unit_id = uid },
                    }
                end
                local own = d("player1", "a1")
                Spells._unit_drag = { pk = "player1", ally_id = "a1", card_name = "Armored Revenant" }
                Spells.bind_unit_drag_decision(own)
                assert.is_not_nil(Spells.unit_drag(own))
                assert.is_nil(Spells.unit_drag(d("player1", "a2")), "another anchor's position prompt")
                assert.is_nil(Spells.unit_drag(d("player2", "a1")), "the other seat")
                assert.is_nil(Spells.unit_drag(d("player1", "a1", "action_select_skill_position")), "another type")
                assert.is_nil(Spells.unit_drag(nil))
            end)
        end)

        -- ============================================================
        -- C. every other exit
        -- ============================================================

        describe("the exits", function()
            it("a refused drop sends the standee home and re-raises with the ring still up", function()
                walk_to_position()
                drop(rev1, "Red", { 2, 1, 0 }) -- far out of range
                -- (fix round P-B: the drag's range refusal is in the HUD sentence's words)
                assert.is_true(said_anything_about("base must reach inside the green ring"))
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last, "sent home")
                assert.is_near(16.5, last[1], 1e-6)
                assert.is_near(-17, last[3], 1e-6)
                assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
                assert.is_not_nil(Bridge._reinforcement_ring, "re-armed")
                assert.are.equal("spell_pick_position", Phases._action_mode)
                -- and then the right drop still works
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.are.equal("rev_1", deployed_revenant().guid)
            end)

            it("cancel: ring hidden, mode and holder restored, nothing moved", function()
                walk_to_position()
                assert.is_not_nil(Bridge._reinforcement_ring)
                State.resolve_decision("cancel")
                assert.is_nil(Bridge._reinforcement_ring)
                assert.is_nil(Spells._unit_drag)
                assert.is_nil(Phases._pending_position_spell)
                assert.are_not.equal("spell_pick_position", Phases._action_mode)
                assert.are.equal(0, #rev1_rec.moves + #rev1_rec.smooth)
                assert.are.equal(0, #green_rings(), "the last push carries no ring")
            end)

            it("a throwing filter: the dropped standee goes home, ring hidden, holder and mode restored", function()
                walk_to_position()
                Spells._answer_the_call_point_ok = function()
                    error("boom")
                end
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.is_true(said_anything_about("Could not validate"))
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last, "sent home")
                assert.is_near(16.5, last[1], 1e-6)
                assert.is_nil(Bridge._reinforcement_ring)
                assert.is_nil(Spells._unit_drag)
                assert.is_nil(Phases._pending_position_spell)
            end)

            it("a refused render clears the record and the ring", function()
                walk_to_position()
                local d = State.pending_decision
                State.pending_decision = nil
                d.on_refused()
                assert.is_nil(Bridge._reinforcement_ring)
                assert.is_nil(Spells._unit_drag)
                assert.is_nil(Phases._pending_position_spell)
            end)

            it("a cast that fails after the accept (the resolver refuses) sends the standee home", function()
                walk_to_position()
                -- the unit's echo is spent before the resolver can pay it
                local real = Spells.DEFINITIONS["Answer the Call"].echo_reserve
                Spells.DEFINITIONS["Answer the Call"].echo_reserve = function()
                    return 0
                end
                State.players.player1.echo = 3 -- 2 for the spell, 1 left: Revenant costs 5
                drop(rev1, "Red", { 7.8, 1, 0 })
                Spells.DEFINITIONS["Answer the Call"].echo_reserve = real
                assert.is_nil(deployed_revenant())
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last, "sent home after the failed resolution")
                assert.is_near(16.5, last[1], 1e-6)
                assert.is_nil(Spells._unit_handoff)
                assert.is_nil(tostring(rev1_rec.notes):find("pending", 1, true))
            end)

            it("a reload with a hand-off still open: the onLoad sweep sends the tagged standee home", function()
                -- the hand-off record does not survive a reload; the tag on the
                -- standee's GMNotes does
                rev1_rec.pos = { 7.8, 1, 0 }
                rev1_rec.notes = origin_note(16.5, 1.1, -17) .. ";reinforce:pending"
                Spells._unit_handoff = nil
                Spells.sweep_stranded_unit_standees()
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last)
                assert.is_near(16.5, last[1], 1e-6)
                assert.are.equal(origin_note(16.5, 1.1, -17), rev1_rec.notes)
            end)

            it("the sweep leaves a tagged standee that a unit owns alone (and strips its tag)", function()
                make_unit({ unit_id = "u_rev", owner = "player1", card_name = "Armored Revenant", guid = "rev_1" })
                rev1_rec.pos = { 7.8, 1, 0 }
                rev1_rec.notes = origin_note(16.5, 1.1, -17) .. ";reinforce:pending"
                Spells.sweep_stranded_unit_standees()
                assert.are.equal(0, #rev1_rec.smooth)
                assert.are.equal(origin_note(16.5, 1.1, -17), rev1_rec.notes)
            end)
        end)

        -- ============================================================
        -- D. the ring
        -- ============================================================

        describe("the ring", function()
            for _, case in ipairs({ { round = 1, r = 1.15 }, { round = 3, r = 1.6 } }) do
                it(
                    "round " .. case.round .. ": the deployment ring around the ENGAGED ally, radius base " .. case.r,
                    function()
                        State.round = case.round
                        Bridge.get_base_radius = function(guid)
                            if guid == "ally_g" then
                                return case.r
                            end
                            return 0.75
                        end
                        walk_to_position()
                        local rings = green_rings()
                        assert.are.equal(1, #rings, "one ring")
                        local expected = Movement.to_tts(case.r + Config.REINFORCEMENT_RANGE)
                        assert.is_near(expected, rings[1].r, 1e-6)
                        assert.is_near(10, rings[1].cx, 1e-6)
                        assert.is_near(0, rings[1].cz, 1e-6)
                        assert.are.equal(0.06, rings[1].thickness)
                    end
                )
            end
        end)

        -- ============================================================
        -- E. the fallback marker
        -- ============================================================

        describe("no idle standee", function()
            it("falls back to the target marker, same point rule, ring still shown", function()
                -- the tray is empty of Revenants
                for i = #world, 1, -1 do
                    local n = world[i].getName()
                    if n:find("Armored Revenant", 1, true) then
                        by_guid[world[i].getGUID()] = nil
                        table.remove(world, i)
                    end
                end
                walk_to_position()
                local rd = Spells.unit_drag(State.pending_decision)
                assert.is_not_nil(rd)
                assert.is_not_nil(rd.marker, "the marker is the handle")
                assert.are.equal(1, #green_rings())
                UI_Decision.show(State.pending_decision)
                -- (fix round P-B wording)
                assert.are.equal(
                    "Answer the Call — drag the target marker to where Armored Revenant arrives next to Test Unit: "
                        .. "its base must reach inside the green ring",
                    last_attr("enginePromptText", "text")
                )
                local m = place("mk", Phases.TARGET_MARKER_NAME, { 2, 1, 0 })
                drop(m, "Red")
                assert.is_true(said_anything_about("base must reach inside the green ring"), "the same point rule")
                assert.is_nil(deployed_revenant())
                m._rec.pos = { 7.8, 1, 0 }
                drop(m, "Red")
                assert.is_not_nil(deployed_revenant(), "deployed at the marker's point")
                assert.is_nil(Bridge._reinforcement_ring)
            end)
        end)

        -- ============================================================
        -- F. bot / scripted seats: unchanged
        -- ============================================================

        describe("a bot seat", function()
            it("arms nothing, draws no ring, and its answer claims as it always did", function()
                State.bot_players = { player1 = true }
                walk_to_position()
                assert.is_nil(Spells._unit_drag)
                assert.is_nil(Bridge._reinforcement_ring)
                State.resolve_decision({ destination = { 7.8, 1, 0 } })
                local u = deployed_revenant()
                assert.is_not_nil(u)
                -- the old claim order: the parked, lowest-named Revenant
                assert.are.equal("rev_1", u.guid)
                assert.are.equal(0, #green_rings())
            end)

            it("an auto-resolved (scripted) answer arms nothing either", function()
                State._decision_auto_resolver = function(d)
                    if d.type == "action_select_spell_slot_position" then
                        assert.is_nil(Spells._unit_drag, "nothing armed under an auto-resolver")
                        return { destination = { 7.8, 1, 0 } }
                    end
                    return nil
                end
                State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
                Phases._action_spell("player1", "Answer the Call", nil)
                if State.pending_decision then
                    State.resolve_decision({ card_name = "Armored Revenant" })
                end
                if State.pending_decision then
                    State.resolve_decision({ target_id = ally })
                end
                assert.is_nil(Bridge._reinforcement_ring)
            end)

            it("a scripted answer at a human prompt claims by the old order (nothing was dropped)", function()
                -- the parked rev_2 sorts AFTER rev_1 by name; move rev_1 off its
                -- slot so the old order picks rev_2 -- and a scripted answer must not
                -- prefer rev_1 just because it is the prompt's candidate
                rev1_rec.pos = { 5, 1, 5 }
                walk_to_position()
                State.resolve_decision({ destination = { 7.8, 1, 0 } })
                assert.are.equal("rev_2", deployed_revenant().guid)
            end)
        end)

        -- ============================================================
        -- G. the agent snapshot
        -- ============================================================

        describe("the agent snapshot", function()
            it("the new state lives off every shipped root", function()
                walk_to_position()
                assert.is_not_nil(Spells._unit_drag)
                -- Spells is not a snapshot root except its two listed fields
                local roots = {}
                local f = io.open("lua/agent_snapshot.lua", "r")
                local txt = f:read("*a")
                f:close()
                assert.is_nil(txt:find('"Spells._unit_', 1, true), "never a root")
                assert.is_nil(txt:find('"Spells.%*"', 1, true))
                for k in pairs(Bridge._reinforcement_ring or {}) do
                    roots[#roots + 1] = k
                end
                assert.are.same({ "unit_id" }, roots, "the ring holds the (public) ally only")
                assert.is_truthy(txt:find('_reinforcement_ring = "public"', 1, true), "the ring field has a rule")
            end)
        end)

        -- ============================================================
        -- S179 fix round
        -- ============================================================

        local function on_battlefield(rec)
            return math.abs(rec.pos[1]) <= 15 and math.abs(rec.pos[3]) <= 15
        end

        ---The dropped model went home: its last move is its tray slot, untagged,
        ---and no hand-off is left open.
        local function assert_home(rec, x, msg)
            frames() -- (S180 fix round: the glide home arrives first)
            local last = rec.smooth[#rec.smooth]
            assert.is_not_nil(last, msg .. ": never sent home")
            assert.is_near(x, last[1], 1e-6, msg)
            assert.is_false(on_battlefield(rec), msg .. ": still on the battlefield")
            assert.is_nil(tostring(rec.notes):find("pending", 1, true), msg .. ": tag left")
            assert.is_nil(Spells._unit_handoff, msg .. ": hand-off left open")
        end

        describe("fix round P-A: every cast end settles the hand-off", function()
            ---Walk Answer the Call's slots through a door of our own (on_targets),
            ---answer the unit and the ally, drop the model legally.
            local function walk_door(on_targets)
                State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
                Phases._walk_target_slots("player1", "Answer the Call", Spells.DEFINITIONS["Answer the Call"], {
                    on_targets = on_targets,
                    on_cancel = function() end,
                })
                State.resolve_decision({ card_name = "Armored Revenant" })
                State.resolve_decision({ target_id = ally })
                drop(rev1, "Red", { 7.8, 1, 0 })
            end

            it("REV-1a Runefold: a Catalyst decline after the drop leaves no model on the battlefield", function()
                State.players.player1.hand = { "Armored Revenant" }
                State.players.player1.discard = { "Answer the Call" }
                Spells.offer_catalyst = function(_, _, _, _, _, on_done)
                    on_done(false, "declined")
                end
                Legacies.can_play_runefold = function()
                    return true, nil, 2
                end
                local ended = false
                Phases._walk_target_slots("player1", "Answer the Call", Spells.DEFINITIONS["Answer the Call"], {
                    cast_from_hand = false,
                    on_targets = function(targets)
                        Legacies.play_runefold_spell("player1", "Answer the Call", targets, function()
                            ended = true
                            -- the Runefold door's own tail (phases.lua): the menu again
                            Phases._prompt_action({ queue = true })
                        end)
                    end,
                    on_cancel = function() end,
                })
                State.resolve_decision({ card_name = "Armored Revenant" })
                State.resolve_decision({ target_id = ally })
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.is_true(ended, "precondition: the Runefold cast ended (refused)")
                assert.is_nil(deployed_revenant(), "precondition: nothing deployed")
                assert_home(rev1_rec, 16.5, "Runefold decline")
            end)

            it("REV-1b a door that ends without play_spell and returns to the menu settles", function()
                walk_door(function()
                    Phases._prompt_action()
                end)
                assert_home(rev1_rec, 16.5, "menu after the door")
            end)

            it("Liastrum shape: a door whose decline ends the activation settles", function()
                walk_door(function()
                    Actions.end_activation()
                end)
                assert_home(rev1_rec, 16.5, "activation end")
            end)

            it(
                "Spell Recall shape: the resolver called directly and refusing (echo short) settles at the menu",
                function()
                    walk_door(function(targets)
                        State.players.player1.echo = 1
                        Spells._resolvers["answer_the_call"](Spells.DEFINITIONS["Answer the Call"], targets, "player1")
                        Phases._prompt_action()
                    end)
                    assert.is_nil(deployed_revenant())
                    assert_home(rev1_rec, 16.5, "Spell Recall refusal")
                end
            )

            it("Spell Recall shape: the resolver called directly and deploying claims the dropped model", function()
                walk_door(function(targets)
                    Spells._resolvers["answer_the_call"](Spells.DEFINITIONS["Answer the Call"], targets, "player1")
                    Phases._prompt_action()
                end)
                assert.are.equal("rev_1", deployed_revenant().guid)
                assert.is_true(on_battlefield(rev1_rec), "the unit's model stays")
            end)

            it("the menu does NOT settle while the spell's own frame is open (the counter window)", function()
                walk_door(function()
                    ResolutionStack.push({
                        type = "spell",
                        source_id = "Answer the Call",
                        context = { player_key = "player1" },
                    })
                    Phases._prompt_action()
                end)
                assert.is_not_nil(Spells._unit_handoff, "a cast under way keeps its model")
                assert.are.equal(0, #rev1_rec.smooth)
                ResolutionStack.pop()
                Phases._prompt_action()
                assert_home(rev1_rec, 16.5, "after the frame closed")
            end)

            it("a phase change settles", function()
                walk_door(function() end)
                assert.is_not_nil(Spells._unit_handoff)
                Phases.advance()
                assert_home(rev1_rec, 16.5, "phase change")
            end)

            it("arming settles a stale hand-off first", function()
                local rev2 = by_guid.rev_2
                rev2._rec.pos = { 5, 1, 5 }
                rev2._rec.notes = origin_note(19, 1.1, -17) .. ";reinforce:pending"
                Spells._unit_handoff =
                    { pk = "player1", spell = "Answer the Call", card_name = "Armored Revenant", guid = "rev_2" }
                walk_to_position()
                assert_home(rev2._rec, 19, "stale hand-off")
            end)

            it("R23 a payment refusal (Catalyst / Soul Sacrifice declined) after the drop settles", function()
                Spells.pay_cast_cost = function(_, _, _, _, on_paid)
                    on_paid(false, "cancelled")
                end
                walk_to_position()
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.is_nil(deployed_revenant())
                assert_home(rev1_rec, 16.5, "payment refused")
            end)

            it("R28 a can_play refusal at the cast (after the walk) settles", function()
                walk_to_position()
                Spells.can_play_spell = function()
                    return { valid = false, reason = "probe" }
                end
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.is_nil(deployed_revenant())
                assert_home(rev1_rec, 16.5, "can_play refused")
            end)
        end)

        describe("fix round P-B: the ring and the sentence state the rule", function()
            for _, r in ipairs({ 0.75, 1.15 }) do
                describe("ally base " .. r, function()
                    before_each(function()
                        Bridge.get_base_radius = function()
                            return r
                        end
                    end)
                    -- Drops WEST of the ally (10,1,0): the enemy stands east.
                    -- Legal centres lie 2r .. 2r + 1 from the ally: the new base
                    -- (radius r, the rule's estimate) reaches inside the ring at
                    -- r + 1 without overlapping the ally.
                    it("a base that just reaches inside the ring is accepted", function()
                        walk_to_position()
                        drop(rev1, "Red", { 10 - (2 * r + 0.9), 1, 0 })
                        assert.is_not_nil(deployed_revenant(), table.concat(said, " | "))
                    end)
                    it("a base that stays outside the ring is refused, in the sentence's words", function()
                        walk_to_position()
                        drop(rev1, "Red", { 10 - (2 * r + 1.1), 1, 0 })
                        assert.is_nil(deployed_revenant())
                        local words = "the new unit's base must reach inside the green ring around Test Unit"
                        assert.is_true(said_anything_about(words), table.concat(said, " | "))
                        assert.is_false(said_anything_about("Armored Revenant"), "the chosen card stays out of chat")
                    end)
                    it("a centre inside the ring that overlaps the ally is refused for the overlap", function()
                        walk_to_position()
                        drop(rev1, "Red", { 10 - (2 * r - 0.2), 1, 0 })
                        assert.is_nil(deployed_revenant())
                        assert.is_true(said_anything_about("overlaps"), table.concat(said, " | "))
                    end)
                end)
            end

            it("the ring reads the ally's radius where the rule does (unit.base_radius first)", function()
                State.units[ally].base_radius = 1.4
                walk_to_position()
                local rings = green_rings()
                assert.are.equal(1, #rings)
                assert.is_near(Movement.to_tts(1.4 + Config.REINFORCEMENT_RANGE), rings[1].r, 1e-6)
            end)

            it("the HUD sentence", function()
                walk_to_position()
                UI_Decision.show(State.pending_decision)
                assert.are.equal(
                    "Answer the Call — drag Armored Revenant from your tray next to Test Unit: "
                        .. "its base must reach inside the green ring",
                    last_attr("enginePromptText", "text")
                )
            end)
        end)

        describe("fix round P-C / P-D / R25", function()
            it("the record belongs to its own decision TABLE (identity)", function()
                walk_to_position()
                local d = State.pending_decision
                assert.is_not_nil(Spells.unit_drag(d))
                local twin = { type = d.type, player_key = d.player_key, context = { unit_id = d.context.unit_id } }
                assert.is_nil(Spells.unit_drag(twin), "a look-alike decision is not this prompt")
            end)

            it("an in-place claim that cannot keep the dropped model sends it home before claiming another", function()
                walk_to_position()
                local real = rev1.setPosition
                rev1.setPosition = function()
                    error("gone")
                end
                drop(rev1, "Red", { 7.8, 1, 0 })
                rev1.setPosition = real
                assert.are.equal("rev_2", deployed_revenant().guid, "the parked duplicate is claimed instead")
                local last = rev1_rec.smooth[#rev1_rec.smooth]
                assert.is_not_nil(last, "the dropped model went home")
                assert.is_near(16.5, last[1], 1e-6)
            end)

            it("R25 an in-place claim writes no return record", function()
                Bridge._claimed_standee_return = {}
                walk_to_position()
                drop(rev1, "Red", { 7.8, 1, 0 })
                assert.are.equal("rev_1", deployed_revenant().guid)
                assert.is_nil(Bridge._claimed_standee_return.rev_1)
            end)
        end)

        describe("fix round P-F: an origin-less model of the right card", function()
            it("picked up off the field on the caster's side: adopted there and accepted", function()
                local loose, loose_rec = place("loose", "Armored Revenant", { 22, 1, -21 })
                walk_to_position()
                onObjectPickUp("Red", loose)
                drop(loose, "Red", { 7.8, 1, 0 })
                assert.are.equal("loose", deployed_revenant().guid)
                assert.is_truthy(
                    tostring(loose_rec.notes):find("origin:22.000,1.000,-21.000", 1, true),
                    loose_rec.notes
                )
            end)

            it("from anywhere else: not accepted, and a line says why", function()
                local loose = place("loose", "Armored Revenant", { 5, 1, 5 })
                walk_to_position()
                onObjectPickUp("Red", loose)
                drop(loose, "Red", { 7.8, 1, 0 })
                assert.is_nil(deployed_revenant())
                assert.is_true(said_anything_about("not from your tray"), table.concat(said, " | "))
                assert.is_false(said_anything_about("Armored Revenant"))
            end)
        end)
    end)
end
