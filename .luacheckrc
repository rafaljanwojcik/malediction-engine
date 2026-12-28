-- Luacheck configuration for Malediction TTS engine
-- https://luacheck.readthedocs.io/

std = "lua52"
max_line_length = 120

-- Treat warnings as errors in CI / pre-commit
-- (override with --no-max-line-length or --quiet as needed)

-- ============================================================
-- TTS globals
-- ============================================================
-- Tabletop Simulator injects these at runtime. They don't exist
-- in a normal Lua 5.2 environment, so we must whitelist them.
--
-- Authoritative list built from mod_extracts/ usage + TTS docs.
-- Add new ones here as the engine grows.

globals = {
    -- TTS lifecycle callbacks (defined by our code, called by TTS)
    "onLoad",
    "onSave",
    "onUpdate",
    "onDestroy",
    "onPlayerConnect",
    "onPlayerDisconnect",
    "onPlayerChangeColor",
    "onPlayerTurnStart",
    "onPlayerTurnEnd",
    "onObjectPickUp",
    "onObjectDrop",
    "onObjectEnterZone",
    "onObjectLeaveZone",
    "onObjectEnterContainer",
    "onObjectLeaveContainer",
    "onObjectSpawn",
    "onObjectDestroy",
    "onCollisionEnter",
    "onCollisionExit",
    "onCollisionStay",
    "onChat",
    "onScriptingButtonDown",
    "onScriptingButtonUp",
    "onExternalMessage",
    "onPlayerAction",
    "onObjectHover",
    "onObjectPageChange",
    "onObjectRandomize",
    "onObjectNumberTyped",

    -- Engine module tables (created by our concatenated modules,
    -- read/written across file boundaries)
    "Config",
    "CARD_ID_MAP",
    "CARD_DB",
    "SKILL_DB",
    "State",
    "Events",
    -- S193 (item 6.13): lua/game_log.lua, the game log.
    "GameLog",
    "Phases",
    "HudCompat",
    "ModIntegrity",
    "UI_Engine",
    "Setup",
    "Movement",
    "Engagement",
    "Combat",
    "Actions",
    "Endgame",
    "Bidding",
    "Bridge",
    "EffectRegistry",
    "StatMods",
    "Templates",
    "Spells",
    "SpellsSwift",
    "ResolutionStack",
    "Terrain",
    "Geometry",
    "Placement",
    "DebugOverlay",
    "DebugSpawn",
    "CARD_SPAWN_DB",
    -- Decks screen (S350): lua/data/deck_lists.lua (generated) and lua/deck_build.lua.
    "DECK_LISTS",
    "DeckBuild",
    "Legacies",
    "APSkills",
    "ActiveRelics",
    -- S68 (G36 / D-21): mid-game reload recovery, lua/flow.lua.
    "Flow",
    "MysticReverberation",
    -- S74 (register D-2): lua/effects/necrophage.lua.
    "Necrophage",
    -- S77 (D-3 batch 3): lua/effects/convoke.lua.
    "ConvokeFallen",
    -- S78 (D-3 batch 4): lua/effects/pack_spells_a.lua.
    "PackSpellsA",
    -- S78 (D-3 batch 4): lua/effects/pack_spells_b.lua.
    "PackSpellsB",
    -- S208 (Nar'Tak stages 11-12): lua/effects/nartak_spells.lua.
    "NartakSpells",
    -- S218 (Mad Jonru stage 8): lua/effects/jonru_spells.lua.
    "JonruSpells",
    -- S78 (D-3 batch 4): lua/effects/soul_mimicry.lua.
    "SoulMimicry",
    -- S81 (Stage 3 milestone 1): lua/bot.lua, the Clash vs Bot opponent.
    "Bot",
    -- S192: lua/setup_eval.lua, the setup corner judge (path reach per corner).
    "SetupEval",
    -- S99: lua/tutorial.lua, the guided first game (tips panel).
    "Tutorial",
    -- S243: lua/pointer.lua, the tutorial's visual devices (arrow, drag cue, pop, HUD pulse).
    "Pointer",
    -- S244: lua/lesson.lua (+ lua/lessons/*.lua), the scripted lessons.
    "Lesson",
    -- S262: lua/cues.lua, the table cues (glows, rising numbers, the HUD count).
    "Cues",
    -- S154 (agent connector S-C): lua/agent_view.lua, the agent seat's view, options and journal.
    "AgentView",
    -- S156 (agent connector S-D): lua/agent_link.lua, the mod's link to the agent bridge.
    "AgentLink",
    -- S178 phase I: the agent snapshot (lua/agent_snapshot.lua)
    "AgentSnapshot",
    -- S95 (Stage A of the release): lua/engine_mode.lua, the author Global /
    -- engine switch, and its Global-variable mirror for object scripts (R-6).
    "EngineMode",
    -- 2026-12-05: lua/loading.lua, the full-screen loading overlay.
    "Loading",
    "engineEnabled",
    "onChooseDeploymentZone_1",
    "onChooseDeploymentZone_2",
    "onChooseDeploymentZone_3",
    "onChooseDeploymentZone_4",
    "onConfirmSeekers",
    -- S351: lua/decks_ui.lua, the Decks screen, and its explicit handlers (the per-side ones are made through _G).
    "DecksUI",
    "onDecksReadyRed",
    "onDecksReadyBlue",
    "onDecksStart",
    "onConfirmDecks",
    -- S353: lua/analyser_ui.lua, the Deck Analyser (its handlers are made through _G).
    "AnalyserUI",
    "onSeekerHover",
    "onSeekerCardHover",
    "onSeekerCardHoverEnd",
    "onSeekerHoverEnd",
    "UI_Decision",
    "onDecisionBtn1",
    "onDecisionBtn2",
    "onHandoffReady",
    "onUnitActivateClick",
    "onUnitTargetClick",
    "onUnitTargetRangedClick",
    "onSpellTargetClick",
    "onSkillBtn1Click",
    "onSkillBtn2Click",
    "onSkillBtn3Click",
    "onSkillBtn4Click",
    "onSkillBtn5Click",
    "onSkillBtn6Click",
    "onSkillsToggle",
    "onRelicBtn1Click",
    "onRelicBtn2Click",
    "onRelicBtn3Click",
    "onRelicBtn4Click",
    "onRelicsToggle",
    -- S32 Stage C: the per-seat reaction-prompt switch on the engine HUD.
    "onSwiftPromptsToggle",
    -- S262: the table cues switch on the engine HUD.
    "onCuesToggle",
    -- S28 Stage E: the engineLegacies panel (legacy-granted abilities;
    -- today only Runefold Acquisition).
    "onLegacyBtn1Click",
    "onLegacyBtn2Click",
    "onLegacyBtn3Click",
    "onLegacyBtn4Click",
    "onLegaciesToggle",
    "onSpellPickBtn1Click",
    "onSpellPickBtn2Click",
    "onSpellPickBtn3Click",
    "onSpellPickBtn4Click",
    "onSpellPickBtn5Click",
    "onSpellPickBtn6Click",
    "onDiscardPickBtn1Click",
    "onDiscardPickBtn2Click",
    "onDiscardPickBtn3Click",
    "onDiscardPickBtn4Click",
    "onDiscardPickBtn5Click",
    "onDiscardPickBtn6Click",
    "onSwiftReactionBtn1Click",
    "onSwiftReactionBtn2Click",
    "onSwiftReactionBtn3Click",
    "onSwiftReactionBtn4Click",
    "onSwiftReactionBtn5Click",
    "onSwiftReactionBtn6Click",
    "onKnockbackBtn0Click",
    "onKnockbackBtn1Click",
    "onKnockbackBtn2Click",
    "onKnockbackBtn3Click",
    "onKnockbackBtn4Click",
    "onKnockbackBtn5Click",
    "onToggleChargeMode",
    "onToggleShiftMode",
    "onClaimUnitClick",
    "onRelicDisplayClick",
    "onGameOverDismiss",
    "onActivatedLabelClick",
    "_pile_label_noop",

    -- Test harness
    "TestRunner",
    "runTests",
    "listTests",
    "onDebugRunTests",
    "onToggleTerrainRegions",
    "onAutoHusksClick",
    "create_battlefield_debug_buttons",

    -- XML UI callback stubs (setup_compat.lua, replaced by setup.lua later)
    "hideSplash",
    "closeMainMenuMenu",
    "hideTooltip",
    "setupIntroCheck",
    "preconSelection",
    "setupVeteran",
    -- S81 (BOT-b): the engine-owned "Clash vs Bot" main-menu button.
    "setupVsBot",
    "setupVsBotEasy",
    "setupVsBotHard",
    "setupTutorial",
    "onTutorialHide",
    -- S244: the Lessons start, their panel buttons, and the hover event.
    "setupLessons",
    "onLessonSkip",
    "onLessonNext",
    "onLessonBack",
    "onLessonReplay",
    "onLessonVoice",
    "onLessonFold",
    "onLessonExit",
    "onLessonOffer1",
    "onLessonOffer2",
    "onLessonCh0",
    "onLessonCh1",
    "onLessonCh2",
    "onLessonCh3",
    "onLessonCh4",
    "onLessonCh5",
    "onLessonCh6",
    "onLessonCh7",
    -- S81 (BOT-f): the HUD's Blue Human / Bot toggle.
    "onBotSeatToggle",
    "setupAllegiance",
    "setupNemesis",
    "setupDominion",
    "setupPrecon",
    "onPreconSelection",
    "endRound",
    "nextDialogBox",
    "skipDialogBox",
    "showDeckSpawner",
    "showNewDeckSpawner",
    "playAgain",
    "confirmPlayAgain",
    "cancelPlayAgain",
    "confirmSoloPlay",
    "cancelSoloPlay",
    "learnRules",
    "learnTTS",

}

read_globals = {
    -- TTS API functions
    "spawnObject",
    "spawnObjectJSON",
    "spawnObjectData",
    "getObjectFromGUID",
    "getAllObjects",
    "destroyObject",
    "group",
    "getSeatedPlayers",
    "startLuaCoroutine",
    "sendExternalMessage",
    "printToAll",
    "printToColor",
    "broadcastToAll",
    "broadcastToColor",
    "log",
    "logStyle",

    -- TTS global objects / namespaces
    "self",
    "Global",
    "JSON",
    "UI",
    "Wait",
    "Timer",
    "Player",
    "Turns",
    "Physics",
    "Notes",
    "WebRequest",
    "MusicPlayer",
    "Lighting",
    "Time",
    "Color",
    "Vector",

    -- Lua 5.2 standard (usually auto-detected, but explicit for clarity)
    "bit32",
}

-- ============================================================
-- Per-path overrides
-- ============================================================

-- Test specs: busted injects describe/it/assert/etc. as globals
-- Also allow overriding Physics.cast for mocking in tests
files["spec/**/*_spec.lua"] = {
    globals = { "Physics" },
    read_globals = {
        "describe",
        "it",
        "pending",
        "before_each",
        "after_each",
        "setup",
        "teardown",
        "insulate",
        "expose",
        "randomize",
        "assert",
        "spy",
        "stub",
        "mock",
        "finally",
        "_tts_mock",
    },
}

-- Auto-generated card database: long string literals expected
files["lua/cards.lua"] = {
    max_line_length = false,
}

-- S154: the agent view moved from scripts/agent_bridge/bridge.lua into a do-block (the mod's main-chunk local
-- budget), one indent deeper: its long text literals keep their wording
files["lua/agent_view.lua"] = {
    max_line_length = 128,
}

-- Auto-generated spawn DB: contains long sprite-sheet URLs (FaceURL/BackURL)
files["lua/data/card_spawn_db.lua"] = {
    max_line_length = false,
}

-- Generated deck lists (scripts/gen_deck_lists.py): a community list's source credit is one long string
files["lua/data/deck_lists.lua"] = {
    max_line_length = false,
}

-- Learned policy stage 1: a LightGBM model exported by scripts/policy/train.py
-- and its rows (generated data: one tree / one row per line)
files["spec/fixtures/policy_fixture_*.lua"] = {
    max_line_length = false,
}

-- Mock helper: sets up _G globals intentionally
files["spec/tts_mock.lua"] = {
    globals = { "_G" },
}

-- mod_extracts: reference copies, don't lint
exclude_files = {
    "mod_extracts/",
}
