-- S180 (owner request): Dimension Breach and Mind Harvest are answered by
-- dragging THE NEW UNIT'S OWN STANDEE out of the answering seat's model tray,
-- not the engine-spawned target marker -- the S179 Answer the Call drag,
-- generalised (one record, one settle, one tag, one door branch).
--
-- Dimension Breach: the CASTER drags its own model, anywhere legal, no ring.
-- Mind Harvest: the OPPONENT -- the hand's owner, who "must deploy it" --
-- drags THEIR OWN model of the stolen card out of THEIR tray, anywhere legal,
-- no ring, mandatory (no Cancel); the unit arrives exhausted and free.
--
-- Driven the way a seat drives it: the real cast door (Phases._action_spell),
-- slot 1 answered through State.resolve_decision, the position slot answered
-- by dropping an object on the real onObjectDrop.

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

-- S321 (owner ruling 2026-12-26): Mind Harvest now deploys by the normal deploy rules (Spells.mind_harvest_point_ok,
-- covered in spec/s321_triage8_engine_spec.lua). This file is about the drag / claim / answer paths, whose points sit
-- in no deploy zone, so the pre-ruling check (on the battlefield, no obstacle) stands in for the rule here.
local real_mh_point_ok
before_each(function()
    _tts_mock.snapshot()
    real_mh_point_ok = Spells.mind_harvest_point_ok
    Spells.mind_harvest_point_ok = function(_pk, _card, dest)
        local r = Spells._unclaimed_base_radius()
        if not Movement.base_in_bounds(dest, r) then
            return false, "Mind Harvest: that point is not fully on the battlefield"
        end
        local obstacle = Movement.base_obstacle_reason(dest, r)
        if obstacle then
            return false, "Mind Harvest: that point " .. obstacle
        end
        return true
    end
end)

after_each(function()
    Spells.mind_harvest_point_ok = real_mh_point_ok
    _tts_mock.restore()
end)

local GREEN = { 0.4, 1, 0.4, 0.5 }
local COST = CARD_DB["Armored Revenant"].echo_cost

-- The two spells, as the seat that answers their position slot sees them.
local SPELLS = {
    {
        name = "Dimension Breach",
        seat = "player1", -- the answering seat = its tray = the new unit's owner
        color = "Red",
        other_color = "Blue",
        model = "rev_1",
        dup = "rev_2",
        wrong = "xbow_1",
        other_tray = "rev_p2",
        home_x = 16.5,
        dup_home_x = 19,
        compelled = false,
        hud = "Dimension Breach — drag Armored Revenant from your tray to where it arrives",
        ctx_keys = { "card_name", "check", "free", "prompt" },
    },
    {
        name = "Mind Harvest",
        seat = "player2",
        color = "Blue",
        other_color = "Red",
        model = "rev_p2",
        dup = "rev_p2b",
        wrong = "xbow_p2",
        other_tray = "rev_1",
        home_x = -16.5,
        dup_home_x = -19,
        compelled = true,
        hud = "Mind Harvest — drag Armored Revenant from your tray to where it arrives"
            .. " — you must choose; this one cannot be declined.",
        ctx_keys = { "card_name", "check", "free", "mandatory", "prompt" },
    },
}

-- S180 fix round (Q-A): every case below runs TWICE -- with the mock's
-- setPositionSmooth taking effect at once ("instant"), and TTS-like
-- ("delayed"): the call starts a glide, isSmoothMoving() answers true, and the
-- object only arrives when the spec runs `frames()` (a player's grab -- drop()
-- -- cancels the glide; an engine setPosition does NOT, the worst case).
for _, GLIDE in ipairs({ "instant", "delayed" }) do
    describe(
        "S180 a unit-deploy position slot answered by the new unit's own standee [" .. GLIDE .. " glide]",
        function()
            local said, ui_calls, world, by_guid, lines_log, spawned, destroyed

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
            local function place(guid, name, pos, notes)
                local rec = { pos = { pos[1], pos[2], pos[3] }, notes = notes, moves = {}, smooth = {}, rot = {} }
                local function xyz(p)
                    return { p.x or p[1], p.y or p[2], p.z or p[3] }
                end
                local o = _tts_mock.make_object({
                    guid = guid,
                    type = "Generic",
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

            local function deployed()
                for _, u in pairs(State.units) do
                    if u.card_name == "Armored Revenant" then
                        return u
                    end
                end
                return nil
            end

            local function green_rings()
                local out = {}
                for _, lines in ipairs(lines_log) do
                    for _, ln in ipairs(lines) do
                        local c = ln.color
                        if type(c) == "table" and c[1] == GREEN[1] and c[2] == GREEN[2] and c[3] == GREEN[3] then
                            out[#out + 1] = ln
                        end
                    end
                end
                return out
            end

            local function on_battlefield(rec)
                return math.abs(rec.pos[1]) <= 15 and math.abs(rec.pos[3]) <= 15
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
                said, ui_calls, world, by_guid, lines_log, spawned, destroyed = {}, {}, {}, {}, {}, {}, {}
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
                _G.spawnObject = function()
                    local mk = place("marker_" .. (#spawned + 1), Phases.TARGET_MARKER_NAME, { 0, 1, 0 })
                    mk.setName = function() end
                    mk.setColorTint = function() end
                    spawned[#spawned + 1] = mk
                    return mk
                end
                _G.destroyObject = function(o)
                    destroyed[#destroyed + 1] = o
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

                State.add_test_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
                State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
                Actions.begin_activation("caster")

                -- player1's tray: two Armored Revenants (parked), a Crossbowman.
                place("rev_1", "Armored Revenant", { 16.5, 1.1, -17 }, origin_note(16.5, 1.1, -17))
                place("rev_2", "Armored Revenant 2", { 19, 1.1, -17 }, origin_note(19, 1.1, -17))
                place("xbow_1", "Citadel Crossbowman", { 21.5, 1.1, -17 }, origin_note(21.5, 1.1, -17))
                -- player2's tray: the same.
                place("rev_p2", "Armored Revenant", { -16.5, 1.1, 17 }, origin_note(-16.5, 1.1, 17))
                place("rev_p2b", "Armored Revenant 2", { -19, 1.1, 17 }, origin_note(-19, 1.1, 17))
                place("xbow_p2", "Citadel Crossbowman", { -21.5, 1.1, 17 }, origin_note(-21.5, 1.1, 17))
            end)

            after_each(function()
                State._decision_auto_resolver = nil
                State._on_pending_decision = nil
                Spells._unit_drag = nil
                Spells._unit_handoff = nil
            end)

            ---Cast `S` and answer slot 1 (the unit). Leaves the position prompt up.
            local function walk(S)
                if S.name == "Dimension Breach" then
                    State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }
                else
                    State.players.player1.hand = { "Mind Harvest" }
                    State.players.player2.hand = { "Armored Revenant", "Twin Flames" }
                end
                Phases._action_spell("player1", S.name, nil)
                State.resolve_decision({ card_name = "Armored Revenant" })
                assert.is_not_nil(State.pending_decision, table.concat(said, " | "))
                assert.are.equal(
                    "action_select_spell_slot_position",
                    State.pending_decision.type,
                    table.concat(said, " | ")
                )
                assert.are.equal(S.seat, State.pending_decision.player_key, "the answering seat")
            end

            local function drop(guid, color, pos)
                local o = by_guid[guid]
                o._rec.gliding = nil -- the player's hand took it
                if pos then
                    o._rec.pos = { pos[1], pos[2], pos[3] }
                end
                onObjectDrop(color, o)
            end

            local function assert_still_open(msg)
                assert.is_not_nil(State.pending_decision, msg)
                assert.are.equal("action_select_spell_slot_position", State.pending_decision.type, msg)
                assert.is_nil(deployed(), msg)
                assert.is_not_nil(Spells.unit_drag(State.pending_decision), msg .. ": the drag is (re-)armed")
            end

            ---The model went home: its last move is its tray slot, untagged, no
            ---hand-off left open.
            local function assert_home(guid, x, msg)
                frames() -- (S180 fix round: the glide home arrives first)
                local rec = by_guid[guid]._rec
                local last = rec.smooth[#rec.smooth]
                assert.is_not_nil(last, msg .. ": never sent home")
                assert.is_near(x, last[1], 1e-6, msg)
                assert.is_false(on_battlefield(rec), msg .. ": still on the battlefield")
                assert.is_nil(tostring(rec.notes):find("pending", 1, true), msg .. ": tag left")
                assert.is_nil(Spells._unit_handoff, msg .. ": hand-off left open")
            end

            local function untouched(guid)
                local rec = by_guid[guid]._rec
                return #rec.moves + #rec.smooth == 0
            end

            for _, S in ipairs(SPELLS) do
                describe(S.name, function()
                    describe("the prompt", function()
                        it(
                            "arms a drag record for the answering seat; decision, context and holder as before",
                            function()
                                walk(S)
                                local d = State.pending_decision
                                local rd = Spells.unit_drag(d)
                                assert.is_not_nil(rd, "a human seat's prompt arms the drag")
                                assert.are.equal("Armored Revenant", rd.card_name)
                                assert.are.equal(S.seat, rd.pk, "the tray is the answering seat's")
                                assert.are.equal("player1", rd.caster)
                                assert.are.equal(S.name, rd.spell)
                                assert.is_nil(rd.ally_id, "no anchor")
                                assert.is_nil(rd.marker, "an idle standee exists: no marker")
                                assert.are.equal(0, #spawned, "no marker spawned")
                                local keys = {}
                                for k in pairs(d.context) do
                                    keys[#keys + 1] = k
                                end
                                table.sort(keys)
                                assert.are.same(S.ctx_keys, keys, "the shipped context is unchanged")
                                assert.is_true(d.context.free)
                                local hkeys = {}
                                for k in pairs(Phases._pending_position_spell) do
                                    hkeys[#hkeys + 1] = k
                                end
                                assert.are.same({}, hkeys, "no marker on the holder, nothing new on it")
                                assert.are.equal(0, #green_rings(), "no ring: no anchor")
                            end
                        )

                        it("the HUD names the unit and the tray, once; the seat is the badge's", function()
                            walk(S)
                            UI_Decision.show(State.pending_decision)
                            local text = last_attr("enginePromptText", "text")
                            assert.are.equal(S.hud, text)
                            local _, n = text:gsub("drag", "")
                            assert.are.equal(1, n, "one drag instruction only")
                            assert.is_nil(text:find("Red", 1, true))
                            assert.is_nil(text:find("Blue", 1, true))
                            assert.is_nil(text:find("marker", 1, true))
                        end)
                    end)

                    describe("the door", function()
                        it(
                            "accepts the chosen card's idle model of the answering seat's tray; THAT model is the unit",
                            function()
                                walk(S)
                                local e1, e2 = State.players.player1.echo, State.players.player2.echo
                                drop(S.model, S.color, { 5, 1, 5 })
                                local u = deployed()
                                assert.is_not_nil(u, "deployed: " .. table.concat(said, " | "))
                                assert.are.equal(S.model, u.guid, "the dragged model became the unit")
                                assert.are.equal(S.seat, u.owner)
                                assert.is_near(5, u.position[1] or u.position.x, 1e-6)
                                assert.is_near(5, u.position[3] or u.position.z, 1e-6)
                                local rec = by_guid[S.model]._rec
                                for _, p in ipairs(rec.moves) do
                                    assert.is_near(5, p[1], 1e-6)
                                    assert.is_near(5, p[3], 1e-6)
                                end
                                assert.are.equal(0, #rec.smooth, "never flown, never sent home")
                                assert.is_true(untouched(S.dup), "the parked duplicate stays parked")
                                assert.is_nil(Spells._unit_drag)
                                assert.is_nil(Spells._unit_handoff, "consumed by the resolver")
                                assert.is_nil(tostring(rec.notes):find("pending", 1, true), "tag cleared")
                                local after = State.pending_decision
                                assert.is_false(
                                    after ~= nil and after.type == "action_select_spell_slot_position",
                                    "closed"
                                )
                                if S.name == "Dimension Breach" then
                                    assert.are.equal(
                                        e1 - 4 - COST,
                                        State.players.player1.echo,
                                        "the spell AND the unit's echo"
                                    )
                                    assert.is_falsy(u.exhausted)
                                else
                                    assert.is_true(u.exhausted == true, "Mind Harvest: deployed exhausted")
                                    assert.are.equal(e2, State.players.player2.echo, "free: the owner spends nothing")
                                    -- S273: Mind Harvest's 2 is spent before the look (inside
                                    -- walk(S)), so `e1` is already net of it.
                                    assert.are.equal(30 - 2, e1, "paid before the look")
                                    assert.are.equal(e1 + COST, State.players.player1.echo, "the caster nets the cost")
                                    assert.are.same({ "Twin Flames" }, State.players.player2.hand)
                                end
                            end
                        )

                        it(
                            "a duplicate ('Armored Revenant 2') dropped is the one bound; the other is never claimed",
                            function()
                                walk(S)
                                drop(S.dup, S.color, { 5, 1, 5 })
                                assert.are.equal(S.dup, deployed().guid)
                                assert.is_true(untouched(S.model), "the parked one never moved")
                                assert.is_nil(tostring(by_guid[S.model]._rec.notes):find("pending", 1, true))
                            end
                        )

                        it("a model of another card from that tray goes home with a line naming no card", function()
                            walk(S)
                            drop(S.wrong, S.color, { 5, 1, 5 })
                            assert_still_open("a Crossbowman is not the chosen card")
                            assert.is_true(said_anything_about("That is not the unit " .. S.name .. " deploys"))
                            local rec = by_guid[S.wrong]._rec
                            assert.is_not_nil(rec.smooth[#rec.smooth], "sent home")
                            assert.is_false(said_anything_about("Armored Revenant"), "the chosen card is never named")
                        end)

                        it("the other seat's tray model of the same card answers nothing", function()
                            walk(S)
                            drop(S.other_tray, S.color, { 5, 1, 5 })
                            assert_still_open("the other tray's Revenant is not the answering seat's")
                            drop(S.other_tray, S.other_color, { 5, 1, 5 })
                            assert_still_open("by either colour")
                        end)

                        it("a model bound to a unit answers nothing", function()
                            State.add_test_unit({
                                unit_id = "old_rev",
                                owner = S.seat,
                                card_name = "Armored Revenant",
                                position = { -5, 1, -5 },
                                guid = "rev_bound",
                            })
                            local sign = (S.seat == "player1") and 1 or -1
                            place(
                                "rev_bound",
                                "Armored Revenant",
                                { -5, 1, -5 },
                                origin_note(24 * sign, 1.1, -17 * sign)
                            )
                            walk(S)
                            drop("rev_bound", S.color, { 5, 1, 5 })
                            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
                            assert.are.equal("rev_bound", State.units.old_rev.guid)
                        end)

                        it(
                            "online: the other seat dropping the right model is ignored, it goes home with a line",
                            function()
                                State.hot_seat = false
                                State.players.player1.color = "Red"
                                State.players.player2.color = "Blue"
                                _G.Player = { Red = { seated = true }, Blue = { seated = true } }
                                walk(S)
                                drop(S.model, S.other_color, { 5, 1, 5 })
                                assert_still_open("the wrong seat cannot answer")
                                local rec = by_guid[S.model]._rec
                                local last = rec.smooth[#rec.smooth]
                                assert.is_not_nil(last, "sent home")
                                assert.is_near(S.home_x, last[1], 1e-6)
                                assert.is_true(said_anything_about(S.color .. "'s to place — the drag was ignored"))
                                assert.is_false(said_anything_about("Armored Revenant"))
                                -- and the right seat still can
                                drop(S.model, S.color, { 5, 1, 5 })
                                assert.are.equal(S.model, deployed().guid)
                            end
                        )

                        it("hot seat: either colour may drop the answering seat's model", function()
                            State.hot_seat = true
                            State.players.player1.color = "Red"
                            State.players.player2.color = "Blue"
                            _G.Player = { Red = { seated = true }, Blue = { seated = true } }
                            walk(S)
                            drop(S.model, S.other_color, { 5, 1, 5 })
                            assert.are.equal(S.model, deployed().guid)
                        end)
                    end)

                    describe("the exits", function()
                        it(
                            -- (S180 fix round, Q-B ruling: a drop back in the seat's OWN tray
                            -- area is no answer now -- pinned in the Q-B block. This case keeps
                            -- the counted off-table refusal, off the table on the OTHER side.)
                            "dropped off the table on the far side: home, the prompt re-raised, the drag re-armed",
                            function()
                                walk(S)
                                drop(S.model, S.color, { -S.home_x, 1.1, S.seat == "player1" and 17 or -17 })
                                assert.is_true(said_anything_about(S.name .. ": that point is not on the battlefield"))
                                assert_still_open("re-raised")
                                frames()
                                assert.is_near(S.home_x, by_guid[S.model]._rec.pos[1], 1e-6)
                                drop(S.model, S.color, { 5, 1, 5 })
                                assert.are.equal(S.model, deployed().guid, "the next drop still works")
                            end
                        )

                        it("a drop the slot's rule refuses: home, one reason line, re-raised", function()
                            walk(S)
                            drop(S.model, S.color, { 14.9, 1, 0 })
                            assert.is_true(
                                said_anything_about(S.name .. ": that point is not fully on the battlefield")
                            )
                            assert_home(S.model, S.home_x, "refused")
                            assert_still_open("re-raised")
                            assert.is_false(said_anything_about("Armored Revenant"))
                        end)

                        it("a throwing filter: the dropped model goes home, record and holder cleared", function()
                            walk(S)
                            Movement.base_in_bounds = function()
                                error("boom")
                            end
                            drop(S.model, S.color, { 5, 1, 5 })
                            assert.is_true(said_anything_about("Could not validate"))
                            if S.name == "Mind Harvest" then
                                -- S273: Mind Harvest is paid before the look, so a fault at its
                                -- compelled deploy slot ends the walk and the PAID cast
                                -- resolves: the taken unit deploys (the default point, as the
                                -- compelled give-up's forfeit does).
                                assert.is_not_nil(deployed(), "the paid cast resolves")
                            else
                                assert_home(S.model, S.home_x, "throw")
                            end
                            assert.is_nil(Spells._unit_drag)
                            assert.is_nil(Phases._pending_position_spell)
                        end)

                        it("a refused render clears the record", function()
                            walk(S)
                            local d = State.pending_decision
                            State.pending_decision = nil
                            d.on_refused()
                            assert.is_nil(Spells._unit_drag)
                            assert.is_nil(Phases._pending_position_spell)
                        end)

                        it("cancel (Dimension Breach) / a decline (Mind Harvest, compelled: re-raised)", function()
                            walk(S)
                            State.resolve_decision("cancel")
                            if S.compelled then
                                assert_still_open("a compelled slot re-raises")
                            else
                                assert.is_nil(Spells._unit_drag)
                                assert.is_nil(Phases._pending_position_spell)
                                assert.are_not.equal("spell_pick_position", Phases._action_mode)
                            end
                            assert.is_true(untouched(S.model), "nothing moved")
                        end)

                        it("the payment refused after the drop: home", function()
                            Spells.pay_cast_cost = function(_, _, _, _, on_paid)
                                on_paid(false, "cancelled")
                            end
                            if S.name == "Mind Harvest" then
                                -- S273: Mind Harvest pays BEFORE the look (rules 7.3), so a
                                -- refused payment shows no hand and raises no deploy prompt.
                                State.players.player1.hand = { "Mind Harvest" }
                                State.players.player2.hand = { "Armored Revenant", "Twin Flames" }
                                Phases._action_spell("player1", S.name, nil)
                                assert.are.equal("action_choose_action", State.pending_decision.type)
                                assert.is_false(said_anything_about("is looking at"), "no look")
                                assert.is_nil(deployed())
                                assert.is_true(untouched(S.model), "nothing moved")
                                return
                            end
                            walk(S)
                            drop(S.model, S.color, { 5, 1, 5 })
                            assert.is_nil(deployed())
                            assert_home(S.model, S.home_x, "payment refused")
                        end)

                        it("can_play refusing at the cast (after the walk): home", function()
                            walk(S)
                            Spells.can_play_spell = function()
                                return { valid = false, reason = "probe" }
                            end
                            drop(S.model, S.color, { 5, 1, 5 })
                            if S.name == "Mind Harvest" then
                                -- S273: checked and paid before the look; the paid cast is not
                                -- asked again, so the drop deploys.
                                assert.are.equal(S.model, deployed().guid)
                                return
                            end
                            assert.is_nil(deployed())
                            assert_home(S.model, S.home_x, "can_play refused")
                        end)

                        it("the resolver refusing after the accept: home", function()
                            walk(S)
                            if S.name == "Dimension Breach" then
                                -- the unit's echo is gone by the time the resolver pays it
                                local real = Spells.DEFINITIONS[S.name].echo_reserve
                                Spells.DEFINITIONS[S.name].echo_reserve = function()
                                    return 0
                                end
                                State.players.player1.echo = 4 + COST - 1
                                drop(S.model, S.color, { 5, 1, 5 })
                                Spells.DEFINITIONS[S.name].echo_reserve = real
                            else
                                -- the card left the hand before the resolver took it
                                State.players.player2.hand = { "Twin Flames" }
                                drop(S.model, S.color, { 5, 1, 5 })
                            end
                            assert.is_nil(deployed())
                            assert_home(S.model, S.home_x, "resolver refused")
                        end)

                        it("countered: the menu does not settle while the frame is open; its end does", function()
                            if S.name == "Dimension Breach" then
                                State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }
                            else
                                State.players.player2.hand = { "Armored Revenant" }
                            end
                            Phases._walk_target_slots("player1", S.name, Spells.DEFINITIONS[S.name], {
                                -- S273: a door of our own pays nothing, so no slot is held for
                                -- after a payment (Mind Harvest's look would otherwise be).
                                no_defer = true,
                                on_targets = function()
                                    ResolutionStack.push({
                                        type = "spell",
                                        source_id = S.name,
                                        context = { player_key = "player1" },
                                    })
                                    Phases._prompt_action()
                                end,
                                on_cancel = function() end,
                            })
                            State.resolve_decision({ card_name = "Armored Revenant" })
                            drop(S.model, S.color, { 5, 1, 5 })
                            assert.is_not_nil(
                                Spells._unit_handoff,
                                "a cast under way keeps its model (the CASTER's frame)"
                            )
                            assert.are.equal("player1", Spells._unit_handoff.pk)
                            assert.are.equal(S.seat, Spells._unit_handoff.owner)
                            assert.are.equal(0, #by_guid[S.model]._rec.smooth)
                            ResolutionStack.pop()
                            Phases._prompt_action()
                            assert_home(S.model, S.home_x, "after the frame closed")
                        end)

                        ---Walk the slots through a door of our own and drop legally.
                        local function walk_door(on_targets)
                            if S.name == "Dimension Breach" then
                                State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }
                            else
                                State.players.player2.hand = { "Armored Revenant" }
                            end
                            Phases._walk_target_slots("player1", S.name, Spells.DEFINITIONS[S.name], {
                                no_defer = true, -- S273: see the countered case above
                                on_targets = on_targets,
                                on_cancel = function() end,
                            })
                            State.resolve_decision({ card_name = "Armored Revenant" })
                            drop(S.model, S.color, { 5, 1, 5 })
                        end

                        it(
                            "a door that ends without play_spell and returns to the menu (Runefold / Catalyst decline)",
                            function()
                                walk_door(function()
                                    Phases._prompt_action()
                                end)
                                assert_home(S.model, S.home_x, "menu")
                            end
                        )

                        it("a door whose end is the activation's end (Liastrum Transmuter)", function()
                            walk_door(function()
                                Actions.end_activation()
                            end)
                            assert_home(S.model, S.home_x, "activation end")
                        end)

                        it("a phase change", function()
                            walk_door(function() end)
                            assert.is_not_nil(Spells._unit_handoff)
                            Phases.advance()
                            assert_home(S.model, S.home_x, "phase change")
                        end)

                        it("the resolver called directly (Spell Recall) claims the dropped model in place", function()
                            walk_door(function(targets)
                                Spells._resolvers[Spells.DEFINITIONS[S.name].effect](
                                    Spells.DEFINITIONS[S.name],
                                    targets,
                                    "player1"
                                )
                                Phases._prompt_action()
                            end)
                            assert.are.equal(S.model, deployed().guid)
                            assert.is_true(on_battlefield(by_guid[S.model]._rec), "the unit's model stays")
                        end)

                        it("a reload with a hand-off open: the sweep sends the tagged model home", function()
                            local rec = by_guid[S.model]._rec
                            rec.pos = { 5, 1, 5 }
                            rec.notes = rec.notes .. Bridge.DEPLOY_TAG
                            Spells.sweep_stranded_unit_standees()
                            assert.is_near(S.home_x, rec.smooth[#rec.smooth][1], 1e-6)
                            assert.is_nil(rec.notes:find("pending", 1, true))
                        end)

                        it("game over with the prompt up: the record is taken down", function()
                            walk(S)
                            Phases.close_for_game_over()
                            assert.is_nil(Spells._unit_drag)
                            assert.is_true(untouched(S.model))
                        end)
                    end)

                    describe("the record", function()
                        it("belongs to its own decision TABLE (identity)", function()
                            walk(S)
                            local d = State.pending_decision
                            local twin = { type = d.type, player_key = d.player_key, context = d.context }
                            assert.is_nil(Spells.unit_drag(twin))
                            assert.is_not_nil(Spells.unit_drag(d))
                        end)

                        it("a displaced prompt's exit never takes down a newer prompt's record", function()
                            walk(S)
                            local old = State.pending_decision
                            local newer = { pk = S.seat, card_name = "Armored Revenant" }
                            Spells._unit_drag = newer
                            State.pending_decision = nil
                            old.on_refused()
                            assert.are.equal(newer, Spells._unit_drag, "the newer record survives")
                        end)

                        it("a stale hand-off never reaches a later summon of another spell", function()
                            Spells._unit_handoff = {
                                pk = "player1",
                                owner = S.seat,
                                spell = S.name,
                                card_name = "Armored Revenant",
                                guid = S.dup,
                            }
                            assert.is_nil(Spells.take_unit_handoff(S.seat, "Armored Revenant", "Answer the Call"))
                            assert.is_not_nil(Spells._unit_handoff, "not consumed by the wrong spell")
                            assert.is_nil(
                                Spells.take_unit_handoff(
                                    S.seat == "player1" and "player2" or "player1",
                                    "Armored Revenant",
                                    S.name
                                )
                            )
                            assert.are.equal(S.dup, Spells.take_unit_handoff(S.seat, "Armored Revenant", S.name))
                        end)

                        it("a stale hand-off is settled when the next drag is armed", function()
                            local rec = by_guid[S.dup]._rec
                            rec.pos = { -5, 1, 5 }
                            rec.notes = rec.notes .. Bridge.DEPLOY_TAG
                            Spells._unit_handoff = {
                                pk = "player1",
                                owner = S.seat,
                                spell = S.name,
                                card_name = "Armored Revenant",
                                guid = S.dup,
                            }
                            walk(S)
                            assert_home(S.dup, S.dup_home_x, "stale")
                        end)
                    end)

                    describe("no idle standee", function()
                        it("the target marker exactly as before: nothing armed, the old HUD line", function()
                            for i = #world, 1, -1 do
                                if world[i].getName():find("Armored Revenant", 1, true) then
                                    by_guid[world[i].getGUID()] = nil
                                    table.remove(world, i)
                                end
                            end
                            walk(S)
                            assert.is_nil(Spells._unit_drag, "nothing armed")
                            assert.are.equal(1, #spawned, "the marker spawned")
                            assert.are.equal(spawned[1], Phases._pending_position_spell.marker)
                            UI_Decision.show(State.pending_decision)
                            local text = last_attr("enginePromptText", "text")
                            assert.is_truthy(text:find("drag the target marker to the destination", 1, true), text)
                            assert.is_nil(text:find("Armored Revenant", 1, true))
                        end)
                    end)

                    describe("bot and scripted seats", function()
                        it(
                            "a bot answering seat: nothing armed, the marker spawned, the point claims as before",
                            function()
                                State.bot_players = { [S.seat] = true }
                                walk(S)
                                assert.is_nil(Spells._unit_drag)
                                assert.are.equal(1, #spawned)
                                State.resolve_decision({ destination = { 5, 1, 5 } })
                                local u = deployed()
                                assert.is_not_nil(u)
                                assert.are.equal(S.model, u.guid, "the parked, lowest-named model, flown")
                                assert.is_true(#by_guid[S.model]._rec.smooth > 0 or #by_guid[S.model]._rec.moves > 0)
                            end
                        )

                        it("an auto-resolver: nothing armed", function()
                            State._decision_auto_resolver = function(d)
                                if d.type == "action_select_spell_slot_position" then
                                    assert.is_nil(Spells._unit_drag, "nothing armed under an auto-resolver")
                                    return { destination = { 5, 1, 5 } }
                                end
                                if d.type == "action_select_spell_slot_card_name" then
                                    return { card_name = "Armored Revenant" }
                                end
                                return nil
                            end
                            if S.name == "Dimension Breach" then
                                State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }
                            else
                                State.players.player1.hand = { "Mind Harvest" }
                                State.players.player2.hand = { "Armored Revenant" }
                            end
                            Phases._action_spell("player1", S.name, nil)
                            assert.is_nil(Spells._unit_drag)
                            assert.are.equal(0, #spawned, "no marker under an auto-resolver")
                            assert.is_not_nil(deployed())
                        end)

                        it(
                            "a scripted answer at a human prompt claims by the old order (nothing was dropped)",
                            function()
                                by_guid[S.model]._rec.pos = { 5, 1, -5 }
                                walk(S)
                                State.resolve_decision({ destination = { 5, 1, 5 } })
                                assert.are.equal(S.dup, deployed().guid)
                            end
                        )
                    end)
                end)
            end

            describe("Mind Harvest only", function()
                local MH = SPELLS[2]

                it("the CASTER dropping the opponent's model online is refused (its owner's drag)", function()
                    State.hot_seat = false
                    State.players.player1.color = "Red"
                    State.players.player2.color = "Blue"
                    _G.Player = { Red = { seated = true }, Blue = { seated = true } }
                    walk(MH)
                    drop("rev_p2", "Red", { 5, 1, 5 })
                    assert_still_open("the caster cannot place it")
                    assert.is_true(said_anything_about("That model is Blue's to place"))
                end)

                it("the caster's own model of the stolen card answers nothing", function()
                    walk(MH)
                    drop("rev_1", "Red", { 5, 1, 5 })
                    assert_still_open("player1's tray is not the deploying seat's")
                    drop("rev_1", "Blue", { 5, 1, 5 })
                    assert_still_open("by either colour")
                end)

                -- (S180 fix round, Q-A: the 4th refusal no longer sends the model home --
                -- the forfeit claims THAT model in place; pinned in the Q-A block)
                it("four refused drops still forfeit to the centre (MH-1), the model home after each re-ask", function()
                    walk(MH)
                    for k = 1, 4 do
                        drop("rev_p2", "Blue", { 14.9, 1, 0 })
                        local smooth = by_guid.rev_p2._rec.smooth
                        if k < 4 then
                            assert.is_near(-16.5, smooth[k][1], 1e-6, "refusal " .. k .. ": home")
                        end
                    end
                    assert.is_true(said_anything_about("gave up placement"))
                    local u = deployed()
                    assert.is_not_nil(u, "the stall is not a veto")
                    assert.are.equal(0, u.position[1])
                    assert.are.equal(0, u.position[3])
                    assert.is_true(u.exhausted == true)
                    assert.is_nil(Spells._unit_drag)
                    assert.is_nil(Spells._unit_handoff)
                end)

                it("a bot CASTER and a human opponent: the drag is armed for the opponent", function()
                    State.bot_players = { player1 = true }
                    walk(MH)
                    local rd = Spells.unit_drag(State.pending_decision)
                    assert.is_not_nil(rd)
                    assert.are.equal("player2", rd.pk)
                end)

                it("no chat line ever names the stolen card during the drag", function()
                    walk(MH)
                    drop("xbow_p2", "Blue", { 5, 1, 5 })
                    drop("rev_p2", "Blue", { 14.9, 1, 0 })
                    drop("rev_p2", "Blue", { 5, 1, 5 })
                    assert.is_not_nil(deployed())
                    for _, line in ipairs(said) do
                        assert.is_nil(tostring(line):find("Armored Revenant", 1, true), line)
                    end
                end)
            end)

            -- ============================================================
            -- S180 fix round
            -- ============================================================

            ---The decision is the SAME table (no re-raise happened).
            local function same_prompt(d, msg)
                assert.are.equal(d, State.pending_decision, msg .. ": the prompt stays as it is")
                assert.is_not_nil(Spells.unit_drag(d), msg .. ": still armed")
            end

            local MH = SPELLS[2]
            local DB = SPELLS[1]

            describe("Q-A the Mind Harvest forfeit after a model drop", function()
                local function four_edge_drops()
                    walk(MH)
                    for _ = 1, 4 do
                        drop("rev_p2", "Blue", { 14.9, 1, 0 })
                    end
                end

                it("claims THE DROPPED model in place at the centre -- no glide home, no other tray", function()
                    four_edge_drops()
                    local u = deployed()
                    assert.is_not_nil(u, table.concat(said, " | "))
                    assert.are.equal("rev_p2", u.guid, "the model Blue dropped is the unit")
                    assert.are.equal("player2", u.owner)
                    assert.is_true(u.exhausted == true)
                    local rec = by_guid.rev_p2._rec
                    assert.are.equal(3, #rec.smooth, "sent home after refusals 1-3 only, never on the forfeit")
                    frames()
                    assert.is_near(0, rec.pos[1], 1e-6, "at the centre after the frames")
                    assert.is_near(0, rec.pos[3], 1e-6)
                    assert.is_true(untouched("rev_1") and untouched("rev_2"), "Red's tray untouched")
                    assert.is_true(untouched("rev_p2b"), "the parked duplicate untouched")
                    assert.is_nil(Spells._unit_handoff)
                    assert.is_nil(tostring(rec.notes):find("pending", 1, true))
                end)

                it("with only Red's tray holding another copy, still Blue's dropped model", function()
                    for k = #world, 1, -1 do
                        if world[k].getGUID() == "rev_p2b" then
                            by_guid.rev_p2b = nil
                            table.remove(world, k)
                        end
                    end
                    four_edge_drops()
                    assert.are.equal("rev_p2", deployed().guid)
                    assert.is_true(untouched("rev_1"), "never a model of the other seat")
                end)
            end)

            describe("Q-A the returning mark", function()
                it("a model sent home is 'returning' until it arrives", function()
                    Bridge.return_standee_to_origin("rev_1")
                    if GLIDE == "delayed" then
                        assert.is_true(Bridge.is_returning("rev_1"), "on its way")
                    end
                    frames()
                    assert.is_false(Bridge.is_returning("rev_1"), "arrived")
                end)

                it("the claim ranks a returning model as parked at its origin, after a truly parked one", function()
                    by_guid.rev_p2._rec.pos = { 5, 1, 5 }
                    Bridge.return_standee_to_origin("rev_p2")
                    local got = nil
                    Bridge.claim_standee_for_card("Armored Revenant", "player2", { 3, 1, 3 }, function(ok, g)
                        got = ok and g or false
                    end)
                    frames()
                    -- (instant glide: rev_p2 is home at once and sorts first by name)
                    local want = (GLIDE == "delayed") and "rev_p2b" or "rev_p2"
                    assert.are.equal(want, got, "a parked Blue copy, never Red's, never the gliding one")
                    assert.is_true(untouched("rev_1") and untouched("rev_2"))
                end)

                it("a returning model that is the only own copy is claimed only after it arrived", function()
                    for k = #world, 1, -1 do
                        if world[k].getGUID() == "rev_p2b" then
                            by_guid.rev_p2b = nil
                            table.remove(world, k)
                        end
                    end
                    local rec = by_guid.rev_p2._rec
                    rec.pos = { 5, 1, 5 }
                    Bridge.return_standee_to_origin("rev_p2")
                    local got = nil
                    Bridge.claim_standee_for_card("Armored Revenant", "player2", { 3, 1, 3 }, function(ok, g)
                        got = ok and g or false
                    end)
                    if GLIDE == "delayed" then
                        assert.is_nil(got, "not claimed while it glides")
                        assert.are.equal(0, #rec.moves, "no claim flight against the glide")
                    end
                    frames()
                    frames()
                    assert.are.equal("rev_p2", got, "its own seat's model, once home (never Red's)")
                    assert.is_true(untouched("rev_1"))
                    assert.is_near(3, rec.pos[1], 1e-6, "and it ends at the point")
                end)

                it("a player's grab supersedes the glide: the mark is cleared at the drop", function()
                    walk(DB)
                    drop("rev_1", "Red", { 14.9, 1, 0 })
                    if GLIDE == "delayed" then
                        assert.is_true(Bridge.is_returning("rev_1"), "gliding home after the refusal")
                    end
                    drop("rev_1", "Red", { 5, 1, 5 })
                    assert.is_false(Bridge.is_returning("rev_1"), "the hand took it")
                    assert.are.equal("rev_1", deployed().guid)
                end)

                it("a legal drop ON THE BATTLEFIELD inside the seat's own quadrant is an answer", function()
                    walk(DB)
                    drop("rev_1", "Red", { 5, 1, -5 })
                    assert.are.equal("rev_1", deployed().guid, "x > 0, z < 0 but on the field")
                end)

                it(
                    "Dimension Breach: a scripted answer right after a refused drop never claims the gliding model",
                    function()
                        walk(DB)
                        drop("rev_1", "Red", { 14.9, 1, 0 })
                        State.resolve_decision({ destination = { 5, 1, 5 } })
                        frames()
                        frames()
                        local u = deployed()
                        assert.is_not_nil(u)
                        local want = (GLIDE == "delayed") and "rev_2" or "rev_1"
                        assert.are.equal(want, u.guid, "a parked copy, not the one gliding home")
                    end
                )
            end)

            describe("Q-B a model put back in its own tray area is no answer", function()
                for _, S in ipairs(SPELLS) do
                    local home = { S.home_x, 1.1, S.seat == "player1" and -17 or 17 }
                    local far = S.seat == "player1" and { 25, 1, -25 } or { -25, 1, 25 }
                    local other = S.seat == "player1" and { -25, 1, 25 } or { 25, 1, -25 }

                    it(
                        S.name .. ": a plain click (pick-up and drop in place): nothing said, nothing counted",
                        function()
                            walk(S)
                            local d = State.pending_decision
                            local n_said = #said
                            for _ = 1, 5 do
                                drop(S.model, S.color, home)
                            end
                            same_prompt(d, "clicks")
                            assert.are.equal(n_said, #said, "no line")
                            assert.is_nil(Spells._unit_handoff)
                            drop(S.model, S.color, { 5, 1, 5 })
                            assert.are.equal(S.model, deployed().guid, "and the real drop still works")
                        end
                    )

                    it(S.name .. ": put down elsewhere in its own tray area: home, no line, prompt as it is", function()
                        walk(S)
                        local d = State.pending_decision
                        local n_said = #said
                        drop(S.model, S.color, far)
                        same_prompt(d, "own area")
                        assert.are.equal(n_said, #said)
                        frames()
                        assert.is_near(S.home_x, by_guid[S.model]._rec.pos[1], 1e-6, "home")
                    end)

                    it(S.name .. ": off the table in the OTHER seat's area: a counted refusal, as before", function()
                        walk(S)
                        local d = State.pending_decision
                        drop(S.model, S.color, other)
                        assert.is_true(said_anything_about(S.name .. ": that point is not on the battlefield"))
                        assert.are_not.equal(d, State.pending_decision, "re-raised")
                    end)

                    it(S.name .. ": the clicks do not count toward the bound", function()
                        walk(S)
                        for _ = 1, 3 do
                            drop(S.model, S.color, home)
                        end
                        for _ = 1, 3 do
                            drop(S.model, S.color, { 14.9, 1, 0 })
                        end
                        assert.is_nil(deployed(), "three counted refusals only: no forfeit, no cancel")
                        assert.is_false(said_anything_about("still refused"))
                    end)

                    it(S.name .. ": a click on another card's model of that tray is silent too", function()
                        walk(S)
                        local d = State.pending_decision
                        local wrong_home =
                            { S.seat == "player1" and 21.5 or -21.5, 1.1, S.seat == "player1" and -17 or 17 }
                        drop(S.wrong, S.color, wrong_home)
                        same_prompt(d, "wrong card clicked")
                        assert.is_false(said_anything_about("That is not the unit"))
                    end)
                end

                it("Answer the Call: a click on the model in its tray is no answer either", function()
                    local ally =
                        State.add_test_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 } })
                    State.add_test_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 } })
                    Engagement.update()
                    State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
                    Phases._action_spell("player1", "Answer the Call", nil)
                    State.resolve_decision({ card_name = "Armored Revenant" })
                    State.resolve_decision({ target_id = ally })
                    local d = State.pending_decision
                    local n_said = #said
                    drop("rev_1", "Red", { 16.5, 1.1, -17 })
                    same_prompt(d, "ATC click")
                    assert.are.equal(n_said, #said, "no 'reinforcement range' line")
                end)
            end)

            describe("Q-B Mind Harvest says how many refused drops are left", function()
                it("counts down, then forfeits", function()
                    walk(MH)
                    drop("rev_p2", "Blue", { 14.9, 1, 0 })
                    assert.is_true(
                        said_anything_about(
                            "Mind Harvest: that point is not fully on the battlefield "
                                .. "(3 more refused drops and the unit is placed at the battlefield centre)"
                        ),
                        table.concat(said, " | ")
                    )
                    drop("rev_p2", "Blue", { 40, 1, 0 })
                    assert.is_true(
                        said_anything_about(
                            "Mind Harvest: that point is not on the battlefield "
                                .. "(2 more refused drops and the unit is placed at the battlefield centre)"
                        ),
                        table.concat(said, " | ")
                    )
                    drop("rev_p2", "Blue", { 14.9, 1, 0 })
                    assert.is_true(
                        said_anything_about("(1 more refused drop and the unit is placed at the battlefield centre)"),
                        table.concat(said, " | ")
                    )
                    drop("rev_p2", "Blue", { 14.9, 1, 0 })
                    assert.is_true(said_anything_about("gave up placement"))
                    assert.is_false(said_anything_about("(0 more"))
                end)

                it("Dimension Breach's line has no count", function()
                    walk(DB)
                    drop("rev_1", "Red", { 14.9, 1, 0 })
                    assert.is_true(said_anything_about("Dimension Breach: that point is not fully on the battlefield"))
                    assert.is_false(said_anything_about("more refused drop"))
                end)

                it("the marker flow's lines are unchanged (no idle model)", function()
                    for k = #world, 1, -1 do
                        if world[k].getName():find("Armored Revenant", 1, true) then
                            by_guid[world[k].getGUID()] = nil
                            table.remove(world, k)
                        end
                    end
                    walk(MH)
                    local mk = Phases._pending_position_spell.marker
                    mk._rec.pos = { 14.9, 1, 0 }
                    onObjectDrop("Blue", mk)
                    assert.is_true(said_anything_about("Mind Harvest: that point is not fully on the battlefield"))
                    assert.is_false(said_anything_about("more refused drop"))
                end)
            end)

            describe("Q-D cover", function()
                it(
                    "R9/R10 Mind Harvest: an origin-less Blue model picked up in BLUE's area is adopted and accepted",
                    function()
                        local _, loose_rec = place("loose_p2", "Armored Revenant", { -22, 1, 21 })
                        walk(MH)
                        onObjectPickUp("Blue", by_guid.loose_p2)
                        drop("loose_p2", "Blue", { 5, 1, 5 })
                        assert.are.equal("loose_p2", deployed().guid)
                        assert.is_truthy(tostring(loose_rec.notes):find("origin:-22.000,1.000,21.000", 1, true))
                    end
                )

                it("R9/R10 ... picked up in RED's area (the caster's): refused with the line", function()
                    place("loose_p2", "Armored Revenant", { 22, 1, -21 })
                    walk(MH)
                    onObjectPickUp("Blue", by_guid.loose_p2)
                    drop("loose_p2", "Blue", { 5, 1, 5 })
                    assert.is_nil(deployed())
                    assert.is_true(said_anything_about("not from your tray"))
                end)

                for _, S in ipairs(SPELLS) do
                    it(
                        S.name .. ": R12 between a refused drop and its re-raise nothing is handed off or tagged",
                        function()
                            walk(S)
                            drop(S.model, S.color, { 14.9, 1, 0 })
                            assert.is_nil(Spells._unit_handoff, "no hand-off")
                            local rec = by_guid[S.model]._rec
                            assert.is_nil(tostring(rec.notes):find("pending", 1, true), "no tag")
                            assert.is_near(S.home_x, rec.smooth[#rec.smooth][1], 1e-6, "sent home")
                            local rd = Spells.unit_drag(State.pending_decision)
                            assert.is_not_nil(rd, "re-armed")
                            assert.is_nil(rd.dropped_guid, "a fresh record")
                        end
                    )
                end
            end)

            describe("Answer the Call is untouched", function()
                it("its record still carries the ring, its own words and its caster", function()
                    local ally =
                        State.add_test_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 } })
                    State.add_test_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 } })
                    Engagement.update()
                    State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
                    Phases._action_spell("player1", "Answer the Call", nil)
                    State.resolve_decision({ card_name = "Armored Revenant" })
                    State.resolve_decision({ target_id = ally })
                    local rd = Spells.unit_drag(State.pending_decision)
                    assert.is_not_nil(rd)
                    assert.are.equal(ally, rd.ally_id)
                    assert.is_not_nil(Bridge._reinforcement_ring)
                    drop("xbow_1", "Red", { 7.8, 1, 0 })
                    assert.is_true(said_anything_about("That is not the unit this reinforcement deploys"))
                end)
            end)
        end
    )
end
