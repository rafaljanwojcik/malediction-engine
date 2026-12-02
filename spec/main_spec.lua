-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- These requires live at FILE scope, not inside describe("main"), and must stay
-- there. busted executes a describe's body when it RUNS that block, not when the
-- file loads -- so under --shuffle a sibling top-level describe can run first,
-- and anything that depended on describe("main") having already required the
-- engine got a nil global. That is exactly how describe("onLoad hot-seat
-- recompute") below went red on `State` (S24). At file scope the load happens
-- once, before any block runs, whatever order busted picks.
require("config")
require("state")
require("events")
require("phases")
require("bidding")
require("bridge")
require("ui")
-- Stub Setup before main loads (main.lua calls Setup.init_ui)
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
-- setup_compat and test_harness loaded via require order
require("main")

describe("main", function()
    before_each(function()
        State.init()
        Events.reset()
        Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }

        -- Replace JSON mock with a closure-based round-trip.
        local captured = nil
        _G.JSON.encode = function(val)
            captured = val
            return "ENCODED"
        end
        _G.JSON.decode = function(str)
            if str == "ENCODED" then
                return captured
            end
            if str == nil or str == "" then
                return nil
            end
            return {}
        end

        _G.printToAll = spy.new(function() end)
    end)

    describe("onLoad", function()
        it("initializes State on first load", function()
            onLoad("")
            assert.are.equal("setup", State.current_phase)
            assert.are.equal(1, State.round)
        end)

        it("handles nil saved_data", function()
            onLoad(nil)
            assert.are.equal("setup", State.current_phase)
            assert.are.equal(1, State.round)
        end)

        it("restores state from saved data", function()
            -- Set up state, save, then reload
            State.round = 3
            State.current_phase = "action"
            State.players.player1.echo = 8
            local saved = onSave()

            onLoad(saved)
            assert.are.equal(3, State.round)
            assert.are.equal("action", State.current_phase)
            assert.are.equal(8, State.players.player1.echo)
        end)

        it("calls printToAll with engine loaded message", function()
            onLoad("")
            assert.spy(_G.printToAll).was.called(1)
            local msg = _G.printToAll.calls[1].vals[1]
            assert.is_truthy(msg:find("Malediction engine loaded"))
        end)

        it("message includes round and phase", function()
            onLoad("")
            local msg = _G.printToAll.calls[1].vals[1]
            assert.is_truthy(msg:find("round: 1"))
            assert.is_truthy(msg:find("phase: setup"))
        end)

        it("rehydrates setup_ready decision on reload mid-setup", function()
            -- Save during the post-seeker-confirm pre-mulligan window:
            -- phase=setup, setup_started=true, no pending decision. The HUD
            -- needs a clickable Start-the-Game prompt after reload (callbacks
            -- aren't serialized).
            State.current_phase = "setup"
            State.setup_started = true
            State.players.player1.deck = { "A" }
            State.players.player2.deck = { "B" }
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.is_not_nil(State.pending_decision)
            assert.are.equal("setup_ready", State.pending_decision.type)
            assert.is_function(State.pending_decision.callback)
        end)

        it("does not rehydrate setup_ready before seeker confirmation", function()
            State.current_phase = "setup"
            State.setup_started = false -- still in seeker menu
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.is_nil(State.pending_decision)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B review -- reload while placement is in flight
    --
    -- Under D1, terrain + husk placement is the FIRST and longest
    -- physical-interaction phase, so it is the likeliest reload point in the
    -- whole game. Two things that do not survive a reload:
    --   * `Bridge._placement_keepout_zones_visible` is module state, and
    --     onLoad's `Global.setVectorLines({})` wipes the layer -- so the
    --     player comes back dropping pieces against four INVISIBLE 6" corner
    --     keep-outs, which is the exact defect the overlay was built to
    --     remove. The deployment-arc rehydration next to it cannot cover
    --     this: it is gated on `State.deployment_zone`, which is nil for the
    --     whole placement window by construction under D1;
    --   * `State.pending_decision`, so a save taken during the asynchronous
    --     D2 roll loses the prompt whose callback runs `Placement.start()`.
    -- Both are `Placement.rehydrate_after_reload()`'s job; onLoad's part is
    -- to ASK, on every reload that reaches the HUD block. (placement_spec owns
    -- what it does, including the two no-op cases.)
    -- =====================================================================
    describe("onLoad placement rehydration", function()
        local seen

        ---Minimal Placement stand-in. main_spec deliberately does not
        ---require("placement"); `Placement` is in tts_mock's ISOLATED_NAMES,
        ---so the file-level after_each puts it back exactly as it was.
        local function stub_placement()
            seen = 0
            _G.Placement = { -- luacheck: ignore 122
                rehydrate_after_reload = function()
                    seen = seen + 1
                    return true
                end,
            }
        end

        it("calls rehydrate_after_reload when placement is in flight", function()
            stub_placement()
            State.current_phase = "setup"
            State.setup_started = true
            State.placement._activated = true
            State.placement.stage = "terrain_1"
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.are.equal(1, seen, "a reload mid-placement must re-raise the keep-out layer")
        end)

        -- onLoad asks UNCONDITIONALLY and `rehydrate_after_reload` owns the
        -- "was placement in flight" predicate, returning false when there is
        -- nothing to do. Deliberate: `_activated and stage ~= "done"` already
        -- exists twice (onObjectPickUp below, phases.lua:133) and a third
        -- inline copy here is a third thing to keep in step. placement_spec
        -- covers both no-op cases.
        it("delegates the in-flight predicate to Placement instead of re-deriving it", function()
            stub_placement()
            State.current_phase = "deploy"
            State.setup_started = true
            State.placement._activated = true
            State.placement.stage = "done"
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.are.equal(1, seen)
        end)

        it("does not ask before the seeker menu is confirmed (the HUD block is skipped)", function()
            stub_placement()
            State.current_phase = "setup"
            State.setup_started = false
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.are.equal(0, seen)
        end)

        it("survives a build with no Placement module loaded", function()
            seen = 0
            _G.Placement = nil -- luacheck: ignore 122
            State.current_phase = "setup"
            State.setup_started = true
            local saved = onSave()
            State.init()

            assert.has_no.errors(function()
                onLoad(saved)
            end)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B review -- legacy integer `State.deployment_zone`
    --
    -- The deployment-arc rehydration raw-indexed `State.deployment_zone`.
    -- Indexing a NUMBER is a hard Lua error, and the site sits inside onLoad's
    -- `Wait.frames` block ABOVE the setup_ready rehydration -- so a save whose
    -- `deployment_zone` is a bare legacy integer threw and skipped the block
    -- that re-creates the only clickable prompt: the game came back with
    -- nothing to click. `Bridge._zone_id_for` already tolerates both shapes
    -- (bridge_spec covers its legacy branch); this site has to route through
    -- it rather than keep its own copy of the lookup.
    -- =====================================================================
    describe("onLoad with a legacy integer deployment_zone", function()
        it("does not throw", function()
            State.current_phase = "action"
            State.deployment_zone = 3
            local saved = onSave()
            State.init()

            assert.has_no.errors(function()
                onLoad(saved)
            end)
            assert.are.equal(3, State.deployment_zone)
        end)

        it("still reaches the setup_ready rehydration below it", function()
            State.current_phase = "setup"
            State.setup_started = true
            State.deployment_zone = 2
            State.players.player1.deck = { "A" }
            State.players.player2.deck = { "B" }
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.is_not_nil(State.pending_decision, "the throw used to skip the whole Wait.frames block")
            assert.are.equal("setup_ready", State.pending_decision.type)
        end)

        it("renders the arcs for a legacy integer zone", function()
            local shown = nil
            local saved_show = Bridge.show_deployment_zones
            Bridge.show_deployment_zones = function(active)
                shown = active
            end
            State.current_phase = "action"
            State.deployment_zone = 4
            local saved = onSave()
            State.init()

            onLoad(saved)
            Bridge.show_deployment_zones = saved_show

            assert.is_true(shown)
        end)
    end)

    -- Audit Item 3: the visibility writes are guarded by State.hot_seat ==
    -- false, but pending_decision (and its callback) doesn't survive
    -- save/load -- and State.init() sets hot_seat = true UNCONDITIONALLY on
    -- every onLoad, while the runtime XmlUI attribute survives a
    -- Global-script re-push. Without an unconditional reset here too, a
    -- colour painted before the reload/re-push stays stuck, hiding that
    -- panel from EVERY player (the seat it names is empty) forever.
    --
    -- This covers all four restricted panels, not just enginePrompt: the
    -- three card-pick popups are the ones carrying hidden information, and
    -- resetting only enginePrompt left them latched across a re-push.
    describe("onLoad visibility reset (Audit Item 3)", function()
        it("resets EVERY restricted panel's visibility unconditionally, mirroring the active=false reset", function()
            local ui_calls = {}
            local saved_set = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(ui_calls, { id = id, attr = attr, val = val })
            end

            onLoad("")

            _G.UI.setAttribute = saved_set

            assert.is_true(
                #UI_Decision.VISIBILITY_PANEL_IDS >= 4,
                "the restricted-panel list must still cover the prompt plus the three card-pick popups"
            )
            for _, panel_id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
                local found = false
                for _, c in ipairs(ui_calls) do
                    if c.id == panel_id and c.attr == "visibility" and c.val == "" then
                        found = true
                    end
                end
                assert.is_true(found, "onLoad must reset " .. panel_id .. ' visibility to "" alongside active=false')
            end
        end)

        -- S25 Stage C: the seat badge is the fifth thing on this panel whose
        -- runtime XmlUI attribute survives a Global-script re-push while the
        -- Lua state driving it does not. Same failure mode as the visibility
        -- attribute above, one step worse: a stale visibility hides the panel,
        -- a stale badge tells the player the wrong seat owns the prompt.
        it("clears the seat badge and re-arms the hand-off toast", function()
            local ui_calls = {}
            local saved_set = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(ui_calls, { id = id, attr = attr, val = val })
            end
            -- Paint a badge first, so a no-op onLoad cannot pass this.
            UI_Decision.show({ type = "mulligan", player_key = "player2", context = { hand = {} } })
            assert.is_not_nil(UI_Decision.get_seat_badge(), "precondition: a badge is painted")

            onLoad("")
            _G.UI.setAttribute = saved_set

            assert.is_nil(UI_Decision.get_seat_badge(), "the badge survived the reload naming a stale seat")
            local cleared = false
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptOwner" and c.attr == "active" and c.val == "false" then
                    cleared = true
                end
            end
            assert.is_true(cleared, "onLoad never hid enginePromptOwner -- the XmlUI attribute outlives the re-push")
        end)

        -- Structural, and deliberately so. The loop above walks
        -- UI_Decision.VISIBILITY_PANEL_IDS instead of naming four panel ids
        -- because a hand-copied reset is a reset that drifts -- the list is
        -- exported with exactly that comment on it. The badge clear was then
        -- written beside it as a pair of setAttribute literals anyway, in three
        -- separate places. Asserting the ATTRIBUTES here would keep passing
        -- through a fourth copy; asserting the CALL is what stops the drift.
        it("clears the badge through UI_Decision.clear_seat_badge, not its own copy of the literals", function()
            local real = UI_Decision.clear_seat_badge
            local n = 0
            UI_Decision.clear_seat_badge = function()
                n = n + 1
                real()
            end

            local ok, err = pcall(onLoad, "")

            UI_Decision.clear_seat_badge = real
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, n, "onLoad hand-copies the badge clear instead of calling the shared one")
        end)
    end)

    -- S27-D1 (NOT the D1 in docs/architecture/game_sequence.md -- that one is a
    -- closed S25 setup-order divergence).
    --
    -- onLoad appends the engine's XmlUI panels onto whatever document
    -- UI.getXml() hands back, and both comments in the reset block above (plus
    -- three more in lua/ui.lua) depend on one fact: the runtime XmlUI document
    -- SURVIVES a Global-script re-push. Both cannot hold without an
    -- idempotence guard -- the block gets
    -- appended a second time on the next re-push, a third on the one after.
    --
    -- Measured live in S27, not theorised: #UI.getXml() went 36731 -> 60225
    -- after ONE re-install, with enginePrompt, engineSwiftReaction,
    -- engineSpellPick and gameOverOverlay all present twice.
    --
    -- It is not cosmetic. UI.setAttribute resolves an id to exactly ONE
    -- element, so the reset loop directly above clears one copy and the ghost
    -- keeps whatever it was last showing -- and three of those four panels are
    -- the card-pick popups that carry hidden information.
    describe("engine XML install is idempotent (S27-D1)", function()
        local BASE = '<Panel id="hostMainMenu" active="true"><Text text="host" /></Panel>'
        local ENGINE_IDS = { "enginePrompt", "engineSwiftReaction", "engineSpellPick", "gameOverOverlay" }

        ---Count non-overlapping plain-text occurrences of `needle`.
        ---@param haystack string
        ---@param needle string
        ---@return integer
        local function count(haystack, needle)
            local n, pos = 0, 1
            while true do
                local s, e = string.find(haystack, needle, pos, true)
                if not s then
                    return n
                end
                n = n + 1
                pos = e + 1
            end
        end

        -- A live-ish XmlUI document: getXml returns what setXml last stored.
        -- That persistence is the whole defect -- the default tts_mock getXml
        -- returns "" every time, which is exactly why no existing spec could
        -- see the accumulation.
        ---@param initial string
        ---@param body function
        ---@return string document after `body` ran
        local function with_xml_doc(initial, body)
            local doc = initial
            local saved_get, saved_set = _G.UI.getXml, _G.UI.setXml
            _G.UI.getXml = function()
                return doc
            end
            _G.UI.setXml = function(xml)
                doc = xml
            end
            local ok, err = pcall(body)
            _G.UI.getXml, _G.UI.setXml = saved_get, saved_set
            assert.is_true(ok, tostring(err))
            return doc
        end

        it("installs each engine panel exactly once on a fresh document (0 prior installs)", function()
            local doc = with_xml_doc(BASE, function()
                onLoad("")
            end)

            assert.are.equal(BASE, string.sub(doc, 1, #BASE), "the host document must survive the install untouched")
            for _, id in ipairs(ENGINE_IDS) do
                assert.are.equal(1, count(doc, 'id="' .. id .. '"'), id .. " was not installed exactly once")
            end
        end)

        it("does not duplicate any engine id across repeated re-pushes (1 prior install)", function()
            local doc = with_xml_doc(BASE, function()
                onLoad("")
                onLoad("")
            end)

            for _, id in ipairs(ENGINE_IDS) do
                assert.are.equal(
                    1,
                    count(doc, 'id="' .. id .. '"'),
                    id .. " duplicated: setAttribute reaches one copy, the ghost keeps its hidden information"
                )
            end
            assert.are.equal(1, count(doc, 'id="hostMainMenu"'), "the host document was duplicated too")
        end)

        it("converges: five re-pushes leave the same document as one (N prior installs)", function()
            local once = with_xml_doc(BASE, function()
                onLoad("")
            end)
            local five = with_xml_doc(BASE, function()
                for _ = 1, 5 do
                    onLoad("")
                end
            end)

            assert.are.equal(#once, #five, "the document grew: " .. #once .. " -> " .. #five)
            -- is_true, not are.equal: a failed are.equal on two ~26 KB XML
            -- documents dumps both into the busted output.
            assert.is_true(once == five, "same length, different content")
        end)

        it("heals a session that already accumulated N blocks", function()
            -- Rebuild the corrupted document the way the live session made it:
            -- the installed suffix, repeated. A guard that only skips a second
            -- install would leave this one broken forever.
            local once = with_xml_doc(BASE, function()
                onLoad("")
            end)
            local suffix = string.sub(once, #BASE + 1)
            local corrupted = BASE .. suffix .. suffix .. suffix

            local healed = with_xml_doc(corrupted, function()
                onLoad("")
            end)

            assert.is_true(
                once == healed,
                "a document carrying three engine blocks must come back carrying one (got "
                    .. #healed
                    .. " chars, want "
                    .. #once
                    .. ")"
            )
        end)

        -- UI.getXml() does NOT hand back the string we fed setXml -- TTS
        -- re-serializes. The live S27 measurement proves it: one install added
        -- 23494 characters to the returned document against the 25843 we
        -- passed in. So the strip has to survive the round trip, and the
        -- dangerous rewrite is a self-closing sentinel coming back as an
        -- open/close pair: cutting at the first ">" would then leave a stray
        -- "</Panel>", and TTS discards a MALFORMED document whole, silently.
        ---@param xml string
        ---@return string
        local function serialize_like_tts(xml)
            local out = string.gsub(xml, "(<Panel[^>]-)%s*/>", "%1></Panel>")
            out = string.gsub(out, "<Panel ", "<Panel\n        ")
            return out
        end

        it("survives a serializer that expands self-closing tags and reflows attributes", function()
            local doc = BASE
            local saved_get, saved_set = _G.UI.getXml, _G.UI.setXml
            _G.UI.getXml = function()
                return doc
            end
            _G.UI.setXml = function(xml)
                doc = serialize_like_tts(xml)
            end

            local ok, err = pcall(function()
                onLoad("")
                onLoad("")
                onLoad("")
            end)

            _G.UI.getXml, _G.UI.setXml = saved_get, saved_set
            assert.is_true(ok, tostring(err))

            for _, id in ipairs(ENGINE_IDS) do
                assert.are.equal(1, count(doc, 'id="' .. id .. '"'), id .. " duplicated through the serializer")
            end
            -- The stray-close-tag check: every <Panel needs exactly one
            -- </Panel> once the serializer has expanded them all.
            assert.are.equal(
                count(doc, "<Panel"),
                count(doc, "</Panel>"),
                "unbalanced Panel tags -- TTS drops a malformed document whole and the engine UI never installs"
            )
        end)

        it("keeps XML that some other writer appended after the engine block", function()
            -- Rules out the cheap fix (truncate everything from the block's
            -- start to the end of the document), which silently eats it.
            local once = with_xml_doc(BASE, function()
                onLoad("")
            end)
            local trailer = '<Panel id="lateJoinerPanel" active="false" />'

            local doc = with_xml_doc(once .. trailer, function()
                onLoad("")
            end)

            assert.are.equal(1, count(doc, 'id="lateJoinerPanel"'), "a later appender's panel was swallowed")
            assert.are.equal(1, count(doc, 'id="enginePrompt"'), "the engine block was not de-duplicated")
        end)
    end)

    -- The engine paints its own "ACTIVATED" marker on each standee
    -- (hud_compat.lua) because 394 of the mod's 468 standee scripts no longer
    -- render the model-side icon. Those markers are obj.createButton buttons,
    -- which TTS saves with the OBJECT, while `exhausted` comes back from
    -- saved_data — two independent restore paths that can disagree, and
    -- nothing else on the load path re-paints.
    describe("onLoad activated-marker resync", function()
        it("resyncs markers AFTER state restore, so it sees the restored units", function()
            -- Ordering is the whole point: a resync placed before
            -- State.deserialize would run against an empty State.units and
            -- silently repaint nothing. Capture what the resync could see.
            local seen = nil
            _G.HudCompat = {
                resync_activated_labels = function()
                    seen = {}
                    for uid, u in pairs(State.units) do
                        seen[uid] = u.exhausted
                    end
                end,
            }
            State.add_test_unit({ unit_id = "u_ex", guid = "g_ex", exhausted = true })
            State.add_test_unit({ unit_id = "u_ready", guid = "g_ready", exhausted = false })
            local saved = onSave()
            State.init()

            onLoad(saved)

            assert.is_not_nil(seen, "onLoad must resync the activated markers")
            assert.is_true(seen.u_ex)
            assert.is_false(seen.u_ready)
        end)

        it("onActivatedLabelClick exists as a bindable no-op", function()
            -- TTS refuses to attach a button whose click_function is unbound,
            -- so the marker silently fails to paint if this global goes away.
            -- Read through _G: the name is whitelisted for lua/ but not for
            -- spec/, and going through _G keeps luacheck honest either way.
            assert.is_function(_G.onActivatedLabelClick)
            assert.has_no.errors(function()
                _G.onActivatedLabelClick(nil, "Red", false)
            end)
        end)
    end)

    -- Audit Item 1: UI_Decision.show has no terminal else, so an
    -- unrecognized decision type fell through and rendered nothing --
    -- silently. Since State.set_pending_decision assigns
    -- State.pending_decision BEFORE firing the UI hook regardless of
    -- whether anything could render it, the decision-queue drain's loop
    -- condition (pending_decision == nil) read the unrenderable entry as
    -- "a prompt is on screen" and never promoted anything else: one
    -- unrenderable type parks the WHOLE queue behind an invisible prompt.
    -- The hook (wired here in main.lua) must treat show()'s `false` return
    -- as a refusal: clear the decision and let the drain continue.
    describe("decision UI hook refusal path (Audit Item 1)", function()
        it("an unrenderable queued decision is dropped and the drain continues to the next queued entry", function()
            onLoad("")

            State.enqueue_decision({
                type = "totally_bogus_type_no_handler",
                player_key = "player1",
                context = {},
                callback = function() end,
            })

            State.enqueue_decision({
                type = "setup_ready",
                player_key = "player1",
                context = {},
                callback = function() end,
            })

            assert.is_not_nil(State.pending_decision, "the queue must not be parked behind the unrenderable entry")
            assert.are.equal("setup_ready", State.pending_decision.type)
        end)

        it("a plain (non-queued) unrenderable decision is cleared rather than left stuck forever", function()
            onLoad("")

            State.set_pending_decision({
                type = "another_bogus_type",
                player_key = "player1",
                context = {},
                callback = function() end,
            })

            assert.is_nil(State.pending_decision, "a plain unrenderable decision must not be left stuck pending")
        end)
    end)

    -- Re-audit Item 7: the refusal path (decision types with no
    -- UI_Decision.show branch) correctly frees the slot, but silently drops
    -- the decision's callback. Fire-and-forget raisers are fine with that;
    -- a raiser that mutated state BEFORE prompting (e.g. last_wail restoring
    -- 1 HP and opening a sub-activation, effects/legacies.lua:1620-1625)
    -- needs a chance to undo that mutation when its prompt turns out to be
    -- unrenderable. `decision.on_refused`, if present, is now called before
    -- the slot is cleared.
    describe("decision UI hook refusal path (Re-audit Item 7 -- on_refused escape hatch)", function()
        it("calls on_refused before clearing an unrenderable decision", function()
            onLoad("")

            local refused_with
            State.set_pending_decision({
                type = "totally_bogus_type_no_handler",
                player_key = "player1",
                context = {},
                on_refused = function(d)
                    refused_with = d
                end,
                callback = function() end,
            })

            assert.is_not_nil(refused_with, "on_refused must run before the slot is cleared")
            assert.are.equal("totally_bogus_type_no_handler", refused_with.type)
            assert.is_nil(State.pending_decision)
        end)

        it("a refusal with no on_refused behaves exactly as before (cleared, no crash)", function()
            onLoad("")

            local ok = pcall(State.set_pending_decision, {
                type = "still_bogus_no_handler",
                player_key = "player1",
                context = {},
                callback = function() end,
            })

            assert.is_true(ok)
            assert.is_nil(State.pending_decision)
        end)
    end)

    -- 2026-08-03 third re-audit Item 5: this refusal branch used to call
    -- d.on_refused(d) BARE and clear the slot UNCONDITIONALLY, unlike
    -- state.lua's mirror branches -- pcall it and identity-guard the clear,
    -- folded into the SAME one-shot _resolved/_refused flags state.lua uses.
    describe("decision UI hook refusal path (2026-08-03 third re-audit Item 5)", function()
        it("a throwing on_refused does not escape (pcall'd, mirrors state.lua)", function()
            onLoad("")

            local ok = pcall(State.set_pending_decision, {
                type = "totally_bogus_type_no_handler",
                player_key = "player1",
                context = {},
                on_refused = function()
                    error("on_refused itself blew up")
                end,
                callback = function() end,
            })

            assert.is_true(ok, "a throwing on_refused must not escape the refusal branch")
            assert.is_nil(State.pending_decision)
        end)

        it(
            "a throwing on_refused does not get invoked a SECOND time by set_pending_decision's own "
                .. "hook-throw branch one level up",
            function()
                onLoad("")

                local refused_count = 0
                State.set_pending_decision({
                    type = "totally_bogus_type_no_handler",
                    player_key = "player1",
                    context = {},
                    on_refused = function()
                        refused_count = refused_count + 1
                        error("on_refused itself blew up")
                    end,
                    callback = function() end,
                })

                assert.are.equal(
                    1,
                    refused_count,
                    "on_refused must fire exactly once -- not again via set_pending_decision's outer pcall"
                )
            end
        )

        it(
            "a legitimate prompt raised from inside on_refused survives the refusal branch's trailing clear "
                .. "(identity-guarded, mirrors state.lua)",
            function()
                onLoad("")

                State.set_pending_decision({
                    type = "totally_bogus_type_no_handler",
                    player_key = "player1",
                    context = {},
                    on_refused = function()
                        State.set_pending_decision({
                            type = "setup_ready",
                            player_key = "player1",
                            context = {},
                            callback = function() end,
                        })
                    end,
                    callback = function() end,
                })

                assert.is_not_nil(
                    State.pending_decision,
                    "on_refused's own promotion must survive the refusal branch's trailing clear"
                )
                assert.are.equal("setup_ready", State.pending_decision.type)
            end
        )
    end)

    describe("onSave", function()
        it("returns encoded state", function()
            onLoad("")
            local result = onSave()
            assert.are.equal("ENCODED", result)
        end)

        it("round-trips state through save/load", function()
            State.round = 5
            State.current_phase = "deploy"
            State.players.player2.mastery = 25

            local saved = onSave()
            State.init() -- reset
            onLoad(saved)

            assert.are.equal(5, State.round)
            assert.are.equal("deploy", State.current_phase)
            assert.are.equal(25, State.players.player2.mastery)
        end)
    end)

    -- =========================================================
    -- onObjectEnterZone
    -- =========================================================

    describe("onObjectEnterZone", function()
        local original_getObjectFromGUID
        local resolve_spy
        local confirm_spy

        before_each(function()
            original_getObjectFromGUID = _G.getObjectFromGUID
            -- Set up Bridge bid zone GUIDs
            Bridge._bid_zone_guids = { player1 = "bz_p1", player2 = "bz_p2" }
            Bridge._bid_card_objects = { player1 = nil, player2 = nil }

            -- resolve_spy tracks final resolution; confirm_spy tracks the
            -- intermediate confirm prompt that valid-card drops now trigger.
            resolve_spy = spy.on(UI_Decision, "resolve")
            confirm_spy = spy.on(UI_Decision, "show_bid_confirm")
        end)

        after_each(function()
            _G.getObjectFromGUID = original_getObjectFromGUID
            UI_Decision.resolve:revert()
            UI_Decision.show_bid_confirm:revert()
            State.pending_decision = nil
        end)

        it("ignores non-bid zones", function()
            State.pending_decision = { type = "setup_bid", player_key = "player1" }
            local zone = _tts_mock.make_object({ guid = "other_zone" })
            local card = _tts_mock.make_object({ type = "Card" })

            onObjectEnterZone(zone, card)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("ignores non-Card objects", function()
            State.pending_decision = { type = "setup_bid", player_key = "player1" }
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            local token = _tts_mock.make_object({ type = "Generic", guid = "bz_p1" })
            token.getGUID = function()
                return "bz_p1"
            end
            zone.getGUID = function()
                return "bz_p1"
            end

            onObjectEnterZone(zone, token)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("ignores when no pending decision", function()
            State.pending_decision = nil
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({ type = "Card" })

            onObjectEnterZone(zone, card)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("ignores non-bid decision types", function()
            State.pending_decision = { type = "mulligan", player_key = "player1" }
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "SomeCard"
                end,
            })

            State.players.player1.hand = { "SomeCard" }
            onObjectEnterZone(zone, card)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("resolves setup_bid when valid card enters zone", function()
            State.players.player1.hand = { "Alpha", "Beta" }
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function() end,
            }

            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Alpha"
                end,
            })

            _G.getObjectFromGUID = function(guid)
                if guid == "bz_p1" then
                    return _tts_mock.make_object({ guid = "bz_p1" })
                end
                return original_getObjectFromGUID(guid)
            end

            onObjectEnterZone(zone, card)
            -- Valid drop shows the confirm prompt instead of resolving the
            -- bid immediately; the player chooses Confirm or Return afterward.
            assert.spy(confirm_spy).was.called(1)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("warns and rejects wrong player's card", function()
            State.players.player1.hand = {}
            State.players.player2.hand = { "EnemyCard" }
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function() end,
            }

            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "EnemyCard"
                end,
            })

            onObjectEnterZone(zone, card)
            assert.spy(resolve_spy).was_not.called()
            assert.spy(_G.printToAll).was.called()
        end)

        it("resolves initiative_bid_challenger when valid card enters zone", function()
            State.players.player1.hand = { "BidCard" }
            State.pending_decision = {
                type = "initiative_bid_challenger",
                player_key = "player1",
                callback = function() end,
            }

            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "BidCard"
                end,
            })

            _G.getObjectFromGUID = function(guid)
                if guid == "bz_p1" then
                    return _tts_mock.make_object({ guid = "bz_p1" })
                end
                return original_getObjectFromGUID(guid)
            end

            onObjectEnterZone(zone, card)
            assert.spy(confirm_spy).was.called(1)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("silently ignores unrecognized card (engine-moved relics, etc.)", function()
            -- A card not in either player's hand reaching the bid zone is
            -- almost always engine-animated (e.g. "From Deck" relic claim
            -- clipping through the zone), not a player drop. Don't advance
            -- the bid and don't surface a noisy "Unrecognized card" warning.
            State.players.player1.hand = { "Alpha" }
            State.players.player2.hand = { "Beta" }
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function() end,
            }

            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Nonexistent"
                end,
            })

            onObjectEnterZone(zone, card)
            assert.spy(resolve_spy).was_not.called()
            assert.spy(_G.printToAll).was_not.called()
        end)

        -- =====================================================
        -- S25 Stage C (D12): the blind bid.
        --
        -- game_rules.md:102 / :117 -- "place one card face-down". The
        -- confirm-time flip in UI_Decision.resolve_bid_confirm leaves the card
        -- face-up on a SHARED zone (Bridge._bid_zone_guids maps both player
        -- keys to the same spawned GUID) for as long as the bidder takes to
        -- press Confirm. That is the leak this closes; the confirm-time flip
        -- stays as a backstop.
        -- =====================================================

        it("conceals the bid card the moment it lands, not at Confirm time", function()
            State.players.player1.hand = { "Alpha" }
            State.pending_decision = { type = "setup_bid", player_key = "player1", callback = function() end }
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Alpha"
                end,
            })
            local conceal_spy = spy.on(Bridge, "conceal_bid_card")
            onObjectEnterZone(zone, card)
            assert.spy(conceal_spy).was.called_with(card)
            Bridge.conceal_bid_card:revert()
        end)

        it("the card is physically face-down before any player interaction", function()
            -- The end state is the claim, not the call: the confirm dialog can
            -- sit on screen indefinitely, so a flip that waits for it leaves
            -- the window open for however long the bidder deliberates. After
            -- onObjectEnterZone returns, nothing has been clicked yet -- and
            -- the card must already be face-down.
            State.players.player1.hand = { "Alpha" }
            State.pending_decision = { type = "setup_bid", player_key = "player1", callback = function() end }
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local rot_z = 0
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Alpha"
                end,
            })
            card.getRotation = function()
                return { x = 0, y = 0, z = rot_z }
            end
            card.setRotation = function(r)
                rot_z = r.z or r[3] or 0
            end
            onObjectEnterZone(zone, card)
            assert.are.equal(180, rot_z, "the card is still face-up on a shared zone with the prompt already up")
        end)

        it("does NOT conceal a card that failed the ownership check", function()
            -- That card belongs to the other player and is being handed back;
            -- flipping it face-down would be the engine hiding a card nobody
            -- bid, on a zone the owner now has to fish it out of.
            State.players.player1.hand = {}
            State.players.player2.hand = { "EnemyCard" }
            State.pending_decision = { type = "setup_bid", player_key = "player1", callback = function() end }
            local zone = _tts_mock.make_object({ guid = "bz_p1" })
            zone.getGUID = function()
                return "bz_p1"
            end
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "EnemyCard"
                end,
            })
            local conceal_spy = spy.on(Bridge, "conceal_bid_card")
            onObjectEnterZone(zone, card)
            assert.spy(conceal_spy).was_not.called()
            Bridge.conceal_bid_card:revert()
        end)
    end)

    -- onObjectLeaveZone is intentionally not defined: the bid-card flip is
    -- issued when the card ENTERS the bid zone (Bridge.conceal_bid_card, which
    -- re-issues itself once a still-held card is released) and again
    -- statically in UI_Decision.resolve_bid_confirm after the card has settled
    -- (TTS reverts setRotation on drop for still-held cards).

    -- =========================================================
    -- onObjectDrop (deploy phase)
    -- =========================================================

    describe("onObjectDrop", function()
        local resolve_spy

        before_each(function()
            resolve_spy = spy.on(UI_Decision, "resolve")
            -- Set up CARD_DB for deploy tests
            _G.CARD_DB = _G.CARD_DB or {}
            CARD_DB["Soldier"] = {
                card_type = "unit",
                echo_cost = 5,
                name = "Soldier",
                stats = {
                    accuracy = 3,
                    power_hit = 4,
                    power_graze = 2,
                    range = 0,
                    speed = 5,
                    defense = 10,
                    health = 8,
                },
            }
            CARD_DB["Heal Spell"] = {
                card_type = "channel",
                echo_cost = 2,
                name = "Heal Spell",
            }
        end)

        after_each(function()
            UI_Decision.resolve:revert()
            State.pending_decision = nil
        end)

        it("ignores non-deploy phase", function()
            State.current_phase = "action"
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
            local card = _tts_mock.make_object({ type = "Card" })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("ignores non-Card objects", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
            local token = _tts_mock.make_object({ type = "Generic" })
            onObjectDrop("Red", token)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("ignores wrong decision type", function()
            State.current_phase = "deploy"
            State.pending_decision = { type = "mulligan", player_key = "player1" }
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Soldier"
                end,
            })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
        end)

        it("rejects wrong player's card", function()
            State.current_phase = "deploy"
            State.players.player1.hand = {}
            State.players.player2.hand = { "Soldier" }
            State.pending_decision = {
                type = "deploy_select",
                player_key = "player1",
                callback = function() end,
            }
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Soldier"
                end,
            })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
            assert.spy(_G.printToAll).was.called()
        end)

        it("rejects non-unit card type", function()
            State.current_phase = "deploy"
            State.players.player1.hand = { "Heal Spell" }
            State.players.player1.echo = 10
            State.pending_decision = {
                type = "deploy_select",
                player_key = "player1",
                callback = function() end,
            }

            _G.getObjectFromGUID = function()
                return _tts_mock.make_object({
                    getPosition = function()
                        return { x = 0, y = 2, z = 0 }
                    end,
                })
            end

            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Heal Spell"
                end,
            })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
            assert.spy(_G.printToAll).was.called()
        end)

        it("rejects insufficient echo", function()
            State.current_phase = "deploy"
            State.players.player1.hand = { "Soldier" }
            State.players.player1.echo = 2
            State.pending_decision = {
                type = "deploy_select",
                player_key = "player1",
                callback = function() end,
            }

            _G.getObjectFromGUID = function()
                return _tts_mock.make_object({
                    getPosition = function()
                        return { x = 0, y = 2, z = 0 }
                    end,
                })
            end

            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Soldier"
                end,
            })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
            assert.spy(_G.printToAll).was.called()
        end)

        it("shows deploy_confirm with card_name and drop position (not auto-resolve)", function()
            State.current_phase = "deploy"
            State.players.player1.hand = { "Soldier" }
            State.players.player1.echo = 10
            State.round = 1
            State.deployment_zone = nil
            State.pending_decision = {
                type = "deploy_select",
                player_key = "player1",
                callback = function() end,
            }

            local show_confirm_spy = spy.on(UI_Decision, "show_deploy_confirm")

            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Soldier"
                end,
                getPosition = function()
                    return { x = 5, y = 1, z = -10 }
                end,
            })

            onObjectDrop("Red", card)
            -- No immediate resolve; the player explicitly confirms via the dialog.
            assert.spy(resolve_spy).was_not.called()
            assert.spy(show_confirm_spy).was.called(1)
            local args = show_confirm_spy.calls[1].vals
            assert.are.equal("player1", args[1])
            assert.are.equal("Soldier", args[2])
            assert.is_not_nil(args[4])
            UI_Decision.show_deploy_confirm:revert()
        end)

        it("ignores when no pending decision", function()
            State.current_phase = "deploy"
            State.pending_decision = nil
            local card = _tts_mock.make_object({
                type = "Card",
                getName = function()
                    return "Soldier"
                end,
            })
            onObjectDrop("Red", card)
            assert.spy(resolve_spy).was_not.called()
        end)

        -- S99 F1 (measured live): a card let go over the hand strip is already
        -- back among `Player[color].getHandObjects()` when TTS fires
        -- onObjectDrop. It was never played: no door may answer it.
        describe("a card released back into a hand (S99 F1)", function()
            local card

            local function hold_in_hand(color)
                rawset(Player, color, {
                    color = color,
                    getHandObjects = function()
                        return { card }
                    end,
                })
            end

            before_each(function()
                card = _tts_mock.make_object({
                    type = "Card",
                    getName = function()
                        return "Soldier"
                    end,
                    getPosition = function()
                        return { x = -2.4, y = 4.1, z = -25.8 }
                    end,
                })
                State.players.player1.hand = { "Soldier" }
                State.players.player1.echo = 10
                State.round = 1
            end)

            after_each(function()
                rawset(Player, "Red", nil)
                rawset(Player, "Blue", nil)
            end)

            it("raises no deploy confirm while staging", function()
                State.current_phase = "deploy"
                State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
                local show_confirm_spy = spy.on(UI_Decision, "show_deploy_confirm")
                hold_in_hand("Red")
                onObjectDrop("Red", card)
                assert.spy(show_confirm_spy).was_not.called()
                -- control: the same card, same state, lying on the table
                rawset(Player, "Red", nil)
                onObjectDrop("Red", card)
                assert.spy(show_confirm_spy).was.called(1)
                UI_Decision.show_deploy_confirm:revert()
            end)

            it("is found in the other seat's hand too (hot seat: one host, two hands)", function()
                State.current_phase = "deploy"
                State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
                local show_confirm_spy = spy.on(UI_Decision, "show_deploy_confirm")
                hold_in_hand("Blue")
                onObjectDrop("Red", card)
                assert.spy(show_confirm_spy).was_not.called()
                UI_Decision.show_deploy_confirm:revert()
            end)

            it("casts nothing and prints nothing in the action phase", function()
                CARD_DB["Heal Spell"].card_type = "channel"
                card.getName = function()
                    return "Heal Spell"
                end
                State.players.player1.hand = { "Heal Spell" }
                State.current_phase = "action"
                State.pending_decision = { type = "action_choose_action", player_key = "player1" }
                local detect_spy = spy.on(Bridge, "detect_zone_card")
                hold_in_hand("Red")
                onObjectDrop("Red", card)
                assert.spy(detect_spy).was_not.called()
                assert.spy(resolve_spy).was_not.called()
                -- control: on the table the action door does look at the card
                rawset(Player, "Red", nil)
                onObjectDrop("Red", card)
                assert.spy(detect_spy).was.called()
                Bridge.detect_zone_card:revert()
            end)

            -- The bot's item delivery (bot.lua M6S1): the same door, no colour,
            -- the card still listed in its hand. Caught by s93_bot_items W2.
            it("a scripted delivery with no colour is a play, hand or not", function()
                State.current_phase = "deploy"
                State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
                local show_confirm_spy = spy.on(UI_Decision, "show_deploy_confirm")
                hold_in_hand("Red")
                onObjectDrop(nil, card)
                assert.spy(show_confirm_spy).was.called(1)
                UI_Decision.show_deploy_confirm:revert()
            end)

            it("a standee is never treated as a hand card", function()
                State.current_phase = "deploy"
                State.pending_decision = { type = "deploy_select", player_key = "player1", callback = function() end }
                local token = _tts_mock.make_object({ type = "Generic" })
                rawset(Player, "Red", {
                    getHandObjects = function()
                        error("not asked for a non-card")
                    end,
                })
                assert.has_no.errors(function()
                    onObjectDrop("Red", token)
                end)
            end)
        end)
    end)

    -- =========================================================
    -- onObjectDrop -> standee-name matching during deploy_place.
    --
    -- Task A6: main.lua used to carry its own byte-identical copy of the
    -- standee alias table and matcher. The call site now delegates to
    -- Bridge.standee_name_matches so there is exactly ONE alias table.
    --
    -- The "alias added to Bridge at runtime" test is the one that makes the
    -- de-duplication observable: with a private table back in main.lua the
    -- injected alias is invisible, no staged card matches, and the standee
    -- snaps back. Everything else here is a behaviour lock -- the names that
    -- matched before the delete must still match after it, including the
    -- alias-only names (a lost alias is exactly how claim_standee_for_card
    -- fails to find a model) and the " <digits>" duplicate suffix TTS adds.
    -- Driven through the real onObjectDrop entry point, not the matcher.
    -- =========================================================

    describe("onObjectDrop deploy_place standee matching", function()
        local show_spy
        local orig_show

        ---Stage `names` for player1 the way Bridge.stage_deploy_card would.
        local function stage(names)
            State.deploy_state = { sub_phase = "placing", staged = { player1 = {}, player2 = {} } }
            for _, n in ipairs(names) do
                table.insert(State.deploy_state.staged.player1, { card_name = n, echo_paid = 0 })
            end
        end

        ---Drop a standee named `name` through the real TTS callback.
        local function drop_standee(name)
            local obj = _tts_mock.make_object({
                guid = "std001",
                type = "Custom_Model",
                getName = function()
                    return name
                end,
            })
            onObjectDrop("Red", obj)
            return obj
        end

        before_each(function()
            State.current_phase = "deploy"
            -- Terrain/husk placement finished back in setup, so the drop is
            -- not intercepted by the placement state machine.
            State.placement = { stage = "done", turn = 1, skip_request = { p1 = false, p2 = false } }
            State.pending_decision = {
                type = "deploy_place",
                player_key = "player1",
                callback = function() end,
            }
            -- Stub (not spy.on) so the real show_place_confirm never latches
            -- ui.lua's file-local _place_confirm, which has no reset export
            -- and would make every later drop a no-op.
            orig_show = UI_Decision.show_place_confirm
            show_spy = spy.new(function() end)
            UI_Decision.show_place_confirm = show_spy
        end)

        after_each(function()
            UI_Decision.show_place_confirm = orig_show
            State.pending_decision = nil
            State.deploy_state = nil
        end)

        it("matches an exact standee name", function()
            stage({ "Citadel Crossbowman" })
            drop_standee("Citadel Crossbowman")
            assert.spy(show_spy).was.called(1)
            local args = show_spy.calls[1].vals
            assert.are.equal("player1", args[1])
            assert.are.equal(1, args[2])
            assert.are.equal("Citadel Crossbowman", args[3])
        end)

        it("strips the TTS duplicate-suffix before matching", function()
            stage({ "Soldier", "Citadel Crossbowman" })
            drop_standee("Citadel Crossbowman 2")
            assert.spy(show_spy).was.called(1)
            local args = show_spy.calls[1].vals
            assert.are.equal(2, args[2])
            assert.are.equal("Citadel Crossbowman", args[3])
        end)

        it("matches a name that only resolves through an alias", function()
            -- "Efigy of Chaos" is the mod-side Nickname typo; the staged card
            -- carries the canonical CARD_DB name. Without the alias table this
            -- drop finds nothing and snaps back.
            stage({ "Effigy of Chaos" })
            drop_standee("Efigy of Chaos")
            assert.spy(show_spy).was.called(1)
            assert.are.equal("Effigy of Chaos", show_spy.calls[1].vals[3])
        end)

        it("matches an aliased name that also carries a numeric suffix", function()
            stage({ "Farsight Ambusher" })
            drop_standee("Fasrsight Ambusher 3")
            assert.spy(show_spy).was.called(1)
            assert.are.equal("Farsight Ambusher", show_spy.calls[1].vals[3])
        end)

        it("picks up an alias added to Bridge.STANDEE_NAME_ALIASES (single source of truth)", function()
            -- Proves main.lua reads Bridge's table rather than a private copy.
            -- _tts_mock.restore() reverts the injected key (Bridge is isolated
            -- and its nested tables are refilled), so no cleanup is needed.
            Bridge.STANDEE_NAME_ALIASES["Sordier"] = "Soldier"
            stage({ "Soldier" })
            drop_standee("Sordier 1")
            assert.spy(show_spy).was.called(1)
            assert.are.equal("Soldier", show_spy.calls[1].vals[3])
        end)

        it("rejects a standee matching no staged card", function()
            stage({ "Soldier" })
            drop_standee("Some Other Model")
            assert.spy(show_spy).was_not.called()
            assert.spy(_G.printToAll).was.called()
        end)
    end)
end)

-- =========================================================
-- onLoad hot-seat recompute.
--
-- THE LANDMINE these exist for: State.init() re-forces hot_seat = true on
-- EVERY onLoad, and onLoad runs again on every Global-script re-push in a
-- live session. A writer that only ran once at game start would therefore
-- let a mid-game re-push drop a genuine two-human game back into hot-seat
-- mode, silently disarming the whole per-seat prompt layer in lua/ui.lua
-- (12 readers, click gate included) with no visible symptom. Testing the
-- setter or the detector in isolation cannot catch that -- only running the
-- load path AFTER a detected `false` can.
-- =========================================================
describe("onLoad hot-seat recompute", function()
    local original_Player
    local seated

    before_each(function()
        State.init()
        seated = { Red = false, Blue = false }
        original_Player = _G.Player
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    seated = seated[color] == true,
                    changeColor = function() end,
                }
            end,
        })
        _G.printToAll = function() end

        -- The default JSON mock stringifies every table to "{}" and decodes
        -- back to an EMPTY table, so an onSave/onLoad round-trip silently
        -- carries no state at all -- a saved-data test written against it
        -- passes without deserialize ever seeing the field it claims to
        -- test. Same closure round-trip the describe("main") block installs.
        local captured = nil
        _G.JSON.encode = function(val)
            captured = val
            return "ENCODED"
        end
        _G.JSON.decode = function(str)
            if str == "ENCODED" then
                return captured
            end
            if str == nil or str == "" then
                return nil
            end
            return {}
        end
    end)

    after_each(function()
        _G.Player = original_Player
        State.pending_decision = nil
        State._on_pending_decision = nil
    end)

    it("both seats occupied at load -> hot seat OFF", function()
        seated.Red = true
        seated.Blue = true

        onLoad("")

        assert.is_false(State.hot_seat)
    end)

    it("solo (nobody seated) -> load leaves hot seat ON, unchanged", function()
        onLoad("")
        assert.is_true(State.hot_seat)
    end)

    it("one seat occupied at load -> hot seat stays ON", function()
        seated.Red = true
        onLoad("")
        assert.is_true(State.hot_seat)
    end)

    it("REGRESSION: a mid-game script re-push must not flip an online game back to hot seat", function()
        -- The exact live sequence: two humans seated, detection has already
        -- run and stored false, then the engine script is re-pushed --
        -- which runs State.init() (hot_seat = true again) and then the whole
        -- onLoad path.
        seated.Red = true
        seated.Blue = true
        Bridge.refresh_hot_seat()
        assert.is_false(State.hot_seat, "precondition: detection stored false before the re-push")

        State.init()
        assert.is_true(State.hot_seat, "precondition: State.init re-forces the pre-detection default")

        onLoad("")

        assert.is_false(
            State.hot_seat,
            "the re-push silently dropped an online game into hot-seat mode -- "
                .. "the recompute is missing from, or misplaced on, the load path"
        )
    end)

    it("REGRESSION: a hot_seat=false restored from saved data is re-derived, not trusted", function()
        -- The saved value describes who was seated in a PREVIOUS session.
        -- Reloading that save alone (nobody else at the table) must not
        -- leave the surviving human locked out of the other seat's prompts.
        seated.Red = true
        seated.Blue = true
        Bridge.refresh_hot_seat()
        local saved = onSave()

        seated.Blue = false -- the second human is gone this session

        onLoad(saved)

        assert.is_true(State.hot_seat, "a stale saved false must be recomputed from the LIVE seat map")
    end)

    -- The observable consequence, not just the flag: ui.lua's server-side
    -- click gate (_prompt_owner_ok) is a module-local, so it is exercised
    -- the only way a player can -- by clicking the HUD button.
    describe("downstream reader: the ui.lua click gate goes live", function()
        ---Raise a real owned prompt through the production path (the hook
        ---main.lua installs on onLoad), which is what sets ui.lua's
        ---_current_prompt_owner.
        ---@return function resolved_count
        local function raise_player1_prompt()
            local resolved = 0
            State.set_pending_decision({
                type = "setup_ready",
                player_key = "player1", -- Red
                context = {},
                callback = function()
                    resolved = resolved + 1
                end,
            })
            assert.is_not_nil(State.pending_decision, "precondition: the prompt must actually be on screen")
            return function()
                return resolved
            end
        end

        it("two seated humans: player2's colour cannot click player1's prompt, player1's can", function()
            seated.Red = true
            seated.Blue = true
            onLoad("")
            assert.is_false(State.hot_seat, "precondition: detection must have turned the per-seat layer on")

            local resolved = raise_player1_prompt()

            onDecisionBtn1({ color = "Blue" })
            assert.are.equal(0, resolved(), "Blue resolved a prompt owned by Red -- the click gate is inert")
            assert.is_not_nil(State.pending_decision, "the prompt must still be waiting for its owner")

            onDecisionBtn1({ color = "Red" })
            assert.are.equal(1, resolved(), "the owner's own click must still resolve")
        end)

        it("solo play is unchanged: a click from any colour still resolves", function()
            onLoad("")
            assert.is_true(State.hot_seat)

            local resolved = raise_player1_prompt()

            onDecisionBtn1({ color = "Blue" })
            assert.are.equal(1, resolved(), "hot-seat play must never gate clicks -- there is only one human")
        end)
    end)
end)

-- =========================================================
-- S25 Stage C (D4 / D5): the LOAD-TIME DECISION_BTN_CHOICES literals for the
-- two turn-order prompts.
--
-- Deliberately in THIS file rather than spec/ui_spec.lua. DECISION_BTN_CHOICES
-- is a ui.lua upvalue that _tts_mock cannot reach, and _show_deploy_order /
-- _show_action_first_activator overwrite the entry for their type on every
-- render -- so once ui_spec has rendered one of these prompts, the load-time
-- literal is gone for the rest of that file and an assertion on it there passes
-- (or fails) on test order, not on the code. busted insulates spec FILES from
-- one another and restores package.loaded per file, so ui.lua is freshly loaded
-- here, and nothing in main_spec renders either prompt.
--
-- PRECONDITION FOR FUTURE EDITORS: if a test is ever added to this file that
-- calls UI_Decision.show / _show_* on "deploy_order" or "action_first_activator"
-- ahead of these, this block stops measuring the literal. Move it, don't
-- "fix" it.
--
-- What it guards: G4 item 3. Deleting the entry makes btn1 a dead button; a bare
-- value in slot 2 makes btn2 dead (`if choices[2]`), which is how the Overwatch
-- "No" button shipped firing the shot in S21.
-- =========================================================

describe("turn-order button defaults (S25 Stage C)", function()
    before_each(function()
        State.init()
        Events.reset()
        -- The five direct-call confirm dialogs latch module-local state inside
        -- ui.lua that State.init() cannot reach, and onDecisionBtn1/2 consult
        -- all five BEFORE they ever look at State.pending_decision. A test
        -- elsewhere in this file that ends mid-confirm therefore hijacks the
        -- clicks below -- under `--shuffle --seed=4242` a stale bid confirm
        -- resolved with "BidCard" and this block went red for a reason that had
        -- nothing to do with the buttons under test. Same teardown ui_spec.lua
        -- runs for the same reason.
        UI_Decision._placement_pending = nil
        if UI_Decision.is_bid_confirm_active() then
            UI_Decision.resolve_bid_confirm("cancel")
        end
        if UI_Decision.is_deploy_confirm_active() then
            UI_Decision.resolve_deploy_confirm("cancel")
        end
        if UI_Decision.is_place_confirm_active() then
            UI_Decision.resolve_place_confirm("cancel")
        end
        if UI_Decision.is_equip_confirm_active() then
            UI_Decision.resolve_equip_confirm("cancel")
        end
    end)

    ---@param dtype string
    ---@param btn function
    ---@return any
    local function click_without_render(dtype, btn)
        local resolved = nil
        State.pending_decision = {
            type = dtype,
            player_key = "player1",
            context = {},
            callback = function(c)
                resolved = c
            end,
        }
        btn()
        return resolved
    end

    for _, dtype in ipairs({ "deploy_order", "action_first_activator" }) do
        it(dtype .. " ships a two-slot table-envelope entry, initiative slot first", function()
            local c1 = click_without_render(dtype, onDecisionBtn1)
            assert.is_table(c1, dtype .. " has no DECISION_BTN_CHOICES entry — btn1 is a dead button")
            assert.are.equal("player1", c1.first, dtype .. " slot 1 must name the initiative holder")

            local c2 = click_without_render(dtype, onDecisionBtn2)
            assert.is_table(c2, dtype .. " slot 2 is missing or falsy — btn2 is a dead button")
            assert.are.equal("player2", c2.first, dtype .. " slot 2 must name the opponent")
        end)
    end
end)

-- =========================================================
-- S25 Stage C (D7): the swap pickers' Target clicks during the DEPLOY phase.
--
-- 🔴 onUnitTargetClick hard-returns for any non-action phase -- everything
-- below the deploy_equip_target branch is guarded by
-- `if State.current_phase ~= "action" then return end`. So a new deploy-phase
-- picker whose only input is a per-unit Target button is DEAD until its type is
-- handled ABOVE that guard, and no phases-level spec can see it: the engine
-- callback resolves perfectly when called directly. It is the click that never
-- arrives.
-- =========================================================

describe("deploy swap target clicks (S25 Stage C: D7)", function()
    before_each(function()
        State.init()
        Events.reset()
        State.current_phase = "deploy"
        _G.printToAll = function() end
    end)

    ---@param dtype string
    ---@param valid table[]
    ---@param guid string
    ---@return any
    local function click_standee(dtype, valid, guid)
        State.add_test_unit({ unit_id = "d7_a", owner = "player1", guid = "d7_a_guid" })
        State.add_test_unit({ unit_id = "d7_b", owner = "player1", guid = "d7_b_guid" })
        local resolved = nil
        State.pending_decision = {
            type = dtype,
            player_key = "player1",
            context = { valid_targets = valid, source_id = "d7_a", source_name = "A" },
            callback = function(c)
                resolved = c
            end,
        }
        local obj = _tts_mock.make_object({ guid = guid })
        obj.getGUID = function()
            return guid
        end
        onUnitTargetClick(obj, "Red", false)
        return resolved
    end

    for _, dtype in ipairs({ "deploy_swap_source", "deploy_swap_target" }) do
        it(dtype .. " resolves a click on a listed unit while the phase is deploy", function()
            local resolved = click_standee(dtype, { { unit_id = "d7_b", card_name = "B" } }, "d7_b_guid")
            assert.is_table(
                resolved,
                dtype
                    .. " target clicks are dead: onUnitTargetClick returns before reaching them for any "
                    .. 'phase other than "action"'
            )
            assert.are.equal("d7_b", resolved.target_id)
        end)

        it(dtype .. " ignores a click on a unit that is not listed", function()
            local resolved = click_standee(dtype, { { unit_id = "d7_b", card_name = "B" } }, "d7_a_guid")
            assert.is_nil(resolved, "only entries in context.valid_targets may resolve the picker")
        end)
    end
end)
