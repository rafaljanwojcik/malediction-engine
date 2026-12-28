-- Malediction Engine - TTS lifecycle and test entry points.
-- Initializes State from saved data, serializes on save,
-- and hosts the TestRunner TCP interface + debug button (dev builds only:
-- a release build has neither, S95 R-8).

-- =========================================================
-- Engine XmlUI install (S27-D1)
-- =========================================================
--
-- S27-D1 is THIS defect. It is not the D1 in
-- docs/architecture/game_sequence.md, which is a closed S25 setup-order
-- divergence.
--
-- onLoad appends the engine's panels to whatever document UI.getXml() hands
-- back. onLoad runs again on EVERY Global-script re-push mid-session, and five
-- comments across this file and lua/ui.lua (two of them in the reset block in
-- onLoad below) all rest on one fact: the runtime XmlUI document SURVIVES that
-- re-push. Both cannot be true of a bare append -- it
-- installs a second copy of every engine panel, a third on the next push, and
-- so on. (A `push` / Save & Play is a full reload and resets XmlUI to the
-- save's stored value, so this is a within-session accumulation, which is
-- exactly the situation those comments describe.)
--
-- Measured live in S27, not theorised: #UI.getXml() went 36731 -> 60225 after
-- ONE re-install, with enginePrompt, engineSwiftReaction, engineSpellPick and
-- gameOverOverlay all present twice.
--
-- It is not cosmetic. UI.setAttribute resolves an id to exactly ONE element,
-- so the reset loop in onLoad clears one copy and the ghost keeps whatever it
-- was last showing -- and three of those four panels are the card-pick popups
-- carrying hidden information.
--
-- The fix brackets the appended block between two inert sentinel elements and
-- strips every bracketed block before appending a fresh one.
--
-- The sentinels are ELEMENTS, not XML comments. TTS re-serializes the document
-- it returns from UI.getXml() -- that is why the measured delta of one install
-- was 23494 characters against the 25843 we fed it -- and comments do not
-- survive that round trip. Matching is on the id VALUE alone, so a serializer
-- that reorders or requotes attributes cannot defeat it. If TTS ever did drop
-- the sentinels, the strip degrades to a no-op and we are back to today's
-- behaviour: no new failure mode.
local ENGINE_XML_START_ID = "engineXmlBlockStart"
local ENGINE_XML_END_ID = "engineXmlBlockEnd"
local ENGINE_XML_START = '<Panel id="' .. ENGINE_XML_START_ID .. '" active="false" />'
local ENGINE_XML_END = '<Panel id="' .. ENGINE_XML_END_ID .. '" active="false" />'

---Index of the LAST character of the empty element whose opening tag contains
---`id_pos`.
---
---Two serializations have to be handled, because UI.getXml() returns TTS's
---re-serialization rather than the string we fed setXml: `<Panel ... />` and
---`<Panel ...></Panel>`. Cutting at the first ">" in the second case would
---leave a stray "</Panel>" behind, and TTS discards a malformed document
---WHOLE, silently -- the engine UI would simply never install.
---@param xml string
---@param id_pos integer index of the sentinel id inside its opening tag
---@return integer|nil
local function _element_end(xml, id_pos)
    local close = string.find(xml, ">", id_pos, true)
    if not close then
        return nil
    end
    if string.sub(xml, close - 1, close - 1) == "/" then
        return close
    end
    -- Not self-closing. The sentinel is always empty, so its own end tag is
    -- the next thing in the document, whitespace aside. Walked by hand rather
    -- than with an anchored pattern: MoonSharp is the runtime, and plain
    -- string.sub/find is the subset of it this codebase has proven.
    local i = close + 1
    while i <= #xml and string.find(string.sub(xml, i, i), "%s") do
        i = i + 1
    end
    if string.sub(xml, i, i + 1) == "</" then
        local tail = string.find(xml, ">", i, true)
        if tail then
            return tail
        end
    end
    return close
end

---Remove every previously installed engine XML block from a UI document.
---
---Blocks are never nested -- each install appends one flat, bracketed block --
---so a left-to-right sweep is exact at 0, 1 or N prior installs. Each pass
---deletes at least the start sentinel, so `out` strictly shortens and the loop
---always terminates.
---@param xml string the document UI.getXml() returned
---@return string the same document with all engine blocks removed
local function _strip_engine_xml(xml)
    local out = xml
    while true do
        local start = string.find(out, ENGINE_XML_START_ID, 1, true)
        if not start then
            return out
        end
        -- Back up to the "<" that opens the sentinel element: the id value is
        -- the only part we can match on, and it sits inside the tag.
        while start > 1 and string.sub(out, start, start) ~= "<" do
            start = start - 1
        end
        local end_id = string.find(out, ENGINE_XML_END_ID, start, true)
        local close = end_id and _element_end(out, end_id)
        if not close then
            -- A start sentinel with no terminator: an install cut short, or a
            -- hand-edited document. We only ever append, so the tail is ours.
            return string.sub(out, 1, start - 1)
        end
        out = string.sub(out, 1, start - 1) .. string.sub(out, close + 1)
    end
end

-- =========================================================
-- TTS lifecycle
-- =========================================================

function onLoad(saved_data)
    -- S95 (docs/progress/phase_3g.md R-3): with the engine switch OFF this
    -- onLoad still runs -- the engine XML is always installed, so switching on
    -- later in the session needs nothing more -- but QUIETLY: no "engine
    -- loaded" line, no ModIntegrity check, no bot re-arm, no HUD, no
    -- battlefield debug buttons. EngineMode.on_load sets the flag first.
    -- Absent (a spec that never loads lua/engine_mode.lua) reads as ON, so
    -- every pre-S95 spec keeps today's behaviour.
    local engine_on = not EngineMode or EngineMode.enabled ~= false

    State.init()

    -- Wire game-over event to show overlay.
    --
    -- 🔴 HOISTED TO THE TOP OF onLoad, and it must stay above the pristine
    -- capture below. This used to sit at the tail of onLoad. Setup.capture_
    -- pristine_events() records the handler set a new game is entitled to
    -- inherit, and anything registered after it is treated as belonging to the
    -- game in progress and dropped by Setup.reset_for_new_game -- which would
    -- silently leave the SECOND game with no game-over overlay at all. Any
    -- further onLoad-time subscription belongs in this same block.
    Events.on("on_game_over", function(data)
        UI_Decision.show_game_over(data.winner, data.reason)
    end, { source_id = "main_game_over_ui", priority = 10 })

    -- The handler set as it stands from module load + the line above. Restored
    -- (never Events.reset()) whenever a new game starts. See
    -- Setup.capture_pristine_events for why this is the earliest correct point
    -- and why it is deliberately ahead of EffectRegistry.rehydrate_after_load.
    if Setup and Setup.capture_pristine_events then
        Setup.capture_pristine_events()
    end

    -- S68 / G36: the reload record (`flow`, written beside the State fields by
    -- onSave below) is handed to Flow here, and ONLY stored -- the settles run
    -- further down (settle_logical after the orphan-marker sweep, the re-raise
    -- in the 5-frame block). `flow_rec` stays nil for no save, an undecodable
    -- one, or an old save without the key, and load_record(nil) is still
    -- called: Flow.capture returns a loaded record unchanged until it is
    -- consumed, so a record left by an EARLIER onLoad in this VM (TTS rewind,
    -- a driver's onLoad(json)) must not survive into this one.
    local flow_rec = nil
    local loaded = nil
    if saved_data and saved_data ~= "" then
        local data = JSON.decode(saved_data)
        if data then
            State.deserialize(data)
            flow_rec = data.flow
            loaded = data
            -- S193 (item 6.13): the game log rides beside State (GameLog.save)
            if GameLog and GameLog.load then
                pcall(GameLog.load, data.game_log)
            end
        end
    end
    if Flow and Flow.load_record then
        Flow.load_record(flow_rec)
    end
    -- S81 F-7: a vs-Bot save comes back as one. Re-armed HERE, synchronously,
    -- ahead of the deferred block below that re-raises the pending prompt, so
    -- that raise already sees Blue as a bot seat (no seat switch into the
    -- bot's hand, the thinking line painted) and the bot's next tick answers
    -- it. Only for a game in progress -- the same test the HUD restore uses.
    if engine_on and Bot and Bot.after_load then
        pcall(Bot.after_load, loaded, State.current_phase ~= "setup" or State.setup_started == true)
    end
    -- S244: a save taken in a lesson offers to continue that chapter.
    if engine_on and Lesson and Lesson.after_load and type(loaded) == "table" then
        pcall(Lesson.after_load, loaded.lesson)
    end
    -- S262: the table cues switch back; a cue text a save kept destroyed, a
    -- standee saved mid-glow given its old lines. Not gated on the engine: a
    -- leftover text goes either way.
    if Cues and Cues.after_load then
        pcall(Cues.after_load, type(loaded) == "table" and loaded.cues or nil)
    end

    -- Recompute hot-seat mode from the LIVE seat map, and do it HERE -- after
    -- both State.init() and State.deserialize() have had their say. Neither of
    -- them is evidence about who is sitting at the table now: init() hard-sets
    -- hot_seat = true unconditionally (the correct pre-detection default), and
    -- deserialize() can restore a value saved by a previous, differently-seated
    -- session.
    --
    -- The placement is the whole point. onLoad runs again on every Global-script
    -- re-push mid-session, so a writer that only ran once at game start would
    -- let a re-push during a genuine two-human game silently flip it back to
    -- hot-seat -- disarming every per-seat gate in lua/ui.lua (the click gate
    -- included) without a single visible symptom. Detection lives in Bridge
    -- (it touches Player/getSeatedPlayers) and falls back to hot-seat if the
    -- seat map can't be read.
    -- S95 review F2: only with the engine on -- it prints an "[Engine]" line
    -- whenever two players are seated, and the official mod prints nothing.
    -- EngineMode.set_enabled refreshes it when the switch goes on later.
    if engine_on and Bridge and Bridge.refresh_hot_seat then
        Bridge.refresh_hot_seat()
    end
    -- S193 (online fix 6.4): name every live unit's standee for its card. The
    -- mod's model scripts write "RSS_Model" back into the description in
    -- their OWN onLoad, which runs after this one, so the labels go on a few
    -- frames later. pcall'd: a label is cosmetic and must never break a load.
    if engine_on and Bridge and Bridge.label_all_standees and Wait and Wait.frames then
        Wait.frames(function()
            pcall(Bridge.label_all_standees)
        end, 5)
    end

    -- Re-register unit skill / legacy effect handlers after load. Deserialize
    -- restores the unit data but not the Events handlers (those live in the
    -- Lua VM which is reset on script reload), so skills like Counterattack
    -- and Retaliate would be inert until this runs.
    if EffectRegistry and EffectRegistry.rehydrate_after_load then
        EffectRegistry.rehydrate_after_load()
    end

    -- S27-D2: the same problem one module over. Terrain skill handlers
    -- (Boosting, Hazardous) are Events subscriptions registered at terrain DROP
    -- time by Terrain.register_terrain, so they die with the VM while
    -- State.terrain_pieces deserializes with its skills intact. Verified live
    -- this session: terrain listeners 1 -> 0 across a reload, piece still
    -- present. Idempotent, so a re-push is safe.
    if Terrain and Terrain.rehydrate_after_load then
        Terrain.rehydrate_after_load()
    end

    -- S27-D4: re-converge the physical bid cards with the hand / banish lists
    -- that came back with the save. Bridge._bid_card_objects is module state
    -- and dies with the VM, and nothing else on the load path scans the bid
    -- zone -- so without this a card bid before the reload stays FACE-DOWN on
    -- the battlefield for the rest of the game while its owner's hand still
    -- lists it. Verified live: the hand is NOT emptied at drop time, only when
    -- both players have confirmed, so that window is exactly where a reload
    -- strands the card. Must run after State.deserialize; idempotent.
    if Bidding and Bidding.rehydrate_after_load then
        Bidding.rehydrate_after_load()
    end

    -- S35 Stage D1: leaked free-position marker insurance. The engine spawns
    -- a TARGET MARKER (phases.lua's free position fork) whose lifecycle ends
    -- with the decision that raised it -- and pending_decision is never
    -- serialized, so ANY marker alive at load time is an orphan by
    -- construction (a reload mid-pick, a depth-cap give-up, a mid-walk
    -- displacement). Sweep by the reserved name; the seat re-casts and
    -- nothing was spent (the walk does no engine work until the last slot
    -- resolves). Idempotent, so a re-push is safe.
    --
    -- S35 review (F4): the sweep itself now lives in phases.lua, beside the
    -- fork that spawns the marker, because `Setup.reset_for_new_game` needs the
    -- same sweep and a new game started in the same VM never reaches onLoad.
    if Phases and Phases.destroy_orphan_target_markers then
        Phases.destroy_orphan_target_markers()
    end
    -- S179 / S180: the same insurance for a dragged unit model. A reload
    -- between its accepted drop and the resolver's claim (the counter-spell
    -- window, a Spell Immunity prompt) loses the hand-off record; the model's
    -- GMNotes tag survives, so a tagged model no unit holds goes home. After
    -- State.deserialize: the units' guids are what "holds" reads.
    if Spells and Spells.sweep_stranded_unit_standees then
        Spells.sweep_stranded_unit_standees()
    end

    -- S68 / G36, ruling 4 (C-7's split): the LOGICAL half of reload recovery
    -- runs here, synchronously, in the load frame -- State writes only (end a
    -- live Last Wail sub-activation, re-arm Entrap the Mind's restore, clear a
    -- stale `is_charging`, skip door-driven grants; `_defeating` is LEFT for
    -- the 5-frame sweep, which classifies by it; flow.lua
    -- Flow.settle_logical). It sits after EffectRegistry.rehydrate_after_load
    -- above on purpose: nothing here raises, but the settled State is what the
    -- re-registered handlers will see, and the re-raise in the 5-frame block
    -- below must find both in place.
    if Flow and Flow.settle_logical then
        Flow.settle_logical()
    end

    -- Re-assert the engine-painted "ACTIVATED" markers from the state we just
    -- restored. The markers are obj.createButton buttons, which TTS saves with
    -- the OBJECT, while `exhausted` comes back from saved_data — two
    -- independent restore paths, and nothing else on this path re-paints. Must
    -- run AFTER State.deserialize: State is the authority, so a marker left on
    -- a now-refreshed unit has to be cleared (and a missing one painted).
    -- Deferred a few frames so the per-model scripts have run their own onLoad
    -- before set_activated obj.calls into them, matching the settle delay the
    -- HUD / Bridge work below already uses.
    if HudCompat and HudCompat.resync_activated_labels then
        Wait.frames(function()
            HudCompat.resync_activated_labels()
        end, 5)
    end

    -- S28 #9 -- the same restore-path disagreement, one HUD element over, and
    -- until now it had NO production caller at all: HudCompat.resync_health
    -- existed, was tested, and was reachable only from the test bridge. The HP
    -- bar is per-model button state that TTS saves with the OBJECT, while
    -- `health` / `max_health` come back from saved_data — so a save written
    -- mid-damage can restore a bar that disagrees with State, and State is the
    -- authority by definition.
    --
    -- DEFERRED FOR A REASON, not for symmetry. resync_health probes each model
    -- with read_health first and only repairs the ones that ANSWER; run
    -- synchronously here, Global's onLoad precedes the per-model scripts' own
    -- onLoad, every read comes back nil, every unit scores `unresolved`, and
    -- the sweep silently does nothing — while looking, from the outside, like
    -- it ran. Same 5-frame settle as the marker resync above.
    if HudCompat and HudCompat.resync_health then
        Wait.frames(function()
            HudCompat.resync_health()
        end, 5)
    end

    -- S97 review MAJOR-2: a move's glide (S98: every move, 0.35 s pause + 1.5 s,
    -- longer with a queue) and a claim flight (~1 s) LOCK the standee, and the
    -- lock is saved with the object. A save, rewind or script
    -- reload taken mid-glide would bring the unit back locked for good (no
    -- re-grab; a locked object ignores a later setPositionSmooth). Unit
    -- standees are never locked by convention, so every bound one is unlocked
    -- here -- deferred like the resyncs above so the objects have settled.
    -- Verifier N3: a standee saved mid-glide also comes back MID-ROUTE while
    -- State has the unit at the end, so the same sweep puts each bound
    -- standee on its unit when they differ by more than 0.1 inch.
    if Bridge and Bridge.reconcile_unit_standees then
        Wait.frames(function()
            Bridge.reconcile_unit_standees()
        end, 5)
    end

    -- Initialize all custom UI panels in a single setXml call. Strip whatever
    -- a previous install of this same block left in the live document first --
    -- onLoad runs on every re-push and the document survives it. See S27-D1 at
    -- the top of this file.
    --
    -- The loading overlay (lua/loading.lua) goes LAST, so it draws above every
    -- other panel, and is declared active with the engine on: an attribute
    -- written before TTS has applied this document is overwritten by what the
    -- document declares, so declaring it is the only way it covers the load.
    local loading = rawget(_G, "Loading")
    local loading_xml = ""
    if loading and loading.get_xml then
        loading_xml = loading.get_xml(engine_on, loading.TITLES and loading.TITLES.engine)
    end
    -- S231: the seeker menu's portraits and badges are custom UI assets; add them before the document that names them.
    if Setup.ensure_faction_assets then
        Setup.ensure_faction_assets()
    end
    local base_xml = _strip_engine_xml(UI.getXml() or "")
    -- S253: the mod's Tooltip text row gets an id here, so the Deck Importer's instructions can be made taller
    -- (UI_Engine.name_tooltip_row; Setup.show_importer_help reads the flag).
    do
        local named_xml, named = UI_Engine.name_tooltip_row(base_xml)
        base_xml = named_xml
        UI_Engine._tooltip_row_named = named
    end
    -- S351 / S353 fix round (U6): the Decks screen and the Deck Analyser are the FIRST engine panels, so every
    -- other engine panel draws above them -- above all the Hard pairing panel (engineAgentPanel), its stuck popup
    -- and the manual-confirm popup, which can open while either screen is up (a reload between Ready and Start,
    -- a connector restart, the Analyser's own pairing). Nothing else of the engine's is shown while they are:
    -- the HUD stays down until Start, the landing menu steps aside for both, the seeker panel closes first.
    UI.setXml(
        base_xml
            .. ENGINE_XML_START
            -- S351: the Decks screen (lua/decks_ui.lua), declared hidden
            .. ((rawget(_G, "DecksUI") and DecksUI.get_xml) and DecksUI.get_xml() or "")
            -- S353: the Deck Analyser (lua/analyser_ui.lua), declared hidden; a screen of the main menu
            .. ((rawget(_G, "AnalyserUI") and AnalyserUI.get_xml) and AnalyserUI.get_xml() or "")
            .. UI_Engine.get_xml()
            .. UI_Decision.get_xml()
            .. Setup.init_ui()
            .. loading_xml
            .. ENGINE_XML_END
    )

    -- pending_decision isn't serialized (callbacks can't survive save/load),
    -- so hide any decision-driven UI that TTS may have persisted in the XML.
    UI.setAttribute("enginePrompt", "active", "false")
    -- Audit Item 3: also reset the per-player visibility of EVERY restricted
    -- panel here, unconditionally. State.hot_seat is set to true
    -- UNCONDITIONALLY by State.init() (above) on every onLoad, but the
    -- runtime XmlUI visibility attribute survives a Global-script re-push in
    -- a live session -- without this, a colour painted before the
    -- reload/re-push (from an online game that later reverted to hot-seat,
    -- or just a script re-push mid-online-game) stays stuck, hiding that
    -- panel from every player forever once the named seat empties. Mirrors
    -- the same defense UI_Decision.hide()'s resets now use.
    --
    -- The list is UI_Decision.VISIBILITY_PANEL_IDS rather than a literal
    -- here: enginePrompt alone left the three card-pick popups
    -- (engineSwiftReaction / engineSpellPick / engineDiscardPick) latched
    -- across a re-push, and those are the panels carrying hidden
    -- information.
    for _, panel_id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
        UI.setAttribute(panel_id, "visibility", "")
    end
    -- S25 Stage C: the seat badge, same argument one step worse. Its runtime
    -- XmlUI attribute survives a Global-script re-push while the Lua upvalue
    -- driving it does not, so without this the panel comes back naming
    -- whichever seat owned the last prompt of the previous session. A stale
    -- visibility hides a panel; a stale badge tells the player the wrong
    -- person owns the question in front of them. reset_seat_cue also re-arms
    -- the hand-off toast, which must fire for the first prompt after a reload.
    --
    -- The element clear is UI_Decision.clear_seat_badge() rather than a pair of
    -- setAttribute literals here, for the same reason the loop above walks
    -- UI_Decision.VISIBILITY_PANEL_IDS rather than naming four ids: a
    -- hand-copied clear is a clear that drifts. clear_seat_badge deliberately
    -- does NOT re-arm the toast (it is also called on every resolve), which is
    -- why reset_seat_cue stays as a second, separate call.
    UI_Decision.clear_seat_badge()
    if UI_Decision.reset_seat_cue then
        UI_Decision.reset_seat_cue()
    end
    UI.setAttribute("gameOverOverlay", "active", "false")
    -- S95 review F3: only with the engine on. With it off there are no engine
    -- lines to clear, and Global's vector lines are the players' Vector Paint.
    if engine_on and Global and Global.setVectorLines then
        Global.setVectorLines({})
    end

    -- The loading overlay's onLoad session: up until the XML is in and, for a
    -- game in progress, until the restore block below has run. Only with the
    -- engine on (with it off the XML above declared it hidden).
    local restoring = engine_on and (State.current_phase ~= "setup" or State.setup_started) and true or false
    local load_id = nil
    if loading and loading.on_load then
        load_id = loading.on_load(engine_on, restoring)
    end

    -- Show engine HUD if a game is in progress (loaded from save).
    -- If still in setup and not started, leave HUD hidden — menu is shown.
    if restoring then
        Wait.frames(function()
            -- S68 R9: nothing above the Flow call may throw out of this block.
            -- The HUD / zone / label / token restore runs inside this pcall and
            -- Placement inside its own below, so neither can take down the
            -- setup_ready raise or Flow.rehydrate_after_load. A skipped Flow
            -- left its record unconsumed, and Flow.capture returns that record
            -- UNCHANGED -- every later autosave re-wrote the stale record.
            -- S351: a save taken between the Decks screen's confirm and its Start comes back with the Decks
            -- panel at its Start state (the setup_ready raise below gives its button something to answer);
            -- the HUD, PLAY AGAIN and the Deck Importer stay down until Start (Setup.reveal_board).
            local at_decks_start = State.decks_stage == "loading" and State.current_phase == "setup"
            local pre_ok, pre_err = pcall(function()
                if at_decks_start and DecksUI and DecksUI.reopen_at_start then
                    UI.setAttribute("seekerPanel", "active", "false")
                    -- (U16) a seat whose deck was not finished at the save is named in chat and laid out at Start
                    if Setup and Setup.check_decks_after_reload then
                        pcall(Setup.check_decks_after_reload)
                    end
                    DecksUI.reopen_at_start()
                    UI_Engine.update()
                else
                    UI_Engine.show()
                    UI_Engine.update()
                    -- v14.2.2: deckNewSpawnerPanel, not the deprecated deckSpawnerPanel
                    -- (which now sits on playAgainPanel's slot and overlaps it).
                    -- S351: not in the Decks flow (the importer is in the Decks screen's Custom).
                    if not State.decks_stage then
                        UI.setAttribute("deckNewSpawnerPanel", "active", "true")
                    end
                end
                UI.setAttribute("mainMenu", "active", "false")
                if UI_Engine.set_vs_bot_menu then
                    UI_Engine.set_vs_bot_menu(false)
                end
                if Bridge then
                    Bridge.spawn_bid_zones()
                    if Bridge.spawn_pile_labels then
                        Bridge.spawn_pile_labels()
                    end
                end
                -- Re-render deployment-zone outlines if zones were chosen in a
                -- previous session (State.deployment_zone survives save/load).
                --
                -- Routed through Bridge._zone_id_for rather than indexing
                -- State.deployment_zone directly: the field has TWO shapes, the
                -- per-player table { player1 = N, player2 = M } and a legacy bare
                -- integer, and indexing a number is a hard Lua error. This site
                -- sits ABOVE the setup_ready rehydration inside the same
                -- Wait.frames block, so that throw took the Start-the-Game prompt
                -- down with it and the game came back with nothing to click.
                -- Nothing writes the integer any more, but _zone_id_for's legacy
                -- branch (and a bridge spec covering it) exist precisely to keep
                -- such saves loadable — this site must not be the one place that
                -- breaks the guarantee.
                if
                    Bridge
                    and Bridge.show_deployment_zones
                    and Bridge._zone_id_for
                    and State.deployment_zone
                    and (Bridge._zone_id_for("player1") or Bridge._zone_id_for("player2"))
                then
                    Bridge.show_deployment_zones(true)
                end
                -- S51 CA-36: put the physical Initiative token back on the holder's
                -- spot. Config.GUIDS is not saved, so it is found by name;
                -- State.initiative and State.deployment_zone come back from the
                -- save. A no-op until `State.initiative_assigned` (set by the first `Bidding.set_initiative`).
                -- pcall'd: it sits above the setup_ready rehydration in this same
                -- block, and a throw here must not take that prompt down.
                if Bridge and Bridge.sync_initiative_token then
                    pcall(Bridge.sync_initiative_token)
                end
            end)
            if not pre_ok then
                printToAll(
                    "[Engine] reload: restoring the table threw: " .. tostring(pre_err),
                    { r = 1, g = 0.3, b = 0.3 }
                )
            end
            -- Terrain / husk placement in flight when the save was written.
            -- Placement owns what has to come back (the four-corner keep-out
            -- overlay, which is Bridge module state and therefore gone, and
            -- the D2 roll prompt, which is a pending_decision and therefore
            -- also gone); onLoad's job is only to ask. Deliberately BEFORE the
            -- setup_ready rehydration below: if placement re-raises its d20
            -- prompt, that prompt is the thing the player must answer next,
            -- and setup_ready's own `not State.pending_decision` guard then
            -- steps aside without either raise displacing the other.
            if Placement and Placement.rehydrate_after_reload then
                local pl_ok, pl_err = pcall(Placement.rehydrate_after_reload)
                if not pl_ok then
                    printToAll(
                        "[Engine] reload: restoring placement threw: " .. tostring(pl_err),
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
            end
            -- Rehydrate the post-seeker-confirm Start-the-Game prompt.
            -- pending_decision (with its callback) doesn't survive save/load,
            -- so on reload of a save in this window the HUD would otherwise
            -- have nothing clickable to advance the game.
            if State.current_phase == "setup" and State.setup_started and not State.pending_decision then
                State.set_pending_decision({
                    type = "setup_ready",
                    -- (owner, 2026-12-27) a human's whenever there is one: State.setup_ready_owner
                    player_key = (State.setup_ready_owner and State.setup_ready_owner()) or "player1",
                    context = {},
                    callback = function()
                        if Setup and Setup.commit_start_game then
                            Setup.commit_start_game()
                        end
                    end,
                })
            end
            -- S68 / G36: the PRESENTATIONAL half of reload recovery -- the
            -- zero-health sweep (process_defeat moves cards and standees, so it
            -- waits for the per-model onLoads like everything in this block),
            -- the B / A* settles, and the ONE re-raise of the step State says
            -- is next. LAST in the block, after Placement and the setup_ready
            -- raise: Flow is inert in setup, and its exactly-one-prompt guard
            -- steps aside if either of them raised. Flow pcalls its own body
            -- already; this outer pcall is the same insurance the initiative
            -- token gets above -- nothing may throw out of this block.
            if Flow and Flow.rehydrate_after_load then
                local ok, err = pcall(Flow.rehydrate_after_load)
                if not ok then
                    printToAll("[Flow] reload recovery threw: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
                end
            end
            if loading and loading.restore_done then
                loading.restore_done(load_id)
            end
        end, 5)
    elseif Flow and Flow.load_record then
        -- Pre-start setup: the block above never runs, so nothing would ever
        -- consume the record -- and Flow.capture returns a loaded record
        -- UNCHANGED until it is consumed. Every autosave for the rest of this VM
        -- (the game starts here, after the load) would then write this stale
        -- setup record instead of the live slot, and a later reload mid-attack
        -- would lose its B settle (the refund, the notice). Flow has nothing to
        -- do in setup (class C), so drop the record now.
        Flow.load_record(nil)
    end
    -- S244: a lesson's "continue?" offer is painted once the XML above is in
    -- (after_load only recorded it; painted earlier it would be hidden by the
    -- XML's own declaration while the bot waits on it). After the 5-frame
    -- restore block.
    if engine_on and Lesson and Lesson.repaint_after_load and Wait and Wait.frames then
        Wait.frames(function()
            pcall(Lesson.repaint_after_load)
        end, 6)
    end
    -- Armed after the deferred work is scheduled: a load that finished inline
    -- (no deferral) arms nothing.
    if loading and loading.arm_on_load then
        loading.arm_on_load(load_id)
    end

    -- S28 #4 -- THE PRE-PROMPT HAND RESYNC USED TO LIVE HERE, and it is gone
    -- rather than repaired. It called Bridge.resync_hand_from_physical for a
    -- HAND_SENSITIVE_DECISIONS set (setup_bid, both initiative_bid types,
    -- mulligan, deploy_select, deploy_equip_select) to rebuild the logical hand
    -- from the physical hand zone before each of those prompts.
    --
    -- Removing it is behaviour-neutral in the live VM BY CONSTRUCTION: that
    -- function was gated on `type(_G.Player) == "table"`, and TTS hands us
    -- `Player` as USERDATA, so the call has returned 0 without touching
    -- anything since the day it was written. Nothing that ships depends on it.
    --
    -- And repairing the gate (done, in bridge.lua) makes this site actively
    -- harmful, which is why the call did not come back with it. The hook fires
    -- as the prompt is raised — precisely when a card may be physically
    -- mid-flight out of the hand zone — so getHandObjects() answers a hand
    -- SHORT by that card and the rebuild adopts the short answer as truth. A
    -- short hand is not an empty hand, so no zero-guard can catch it: the card
    -- is simply gone, and the prompt that triggered the resync is the one that
    -- can then no longer offer it. docs/log.md:873 records the same failure
    -- measured from the other end — the one previous attempt at this gate
    -- turned `phases.refresh_full` red by overwriting in-flight logical draws.
    --
    -- 🔻 AND THE CAPABILITY HAS NO PRODUCTION CALLER AT ALL NOW. An earlier
    -- draft of this comment said it "survives where it is safe" on
    -- bridge.lua's detect_zone_card recovery path. That path was DELETED later
    -- in S28: switching it on produced three data-loss findings, the worst
    -- being that a SUCCESSFUL recovery committed BOTH rebuilt hands, so a
    -- player who touched nothing lost cards. `Bridge.resync_hand_from_physical`
    -- is kept, with its gate repaired, purely as a manual / live-driving repair
    -- tool. See the headstone comment at the old site in bridge.lua.

    -- Wire decision UI hook: hot-seat handoff first, then show dialog.
    --
    -- Audit Item 1: UI_Decision.show(d) now returns `false` when d.type has
    -- no matching UI handler (rendered nothing). State.set_pending_decision
    -- assigns State.pending_decision BEFORE calling this hook regardless of
    -- whether anything can render it, so without this check the decision
    -- queue's drain loop (State._drain_decision_queue, gated on
    -- pending_decision == nil) reads the unrenderable entry as "a prompt is
    -- on screen" and never promotes anything else -- ONE unrecognized type
    -- parks the WHOLE queue behind an invisible prompt. Treat a `false`
    -- return as a refusal: drop the decision via State.clear_pending_decision
    -- (NOT a bare `State.pending_decision = nil` -- that would leave a
    -- stale `_queued = true` on the entry, see state.lua's own comment) and
    -- re-run the drain so a queued entry behind it gets its turn. Harmless
    -- for a plain (non-queued) raise: the drain attempt is then just a
    -- no-op unless something else happens to be queued.
    State._on_pending_decision = function(d)
        if d and d.player_key and Bridge and Bridge.switch_seat_for_player then
            Bridge.switch_seat_for_player(d.player_key)
        end
        local rendered = UI_Decision.show(d)
        if rendered == false then
            -- Re-audit Item 7: `d.on_refused`, if the raiser set one, gets a
            -- chance to undo any state it mutated BEFORE prompting -- e.g.
            -- last_wail (effects/legacies.lua:1620-1625) restores 1 HP and
            -- opens a sub-activation before raising; refusing that decision
            -- with no escape hatch leaves a live sub-activation on a 1-HP
            -- unit with no prompt ever reaching a seat. See
            -- State.enqueue_decision / set_pending_decision's doc blocks for
            -- the full contract.
            --
            -- 2026-08-03 third re-audit Item 5: this branch used to call
            -- d.on_refused(d) BARE and clear the slot UNCONDITIONALLY,
            -- unlike state.lua's mirror branches (Item 1c) which pcall it
            -- and identity-guard the clear. Two bugs from that mismatch: (a)
            -- a throwing on_refused escaped this function, was caught by
            -- set_pending_decision's own pcall(State._on_pending_decision,
            -- ...) one level up, which treated it as an ordinary hook-throw
            -- failure and invoked on_refused a SECOND time; (b) a legitimate
            -- prompt raised from inside on_refused was wiped by the
            -- unconditional State.clear_pending_decision() right after. Both
            -- fixed the same way as state.lua: clear first (identity-
            -- guarded, so a prompt on_refused itself raised survives), then
            -- pcall on_refused behind the same one-shot _resolved/_refused
            -- flags State.resolve_decision and the other two refusal sites
            -- use -- so this is the SAME guard, not a parallel one; whichever
            -- refusal site runs first wins and the rest are no-ops.
            if State.pending_decision == d then
                State.clear_pending_decision()
            end
            if d and d.on_refused and not d._resolved and not d._refused then
                d._refused = true
                local ok_refuse, err_refuse = pcall(d.on_refused, d)
                if not ok_refuse and printToAll then
                    printToAll("[on_refused failed] " .. tostring(err_refuse), { r = 1, g = 0.4, b = 0.4 })
                end
            end
            State._drain_decision_queue()
        end

        -- C#8: the setup hint resolves off State.pending_decision, so it must
        -- repaint whenever the pending slot changes -- HINT_TEXTS.setup is no
        -- longer one string for the whole phase, it names the sub-state
        -- (placement / husks / mulligan / setup bid) the player is actually in.
        -- Placed after the refusal branch on purpose: on a refusal the slot is
        -- already cleared, or the drain has raised a replacement, so this reads
        -- the situation that is really on screen rather than the one that was
        -- just rejected. Idempotent -- a raise from inside the drain re-enters
        -- this hook and repaints again.
        --
        -- Placement itself needs nothing here: _set_tts_turn_indicator already
        -- calls UI_Engine.update() at Placement.start and on every stage/turn
        -- advance, and placement raises no decision at all between the terrain
        -- roll and the mulligan.
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        -- S244: a running lesson re-points (the prompt was repainted) and
        -- answers the scripted opponent's prompts. Inert outside a lesson.
        if Lesson and Lesson.on and Lesson.notify then
            pcall(Lesson.notify, "decision_set", d)
        end
    end

    if not engine_on then
        return
    end

    printToAll(
        "Malediction engine loaded (round: " .. State.round .. ", phase: " .. State.current_phase .. ")",
        { r = 0.2, g = 1, b = 0.2 }
    )

    -- Detect mod-side patches that need re-applying (e.g. after a Workshop
    -- re-download overwrites the local mod JSON). Deferred a frame so the
    -- "engine loaded" line above appears first in chat.
    if ModIntegrity and ModIntegrity.check_all then
        -- S95 review F13: the first switch-on of the session checks only if
        -- nothing has yet (EngineMode.integrity_checked).
        if EngineMode then
            EngineMode.integrity_checked = true
        end
        -- 2026-12-07: not in a release build. The check walks every object's
        -- getData() (4.1 s measured on the release save, one frame after
        -- onLoad: the opening menu froze under the loading overlay). A release
        -- save is built from the patched mod, and make_release.py runs this
        -- same check on it at build time.
        if rawget(_G, "MALEDICTION_RELEASE") ~= true then
            Wait.frames(function()
                ModIntegrity.check_all()
            end, 1)
        end
    end

    -- S178 mirror: the function fields every root module has after the load (a snapshot names only the ones that
    -- differ; the agent bridge's mirror takes the same baseline after its own onLoad)
    if AgentSnapshot and AgentSnapshot.baseline then
        pcall(AgentSnapshot.baseline)
    end

    -- Persistent battlefield debug buttons. Re-created after any setup flow
    -- that wipes battlefield buttons (deployment-zone selection in setup.lua
    -- clears all to remove the corner pickers). S95: only with the engine on
    -- (the early return above), so the official table never shows them.
    create_battlefield_debug_buttons()
end

---S95 R-8: true in a release build. `build_lua.py --release` leaves the dev
---modules (test_harness, debug_overlay, debug_spawn) out (S350: card_spawn_db
---ships, the Decks screen builds decks from it) and
---sets the global MALEDICTION_RELEASE first thing in the script. A flag, not
---"TestRunner is absent": many specs load main.lua without the harness and
---still expect a dev build.
---@return boolean
local function _is_release()
    return rawget(_G, "MALEDICTION_RELEASE") == true
end

---Create the persistent debug buttons on the battlefield tile (Run Tests,
---Show Regions, Auto Husks). Idempotent re-creation after clearButtons.
---A release build creates none (R-8): setup.lua's re-create calls land here too.
function create_battlefield_debug_buttons()
    if _is_release() then
        return
    end
    local battlefield = getObjectFromGUID(Config.GUIDS.battlefield)
    if not battlefield then
        return
    end
    battlefield.createButton({
        click_function = "onDebugRunTests",
        function_owner = Global,
        label = "Run\nTests",
        position = { -1.4, 0.2, 0 },
        width = 250,
        height = 200,
        font_size = 70,
        color = { 0.2, 0.2, 0.2, 0.8 },
        font_color = { 0, 1, 0 },
        tooltip = "Run all TestRunner tests",
    })
    battlefield.createButton({
        click_function = "onToggleTerrainRegions",
        function_owner = Global,
        label = "Show\nRegions",
        position = { -1.4, 0.2, 0.4 },
        width = 250,
        height = 200,
        font_size = 70,
        color = { 0.2, 0.2, 0.2, 0.8 },
        font_color = { 1, 0.6, 0.6 },
        tooltip = "Toggle terrain region polygons (red=tall, yellow=short)",
    })
    battlefield.createButton({
        click_function = "onAutoHusksClick",
        function_owner = Global,
        label = "Auto\nHusks",
        position = { -1.4, 0.2, 0.8 },
        width = 250,
        height = 200,
        font_size = 70,
        color = { 0.2, 0.2, 0.2, 0.8 },
        font_color = { 0.6, 0.8, 1 },
        tooltip = "Auto-place all 4 husks at preset positions (husks-placement stage only)",
    })
end

---Battlefield button: auto-place all 4 husks during setup husks stage.
function onAutoHusksClick()
    if Placement and Placement.auto_place_husks then
        local ok, reason = Placement.auto_place_husks()
        if not ok and printToAll then
            printToAll("[Auto-Husks] " .. tostring(reason), { 1, 0.6, 0.4 })
        end
    end
end

---Battlefield button: flip the terrain-region overlay on/off.
function onToggleTerrainRegions()
    if DebugOverlay and DebugOverlay.toggle_terrain_regions then
        DebugOverlay.toggle_terrain_regions()
    end
end

---S68 / G36 (ruling 3): the reload record rides HERE, as a top-level `flow`
---key beside the State fields -- never inside State.serialize(), which is also
---State.snapshot() and State.push_undo() (state.lua), so a record there would
---ride into the undo stack and the test-runner snapshots. TTS calls this on
---every autosave, so nothing about `flow` may take the save down: a capture
---that throws is skipped, and an encode that rejects the record (contract G9;
---Flow.capture already proves its own record encodes, this is the outer
---insurance) falls back to the State-only save it wrote before G36.
---@return string
function onSave()
    local data = State.serialize()
    -- S81 F-7: the vs-Bot MODE flag (and "a bot seat was on") ride HERE,
    -- beside State, for the same reason `flow` does: State.serialize is also
    -- push_undo's snapshot, and who drives a seat must never be rewound by an
    -- Undo. Never the roster itself (S35 RP-9): see Bot.save_fields.
    if Bot and Bot.save_fields then
        local ok_b, bf = pcall(Bot.save_fields)
        if ok_b and type(bf) == "table" then
            data.vs_bot = bf.vs_bot
            data.bot_seats = bf.bot_seats
            data.bot_levels = bf.bot_levels
            -- S98: a bot-carried piece or bid card in the air at save time
            -- (Bot.after_load puts it back).
            data.bot_flying = bf.bot_flying
            -- S152: the remote seat (seat, generation, a decision pending);
            -- never the transport or its token.
            data.bot_remote = bf.bot_remote
            -- S152 fix round: the seat taken over in this game (a string).
            data.bot_remote_final = bf.bot_remote_final
        end
    end
    if Flow and Flow.capture then
        local ok, flow = pcall(Flow.capture)
        if ok and flow then
            data.flow = flow
        end
    end
    -- S193 (item 6.13): the game log, beside State and not in State.serialize
    -- (push_undo's snapshot): one string, re-joined only when the log changed.
    if GameLog and GameLog.save then
        local ok_g, gl = pcall(GameLog.save)
        if ok_g and type(gl) == "string" and gl ~= "" then
            data.game_log = gl
        end
    end
    -- S244: the lesson chapter in progress (a reload offers to continue it).
    if Lesson and Lesson.save_fields then
        local ok_l, lf = pcall(Lesson.save_fields)
        if ok_l and type(lf) == "table" then
            data.lesson = lf
        end
    end
    -- S262: the table cues switch when off, and a standee's lines a glow is
    -- drawing over at this instant (Cues.save_fields); nil = nothing to keep.
    if Cues and Cues.save_fields then
        local ok_c, cf = pcall(Cues.save_fields)
        if ok_c and type(cf) == "table" then
            data.cues = cf
        end
    end
    -- S99: State.encode_save is JSON.encode with the terrain outlines' text
    -- reused while they are unchanged (0.095 s of a 0.215 s save, every 10 s).
    if data.flow == nil then
        return State.encode_save(data)
    end
    -- A rejecting encoder may throw OR hand back a non-string (nil); either
    -- way the State-only save below is what gets written.
    local ok, encoded = pcall(State.encode_save, data)
    if ok and type(encoded) == "string" then
        return encoded
    end
    data.flow = nil
    return State.encode_save(data)
end

---TTS chat hook. Returns false to suppress the chat line from the public
---log when a debug command was consumed; otherwise returns nothing so the
---message appears normally.
---@param message string
---@param player table TTS player object (color, steam_name, …)
function onChat(message, player)
    -- S95 R-8: a release build has no DebugOverlay, so the `!` commands are
    -- inert there and every chat line passes through untouched.
    if DebugOverlay and DebugOverlay.handle_chat and DebugOverlay.handle_chat(message, player) then
        return false
    end
end

-- =========================================================
-- Deploy phase: card dropped onto battlefield
-- =========================================================

local DEPLOY_HAND_ZONE_GUIDS = {
    player1 = Config.GUIDS.red_hand_zone,
    player2 = Config.GUIDS.blue_hand_zone,
}

---S193 (online fix 2.4): a line for ONE seat -- the acting colour online
---(Bridge.tell -> printToColor), everyone in hot seat or when the colour is
---nil (Bridge.tell's own contract). Falls back to printToAll on a partial load.
---@param color string|nil the acting colour (or a player_key)
---@param msg string
---@param rgb table|nil
local function _tell(color, msg, rgb)
    if Bridge and Bridge.tell then
        Bridge.tell(color, msg, rgb)
    elseif printToAll then
        printToAll(msg, rgb)
    end
end

---S193 (online fix 2.1): show a card to everyone again -- it went back to
---its hand, or it became public (a cast). Bridge.reveal_card is a no-op in
---hot seat for a card the engine never hid. Never throws.
---@param obj userdata|nil
local function _reveal(obj)
    if obj and Bridge and Bridge.reveal_card then
        pcall(Bridge.reveal_card, obj)
    end
end

---S193 review R-H1: a card on its way back to `player_key`'s hand keeps the
---engine's hide for the flight; Bridge._reveal_on_hand_arrival lifts it once
---the card has landed (or at once when the hand is another seat's). Never throws.
---@param obj userdata|nil
---@param player_key string|nil
local function _back_to_hand(obj, player_key)
    if not obj then
        return
    end
    if Bridge and Bridge._reveal_on_hand_arrival then
        pcall(Bridge._reveal_on_hand_arrival, player_key, obj)
    else
        _reveal(obj)
    end
end

---Send a dropped card home to the seat that actually OWNS it: the hand zone
---for ordinary cards, the SEEKER ZONE slot for a seeker.
---
---🔴 S30 B2 -- NOT the neighbouring `return_to_origin` / `return_to_hand`
---closures. Those target `DEPLOY_HAND_ZONE_GUIDS[d.player_key]`, i.e. the
---ACTIVE player's hand zone. On a "not your card" branch the card belongs to
---`card_owner`, who is by definition NOT the active player, so reusing them
---would fly the opponent's card into the active seat's hand -- a worse bug
---than the stranding they would be fixing, and a silent one.
---
---🔴 MOVES ONLY ON EVIDENCE (S30 review F1). `Bridge.detect_zone_card` resolves
---the owner by NAME when the GUID carries no ownership tag, and its no-tag
---search order is `{player1, player2}` -- so it returns the FIRST hand holding
---that name. Shared names are routine (16 factionless attachments; and in the
---supported duplicate-seeker scenario EVERY name is shared), and
---`Bridge._card_owners` is plain module state: it is not in `State.serialize`,
---is not rehydrated by `onLoad`, and `onLoad` re-runs on every Global-script
---re-push mid-session. So after any re-push or reload every card already in a
---hand is UNTAGGED and a name-only resolution can name the wrong seat. Before
---S30 that cost a spurious "Not your card" with the card still on the table;
---moving on it would fly a player's own card into the OPPONENT's hidden hand
---and -- because `Bridge._place_card_obj_in_hand` writes the tag it just
---guessed -- make the misattribution sticky. Hence: read the tag here, and
---no-op when it is missing or disagrees with the resolved owner. The caller
---then prints the INSTRUCTION wording instead of a claim (F2).
---
---`Bridge.move_card_to_hand` resolves the OWNER's own hand zone and records the
---new ownership in `Bridge._card_owners`, which is exactly what
---`Bridge.detect_zone_card` reads back on the next drop.
---
---Seekers take the other exit. A seeker card is PUBLIC information living in
---the seeker-zone slot, and `move_card_to_hand` would unlock it and fly it into
---a HIDDEN hand -- leaving the slot empty and the physical/logical hands
---disagreeing by one. `_handle_deploy_drop`'s own `return_to_origin` already
---branches this way; this helper has to as well.
---
---Every TTS call is pcall-guarded: TTS userdata can throw a CLR NRE that an
---unguarded call does not catch (feedback_tts_stale_userdata), and this runs
---inside `onObjectDrop`, where a throw would take the whole drop handler with
---it. No readable GUID => clean no-op.
---@param player_key string|nil the seat the card was resolved to
---@param obj userdata|nil dropped TTS object
---@param card_name string|nil resolved card name; decides hand vs seeker zone
---@return boolean moved
---@return string destination "hand" or "seeker zone" -- for the caller's message
local function _return_card_to_owner(player_key, obj, card_name)
    local card_data = card_name and CARD_DB and CARD_DB[card_name]
    local is_seeker = (card_data and card_data.card_type == "seeker") or false
    local where = is_seeker and "seeker zone" or "hand"
    if not player_key or not obj then
        return false, where
    end
    local guid = nil
    pcall(function()
        guid = obj.getGUID()
    end)
    if type(guid) ~= "string" or guid == "" then
        return false, where
    end
    -- Evidence gate: only the engine's own ownership tag authorises a move.
    local tagged = Bridge and Bridge._card_owners and Bridge._card_owners[guid]
    if tagged ~= player_key then
        return false, where
    end
    if is_seeker then
        if not (Bridge and Bridge.move_card_to_seeker_zone) then
            return false, where
        end
        -- move_card_to_seeker_zone returns nothing, so mirror its own
        -- resolvability check rather than claiming a move it may have skipped.
        local resolved = nil
        pcall(function()
            resolved = getObjectFromGUID(guid)
        end)
        if not resolved then
            return false, where
        end
        local ok_seeker = pcall(Bridge.move_card_to_seeker_zone, player_key, guid)
        if ok_seeker then
            _reveal(obj)
        end
        return ok_seeker == true, where
    end
    if not (Bridge and Bridge.move_card_to_hand) then
        return false, where
    end
    -- S193 review R-H1: move_card_to_hand keeps the hide for the flight and
    -- lifts it on landing (Bridge._place_card_obj_in_hand); no reveal here.
    local ok, moved = pcall(Bridge.move_card_to_hand, player_key, guid)
    return (ok and moved == true), where
end

---Refusal text for a "not your card" drop, phrased to match what actually
---happened. S30 review F2: the three call sites used to print the claim
---"returned to its owner's hand" on the line BEFORE the move was attempted,
---and the move fails on real paths -- an unreadable GUID, a dead hand zone
---after a Workshop GUID change, a faulting setPositionSmooth, and (since F1)
---the much commoner untagged-card path. An INSTRUCTION cannot be false; a
---claim about what just happened can be, and shipping a confident denial over
---the S29 stranded-card symptom is worse than the symptom.
---@param moved boolean
---@param where string "hand" or "seeker zone"
---@return string
local function _not_your_card_message(moved, where)
    if moved then
        return "Not your card — returned to its owner's " .. where .. "."
    end
    return "Not your card — return it to your hand."
end

---Diagnose a card drop whose name could not be resolved at all.
---
---A silent no-op makes the drop feel broken when the card's CardID is missing
---from CARD_ID_MAP or the resolved name isn't in either player's hand. Print
---the inputs so the player can report exactly what failed.
---
---🔴 DELIBERATELY DOES NOT MOVE THE OBJECT. If the card did not resolve, the
---dropped thing may not be a game card at all -- a die, a token, the player's
---own scenery -- and nothing here knows whose hand it would belong in. Guessing
---a destination would teleport a player's own props off the table. The defect
---these call sites had was the SILENCE, not the position.
---
---🔴 TWO causes, not one (S30 review F6). `Bridge.detect_zone_card` returns nil
---from two quite different places, and the advice has to cover both because
---the caller cannot tell them apart:
---  (1) the NAME never resolved -- no CARD_ID_MAP entry for the CardID and no
---      usable getName/getNickname. That is the CARD_ID_MAP-override case.
---  (2) the name resolved perfectly but matched no entry of either player's
---      `State.players[pk].hand` and neither `seeker_card`. This is the
---      COMMONER one -- a card already deployed or discarded, a card taken off
---      the deck outside the engine, or a hand that has desynced -- and an
---      override file would do nothing whatsoever for it.
---Naming only (1) sent the player to edit a data file over a state problem,
---and after S30 this text ships from FOUR call sites instead of one.
---
---The getName/getNickname fallback is now live. It was dead: TTS returns the
---EMPTY STRING, not nil, for an unnamed object, and `"" or x` is `""` in Lua,
---so `getNickname` was never once consulted. Ordered as
---`Bridge.detect_zone_card` orders it.
---@param dropped_obj userdata
local function _warn_unresolved_card_drop(dropped_obj, player_color)
    local function safe_str(method_name)
        local ok, result = pcall(function()
            return dropped_obj[method_name]()
        end)
        if ok and type(result) == "string" and result ~= "" then
            return result
        end
        return nil
    end
    local diag_name = safe_str("getName") or safe_str("getNickname") or "?"
    local diag_id = "?"
    pcall(function()
        local data = dropped_obj.getData()
        if data and data.CardID ~= nil then
            diag_id = tostring(data.CardID)
        end
    end)
    _tell(
        player_color,
        "Card drop ignored: could not identify this card (got name='"
            .. diag_name
            .. "', CardID="
            .. diag_id
            .. "). Either it is not in either player's hand — only cards the engine dealt into a hand "
            .. "are recognised — or its CardID needs an entry in lua/card_id_map_overrides.lua.",
        { r = 1, g = 0.6, b = 0.4 }
    )
end

---S35 Stage D fix round F2 -- the PHYSICAL answer channel's seat gate, a
---deliberate mirror of ui.lua's `_prompt_owner_ok` (the predicate all nine HUD
---click channels share). Same three arms, in the same order and for the same
---reasons, so the two halves of the answer surface can never disagree about
---who owes an answer:
---  1. hot seat (the project default) falls open -- one human answers for both
---     seats, and a colour test there would break the ordinary table;
---  2. an owner with no configured colour falls open;
---  3. an owner whose colour NOBODY OCCUPIES falls open -- the bot-opponent /
---     disconnect shape (S31's ruling: tightening this arm deadlocks the
---     prompt for everyone, and what the fall-open owes is disclosure, not
---     enforcement).
---Only when a real human is seated at the owner's colour does the dropping
---colour have to match. Scope (S70, register B-7 closed): every STANDEE door
----- the free-position marker (S35, where it began: a decision ROUTED to the
---other seat whose only affordance is a drag), the anchored spell position,
---the granted move, Teleport's position pick, the active unit's own move /
---shift / charge, the deploy placement -- and the two world-space unit
---buttons (onUnitActivateClick / onUnitTargetClick). The CARD drop doors
---authenticate a card by the hand it came from (`Bridge.detect_zone_card`
---resolves its owner, which must be the prompt's seat) AND, since the S193
---review (R-S6), through `_card_seat_refused` below: the dropping colour must
---be that seat's, so a card pulled from the other hand cannot be played for it.
---@param d table|nil the live pending decision
---@param player_color string|nil the colour of the seat that dropped the object
---@return boolean ok
---@return string|nil owner_color the seat owed the answer, when the gate bites
local function _drop_owner_ok(d, player_color)
    -- S81 (BOT-l): a BOT seat answers its own prompts. A human's drag or
    -- world-button click on one is ignored -- hot seat included, which is the
    -- bot game's own configuration (one human at the table). Only a coloured
    -- event is refused: the bot and the S68 drivers act with no colour.
    --
    -- S81 F-10: this predicate PRINTS NOTHING. The doors that print their own
    -- refusal ("That marker is Blue (Bot)'s to place") already name the bot
    -- seat through the returned colour; a note_bot_click here printed a
    -- second line on every one of them, and broke the S70 N-2 rule (a
    -- non-door standee snaps back silently). The third return tells the
    -- SILENT doors (the two world-space buttons) to note it themselves.
    if player_color and d and d.player_key and State.is_bot and State.is_bot(d.player_key) then
        local bp = State.players[d.player_key]
        return false, ((bp and bp.color) or d.player_key) .. " (Bot)", true
    end
    -- S193 (online fix 1.1): the seat half is THE shared predicate,
    -- Bridge.seat_ok -- hot seat, an owner without a colour and an unseated
    -- owner fall open exactly as the three arms here used to. One change of
    -- contract, deliberate: a NIL colour (a scripted drop, the bot, an agent
    -- exec) now falls open online too; it used to be refused when the owner's
    -- colour was seated (`nil == color` was false).
    if not (Bridge and Bridge.seat_ok) then
        return true
    end
    local ok, owner_color = Bridge.seat_ok(player_color, d and d.player_key)
    if ok then
        return true
    end
    return false, owner_color
end

---S219 (L4, V1): a card dropped while no deploy door takes one (an item's
---open equip target or its confirm, a placement, a swap pick) goes back to its
---owner's hand ONLY when every one of these holds:
---  * it is not the open prompt's own card (`context.card_obj`, by GUID) --
---    that card is out on the table on purpose while its target is picked;
---  * the dropper may act for the owner (`_drop_owner_ok`: hot seat and a bot
---    seat behave as at every other card door);
---  * the owner's PHYSICAL hand (`getHandObjects`) holds fewer cards of that
---    name than the LOGICAL hand -- so one of them really is out of the hand.
---    A table twin of a card still held, or a card whose seat's hand cannot be
---    read, is left where it is.
---The move itself needs the engine's ownership tag (`_return_card_to_owner`).
---A line is printed only when the card actually moved.
---@param obj userdata
---@param d table the open decision
---@param player_color string
local function _refuse_card_drop_to_hand(obj, d, player_color)
    local ok, card_name, card_owner = pcall(Bridge.detect_zone_card, nil, obj)
    if not (ok and card_name and card_owner) then
        return
    end
    local guid = Bridge._card_guid_of and Bridge._card_guid_of(obj)
    local own = d and d.context and d.context.card_obj
    local own_guid = own and Bridge._card_guid_of and Bridge._card_guid_of(own)
    if guid and own_guid and guid == own_guid then
        return
    end
    if not _drop_owner_ok({ player_key = card_owner }, player_color) then
        return
    end
    local p = State.players and State.players[card_owner]
    local logical = 0
    for _, c in ipairs((p and p.hand) or {}) do
        if c == card_name then
            logical = logical + 1
        end
    end
    local color = p and p.color
    local read, list = pcall(function()
        return Player[color].getHandObjects()
    end)
    if not (color and read and type(list) == "table") then
        return
    end
    local physical = 0
    for _, held in ipairs(list) do
        local ok_n, n = pcall(Bridge.detect_zone_card, nil, held)
        if ok_n and n == card_name then
            physical = physical + 1
        end
    end
    if physical >= logical then
        return
    end
    if _return_card_to_owner(card_owner, obj, card_name) then
        local seat = (GameLog and GameLog.seat and GameLog.seat(card_owner)) or tostring(card_owner)
        _tell(
            player_color,
            tostring(card_name) .. " cannot be played now — returned to " .. seat .. "'s hand.",
            { r = 1, g = 0.5, b = 0.4 }
        )
    end
end

---S193 review R-S6: a card door's seat check. Called once the card's owner
---(the hand it came from) is known to be the prompt's seat `d.player_key`:
---the DROPPING colour must be that seat's too (`_drop_owner_ok` -- hot seat,
---a nil colour and an unseated owner fall open; a human's drop on a bot
---seat's prompt is refused). A refused card goes home to its owner and the
---dropper alone is told. True when refused (the drop is consumed).
---@param dropped_obj userdata
---@param d table the live pending decision
---@param card_name string
---@param card_owner string the card's seat (== d.player_key here)
---@param player_color string|nil
---@return boolean refused
local function _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color)
    if _drop_owner_ok(d, player_color) then
        return false
    end
    local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
    _tell(player_color, _not_your_card_message(moved, where), { r = 1, g = 0.4, b = 0.4 })
    return true
end

---Card drop during Deploy phase. Ownership/type/echo are validated up-front;
---position is NOT validated here — the card can be dropped anywhere on the
---table. On pass, show a Confirm/Return-to-hand dialog; the player explicitly
---commits the deployment. The deployment-zone outline remains visible all
---game so the player can use it to place their standees separately.
---@param dropped_obj userdata
---@param d table pending decision
local function _handle_deploy_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name then
        _warn_unresolved_card_drop(dropped_obj, player_color)
        return
    end

    local function return_to_origin()
        -- S193 (2.1) / review R-H1: hidden on its way home, lifted on landing
        -- (a seeker is revealed by move_card_to_seeker_zone: its slot is public).
        _back_to_hand(dropped_obj, d.player_key)
        -- Seekers go back to their zone slot; units return to the hand zone.
        local cd = CARD_DB and CARD_DB[card_name]
        if cd and cd.card_type == "seeker" and Bridge and Bridge.move_card_to_seeker_zone then
            local ok_g, g = pcall(function()
                return dropped_obj.getGUID()
            end)
            if ok_g and type(g) == "string" then
                Bridge.move_card_to_seeker_zone(d.player_key, g)
                return
            end
        end
        local hz_guid = DEPLOY_HAND_ZONE_GUIDS[d.player_key]
        local hz = hz_guid and getObjectFromGUID(hz_guid)
        if hz then
            dropped_obj.setPositionSmooth(hz.getPosition())
        end
    end

    if card_owner ~= d.player_key then
        -- Sent to CARD_OWNER's own home, never `return_to_origin()` -- that
        -- closure targets the ACTIVE seat's hand zone. See
        -- _return_card_to_owner, which also picks hand vs seeker zone.
        -- The message is issued AFTER the attempt and reports its outcome (F2).
        local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
        _tell(player_color, _not_your_card_message(moved, where), { r = 1, g = 0.4, b = 0.4 })
        return
    end
    if _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color) then
        return -- S193 review R-S6
    end

    local card_data = CARD_DB and CARD_DB[card_name]
    if not card_data then
        _tell(player_color, "Unknown card.", { r = 1, g = 0.4, b = 0.4 })
        return_to_origin()
        return
    end
    if card_data.card_type == "attachment" then
        _tell(
            player_color,
            "Place all your units first, then equip items — drop attachments in the EQUIP step.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return_to_origin()
        return
    end
    if card_data.card_type ~= "unit" and card_data.card_type ~= "seeker" then
        _tell(player_color, "Only unit/seeker cards can be deployed.", { r = 1, g = 0.4, b = 0.4 })
        return_to_origin()
        return
    end

    local cost = card_data.echo_cost or 0
    local player = State.players[d.player_key]
    if cost > player.echo then
        _tell(player_color, "Not enough echo (" .. player.echo .. "/" .. cost .. ").", { r = 1, g = 0.4, b = 0.4 })
        return_to_origin()
        return
    end

    local pos = dropped_obj.getPosition()
    local pos_table = { pos.x or pos[1] or 0, pos.y or pos[2] or 1, pos.z or pos[3] or 0 }
    UI_Decision.show_deploy_confirm(d.player_key, card_name, dropped_obj, pos_table)
end

---Card drop during the deploy item_equip sub-phase. Validates attachment
---type / ownership, then delegates to Phases._deploy_equip_drop which
---handles echo check, target enumeration, and the picker hand-off.
---Rejects non-attachment cards (units / spells) with a clear message.
---@param dropped_obj userdata
---@param d table pending decision (type=deploy_equip_select)
local function _handle_deploy_equip_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name then
        _warn_unresolved_card_drop(dropped_obj, player_color)
        return
    end

    local function return_to_hand()
        _back_to_hand(dropped_obj, d.player_key) -- S193 (2.1) / review R-H1
        local hz_guid = DEPLOY_HAND_ZONE_GUIDS[d.player_key]
        local hz = hz_guid and getObjectFromGUID(hz_guid)
        if hz then
            dropped_obj.setPositionSmooth(hz.getPosition())
        end
    end

    if card_owner ~= d.player_key then
        -- Sent to CARD_OWNER's own home, never `return_to_hand()` -- that
        -- closure targets the ACTIVE seat's hand zone. See
        -- _return_card_to_owner. Message follows the outcome (F2).
        local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
        _tell(player_color, _not_your_card_message(moved, where), { r = 1, g = 0.4, b = 0.4 })
        return
    end
    if _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color) then
        return -- S193 review R-S6
    end

    local card_data = CARD_DB and CARD_DB[card_name]
    if not card_data then
        _tell(player_color, "Unknown card.", { r = 1, g = 0.4, b = 0.4 })
        return_to_hand()
        return
    end
    if card_data.card_type ~= "attachment" then
        _tell(
            player_color,
            "Only attachments can be equipped — units / seekers are placed in the previous step.",
            { r = 1, g = 0.5, b = 0.4 }
        )
        return_to_hand()
        return
    end

    Phases._deploy_equip_drop(d.player_key, card_name, dropped_obj)
end

---Handle card drop during action phase (spell casting).
---@param dropped_obj userdata
---@param d table pending decision
local function _handle_action_card_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name then
        _warn_unresolved_card_drop(dropped_obj, player_color)
        return
    end

    -- Validate ownership matches active player
    if card_owner ~= d.player_key then
        -- Home to CARD_OWNER's own slot. This handler has no snap-back closure
        -- of its own, and the two in the deploy handlers would have been the
        -- wrong destination anyway. See _return_card_to_owner. Message follows
        -- the outcome (F2).
        local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
        _tell(player_color, _not_your_card_message(moved, where), { r = 1, g = 0.4, b = 0.4 })
        return
    end
    if _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color) then
        return -- S193 review R-S6
    end

    -- Check if it's a spell card
    local card_data = CARD_DB and CARD_DB[card_name]
    if not card_data or (card_data.card_type ~= "channel" and card_data.card_type ~= "swift") then
        _tell(player_color, "Not a spell card — return it to your hand.", { r = 1, g = 0.4, b = 0.4 })
        _back_to_hand(dropped_obj, d.player_key) -- S193 (2.1) / review R-H1
        local hz_guid = DEPLOY_HAND_ZONE_GUIDS[d.player_key]
        local hz = hz_guid and getObjectFromGUID(hz_guid)
        if hz then
            dropped_obj.setPositionSmooth(hz.getPosition())
        end
        return
    end

    -- Capture the physical card so Bridge's on_spell_resolved listener
    -- can move it to the discard pile once the spell finishes resolving
    -- (handles both immediate-resolve and target-picker spell flows).
    -- `card_name` is passed so the listener can tell THIS cast's resolution
    -- apart from an opponent's reactive swift resolving mid-flight, which used
    -- to discard this card and disarm the capture (S30 B1).
    if Bridge and Bridge.capture_spell_drop then
        local ok, guid = pcall(function()
            return dropped_obj.getGUID()
        end)
        if ok and type(guid) == "string" and guid ~= "" then
            Bridge.capture_spell_drop(guid, card_owner, card_name)
        end
    end

    -- S193 review R-H2a: NOT revealed here -- the cast is not validated yet
    -- (a refused or cancelled cast sends the card back to the hand). The
    -- reveal belongs to the accepted cast (phases.lua, stage F4) or the pile.
    -- Resolve as spell action through orchestration
    UI_Decision.resolve({ action = "spell", card_name = card_name })
end

---R28-d (S79, register R-28): a card dropped while the quiet-point window
---(`proactive_swift_window`) is up. The window's owner -- the NON-active seat --
---may answer it by dragging the card as well as by clicking it. The CARD door's
---authentication, as at `_handle_action_card_drop`: the card's owner (the hand
---it came from, `Bridge.detect_zone_card`) must be the window's seat, and
---(S193 review R-S6) so must the dropping colour (`_card_seat_refused`). And
---only a card the window OFFERED casts: anything else (a
---reaction-only swift, a channel, a card that cannot be cast now) goes home and
---the window stays up for a real answer. The card name is not printed: this
---line is public and the card was in a hidden hand.
---@param dropped_obj userdata
---@param d table the live `proactive_swift_window` decision
local function _handle_proactive_window_card_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name then
        _warn_unresolved_card_drop(dropped_obj, player_color)
        return
    end
    if card_owner ~= d.player_key then
        -- Rules m2 (S79 F1): the only other seat is the ACTIVE one, dropping
        -- its OWN card before its menu is up -- not "not your card". Homed to
        -- the card's owner either way; the card is not named.
        -- S193 review R-H6: the line names no swift -- the window opens only
        -- when the other seat holds a castable one, so saying so tells the
        -- active seat what is in the other hand.
        local moved = _return_card_to_owner(card_owner, dropped_obj, card_name)
        if moved then
            _tell(
                player_color,
                "Wait — the other player is still deciding. The card was returned to your hand.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        else
            _tell(
                player_color,
                "Wait — the other player is still deciding. Return the card to your hand.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end
    if _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color) then
        return -- S193 review R-S6
    end
    local offered = false
    for _, n in ipairs((d.context and d.context.available_swifts) or {}) do
        if n == card_name then
            offered = true
            break
        end
    end
    if not offered then
        local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
        if moved then
            _tell(
                player_color,
                "That card cannot be cast in this window — it was returned to its owner's " .. where .. ".",
                { r = 1, g = 0.7, b = 0.4 }
            )
        else
            _tell(
                player_color,
                "That card cannot be cast in this window — return it to your hand.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end
    -- Captured exactly as the active player's drop is, so the on_spell_resolved
    -- listener discards THIS physical card and every non-resolving exit of the
    -- window's cast (spells_swift.lua `_proactive_window_cast`) releases it.
    if Bridge and Bridge.capture_spell_drop then
        local ok, guid = pcall(function()
            return dropped_obj.getGUID()
        end)
        if ok and type(guid) == "string" and guid ~= "" then
            Bridge.capture_spell_drop(guid, card_owner, card_name)
        end
    end
    -- S193 review R-H2a: not revealed here; the accepted cast reveals it
    -- (stage F4) or the pile does.
    UI_Decision.resolve({ card_name = card_name })
end

---The reserved Nickname phases.lua's free-position fork stamps on the target
---marker, and the drop door's key below. Read from `Phases`, which spawns the
---marker and owns the sweep that destroys it -- the literal used to be spelled
---out here AND in this file's onLoad sweep, which is two copies of a key that
---has to match the setName call in a third file. Never a guid -- see the door's
---own comment.
local TARGET_MARKER_NAME = Phases.TARGET_MARKER_NAME

---Is this dropped object the engine's free-position target marker?
---
---Name-keyed, and the " <digits>" duplicate suffix is stripped first --
---Bridge's own convention (Bridge.is_standee_object / _standee_name_matches,
---`name:gsub("%s+%d+$", "")`): TTS renames a second object sharing a Nickname
---to "Foo 2", and a marker cloned while a stale one is still in the world
---comes back suffixed. Every access is pcall'd: getAllObjects and the drop
---callbacks can both hand back a wrapper for an object TTS already destroyed,
---where even a plain field read faults (feedback_tts_stale_userdata).
---@param obj userdata
---@return boolean
local function _is_target_marker(obj)
    local ok_name, name = pcall(function()
        return obj.getName()
    end)
    if not (ok_name and type(name) == "string") then
        return false
    end
    local stripped = name:gsub("%s+%d+$", "")
    return stripped == TARGET_MARKER_NAME
end

---S193 (online fix 1.1): the seat gate of a CLICK door (a world-space button
---or a HUD toggle that answers `d`). `_drop_owner_ok` decides; a refused bot
---prompt gets the one amber bot note (UI_Decision.note_bot_click), any other
---refusal one private line to the clicking seat naming what it is not theirs
---to do. Returns true when the click may go on.
---@param d table|nil the live pending decision
---@param color string|nil the clicking colour
---@param what string e.g. "That target pick"
---@return boolean ok
local function _click_seat_ok(d, color, what)
    local ok, owner_color, bot = _drop_owner_ok(d, color)
    if ok then
        return true
    end
    if bot then
        if UI_Decision and UI_Decision.note_bot_click then
            UI_Decision.note_bot_click(d.player_key)
        end
        return false
    end
    _tell(
        color,
        what .. " is " .. tostring(owner_color) .. "'s — the click was ignored.",
        { r = 1, g = 0.7, b = 0.4 }
    )
    return false
end

---Pickup-position cache, populated by onObjectPickUp. Used to snap a standee
---back to where the player grabbed it when its name doesn't match any staged
---card during the deploy-phase placing sub-phase, and (S179 fix round, P-F) by
---Answer the Call's door to adopt an origin-less model the seat picked up from
---its own side of the table. Declared here so the action door below sees it.
local _pickup_state = {}

---The ONE unit whose standee the live action-phase door accepts: the granted
---ally, the anchored slot's anchor, the Teleport picker's unit, or the active
---unit. nil when no door is live. Mirrors the per-branch keys below (S70).
---@param d table|nil the live pending decision
---@return string|nil unit_id
local function _door_unit_id(d)
    local mode = Phases and Phases._action_mode or nil
    if
        mode == "granted_move"
        or mode == "granted_ap_move"
        or mode == "granted_ap_charge"
        or mode == "granted_ap_shift"
    then
        return d and d.context and d.context.unit_id or nil
    end
    if mode == "spell_pick_position" and d and d.type == "action_select_spell_slot_position" then
        -- S179 / S180: a unit drag's handle is the new unit's tray model
        -- (an unregistered object), never the ally.
        if Spells and Spells.unit_drag and Spells.unit_drag(d) then
            return nil
        end
        local pending = Phases._pending_position_spell
        return pending and pending.unit_id or nil
    end
    if mode == "skill_pick_position" then
        local pending = Phases._pending_position_skill
        return pending and pending.unit_id or nil
    end
    return State.current_activation and State.current_activation.unit_id or nil
end

---Handle standee (non-Card) drop during action phase (movement).
---@param dropped_obj userdata
---@param d table pending decision
---@param player_color string|nil the colour of the seat that dropped it (F2)
local function _handle_action_unit_drop(dropped_obj, d, player_color)
    local guid = dropped_obj.getGUID()

    -- S35 Stage D1: the FREE-position TARGET MARKER (the answer protocol's
    -- `free = true` position variant). The marker is not a unit, so this
    -- branch must sit BEFORE the find_unit_by_guid bail below -- and it keys
    -- on the SAME two-key gate as the anchored branch (the spell mode AND a
    -- live pending decision of the position type, S34 fix round [1]) PLUS the
    -- dropped object's reserved NAME plus its not being a registered unit.
    -- The anchored holder carries unit_id and no marker, the free holder a
    -- marker and no unit_id, so the two door keys can never claim each other's
    -- drops. A leaked pair (mode outliving its decision) self-disarms on the
    -- decision-type key, and a leaked MARKER's drop then resolves nothing --
    -- the onLoad sweep is what cleans the object up.
    --
    -- 🔴 NEVER BY GUID (Stage D fix round, F1). The pre-fix key was
    -- `pending.marker_guid == guid`, captured synchronously off a fresh
    -- `template.clone` -- and a clone initially reports its SOURCE object's
    -- guid, because TTS reassigns colliding guids asynchronously, frames
    -- later (bridge.lua's measured spawn contract; the 2H-46 die prompt froze
    -- twice on the same drift). So the held key addressed the mod's own
    -- deploy-zone template, the real marker's drop-time guid never matched,
    -- and a compelled slot -- which paints no Cancel -- had no working
    -- affordance at all. The name is stable across the reassignment; the
    -- holder's marker REFERENCE is what teardown uses.
    if Phases._action_mode == "spell_pick_position" and d and d.type == "action_select_spell_slot_position" then
        local pending = Phases._pending_position_spell
        -- S179: Answer the Call's fallback handle (no idle model of the card)
        -- is the same marker, held on the drag record instead of the holder.
        -- (S180: a free slot under the drag has no marker at all -- with no
        -- idle model nothing is armed and the holder's marker is the handle.)
        local rd = Spells and Spells.unit_drag and Spells.unit_drag(d) or nil
        local live_marker = pending and (pending.marker or (rd and rd.marker))
        -- `not Bridge.find_unit_by_guid(guid)`: a registered standee is never
        -- the marker, whatever it is nicknamed -- so a mod-side rename can
        -- never turn somebody's unit into an answer token.
        if live_marker and not Bridge.find_unit_by_guid(guid) and _is_target_marker(dropped_obj) then
            -- F2: enforce the routing the HUD already enforces. A wrong-seat
            -- drag is IGNORED, not refused into the walk -- the decision must
            -- survive so the seat that actually owes the answer can still
            -- give it -- and the marker goes home to its spawn point so the
            -- next drag starts where the prompt put it.
            local ok_seat, owner_color = _drop_owner_ok(d, player_color)
            if not ok_seat then
                pcall(function()
                    -- phases.lua's free fork spawns at the battlefield
                    -- centre (ruling #5); this is that same point.
                    dropped_obj.setPositionSmooth({ 0, 1, 0 })
                end)
                _tell(
                    player_color,
                    "That marker is " .. tostring(owner_color) .. "'s to place — the drag was ignored.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
                return
            end
            local mpos = dropped_obj.getPosition()
            local mdest = { mpos.x or mpos[1] or 0, mpos.y or mpos[2] or 1, mpos.z or mpos[3] or 0 }
            UI_Decision.resolve({ destination = mdest })
            return
        end
        -- S179 (owner): Answer the Call -- the seat drags the NEW unit's own
        -- model out of its tray; S180: Dimension Breach and Mind Harvest the
        -- same, through this one branch. That model is not a registered unit,
        -- so this branch sits before the find_unit_by_guid bail below. Same
        -- two-key gate as the anchored branch (mode + decision type) plus the
        -- drag record of THIS decision (Spells.unit_drag, by identity). The
        -- model must be Bridge.deploy_standee_ok's: a standee, no unit's /
        -- husk's / terrain's, named for the chosen card, from the ANSWERING
        -- seat's tray (rd.pk -- Mind Harvest: the opponent's, not the
        -- caster's). A wrong-seat drop is ignored and the model goes home (the
        -- F2 contract). A tray model of that seat's that is not the chosen
        -- card goes home too, with a line that never names the card (it is in
        -- a hand the other seat may not see). Anything else unregistered (the
        -- other seat's tray, props) falls through to the bail below, silent
        -- as before.
        if pending and rd and not Bridge.find_unit_by_guid(guid) then
            -- S180 fix round (Q-A): a player's hand took the model, so a glide
            -- home it was on is superseded -- the drop is taken at face value.
            if Bridge.clear_returning then
                Bridge.clear_returning(guid)
            end
            ---S180 fix round (Q-B, ruling): put back in the answering seat's
            ---OWN tray area (off the battlefield, its quadrant: the adopt
            ---rule) -- a plain click included -- is NO ANSWER: home, nothing
            ---said, nothing counted, the prompt stays as it is.
            local function back_in_own_tray()
                local ok_p, p = pcall(function()
                    return dropped_obj.getPosition()
                end)
                return ok_p and Bridge.adoptable_tray_spot(rd.pk, p) or false
            end
            local ok_model, why = Bridge.deploy_standee_ok(dropped_obj, rd.card_name, rd.pk)
            -- S179 fix round (P-F): the right card with NO origin (an importer
            -- mini the layout never adopted -- a reload mid-setup): adopted at
            -- its pickup spot when it was picked up off the field on the
            -- caster's own side (Bridge.adoptable_tray_spot), else refused
            -- with a line (never silently ignored).
            if not ok_model and why == "owner" and Bridge.standee_tray_owner(dropped_obj) == nil then
                local snap = _pickup_state[guid]
                if snap and snap.pos and Bridge.adoptable_tray_spot(rd.pk, snap.pos) then
                    Bridge.adopt_standee_origin(dropped_obj, snap.pos)
                    ok_model, why = Bridge.deploy_standee_ok(dropped_obj, rd.card_name, rd.pk)
                else
                    _tell(
                        player_color,
                        "That model is not from your tray — drag the one from your own tray.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                    return
                end
            end
            if not ok_model then
                if why == "name" and Bridge.standee_tray_owner(dropped_obj) == rd.pk then
                    local clicked = back_in_own_tray() -- (read before it moves)
                    pcall(Bridge.return_standee_to_origin, guid)
                    if clicked then
                        return
                    end
                    -- (S180: Answer the Call keeps its S179 words; the other
                    -- spells name themselves -- never the chosen card)
                    local what = (rd.spell == nil or rd.spell == "Answer the Call") and "this reinforcement"
                        or tostring(rd.spell)
                    _tell(
                        player_color,
                        "That is not the unit " .. what .. " deploys — drag the one the prompt names.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                return
            end
            local ok_seat, owner_color = _drop_owner_ok(d, player_color)
            if not ok_seat then
                pcall(Bridge.return_standee_to_origin, guid)
                _tell(
                    player_color,
                    "That model is " .. tostring(owner_color) .. "'s to place — the drag was ignored.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
                return
            end
            if back_in_own_tray() then
                pcall(Bridge.return_standee_to_origin, guid)
                return
            end
            local rpos = dropped_obj.getPosition()
            local rdest = { rpos.x or rpos[1] or 0, rpos.y or rpos[2] or 1, rpos.z or rpos[3] or 0 }
            rd.dropped_guid = guid
            UI_Decision.resolve({ destination = rdest })
            return
        end
    end

    -- Find the unit by its GUID
    local uid = Bridge.find_unit_by_guid(guid)
    if not uid then
        return
    end

    -- S70 (register B-7): the seat gate for EVERY standee door below -- the
    -- granted move, the anchored spell position, Teleport's position pick
    -- and the active unit's own move / shift / charge. Same predicate as the
    -- free-marker branch above and as ui.lua's `_prompt_owner_ok`, so the
    -- physical and HUD halves of the answer surface agree about who owes the
    -- answer. The owner is `d.player_key` in every case: the ally's owner on
    -- a granted move, the RESPONDER on an anchored slot, the active player
    -- otherwise. Hot seat, an owner without a colour and an unseated owner
    -- all fall open, so the ordinary table is untouched.
    --
    -- A wrong-seat drag is IGNORED, never refused into the flow (the F2
    -- contract): the decision survives for the seat that owes it, and the
    -- standee goes back to where the engine has it, exactly as the stray
    -- branches below send a non-matching standee home.
    --
    -- The amber line is printed only when the dragged standee is the one the
    -- live door would have ACCEPTED (S70 review N-2): any other standee was a
    -- silent snap-back before this gate and stays one -- the active player
    -- dragging their own unit while the opponent owes an anchored slot must
    -- not be told "that unit is Blue's".
    local ok_seat, owner_color = _drop_owner_ok(d, player_color)
    if not ok_seat then
        local held = State.units[uid]
        if held and held.position then
            dropped_obj.setPositionSmooth(held.position)
        end
        if uid == _door_unit_id(d) then
            _tell(
                player_color,
                "That unit is " .. tostring(owner_color) .. "'s to move — the drag was ignored.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end

    -- Phase 2H-51: granted move (or granted-ap move sub-action). The dragged
    -- standee must be the granted ally itself (d.context.unit_id) AND we must
    -- be in a granted drag mode. Any other standee drag snaps back so a stray
    -- ally drag can't move a non-granted unit. This branch is FIRST because
    -- the granted ally is NOT the active unit, so the active-unit gate below
    -- would otherwise snap it back.
    -- S151: the granted charge / shift drag modes (the granted AP prompt's
    -- Charge / Shift buttons) resolve the same drop as a charge or a shift.
    -- The charge's target is the engine's to find (the one chargeable enemy in
    -- melee reach of the drop; several -> action_granted_charge_pick).
    local gmode = Phases._action_mode
    if
        gmode == "granted_move"
        or gmode == "granted_ap_move"
        or gmode == "granted_ap_charge"
        or gmode == "granted_ap_shift"
    then
        if not (d and d.context and d.context.unit_id == uid) then
            local stray = State.units[uid]
            if stray and stray.position then
                dropped_obj.setPositionSmooth(stray.position)
            end
            return
        end
        -- Review U3: while the charge pick is up the drop answers nothing (it
        -- used to resolve the pick with a destination, read as Cancel): the
        -- standee goes back to where the engine has it and the pick stays.
        if d.type == "action_granted_charge_pick" then
            local held = State.units[uid]
            if held and held.position then
                dropped_obj.setPositionSmooth(held.position)
            end
            return
        end
        local gpos = dropped_obj.getPosition()
        local gdest = { gpos.x or gpos[1] or 0, gpos.y or gpos[2] or 1, gpos.z or gpos[3] or 0 }
        if gmode == "granted_ap_charge" and d.type == "action_granted_ap_choose" then
            UI_Decision.resolve({ action = "charge", destination = gdest })
        elseif gmode == "granted_ap_shift" and d.type == "action_granted_ap_choose" then
            UI_Decision.resolve({ action = "shift", destination = gdest })
        else
            UI_Decision.resolve({ destination = gdest })
        end
        return
    end

    -- S34: spell-slot position pick (the answer protocol's position kind).
    -- The dragged standee must be the slot's own ANCHOR unit
    -- (Phases._pending_position_spell.unit_id) -- never the active unit: in
    -- a reaction the responder is not the active player and the dragged ally
    -- is not the active unit, so this branch sits before the activated-unit
    -- gate below, like granted_move. Gated on the SPELL mode AND a live
    -- pending decision of the position type -- never on EITHER alone (S34 fix
    -- round [1]): the mode pair can outlive its decision (a depth-cap
    -- give-up, a mid-walk displacement), and pre-fix a leaked pair made the
    -- anchor's drop resolve whatever UNRELATED decision was pending with
    -- { destination = ... }. With both keys required the branch self-disarms:
    -- a leaked-pair drop falls through to the ordinary gates instead. Any
    -- other standee drag while the slot is genuinely live snaps back, so a
    -- stray drop cannot answer the slot with somebody else's position.
    if Phases._action_mode == "spell_pick_position" and d and d.type == "action_select_spell_slot_position" then
        local pending = Phases._pending_position_spell
        -- S179: under a reinforcement drag the anchor (the ally) is not the
        -- handle -- the new unit's tray model is (branch above).
        local reinforcing = Spells and Spells.unit_drag and Spells.unit_drag(d)
        if reinforcing or not (pending and pending.unit_id == uid) then
            local stray = State.units[uid]
            if stray and stray.position then
                dropped_obj.setPositionSmooth(stray.position)
            end
            return
        end
        local spos = dropped_obj.getPosition()
        local sdest = { spos.x or spos[1] or 0, spos.y or spos[2] or 1, spos.z or spos[3] or 0 }
        UI_Decision.resolve({ destination = sdest })
        return
    end

    -- Must be the currently activated unit
    if not State.current_activation or State.current_activation.unit_id ~= uid then
        -- Snap back
        local unit = State.units[uid]
        if unit and unit.position then
            dropped_obj.setPositionSmooth(unit.position)
        end
        return
    end

    local pos = dropped_obj.getPosition()
    local dest = { pos.x or pos[1] or 0, pos.y or pos[2] or 1, pos.z or pos[3] or 0 }

    -- Position-pick mode (Phase 2H-41): the player is choosing a destination
    -- for a position-filter AP skill (e.g. Teleport). Resolve the pending
    -- decision with the drop point; Phases._prompt_skill_position's callback
    -- spends the AP and resolves the skill.
    if Phases._action_mode == "skill_pick_position" then
        local pending = Phases._pending_position_skill
        if not pending or pending.unit_id ~= uid then
            local unit = State.units[uid]
            if unit and unit.position then
                dropped_obj.setPositionSmooth(unit.position)
            end
            return
        end
        UI_Decision.resolve({ destination = dest })
        return
    end

    -- Dispatch: shift mode, charge mode, or normal move. Charge consumes the
    -- drop position as a destination; target is resolved by adjacency inside
    -- Phases._action_charge_drag.
    local action = "move"
    if Phases._action_mode == "shift" then
        action = "shift"
    elseif Phases._action_mode == "charge" then
        action = "charge"
    end

    UI_Decision.resolve({ action = action, destination = dest })
end

-- (_pickup_state, the pickup-position cache, is declared above
-- _door_unit_id: S179 fix round, the action door reads it too.)

-- Standee-name matching (TTS " <digits>" duplicate suffix + the mod-side
-- Nickname typo aliases) lives in ONE place: Bridge.STANDEE_NAME_ALIASES /
-- Bridge.standee_name_matches. This file used to carry a byte-identical
-- private copy, which meant an alias added for one path (deploy drop vs
-- Bridge.claim_standee_for_card) silently missed the other. bridge.lua loads
-- before main.lua (lua/_build_order.txt: 11 vs 36), so the Bridge function is
-- already defined by the time _handle_place_model_drop can run.

---Snap a standee back to where the player picked it up (recorded by
---onObjectPickUp). Falls back to no-op if no pickup state was captured.
---@param obj userdata
local function _snap_back(obj)
    local guid = nil
    pcall(function()
        guid = obj.getGUID()
    end)
    local snap = guid and _pickup_state[guid]
    if not snap then
        return
    end
    pcall(function()
        obj.setPositionSmooth(snap.pos)
        if snap.rot then
            obj.setRotationSmooth(snap.rot)
        end
    end)
end

---S193 (online fix 3.1 / 3.2): are stray standee drags put back? Online, and
---only for a coloured release -- hot seat and a scripted (nil-colour) drop
---keep their old behaviour.
---@param player_color string|nil
---@return boolean
local function _strays_go_back(player_color)
    return State.hot_seat == false and player_color ~= nil
end

---Owner fix 2026-12-08: a stray drag of a REGISTERED unit's standee (the
---action-phase 3.2 branches) goes back in hot seat too -- a vs-bot game is
---hot seat, and a standee left where it fell (on another unit) while the
---engine kept the old position was seen live twice. Only a player's release:
---a scripted (nil-colour) drop is still left alone. The deploy tray and bid
---card strays keep _strays_go_back (online only).
---@param player_color string|nil
---@return boolean
local function _registered_strays_go_back(player_color)
    return player_color ~= nil
end

---@param obj userdata
---@return string|nil
local function _obj_guid(obj)
    local ok, g = pcall(function()
        return obj.getGUID()
    end)
    if ok and type(g) == "string" and g ~= "" then
        return g
    end
    return nil
end

---S193 (3.1): an UNREGISTERED unit model with a recorded tray origin
---(Bridge.standee_tray_owner): an idle model of the tray, or one a seat just
---dragged out of it. Husks, terrain, tokens and dice have no origin. Never
---throws (every Bridge reader here is pcall-safe).
---@param obj userdata
---@return boolean
local function _is_tray_standee(obj)
    local guid = _obj_guid(obj)
    if not guid or not (Bridge and Bridge.is_standee_object and Bridge.standee_tray_owner) then
        return false
    end
    -- Defensive: a registered unit's standee never reaches the callers today
    -- (_enforce_placement_lock snaps it back first), and must never be sent
    -- to a tray slot if that ever changes.
    if Bridge.find_unit_by_guid and Bridge.find_unit_by_guid(guid) then
        return false
    end
    if not Bridge.is_standee_object(obj) then
        return false
    end
    return Bridge.standee_tray_owner(obj) ~= nil
end

---S193 (3.1): send a tray standee home to its tray slot. False (nothing done)
---for anything that is not one.
---@param obj userdata
---@return boolean sent
local function _home_tray_standee(obj)
    if not _is_tray_standee(obj) then
        return false
    end
    pcall(Bridge.return_standee_to_origin, _obj_guid(obj))
    return true
end

---S193 (3.2): put a REGISTERED unit's standee back where the engine has it
---(unit.position). Anything else is left alone. Never throws.
---Review round 3b (2026-12-08): only when it actually LEFT that position
---(Bridge.standee_off) -- a plain left-click fires pickup + drop with no
---movement, and must neither start a needless smooth move nor earn the
---caller's "Finish the current prompt first." An unreadable position counts
---as moved (put back, as before).
---@param obj userdata
---@return boolean put_back true when a registered standee was sent back
local function _put_back_registered(obj)
    local ok_t, otype = pcall(function()
        return obj.type
    end)
    if not ok_t or otype == "Card" then
        return false
    end
    local guid = _obj_guid(obj)
    local uid = guid and Bridge and Bridge.find_unit_by_guid and Bridge.find_unit_by_guid(guid) or nil
    local unit = uid and State.units[uid]
    if unit and unit.position then
        if Bridge.standee_off and Bridge.standee_off(obj, unit.position) == false then
            return false
        end
        pcall(function()
            obj.setPositionSmooth(unit.position)
        end)
        return true
    end
    return false
end

---A refused deploy-placement standee goes back: online (a coloured drop) a
---tray standee goes to its tray slot (S193, 3.1); otherwise, as before, to
---where it was picked up.
---@param obj userdata
---@param player_color string|nil
local function _send_back(obj, player_color)
    if _strays_go_back(player_color) and _home_tray_standee(obj) then
        return
    end
    _snap_back(obj)
end

---Standee drop during the deploy-phase placing sub-phase. Match the dropped
---object's name against the player's staged card list (TTS duplicate-suffix
---tolerated); on hit, open the place-confirm dialog so the player can fine-
---tune position before locking the unit in. Mismatched standees snap back.
---If a place-confirm is already active, this drop is ignored (the snap-back
---gate in onObjectDrop already permits re-drops of the in-confirm standee).
---@param dropped_obj userdata
---@param d table pending decision
---@param player_color string|nil the colour of the seat that dropped it (S70, B-7)
---@return string|nil status S193: "kept" (the drop stands: the place-confirm
---  opened, or the in-confirm standee was re-dropped by its seat), "sent" (it
---  was put back here), nil (ignored -- the caller decides, 3.1)
local function _handle_place_model_drop(dropped_obj, d, player_color)
    local pk = d.player_key
    local staged = (State.deploy_state and State.deploy_state.staged[pk]) or {}
    if #staged == 0 then
        return nil
    end
    -- S70 (register B-7): the same seat gate as the action-phase standee
    -- doors (_drop_owner_ok, the HUD predicate's mirror). The placing seat
    -- owns `deploy_place`; a wrong-seat drag is ignored and the standee goes
    -- back to where it was picked up, like a non-matching standee does.
    -- Gated ONLY where the drop would have done something (S70 review N-1):
    -- the in-confirm standee (Confirm reads its position at click time) and
    -- a staged-name match. This handler is reached for EVERY non-Card drop
    -- -- the waiting seat's own deck, dice and tokens included -- and those
    -- keep their old silent / name-mismatch paths.
    -- S193 review R-RG1: `in_confirm` -- the standee is the one being
    -- place-confirmed, so it goes back to the confirm spot (where the wrong
    -- seat picked it up, `_snap_back`), never to the tray: the placing seat's
    -- Confirm reads its position.
    local function wrong_seat(in_confirm)
        local ok_seat, owner_color = _drop_owner_ok(d, player_color)
        if ok_seat then
            return false
        end
        _tell(
            player_color,
            "That standee is " .. tostring(owner_color) .. "'s to place — the drag was ignored.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        if in_confirm then
            _snap_back(dropped_obj)
        else
            _send_back(dropped_obj, player_color)
        end
        return true
    end
    if UI_Decision.is_place_confirm_active() then
        -- The snap-back gate already permits the in-confirm standee to be
        -- repositioned. Subsequent drops just refine the standee's position;
        -- Confirm reads the standee's current position at click time.
        local pc = UI_Decision.get_place_confirm and UI_Decision.get_place_confirm() or nil
        local guid = nil
        pcall(function()
            guid = dropped_obj.getGUID()
        end)
        if pc and guid and pc.standee_guid == guid then
            if wrong_seat(true) then
                return "sent"
            end
            return "kept"
        end
        return nil
    end
    local name = ""
    pcall(function()
        name = dropped_obj.getName() or ""
    end)
    if name == "" then
        return nil
    end
    local idx = nil
    local matched_entry = nil
    for i, entry in ipairs(staged) do
        if Bridge.standee_name_matches(name, entry.card_name) then
            idx = i
            matched_entry = entry
            break
        end
    end
    if not idx then
        _tell(
            player_color,
            "Standee '" .. name .. "' does not match any staged card for this player.",
            { r = 1, g = 0.5, b = 0.5 }
        )
        _send_back(dropped_obj, player_color)
        return "sent"
    end
    if wrong_seat() then
        return "sent"
    end
    UI_Decision.show_place_confirm(pk, idx, matched_entry.card_name, dropped_obj)
    return "kept"
end

---S193 (2.1): the seat whose LOGICAL hand holds this card object, on the
---engine's own evidence (the ownership tag Bridge._card_owners plus the
---card's name in that seat's hand list), or nil.
---@param obj userdata
---@param guid string
---@return string|nil player_key
local function _hand_card_owner(obj, guid)
    local tag = Bridge and Bridge._card_owners and Bridge._card_owners[guid]
    local pdata = tag and State.players[tag]
    if not pdata or type(pdata.hand) ~= "table" then
        return nil
    end
    local name = Bridge.detect_zone_card and Bridge.detect_zone_card(nil, obj) or nil
    if not name then
        return nil
    end
    for _, c in ipairs(pdata.hand) do
        if c == name then
            return tag
        end
    end
    return nil
end

---S193 (2.1): hide `obj` from the opponent when it is a card from
---`player_color`'s own hand.
---@param player_color string
---@param obj userdata
---@param guid string
local function _hide_if_own_hand_card(player_color, obj, guid)
    if obj.type ~= "Card" or not (Bridge and Bridge.hide_card_from_opponent) then
        return
    end
    local owner = _hand_card_owner(obj, guid)
    if owner and State.players[owner].color == player_color then
        Bridge.hide_card_from_opponent(obj, owner)
    end
end

---Record where each object was picked up so we can snap it back on a rejected
---drop (currently used by the deploy-phase placing handler). Cheap to record
---unconditionally; the cache is keyed by GUID.
function onObjectPickUp(player_color, picked_obj)
    if not picked_obj then
        return
    end
    local guid = nil
    pcall(function()
        guid = picked_obj.getGUID()
    end)
    if not guid or guid == "" then
        return
    end
    -- S98 fix round (review_bridge M1): a standee picked up mid-glide or
    -- mid-claim-flight is the player's from now on. End that motion at once
    -- (unlocked, queue dropped, no further write) so the engine does not keep
    -- teleporting the held model, and the drop reads where the HAND let go.
    -- Before the pickup position below is recorded. pcall'd: it must never
    -- break the pickup.
    if Bridge and Bridge.stop_standee_motion then
        pcall(Bridge.stop_standee_motion, guid)
    end
    local pos, rot
    pcall(function()
        pos = picked_obj.getPosition()
        rot = picked_obj.getRotation()
    end)
    if pos then
        _pickup_state[guid] = { pos = pos, rot = rot }
    end
    -- S244: in a lesson only the piece the step names may be picked up; a
    -- refused piece is put back where it was when it is dropped.
    if Lesson and Lesson.on and Lesson.refuse_pickup(guid, player_color) then
        return
    end
    -- S193 review R-S2: online, the other seat grabbing a d20 whose owner's
    -- roll is awaited cancels the settle in flight (the owner rolls again).
    if Combat and Combat._on_die_picked_up then
        pcall(Combat._on_die_picked_up, picked_obj, player_color)
    end
    -- S193 (online fix 2.1): a card leaving its owner's hand is hidden from
    -- the opponent while it is out (a staged deploy card, a bid card in
    -- flight). Online only (Bridge.hide_card_from_opponent no-ops in hot
    -- seat), and only for the picker's OWN card: the engine's ownership tag
    -- names the picker's seat and the card is in that seat's logical hand (a
    -- seeker or a deployed unit card is public and is never hidden).
    if State.hot_seat == false and player_color ~= nil then
        pcall(_hide_if_own_hand_card, player_color, picked_obj, guid)
    end
    -- Setup placement: paint the keep-out rings appropriate to the current
    -- stage when the player picks up a tray piece. Terrain stages show the
    -- 3" rings around placed terrain. The husks stage shows 10" husk-husk
    -- rings + tall-terrain expansion + deployment-corner circles.
    if
        Placement
        and State.placement
        and State.placement._activated
        and State.placement.stage
        and State.placement.stage ~= "done"
    then
        local is_tray_piece
        if State.placement.stage == "husks" then
            is_tray_piece = Placement._is_tray_husk and Placement._is_tray_husk(guid)
        else
            is_tray_piece = Placement._find_tray_entry and Placement._find_tray_entry(guid) ~= nil
        end
        if is_tray_piece and Placement._show_keepout_lines then
            Placement._show_keepout_lines()
        end
    end
    -- S97: the live move path preview. Started only for the standee the live
    -- action-phase door would MOVE on its drop (Bridge.move_preview_gate: the
    -- active unit on a plain move or in Charge mode -- S237's charge lane --
    -- or the granted ally) and only for a seat
    -- the drop's own seat gate accepts -- a wrong seat gets no preview. Any
    -- other pickup changes nothing. pcall'd: the preview must never break the
    -- pickup.
    if State.current_phase == "action" and Bridge and Bridge.move_preview_gate and Bridge.find_unit_by_guid then
        pcall(function()
            local uid = Bridge.find_unit_by_guid(guid)
            local ok_unit, cap, kind = Bridge.move_preview_gate(uid)
            if ok_unit and _drop_owner_ok(State.pending_decision, player_color) then
                Bridge.move_preview_start(guid, uid, cap, kind)
            end
        end)
    end
end

---Generic position lock for placed unit standees. Once a unit is in
---State.units, its standee may only be repositioned in two contexts:
---  * Action phase, when this unit is the currently-activated unit (the
---    player is moving/charging/shifting it).
---  * Deploy phase placing sub-phase, when this standee is the one
---    currently in the place-confirm dialog (fine-tuning before locking).
---Any other drop snaps the standee back to its recorded `unit.position`.
---Returns true if the drop was consumed (snapped back); the dispatcher
---should then return without further handling.
---@param dropped_obj userdata
---@return boolean snapped
local function _enforce_placement_lock(dropped_obj)
    if dropped_obj.type == "Card" then
        return false
    end
    local guid = nil
    pcall(function()
        guid = dropped_obj.getGUID()
    end)
    if not guid then
        return false
    end
    local uid = Bridge and Bridge.find_unit_by_guid and Bridge.find_unit_by_guid(guid)
    if not uid then
        return false
    end
    -- Permitted move contexts.
    if State.current_phase == "action" then
        local act = State.current_activation
        if act and act.unit_id == uid then
            return false
        end
        -- Phase 2H-51: permit dragging the granted ally during a granted
        -- move / ap-move sub-flow. The ally is NOT the active unit, so the
        -- act.unit_id gate above would otherwise snap it back before the drop
        -- reaches _handle_action_unit_drop. Tightly gated on the granted drag
        -- mode AND this standee being the granted ally (pending decision's
        -- context.unit_id); any other standee still snaps back below.
        if
            Phases
            and (
                Phases._action_mode == "granted_move"
                or Phases._action_mode == "granted_ap_move"
                or Phases._action_mode == "granted_ap_charge"
                or Phases._action_mode == "granted_ap_shift"
            )
        then
            local d = State.pending_decision
            if d and d.context and d.context.unit_id == uid then
                return false
            end
        end
        -- S34: permit dragging the position slot's ANCHOR unit during a
        -- spell-slot position pick. In a reaction the responder's ally is
        -- neither the active unit nor a granted mover, so both permits above
        -- would snap the very drag the prompt asks for. Tightly gated on the
        -- spell position mode AND a LIVE pending decision of the position
        -- type AND this standee being the slot's own anchor
        -- (Phases._pending_position_spell, the walk's dedicated holder --
        -- the same keys _handle_action_unit_drop resolves on); any other
        -- standee still snaps back below.
        --
        -- S34 fix round [1] -- the decision-type key: the mode pair alone can
        -- OUTLIVE its decision (a depth-cap give-up assigns nothing and fires
        -- no on_refused; a mid-walk displacement is refuse_on_clobber-only),
        -- and a leaked pair must not leave the anchor -- possibly an ENEMY
        -- unit under Telekinesis -- permanently lock-exempt. Mirrors the
        -- granted sibling above, which self-disarms the same way.
        if Phases and Phases._action_mode == "spell_pick_position" then
            local d = State.pending_decision
            local pending = Phases._pending_position_spell
            -- S179: not under a reinforcement drag (the ally stays put).
            if
                d
                and d.type == "action_select_spell_slot_position"
                and pending
                and pending.unit_id == uid
                and not (Spells and Spells.unit_drag and Spells.unit_drag(d))
            then
                return false
            end
        end
    elseif State.current_phase == "deploy" then
        local pc = UI_Decision and UI_Decision.get_place_confirm and UI_Decision.get_place_confirm()
        if pc and pc.standee_guid == guid then
            return false
        end
    end
    -- Snap back to the unit's locked position.
    local unit = State.units[uid]
    if unit and unit.position then
        pcall(function()
            dropped_obj.setPositionSmooth(unit.position)
        end)
    end
    return true
end

---@param player_color string|nil the colour of the seat that let go of the
---       object. Read since S35 Stage D fix round F2 by the free-position
---       marker door, and since S70 (register B-7) by every standee door --
---       the action-phase doors in _handle_action_unit_drop and the deploy
---       placement -- through _drop_owner_ok, and since S85 by the placement
---       seat gate (Placement._handle_drop -> Placement._bot_turn_refuses).
---       Since the S193 review (R-S6) the CARD drop paths read it too
---       (`_card_seat_refused`): the card's hand AND the dropping colour.
---@param dropped_obj userdata
---S99 F1: is this card object in either seat's hand right now? Both hands are
---read: in hot seat one host answers for both seats. Every TTS call is
---pcall'd (`Player` is userdata; an unseated colour may have no hand).
---@param obj userdata
---@return boolean
local function _card_is_in_a_hand(obj)
    for _, color in ipairs({ "Red", "Blue" }) do
        local ok, list = pcall(function()
            return Player[color].getHandObjects()
        end)
        if ok and type(list) == "table" then
            for _, held in ipairs(list) do
                if held == obj then
                    return true
                end
            end
        end
    end
    return false
end

---The bid decisions: a card answers them by entering the shared bid zone
---(onObjectEnterZone below); S193 (6.1) reads them in onObjectDrop too.
local BID_DECISION_TYPES = {
    setup_bid = true,
    initiative_bid_challenger = true,
    initiative_bid_holder = true,
}

---S193 (online fix 6.1): a card from the BIDDER's hand let go outside the
---bid zone while its bid is awaited goes back to the hand, with one private
---line. True when the drop was handled here. Inside the zone (the zone event
---owns it), the stored bid card (its confirm prompt owns it), another seat's
---card, an unreadable zone: false, nothing done.
---@param dropped_obj userdata
---@param d table the live bid decision
---@param player_color string
---@return boolean handled
local function _handle_off_zone_bid_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name or card_owner ~= d.player_key then
        return false
    end
    local in_hand = false
    for _, c in ipairs((State.players[card_owner] or {}).hand or {}) do
        if c == card_name then
            in_hand = true
            break
        end
    end
    if not in_hand then
        return false
    end
    if Bridge._is_stored_bid_card and Bridge._is_stored_bid_card(dropped_obj) then
        return false
    end
    local zone_guid = Bridge._bid_zone_guids and Bridge._bid_zone_guids[d.player_key]
    local zone = zone_guid and getObjectFromGUID(zone_guid) or nil
    if not zone then
        return false
    end
    local ok_objs, inside = pcall(function()
        return zone.getObjects()
    end)
    if not ok_objs or type(inside) ~= "table" then
        return false
    end
    for _, o in ipairs(inside) do
        if o == dropped_obj then
            return false
        end
    end
    local moved = _return_card_to_owner(card_owner, dropped_obj, card_name)
    _tell(
        player_color,
        moved and "Drop your bid card inside the gold square — the card went back to your hand."
            or "Drop your bid card inside the gold square — return the card to your hand.",
        { r = 1, g = 0.7, b = 0.4 }
    )
    return true
end

---S193 (online fix 6.10 + B17): a card dropped on a swift_reaction prompt
---answers it, as the quiet-point window's drop does
---(`_handle_proactive_window_card_drop`): the card's owner (the hand it came
---from) must be the responder and the card one the window offered. True when
---it answered; false leaves the drop to the refusal below it.
---
---The physical card goes BACK TO THE HAND first, and no spell-drop capture is
---armed -- deliberately unlike the proactive window:
---  * the reaction's own discard is by name, out of the HAND
---    (Bridge._on_card_discarded_reactive_swift ->
---    Bridge.discard_hand_card_with_retry), exactly as for a side-panel click;
---  * `Bridge._pending_spell_drop` is ONE slot, and during a swift_reaction it
---    may hold the INTERRUPTED seat's dragged channel (spells_swift.lua's note
---    at the reaction's own on_cancel). Capturing here would overwrite it and
---    strand that card.
---Only a card that actually went home is cast; one that could not be moved
---(an untagged card) falls through to the refusal and stays put.
---S193 review R-S6: the responder's card dropped by the OTHER colour is
---refused here (sent home, the dropper told) and reported as handled.
---@param dropped_obj userdata
---@param d table the live swift_reaction decision
---@param player_color string|nil the dropping colour
---@return boolean answered (or, R-S6, refused here)
local function _handle_swift_reaction_card_drop(dropped_obj, d, player_color)
    local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
    if not card_name or card_owner ~= d.player_key then
        return false
    end
    if _card_seat_refused(dropped_obj, d, card_name, card_owner, player_color) then
        return true
    end
    local offered = false
    for _, n in ipairs((d.context and d.context.available_swifts) or {}) do
        if n == card_name then
            offered = true
            break
        end
    end
    if not offered then
        return false
    end
    local moved = _return_card_to_owner(card_owner, dropped_obj, card_name)
    if not moved then
        return false
    end
    UI_Decision.resolve({ card_name = card_name })
    return true
end

function onObjectDrop(player_color, dropped_obj)
    -- S244: a piece the lesson refused at pickup goes back, and nothing else
    -- happens (no roll, no move). Inert outside a lesson.
    if Lesson and Lesson.on then
        local lesson_guid = nil
        pcall(function()
            lesson_guid = dropped_obj.getGUID()
        end)
        if Lesson.refuse_drop(lesson_guid) then
            _snap_back(dropped_obj)
            return
        end
        -- A throw in a step's code must not lose the drop: one line, and the
        -- engine handles the drop as usual.
        local ok_n, err_n = pcall(Lesson.notify, "object_dropped", { guid = lesson_guid, color = player_color })
        if not ok_n then
            printToAll("[Lesson] a step failed on a drop: " .. tostring(err_n), { r = 1, g = 0.6, b = 0.3 })
        end
    end
    -- S97: the live move preview of THIS standee ends before the drop is
    -- handled (its lines and hint go; the drop then decides exactly as it
    -- always did). Any other object's drop leaves a live preview alone.
    if Bridge and Bridge.move_preview_active and Bridge.move_preview_active() then
        pcall(function()
            Bridge.move_preview_stop(dropped_obj.getGUID())
        end)
    end
    -- Die roll: dropping a player-tinted d20 also satisfies a die_roll
    -- waiter (alongside the right-click → Randomize path in
    -- onObjectRandomize). The 2H-46 attempt to make Randomize the sole
    -- trigger was reverted at user request — pick-and-drop is the more
    -- natural in-game action. Tint-keyed waiter handles both events.
    -- S193 (online fix 1.1): the colour rides along, so online a seat cannot
    -- roll the other seat's die (Combat._die_roller_ok); nil stays nil.
    if Combat and Combat._on_die_settled then
        Combat._on_die_settled(dropped_obj, player_color)
    end

    if _enforce_placement_lock(dropped_obj) then
        return
    end

    -- Setup-time terrain / husk placement: route drops on the battlefield to
    -- Placement.on_drop_terrain / on_drop_husk while the placement state
    -- machine is active.
    if State.placement and State.placement.stage and State.placement.stage ~= "done" then
        if Placement and Placement._handle_drop then
            -- S85: the colour feeds the bot-turn seat gate (BOT3-s).
            local handled = Placement._handle_drop(dropped_obj, player_color)
            if handled then
                return
            end
        end
    end

    -- S99 F1: a card let go over the hand strip was never played. Measured
    -- live: it is already among its seat's getHandObjects() when TTS fires
    -- this event (a card set down on the table is not), yet the deploy door
    -- answered it with "DEPLOY ... confirm deployment?" and the action door
    -- would have cast it. No card door below sees such a drop. (The bid is
    -- a zone event, not a drop, and is untouched.)
    --
    -- Only a PLAYER's release: TTS always names the colour that let go. The
    -- bot delivers its item card through this same door with no colour
    -- (bot.lua, M6S1 `deliver`: onObjectDrop(nil, card)) while the card is
    -- still listed in its hand -- that is a play, and it must go through.
    if player_color ~= nil and dropped_obj.type == "Card" and _card_is_in_a_hand(dropped_obj) then
        -- S277: the bid zone's enter event fires while a card is still held, so
        -- a card dragged over the bid area was stored as the bid, and a flip was
        -- armed for its release (Bridge.conceal_bid_card). Let go over the hand,
        -- the bid is taken back: as the confirm prompt's Return button does it
        -- (slot cleared, face up, the bid prompt shown again). Only the card the
        -- confirm prompt is about: another stored bid card is a confirmed bid.
        if
            UI_Decision
            and UI_Decision.bid_confirm_card
            and UI_Decision.bid_confirm_card() == dropped_obj
            and UI_Decision.resolve_bid_confirm
        then
            UI_Decision.resolve_bid_confirm("cancel")
        end
        _reveal(dropped_obj) -- S193 (2.1): back in a hand
        return
    end

    -- S193 (online fix 6.1): a bid card let go off the bid zone goes home.
    if _strays_go_back(player_color) and dropped_obj.type == "Card" then
        local bd = State.pending_decision
        if bd and BID_DECISION_TYPES[bd.type] and _handle_off_zone_bid_drop(dropped_obj, bd, player_color) then
            return
        end
    end

    -- Deploy phase: Card drops while staging, standee drops while placing,
    -- attachment drops during item_equip sub-phase (Phase 2H-45).
    if State.current_phase == "deploy" then
        local d = State.pending_decision
        -- S193 (online fix 3.1): online, a tray standee a seat lets go of
        -- goes back to its tray slot unless the placing door KEEPS the drop
        -- (the placing seat's staged-name match, or its re-drop of the
        -- in-confirm standee). Hot seat and a nil colour: as before.
        local strays = _strays_go_back(player_color) and dropped_obj.type ~= "Card"
        if not d then
            if strays then
                _home_tray_standee(dropped_obj)
            end
            return
        end
        if d.type == "deploy_select" and dropped_obj.type == "Card" then
            _handle_deploy_drop(dropped_obj, d, player_color)
        elseif d.type == "deploy_place" and dropped_obj.type ~= "Card" then
            local status = _handle_place_model_drop(dropped_obj, d, player_color)
            if strays and status == nil then
                _home_tray_standee(dropped_obj)
            end
        elseif d.type == "deploy_equip_select" and dropped_obj.type == "Card" then
            _handle_deploy_equip_drop(dropped_obj, d, player_color)
        elseif dropped_obj.type == "Card" and player_color ~= nil then
            -- S219 (L4): no deploy door takes a card now (an item's equip target or its confirm is open, a model is
            -- being placed, a swap is being picked): a card a seat let go of that its owner's hand still holds goes
            -- back there (moves only on the ownership evidence, _return_card_to_owner), as the refused drops above.
            _refuse_card_drop_to_hand(dropped_obj, d, player_color)
        elseif strays then
            _home_tray_standee(dropped_obj)
        end
        return
    end

    -- Action phase: Card drops (spell) and unit drops (movement). Standee
    -- drops are also accepted during BOTH position picks: skill_pick_position
    -- (the activated unit dropped on its Teleport destination) and the S34
    -- spell-slot position pick (the slot's anchor unit dropped on the cast's
    -- destination).
    if State.current_phase == "action" then
        local d = State.pending_decision
        if not d then
            -- S193 (online fix 3.2): nothing takes a standee now -- a stray
            -- drag of a registered unit goes back to its engine position.
            -- Owner fix 2026-12-08: in hot seat too (a coloured release).
            -- Review round 3b: silent, and a click (no movement) is not
            -- moved at all (_put_back_registered's did-it-move test).
            if _registered_strays_go_back(player_color) then
                _put_back_registered(dropped_obj)
            end
            return
        end
        -- S34: the spell-slot position pick (answer protocol) accepts a
        -- standee drag too -- the slot's ANCHOR unit's, keyed inside
        -- _handle_action_unit_drop on Phases._pending_position_spell, never
        -- on the active unit.
        local is_pos_pick = d.type == "action_select_skill_position" or d.type == "action_select_spell_slot_position"
        -- Phase 2H-51: granted move (and the granted-ap move sub-action, which
        -- runs under the action_granted_ap_choose decision) accept a standee
        -- drag for a NON-active ally. _handle_action_unit_drop gates the drop
        -- on _action_mode + uid so only the granted ally moves.
        local is_granted_drag = d.type == "action_granted_move"
            or d.type == "action_granted_ap_choose"
            or d.type == "action_granted_choose"
            -- S151 review U3: reaches the granted branch, which snaps it back
            -- (the gate used to drop it here with the standee left where it fell)
            or d.type == "action_granted_charge_pick"

        -- 🔴 CARD DROPS ARE HANDLED FOR **EVERY** ACTION-PHASE DECISION TYPE,
        -- which is why this branch sits ABOVE the decision-type gate below
        -- (S30 review F4). B4 taught the gate two extra types -- position-pick
        -- and granted-drag -- and left every other one falling into the bare
        -- `return`: no message, no capture, no snap-back. The stranded list was
        -- `swift_reaction`, `action_select_spell_target`,
        -- `action_select_spell_slot_mode`, `action_select_spell_slot_item`,
        -- `action_select_skill_discard_spell`, `action_select_skill_target`,
        -- `runefold_pick`, `liastrum_transmuter`, `chaotic_impulse`,
        -- `echo_of_sarstan` and `die_roll`.
        --
        -- `swift_reaction` is the one that DESYNCS rather than merely stranding:
        -- the responder drags the swift out of hand (silence), then clicks the
        -- HUD slot for the same card; the swift resolves and
        -- `Bridge._on_card_discarded_reactive_swift` looks the card up in
        -- `getHandObjects()`, does not find it, so the LOGICAL card discards
        -- while the PHYSICAL card stays face-up on the battlefield for the rest
        -- of the game. S30 widened that window materially: a Shatter cast now
        -- holds the decision slot for two prompts instead of one.
        --
        -- Only `action_choose_action` and (S79, R28-d) the quiet-point window
        -- `proactive_swift_window` can actually cast -- each at its own seat;
        -- every other type owns the slot, so the card is refused and sent home.
        if dropped_obj.type == "Card" then
            if d.type == "action_choose_action" then
                _handle_action_card_drop(dropped_obj, d, player_color)
                return
            end
            -- R28-d (S79): the quiet-point window casts too -- at its own seat.
            if d.type == "proactive_swift_window" then
                _handle_proactive_window_card_drop(dropped_obj, d, player_color)
                return
            end
            -- S193 (6.10 + B17): so does a swift_reaction prompt -- the
            -- responder's offered card; anything else is refused below.
            if d.type == "swift_reaction" and _handle_swift_reaction_card_drop(dropped_obj, d, player_color) then
                return
            end
            local card_name, card_owner = Bridge.detect_zone_card(nil, dropped_obj)
            if not card_name then
                -- Unidentifiable: diagnose, do not move. It may not be a
                -- game card at all. See _warn_unresolved_card_drop.
                _warn_unresolved_card_drop(dropped_obj, player_color)
                return
            end
            -- S30 review F5: the card NAME is deliberately not printed. This
            -- goes to `printToAll`, so naming a card that is sitting in the
            -- opponent's HIDDEN hand turns a one-drop physical exposure into a
            -- permanent public chat-log entry. Say where it went instead, and
            -- name the destination SEAT's slot the way the three "Not your
            -- card" siblings do -- the drop may well be the opponent's, and
            -- the prompt-holder is not necessarily the person to instruct.
            local moved, where = _return_card_to_owner(card_owner, dropped_obj, card_name)
            if moved then
                _tell(
                    player_color,
                    "Finish the current prompt first — the card was returned to its owner's " .. where .. ".",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            else
                _tell(
                    player_color,
                    "Finish the current prompt first — return the card to your hand.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
            return
        end

        -- Rules m1 (S79 F1): while the OTHER seat's quiet-point window is up,
        -- a dragged standee is not a move -- the menu is not up yet. Snap a
        -- registered unit's standee back to where the engine has it and say
        -- why, once. Anything that is not a unit is left alone, as below.
        if d.type == "proactive_swift_window" then
            local ok_guid, guid = pcall(function()
                return dropped_obj.getGUID()
            end)
            local uid = ok_guid and Bridge.find_unit_by_guid and Bridge.find_unit_by_guid(guid) or nil
            local unit = uid and State.units[uid]
            if unit and unit.position then
                pcall(function()
                    dropped_obj.setPositionSmooth(unit.position)
                end)
                -- S193 review R-H6: names no swift (see the card door).
                _tell(player_color, "Waiting for the other player.", { r = 1, g = 0.7, b = 0.4 })
            end
            return
        end
        -- Non-Card (standee) drops keep the original narrow gate: only the
        -- active-choice, position-pick and granted-drag decisions accept one.
        if d.type ~= "action_choose_action" and not is_pos_pick and not is_granted_drag then
            -- S193 (online fix 3.2): this decision takes no standee -- a
            -- stray drag of a registered unit goes back to its engine
            -- position instead of staying where it fell. Owner fix
            -- 2026-12-08: in hot seat too (seen live vs the bot: the active
            -- unit dragged during Stance's ability_choice lay on another
            -- unit), and the dropper is told why, once. Review round 3b:
            -- only a standee that actually moved -- a plain left-click on
            -- the active standee (pickup + drop, no movement) is no stray.
            if _registered_strays_go_back(player_color) and _put_back_registered(dropped_obj) then
                _tell(player_color, "Finish the current prompt first.", { r = 1, g = 0.7, b = 0.4 })
            end
            return
        end
        _handle_action_unit_drop(dropped_obj, d, player_color)
        return
    end
end

-- =========================================================
-- Die rolls: TTS fires onObjectRandomize when a player clicks a die
-- (or right-click → Randomize). Forward to Combat so any pending
-- setup-bid-tiebreak roll can register the value.
-- =========================================================

---S193 (online fix 1.1): `player_color` is forwarded so online only the die
---owner's seat answers its roll. A scripted `randomize()` (the bot's
---Bot.roll_physical) fires no onObjectRandomize at all (measured live
---2026-11-02, bot.lua Bot.DIE_SPOTS note); a direct call with no colour
---forwards nil, which Combat lets through.
function onObjectRandomize(obj, player_color)
    if Lesson and Lesson.on then
        local lesson_guid = nil
        pcall(function()
            lesson_guid = obj.getGUID()
        end)
        if Lesson.refuse("roll", { guid = lesson_guid }) then
            return -- S244: not this step's roll
        end
    end
    if Combat and Combat._on_die_settled then
        Combat._on_die_settled(obj, player_color)
    end
end

---S193 review R-S2: a number typed over an object (TTS sets a die's face to
---it). Online, a number the OTHER seat types on an engine d20 is refused --
---returning true stops TTS's default -- and cancels any settle of that die
---in flight. Everything else (hot seat, the owner, a nil colour, an unseated
---owner, any other object) returns nothing, so TTS's default stands.
---@param obj userdata
---@param player_color string|nil
---@param _number integer
---@return boolean|nil
function onObjectNumberTyped(obj, player_color, _number)
    -- Routed "engine_event" in EngineMode.ROUTES, so with the switch off the
    -- dispatcher never calls this; the check stays as a second gate (the
    -- official mod must keep TTS's default). s193_number_typed_engine_off_spec.
    if EngineMode and EngineMode.enabled ~= true then
        return nil
    end
    if Combat and Combat._on_die_number_typed then
        local ok, refused = pcall(Combat._on_die_number_typed, obj, player_color)
        if ok and refused == true then
            return true
        end
    end
end

-- =========================================================
-- Action phase: unit button click callbacks
-- =========================================================

---Player clicks "Activate" button on a unit model.
---@param obj userdata The unit's TTS object
---@param _color string Player color (unused)
---@param _alt boolean Alt-click (unused)
function onUnitActivateClick(obj, color, _alt)
    if State.current_phase ~= "action" then
        return
    end
    if Lesson and Lesson.on and Lesson.refuse("activate", { guid = obj and obj.getGUID() }) then
        return -- S244
    end
    local d = State.pending_decision
    if not d or d.type ~= "action_select_unit" then
        return
    end

    local guid = obj.getGUID()
    local uid = Bridge.find_unit_by_guid(guid)
    if not uid then
        return
    end

    -- S70 (review N-5): the world-space button is the third physical answer
    -- channel; same seat gate as the drags and the HUD. A wrong-seat click is
    -- ignored silently, exactly as the HUD's click channel refuses -- except
    -- a click on a BOT seat's prompt, which gets the one amber line (S81).
    local ok_btn, _, bot_btn = _drop_owner_ok(d, color)
    if not ok_btn then
        if bot_btn and UI_Decision and UI_Decision.note_bot_click then
            UI_Decision.note_bot_click(d.player_key)
        end
        return
    end

    -- Validate unit belongs to the deciding player
    local unit = State.units[uid]
    if not unit or unit.owner ~= d.player_key then
        _tell(color, "Not your unit.", { r = 1, g = 0.4, b = 0.4 })
        return
    end

    UI_Decision.resolve({ unit_id = uid })
end

---Player clicks "Target" button on an enemy unit (attack or charge-pick).
---@param obj userdata The target unit's TTS object
---@param _color string
---@param _alt boolean A right-click: the same as a left-click (S139)
---@param ranged boolean|nil true from the "Ranged" half of a split button
---  (onUnitTargetRangedClick); TTS itself never passes a fourth argument
function onUnitTargetClick(obj, color, _alt, ranged)
    -- S139 (owner, 2026-11-16): "We could have the button split in two halves,
    -- melee and ranged". An enemy that can be hit both ways carries a "Melee"
    -- and a "Ranged" button (Bridge.show_attack_target_buttons); S135's
    -- right-click is gone.
    local alt = ranged == true
    if Lesson and Lesson.on and Lesson.refuse("target", { guid = obj and obj.getGUID(), ranged = alt }) then
        return -- S244
    end
    local d = State.pending_decision
    if not d then
        return
    end

    local guid = obj.getGUID()
    local uid = Bridge.find_unit_by_guid(guid)
    if not uid then
        return
    end

    -- S70 (review N-5): every picker below answers the prompt for
    -- `d.player_key`; a click from another seated colour is ignored silently,
    -- as the HUD's click channel refuses (hot seat and an unseated owner fall
    -- open -- _drop_owner_ok). A BOT seat's prompt gets the one amber line.
    local ok_tgt, _, bot_tgt = _drop_owner_ok(d, color)
    if not ok_tgt then
        if bot_tgt and UI_Decision and UI_Decision.note_bot_click then
            UI_Decision.note_bot_click(d.player_key)
        end
        return
    end

    -- S237 round 3 (R5): a "Charge" button answers only its own menu in Charge
    -- mode (the branch below). Never a Cleave / granted-attack / skill picker
    -- that matches any painted button: a leftover one is ignored.
    if not (d.type == "action_choose_action" and Phases._action_mode == "charge") then
        for _, entry in ipairs(Bridge._unit_buttons or {}) do
            if entry.guid == guid and entry.btn_type == "charge" then
                return
            end
        end
    end

    -- S240 / S241 (equip aid): a blocked unit's hover area (S242) in any bearer picker
    -- (deploy equip, Reforge, Barter / Call to Arms' ally, the swap's source
    -- and partner, the relic claim) says why and spends nothing: the decision
    -- stays pending. Above the phase guards: the swap is a deploy picker, the
    -- claim an end-phase one. Bridge.equip_why answers false for anything else.
    if
        Bridge
        and Bridge.EQUIP_AID_TYPES
        and Bridge.EQUIP_AID_TYPES[d.type]
        and Bridge.equip_why
        and Bridge.equip_why(d, uid)
    then
        return
    end

    -- Phase 2H-45: deploy item-equip target picker. Only listed entries
    -- in valid_targets resolve; clicks on other standees are ignored.
    -- The Target click must NOT resolve the pending decision here —
    -- doing so clears State.pending_decision before the equip-confirm
    -- dialog opens, which would freeze the player when they click Equip
    -- (live-TTS report 2026-05-20). Instead, surface the equip-confirm
    -- dialog directly while the deploy_equip_target decision stays alive;
    -- UI_Decision.resolve_equip_confirm is what eventually resolves it
    -- with {target_id, confirmed=true} or "cancel".
    if d.type == "deploy_equip_target" then
        -- S240 (equip aid): a blocked unit's hover area is answered above.
        local valid = (d.context and d.context.valid_targets) or {}
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                if Bridge and Bridge.clear_unit_buttons then
                    Bridge.clear_unit_buttons()
                end
                if UI_Decision and UI_Decision.show_equip_confirm then
                    UI_Decision.show_equip_confirm(d.player_key, d.context.item_name, uid, d.context.card_obj)
                    -- S240: the rings go with the buttons while the dialog is up.
                    if Bridge and Bridge.equip_aid_refresh then
                        Bridge.equip_aid_refresh()
                    end
                else
                    UI_Decision.resolve({ target_id = uid, confirmed = true })
                end
                return
            end
        end
        return
    end

    -- S25 Stage C (D7): the deploy-phase attachment-swap pickers. Both resolve
    -- straight away with {target_id} -- unlike deploy_equip_target above there
    -- is no confirm dialog to keep alive, because a swap spends no echo and
    -- plays no card. Only listed entries resolve; clicks elsewhere are ignored.
    --
    -- 🔴 These MUST sit above the action-phase guard below. Everything past it
    -- is unreachable during deploy, so a picker whose only input is a per-unit
    -- Target button would be a dead button with a perfectly working engine
    -- behind it -- which no phases-level spec can detect.
    if d.type == "deploy_swap_source" or d.type == "deploy_swap_target" then
        local valid = (d.context and d.context.valid_targets) or {}
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                if Bridge and Bridge.clear_unit_buttons then
                    Bridge.clear_unit_buttons()
                end
                UI_Decision.resolve({ target_id = uid })
                return
            end
        end
        return
    end

    -- All remaining branches are action-phase target pickers.
    if State.current_phase ~= "action" then
        return
    end

    -- Drag-based charge, multi-candidate pick step. Only listed candidates
    -- are valid clicks; any other click is ignored.
    -- S151: the granted charge's pick (several chargeable enemies in reach of
    -- the drop) answers the same way.
    if d.type == "action_charge_pick_target" or d.type == "action_granted_charge_pick" then
        local candidates = d.context and d.context.candidates or {}
        for _, cid in ipairs(candidates) do
            if cid == uid then
                UI_Decision.resolve({ target_id = uid })
                return
            end
        end
        return
    end

    -- Skill target picker: only valid_targets entries are clickable;
    -- ignored otherwise so a stray click on a non-target standee doesn't
    -- consume the prompt. S11: multi-target skills (Onslaught/Sweep) carry
    -- max_targets > 1 and accumulate into context.selected (mirroring the
    -- spell picker); single-select skills resolve on the first click.
    if d.type == "action_select_skill_target" then
        local ctx = d.context or {}
        local valid = ctx.valid_targets or {}
        local is_valid = false
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                is_valid = true
                break
            end
        end
        if not is_valid then
            return
        end

        local max_targets = ctx.max_targets or 1
        if max_targets <= 1 then
            UI_Decision.resolve({ target_id = uid })
            return
        end

        ctx.selected = ctx.selected or {}
        if ctx.distinct then
            -- Distinct skills (Sweep): ignore a repeat click on an already
            -- picked enemy.
            for _, picked in ipairs(ctx.selected) do
                if picked == uid then
                    return
                end
            end
        end
        table.insert(ctx.selected, uid)

        if #ctx.selected >= max_targets then
            UI_Decision.resolve({ targets = ctx.selected })
            return
        end

        -- Re-paint the red melee target buttons. Distinct skills drop the
        -- already-picked enemies; repeat-allowed skills (Onslaught) keep the
        -- full set clickable so the player can stack attacks on one enemy.
        if Bridge and Bridge.clear_unit_buttons then
            Bridge.clear_unit_buttons()
        end
        local remaining
        if ctx.distinct then
            remaining = {}
            local picked_set = {}
            for _, picked in ipairs(ctx.selected) do
                picked_set[picked] = true
            end
            for _, t in ipairs(valid) do
                if not picked_set[t.unit_id] then
                    table.insert(remaining, t)
                end
            end
        else
            remaining = valid
        end
        -- S50 round 2 (P2b): Spirit Master's pair is one proxy + one enemy that
        -- proxy can reach -- repaint only the partner role for the first pick
        -- (APSkills owns the rule). Narrows the PAINT only: `valid` (the
        -- membership check above and the callback's) stays the full list.
        if ctx.skill_name == "Spirit Master" and APSkills and APSkills.spirit_master_second_targets then
            remaining = APSkills.spirit_master_second_targets(ctx.unit_id, ctx.selected[1], remaining)
        end
        if Bridge and Bridge.show_attack_target_buttons then
            Bridge.show_attack_target_buttons(remaining, ctx.skill_name)
        end
        UI_Decision.show(d)
        return
    end

    -- Phase 2H-53: granted-AP skill target picker (drive a non-active ally's
    -- single-unit-target skill inside an Adrenaline / Unstoppable Rush
    -- sub-activation). Same gating as the normal skill target picker — only
    -- valid_targets entries are clickable; resolves { target_id }. Kept
    -- separate from the granted-attack branch (which resolves
    -- {target_id, attack_type}).
    if d.type == "action_granted_ap_skill_target" then
        local ctx = d.context or {}
        local valid = ctx.valid_targets or {}
        local is_valid = false
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                is_valid = true
                break
            end
        end
        if not is_valid then
            return
        end

        -- S11: multi-target skills (Onslaught/Sweep) accumulate into
        -- context.selected, same contract as the normal picker; single-select
        -- skills resolve on the first click.
        local max_targets = ctx.max_targets or 1
        if max_targets <= 1 then
            UI_Decision.resolve({ target_id = uid })
            return
        end

        ctx.selected = ctx.selected or {}
        if ctx.distinct then
            for _, picked in ipairs(ctx.selected) do
                if picked == uid then
                    return
                end
            end
        end
        table.insert(ctx.selected, uid)

        if #ctx.selected >= max_targets then
            UI_Decision.resolve({ targets = ctx.selected })
            return
        end

        if Bridge and Bridge.clear_unit_buttons then
            Bridge.clear_unit_buttons()
        end
        local remaining
        if ctx.distinct then
            remaining = {}
            local picked_set = {}
            for _, picked in ipairs(ctx.selected) do
                picked_set[picked] = true
            end
            for _, t in ipairs(valid) do
                if not picked_set[t.unit_id] then
                    table.insert(remaining, t)
                end
            end
        else
            remaining = valid
        end
        -- S50 round 2 (P2b): same partner-role repaint as the normal picker.
        if ctx.skill_name == "Spirit Master" and APSkills and APSkills.spirit_master_second_targets then
            remaining = APSkills.spirit_master_second_targets(ctx.unit_id, ctx.selected[1], remaining)
        end
        if Bridge and Bridge.show_attack_target_buttons then
            Bridge.show_attack_target_buttons(remaining, ctx.skill_name)
        end
        UI_Decision.show(d)
        return
    end

    -- Phase 2H-46 Reforge target picker. Same gating as skill target,
    -- but the click must NOT resolve the pending decision — it surfaces
    -- the equip-confirm dialog while the action_select_skill_reforge_target
    -- decision stays alive (§51 pattern; resolving early clears
    -- pending_decision and freezes the confirm dialog).
    if d.type == "action_select_skill_reforge_target" then
        -- S240 (equip aid): a blocked unit's hover area is answered above.
        local valid = (d.context and d.context.valid_targets) or {}
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                if Bridge and Bridge.clear_unit_buttons then
                    Bridge.clear_unit_buttons()
                end
                if UI_Decision and UI_Decision.show_equip_confirm then
                    UI_Decision.show_equip_confirm(d.player_key, d.context.item_name, uid, nil)
                    -- S240: the rings go with the buttons while the dialog is up.
                    if Bridge and Bridge.equip_aid_refresh then
                        Bridge.equip_aid_refresh()
                    end
                else
                    UI_Decision.resolve({ target_id = uid, confirmed = true })
                end
                return
            end
        end
        return
    end

    -- Fang of the Damned target picker (Phase 2H-36). Same gating as
    -- skill target — only entries listed in valid_targets resolve.
    if d.type == "action_use_fang" then
        local valid = (d.context and d.context.valid_targets) or {}
        for _, entry in ipairs(valid) do
            if entry.unit_id == uid then
                UI_Decision.resolve({ target_id = uid })
                return
            end
        end
        return
    end

    -- Phase 2H-51: granted free-attack target picker (drive a non-active
    -- ally). Same red Target buttons as a normal attack, but the resolved
    -- choice carries only {target_id, attack_type}: the granting player's
    -- callback (Phases._prompt_granted_attack for a standalone attack grant,
    -- or Phases._run_granted_ap_action for an AP sub-action) runs the matching
    -- execute_granted_* API. Only painted targets (those with a unit-button
    -- entry) are clickable; a stray click on an unpainted standee is ignored.
    -- Both granted attack decision types share this one branch; the Battle Cry
    -- attack-or-move choice (action_granted_choose) resolves its attack half the
    -- same way (a Target click → {target_id, attack_type}).
    -- S151: in the granted charge mode the red marks are the chargeable
    -- enemies; a click charges that one with the engine's landing.
    if d.type == "action_granted_ap_choose" and d.context and d.context.charge_mode then
        for _, ct in ipairs(d.context.charge_targets or {}) do
            if type(ct) == "table" and ct.target_id == uid then
                UI_Decision.resolve({ action = "charge", target_id = uid })
                return
            end
        end
        return
    end
    if
        d.type == "action_granted_attack_target"
        or d.type == "action_granted_ap_choose"
        or d.type == "action_granted_choose"
        or d.type == "cleave_attack"
    then
        for _, entry in ipairs(Bridge._unit_buttons) do
            if entry.guid == guid and entry.unit_id == uid then
                local at = entry.attack_type or "melee"
                -- S135 (round 7 T-E1) / S139: the "Ranged" half of the split
                -- button answers the ranged pair the prompt painted for this
                -- enemy (an engaged archer shooting the enemy beside it).
                if alt then
                    for _, t in ipairs((d.context and d.context.targets) or {}) do
                        if type(t) == "table" and t.unit_id == uid and t.attack_type == "ranged" then
                            at = "ranged"
                            break
                        end
                    end
                end
                UI_Decision.resolve({ target_id = uid, attack_type = at })
                return
            end
        end
        return
    end

    if d.type ~= "action_choose_action" then
        return
    end

    -- S237 round 2 (Part C): in Charge mode the standee buttons are the charge
    -- aid's "Charge" buttons (Phases.paint_action_targets paints no attack
    -- Target then): the click charges with the engine's landing, or says why
    -- it cannot (Phases.charge_click). Never an attack.
    if Phases._action_mode == "charge" then
        local act = State.current_activation
        if act and act.unit_id and Phases.charge_click then
            Phases.charge_click(act.unit_id, uid)
        end
        return
    end

    -- Determine attack type from button metadata
    local attack_type = "melee"
    for _, entry in ipairs(Bridge._unit_buttons) do
        if entry.guid == guid and entry.unit_id == uid then
            attack_type = entry.attack_type or "melee"
            -- S135 / S139: the "Ranged" half in the unit's own activation -- FAQ
            -- p11, a unit may make a ranged attack while engaged (it provokes;
            -- the attack door handles that). Only a button painted
            -- `also_ranged` (Phases._paint_targets; its tooltip says so)
            -- answers ranged; the door re-validates.
            if alt and entry.also_ranged then
                attack_type = "ranged"
            end
            break
        end
    end

    UI_Decision.resolve({ action = "attack", target_id = uid, attack_type = attack_type })
end

---Player clicks the "Ranged" half of a split Target button (S139): the same
---click as onUnitTargetClick, answering the ranged pair.
---@param obj userdata The target unit's TTS object
---@param color string
function onUnitTargetRangedClick(obj, color)
    return onUnitTargetClick(obj, color, false, true)
end

---Player clicks spell target button.
---@param obj userdata The target unit's TTS object
---@param _color string
---@param _alt boolean
function onSpellTargetClick(obj, color, _alt)
    if State.current_phase ~= "action" then
        return
    end
    if Lesson and Lesson.on and Lesson.refuse("spell_target", { guid = obj and obj.getGUID() }) then
        return -- S244
    end
    local d = State.pending_decision
    if not d or d.type ~= "action_select_spell_target" then
        return
    end

    local guid = obj.getGUID()
    local uid = Bridge.find_unit_by_guid(guid)
    if not uid then
        return
    end

    -- S193 (online fix 1.1): only the casting seat picks its spell's targets.
    if not _click_seat_ok(d, color, "That target pick") then
        return
    end

    -- Phase 2H-49 follow-up: multi-target spells (Twin Flames, etc.)
    -- accumulate selections until either max_targets is reached or the
    -- player clicks Done (btn1). Single-target spells resolve on the
    -- first click, as before.
    local ctx = d.context or {}
    local max_targets = ctx.max_targets or 1
    if max_targets <= 1 then
        UI_Decision.resolve({ target_id = uid })
        return
    end

    ctx.selected = ctx.selected or {}
    for _, picked in ipairs(ctx.selected) do
        if picked == uid then
            return -- ignore duplicate click on an already-picked unit
        end
    end
    table.insert(ctx.selected, uid)

    if #ctx.selected >= max_targets then
        UI_Decision.resolve({ targets = ctx.selected })
        return
    end

    -- Re-render: clear all target buttons, then re-paint only on units
    -- that haven't been picked yet. Update the HUD prompt so the player
    -- sees the running selection count.
    if Bridge and Bridge.clear_unit_buttons then
        Bridge.clear_unit_buttons()
    end
    local remaining = {}
    local picked_set = {}
    for _, picked in ipairs(ctx.selected) do
        picked_set[picked] = true
    end
    for _, t in ipairs(ctx.valid_targets or {}) do
        if not picked_set[t.unit_id] then
            table.insert(remaining, t)
        end
    end
    if Bridge and Bridge.show_spell_target_buttons then
        Bridge.show_spell_target_buttons(remaining)
    end
    UI_Decision.show(d)
end

---Click handler for the engine-painted "ACTIVATED" marker
---(HudCompat.ACTIVATED_LABEL_CLICK_FN, hud_compat.lua). The marker is a label,
---not a control, so this does nothing — but TTS will not attach a button whose
---click_function is unbound, so the global has to exist. Its name is
---deliberately absent from Bridge.clear_unit_buttons' sweep list so ordinary
---target-button teardown cannot remove the marker.
---@param _obj userdata The standee the marker sits on (unused)
---@param _color string Player color (unused)
---@param _alt boolean Alt-click (unused)
function onActivatedLabelClick(_obj, _color, _alt) end

---S193: the colour of a HUD toggle's Player argument (nil for a scripted call).
---@param player table|nil
---@return string|nil
local function _mode_toggle_color(player)
    local ok, c = pcall(function()
        return player and player.color or nil
    end)
    return ok and c or nil
end

---S193: the seat a Charge / Shift toggle belongs to -- the active unit's
---owner (the activation's seat), or the pending decision's when no unit is
---active -- in the shape `_drop_owner_ok` reads ({ player_key = ... }).
---Review R-S3: State.current_activation carries no player_key (actions.lua
---builds it from unit_id), so the seat is read off the unit's owner.
---@return table|nil
local function _mode_toggle_decision()
    local act = State.current_activation
    local unit = act and act.unit_id and State.units[act.unit_id]
    local pk = (unit and unit.owner) or (State.pending_decision and State.pending_decision.player_key)
    if not pk then
        return nil
    end
    return { player_key = pk }
end

---Toggle charge mode on/off. Costs 2 AP once the drop resolves — refuse
---to enter the mode when the active unit can't afford it, otherwise the
---player stares at a [CHARGE MODE] HUD that can never do anything.
function onToggleChargeMode(player)
    if Lesson and Lesson.on and Lesson.refuse("charge_mode", {}) then
        return -- S244
    end
    -- S151: on a granted AP action's prompt the toggle is the granted charge's
    -- "Charge (n)" button (UI_Decision.granted_mode_click owns it, seat-gated).
    if UI_Decision and UI_Decision.granted_mode_click and UI_Decision.granted_mode_click(player, "charge") then
        return
    end
    -- S193 (online fix 1.1): only the active seat toggles its unit's mode.
    local color = _mode_toggle_color(player)
    if not _click_seat_ok(_mode_toggle_decision(), color, "That unit's Charge mode") then
        return
    end
    local act = State.current_activation
    local charge_cost = Config.AP_COST_CHARGE or 2
    if Phases._action_mode ~= "charge" and (not act or (act.ap or 0) < charge_cost) then
        _tell(
            color,
            "Cannot enter Charge mode: need " .. charge_cost .. " AP (have " .. ((act and act.ap) or 0) .. ")",
            { r = 1, g = 0.6, b = 0.4 }
        )
        return
    end
    if Phases._action_mode == "charge" then
        Phases._action_mode = nil
    else
        Phases._action_mode = "charge"
    end
    -- S201: the toggle is the plain Charge. Leaving charge mode cancels an
    -- armed Rushdown (the skills panel's button); entering it never arms one.
    Phases._charge_skill_armed = nil
    -- Refresh action prompt to show mode
    if
        State.current_activation
        and State.pending_decision
        and State.pending_decision.type == "action_choose_action"
    then
        State.pending_decision.context.mode = Phases._action_mode
        State.pending_decision.context.charge_skill = nil
        UI_Decision.show(State.pending_decision)
        -- S237 round 2: the standee buttons follow the mode -- Charge buttons
        -- in Charge mode, the attack Target buttons back when it is left.
        if Bridge and Bridge.clear_unit_buttons and Phases.paint_action_targets then
            pcall(Bridge.clear_unit_buttons)
            pcall(Phases.paint_action_targets, State.current_activation.unit_id)
        end
    end
    -- Range circle doubles in charge mode; re-render so the visual matches
    -- the mode immediately.
    if Bridge and Bridge._render_overlays then
        Bridge._render_overlays()
    end
end

-- =========================================================
-- End phase: relic claim click callbacks
-- =========================================================

---Player clicks "Claim" button on a unit eligible for relic claiming.
---@param obj userdata The unit's TTS object
---@param color string|nil the clicking colour (S193: seat-gated)
---@param _alt boolean Alt-click (unused)
function onClaimUnitClick(obj, color, _alt)
    if State.current_phase ~= "end_phase" then
        return
    end
    if Lesson and Lesson.on and Lesson.refuse("claim", { guid = obj and obj.getGUID() }) then
        return -- S244
    end
    local d = State.pending_decision
    if not d or d.type ~= "relic_claim" then
        return
    end

    local guid = obj.getGUID()
    local uid = Bridge.find_unit_by_guid(guid)
    if not uid then
        return
    end

    -- S193 (online fix 1.1 / 4.1): only the claiming seat answers its claim.
    if not _click_seat_ok(d, color, "That relic claim") then
        return
    end

    -- Validate unit belongs to the deciding player
    local unit = State.units[uid]
    if not unit or unit.owner ~= d.player_key then
        _tell(color, "Not your unit.", { r = 1, g = 0.4, b = 0.4 })
        return
    end

    -- Find valid husks for this unit from claimable list
    local ctx = d.context or {}
    local valid_husk = nil
    for _, claim in ipairs(ctx.claimable or {}) do
        if claim.unit_id == uid then
            valid_husk = claim.husk_id
            break
        end
    end
    if not valid_husk then
        return
    end

    -- Store selection and transition to source sub-step
    UI_Decision.set_relic_claim_selection(uid, valid_husk, d)
end

---Player clicks "Select" button on a relic display card.
---@param obj userdata The relic card TTS object
---@param color string|nil the clicking colour (S193: seat-gated)
---@param _alt boolean Alt-click (unused)
function onRelicDisplayClick(obj, color, _alt)
    local d = State.pending_decision
    if not d then
        return
    end
    if Lesson and Lesson.on and Lesson.refuse("relic", { guid = obj and obj.getGUID() }) then
        return -- S244
    end

    -- Look up relic_name from Bridge._unit_buttons entry (shared between
    -- relic_claim and everkeep_reliquary — both paint via show_relic_display_buttons).
    local guid = obj.getGUID()
    local relic_name = nil
    for _, entry in ipairs(Bridge._unit_buttons) do
        if entry.guid == guid and entry.btn_type == "relic_display" then
            relic_name = entry.relic_name
            break
        end
    end
    if not relic_name then
        return
    end
    -- S193 (online fix 1.1 / 4.1): the relic pick (a claim's source, or
    -- Everkeep Reliquary's swap) is answered only by the seat that owes it.
    if
        (d.type == "everkeep_reliquary" or d.type == "relic_claim") and not _click_seat_ok(d, color, "That relic pick")
    then
        return
    end

    -- Phase 2H-36: Everkeep Reliquary swap. Fires during action phase
    -- (on_activation_start), not end phase. The legacies callback expects
    -- just { relic_name = ... } — no unit_id/husk_id, because the swap
    -- target is the activated unit holding Everkeep.
    if d.type == "everkeep_reliquary" then
        UI_Decision.resolve({ relic_name = relic_name })
        return
    end

    if State.current_phase ~= "end_phase" then
        return
    end
    if d.type ~= "relic_claim" then
        return
    end
    if UI_Decision.get_relic_claim_sub_step() ~= "source" then
        return
    end

    local sel = UI_Decision.get_relic_claim_selection()
    if not sel then
        return
    end

    UI_Decision.resolve({
        unit_id = sel.unit_id,
        husk_id = sel.husk_id,
        source = { type = "display", relic_name = relic_name },
    })
end

---Toggle shift mode on/off. Same 2-AP affordability check as charge.
function onToggleShiftMode(player)
    if Lesson and Lesson.on and Lesson.refuse("shift_mode", {}) then
        return -- S244
    end
    -- S151: the granted shift's "Shift" button (see onToggleChargeMode).
    if UI_Decision and UI_Decision.granted_mode_click and UI_Decision.granted_mode_click(player, "shift") then
        return
    end
    -- S193 (online fix 1.1): see onToggleChargeMode.
    local color = _mode_toggle_color(player)
    if not _click_seat_ok(_mode_toggle_decision(), color, "That unit's Shift mode") then
        return
    end
    local act = State.current_activation
    local shift_cost = Config.AP_COST_SHIFT or 2
    if Phases._action_mode ~= "shift" and (not act or (act.ap or 0) < shift_cost) then
        _tell(
            color,
            "Cannot enter Shift mode: need " .. shift_cost .. " AP (have " .. ((act and act.ap) or 0) .. ")",
            { r = 1, g = 0.6, b = 0.4 }
        )
        return
    end
    local left_charge = Phases._action_mode == "charge"
    if left_charge then
        -- As leaving Charge mode by its own toggle: an armed Rushdown is dropped.
        Phases._charge_skill_armed = nil
    end
    if Phases._action_mode == "shift" then
        Phases._action_mode = nil
    else
        Phases._action_mode = "shift"
    end
    -- Refresh action prompt to show mode
    if
        State.current_activation
        and State.pending_decision
        and State.pending_decision.type == "action_choose_action"
    then
        State.pending_decision.context.mode = Phases._action_mode
        UI_Decision.show(State.pending_decision)
        -- S237 round 3 (R4): Charge -> Shift takes the Charge buttons away
        -- and puts the attack Target buttons back, as the Charge toggle does.
        if left_charge and Bridge and Bridge.clear_unit_buttons and Phases.paint_action_targets then
            pcall(Bridge.clear_unit_buttons)
            pcall(Phases.paint_action_targets, State.current_activation.unit_id)
        end
    end
    if Bridge and Bridge._render_overlays then
        Bridge._render_overlays()
    end
end

-- =========================================================
-- Zone detection: bid cards dragged into scripting zones
-- =========================================================

---S193 (online fix 2.4): who to tell about a card in the bid zone. A zone
---event carries no colour, so the colour still holding the card
---(`held_by_color`) when TTS has one, else `fallback` -- the card's owner,
---the seat whose hand it came from.
---@param obj userdata
---@param fallback string|nil a player_key or colour
---@return string|nil
local function _zone_actor(obj, fallback)
    local ok, held = pcall(function()
        return obj.held_by_color
    end)
    if ok and type(held) == "string" and held ~= "" then
        return held
    end
    return fallback
end

function onObjectEnterZone(zone, obj)
    if not Bridge then
        return
    end

    local zone_guid = zone:getGUID()
    -- The bid zone is shared across both players; this just confirms the
    -- dropped object entered the bid acceptance area.
    if not Bridge.get_bid_zone_player(zone_guid) then
        return
    end

    if obj.type ~= "Card" then
        return
    end

    local d = State.pending_decision
    if not d or not BID_DECISION_TYPES[d.type] then
        return
    end
    if Lesson and Lesson.on and Lesson.refuse("zone_enter", { zone = zone_guid }) then
        return -- S244: the lesson places its own bid cards
    end

    local card_name, card_owner = Bridge.detect_zone_card(zone_guid, obj)
    if not card_name then
        -- Card isn't in either player's hand state. Most common cause is
        -- an engine-animated card (e.g. a "From Deck" relic claim
        -- smooth-moving to a unit) clipping through the shared bid zone.
        -- Surfacing "Unrecognized card" in that case is noise: the player
        -- didn't drop anything. A human who drops a wrong card on the
        -- zone will simply see the bid not advance, which is sufficient
        -- feedback. Silent return is correct here.
        return
    end

    if card_owner ~= d.player_key then
        -- S81 F-16: the bot's OWN bid card. The bot fires this event itself
        -- when it bids; TTS fires it again a frame later as the card lands,
        -- and by then the prompt may be the other seat's bid. Nobody dropped
        -- anything, so nobody is told "that's not your card".
        if Bot and Bot.is_own_bid_card and State.is_bot(card_owner) and Bot.is_own_bid_card(obj) then
            return
        end
        -- 🔴 DELIBERATELY NOT wired to `_return_card_to_owner`, unlike the three
        -- onObjectDrop siblings (S30 review F7). Two reasons, both specific to
        -- this event:
        --  * onObjectEnterZone fires while the card can still be held_by_color
        --    -- the player is dragging it ACROSS the shared bid zone, not
        --    necessarily dropping it. TTS's drop-snap fights transforms issued
        --    on a held object (the same reason the bid flip moved to
        --    resolve_bid_confirm; see the note below this function), so a
        --    setPositionSmooth from here would either be reverted or yank a
        --    card out of a player's hand mid-drag. onObjectDrop has no such
        --    ambiguity: the card has landed.
        --  * The message is already the INSTRUCTION form, which cannot become
        --    false, and the card is left face-up in plain sight of the player
        --    who has to retrieve it -- the trade the conceal comment below
        --    makes explicitly.
        -- Reviewers: this divergence is intentional, not an oversight.
        _tell(
            _zone_actor(obj, card_owner),
            "That's not your card — return it to the correct hand.",
            { r = 1, g = 0.4, b = 0.4 }
        )
        return
    end

    -- S50 round 2 (P2a): a bid is "one card from hand" (game_rules.md:102), and
    -- Bridge.detect_zone_card also resolves the player's SEEKER card (a
    -- fallback the deploy handlers need). That used to be stored and concealed
    -- face-down here, then refused by Bidding's W16 hand check -- and nothing
    -- ever returned it. Refuse it HERE, before it is stored or concealed: one
    -- amber line, the bid prompt stays up, and the card goes home once the
    -- dragger lets go (Bridge.after_bid_card_released -- never a transform on a
    -- held card, see the note above). _return_card_to_owner picks the seeker
    -- zone and moves only on the engine's own ownership tag.
    local in_hand = false
    for _, c in ipairs((State.players[card_owner] or {}).hand or {}) do
        if c == card_name then
            in_hand = true
            break
        end
    end
    if not in_hand then
        _tell(
            _zone_actor(obj, card_owner),
            "[bid] " .. card_name .. " is not a card in your hand — bid a card from your hand.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        if Bridge.after_bid_card_released then
            Bridge.after_bid_card_released(obj, function()
                _return_card_to_owner(card_owner, obj, card_name)
            end)
        end
        return
    end

    -- Authoritative bidder comes from the pending decision, not the zone
    -- (the zone is shared between both players).
    Bridge.store_bid_card(d.player_key, obj)
    -- S25 Stage C (D12): face-down NOW, not at Confirm time (game_rules.md:102,
    -- :117). The bid zone is one trigger covering the whole battlefield and
    -- both players are looking at it, so the card must not sit face-up for the
    -- however-long the bidder takes to press Confirm. Deliberately AFTER the
    -- ownership check above: a card that failed it belongs to the other player
    -- and is being handed back, and hiding it would only make it harder to
    -- retrieve. The confirm-time flip in UI_Decision.resolve_bid_confirm stays
    -- as a backstop and is idempotent.
    if Bridge.conceal_bid_card then
        Bridge.conceal_bid_card(obj)
    end
    Bridge.highlight_bid_zone(d.player_key, false)
    -- Ask the player to confirm the bid before resolving. They can cancel and
    -- return the card to their hand if they want to pick a different one.
    UI_Decision.show_bid_confirm(d.player_key, card_name, obj)
end

-- Bid cards are flipped face-down at confirm time by UI_Decision.resolve_bid_confirm
-- instead of via onObjectLeaveZone: TTS's drop-snap reverts any setRotation issued
-- while the card is still held_by_color, so a static check after the card settles
-- is more reliable than racing the pickup/drop event sequence.

-- =========================================================
-- TCP entry points (called by tts_test_bridge.py)
-- =========================================================

---Run tests and return JSON results. Called via Execute Lua over TCP.
---@param filter string|nil Test name, "@tag", or "all"
---@return string JSON-encoded test results
function runTests(filter)
    -- S95 R-8: a release build has no TestRunner. Refuse BEFORE touching the
    -- engine switch, so a stray call cannot turn the engine on.
    if not TestRunner then
        return JSON.encode({ error = "no test harness in this build" })
    end
    -- S95 R-7: a test driver turns the engine on explicitly; dev and release
    -- share the default-off, so a dev test cannot hide a default-off bug.
    if EngineMode and EngineMode.set_enabled then
        EngineMode.set_enabled(true)
    end
    return JSON.encode(TestRunner.run(filter))
end

---List all registered tests. Called via Execute Lua over TCP.
---@return string JSON-encoded test list
function listTests()
    if not TestRunner then
        return JSON.encode({ error = "no test harness in this build" })
    end
    return JSON.encode(TestRunner.list())
end

-- =========================================================
-- Debug button callback
-- =========================================================

---@param _obj userdata The button's parent object (unused)
---@param _player_color string Color of the player who clicked (unused)
---@param _alt_click boolean Whether alt-click was used (unused)
function onDebugRunTests(_obj, _player_color, _alt_click)
    if not TestRunner then
        return
    end
    if EngineMode and EngineMode.set_enabled then
        EngineMode.set_enabled(true)
    end
    local results = TestRunner.run("all")
    local s = results.summary
    local msg = string.format("Tests: %d/%d passed, %d failed", s.passed, s.total, s.failed)
    if s.failed > 0 then
        for _, r in ipairs(results.results) do
            if not r.passed then
                msg = msg .. "\n  FAIL: " .. r.test
                if r.error then
                    msg = msg .. " — " .. r.error
                else
                    for _, a in ipairs(r.assertions or {}) do
                        if not a.passed then
                            msg = msg .. " — " .. a.label .. ": expected " .. a.expected .. ", got " .. a.actual
                        end
                    end
                end
            end
        end
        printToAll(msg, { 1, 0.3, 0.3 })
    else
        printToAll(msg, { 0.3, 1, 0.3 })
    end
end
