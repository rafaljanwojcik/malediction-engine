-- Setup compatibility shim: the engine's side of the mod's XmlUI callbacks.
--
-- S95 (docs/progress/phase_3g.md R-1/R-4): the official mod's author Global
-- now ships verbatim beside the engine, and lua/engine_mode.lua routes each
-- shared name. Only the handlers that do real ENGINE work are left here --
-- Clash setup, the deck spawners, PLAY AGAIN, the vs-bot buttons, and the
-- vs-bot halves of closeMainMenuMenu / cancelSoloPlay. The "not yet
-- implemented" stubs for Allegiance / Nemesis / Dominion / Precon / Intro /
-- learn / dialog boxes / endRound, and the hideSplash / hideTooltip copies of
-- the author's own code, are gone: the author's real handlers run instead.

-- =========================================================
-- UI dismissal (functional)
-- =========================================================

---Routed "both" by EngineMode: the author's closeMainMenuMenu runs first, then
---this one, whose real work is the vs-bot panel the author knows nothing of.
function closeMainMenuMenu()
    UI.setAttribute("mainMenu", "active", "false")
    if UI_Engine and UI_Engine.set_vs_bot_menu then
        UI_Engine.set_vs_bot_menu(false)
    end
end

-- =========================================================
-- Clash setup (engine) -- EngineMode routes setupVeteran here only when the
-- switch is on; the other modes are the author's (R-4, R-5).
-- =========================================================

local function _stub(name)
    printToAll("[Engine] " .. name .. " — not yet implemented", { r = 1, g = 0.7, b = 0.2 })
end

function setupVeteran()
    -- S81: a roster the "Clash vs Bot" button armed earlier in this session is
    -- disarmed here, so the plain Clash button is a two-human game again. A
    -- roster a driver marked by hand (the S49 soak recipe) is left alone.
    if Bot and Bot.on_standard_mode then
        Bot.on_standard_mode()
    end
    Setup.start_standard()
end

---S81 (BOT-b): the engine-owned "Clash vs Bot" main-menu button. Red is the
---human, Blue (player2) the bot: the roster is marked, the bot's driver loop is
---started, and then EXACTLY what the Clash button runs (`Setup.start_standard`),
---so the rest of the chain -- seekers, confirm, Start the Game -- is Step 0.
---TTS calls an XmlUI onClick as (player, value, id). The Player is passed on
---(S81 F-8): a human who clicked from any seat but Red is moved to Red.
---S156 (stage 2 S-D, owner decision 7): the menu's Normal is the bot that was
---Hard, so this global (still called by scripts and old drivers; the menu
---button now calls setupVsBotHard) starts level `hard` too: no global a script
---or a player can reach starts the dropped level. The Hard button pairs
---Claude through the connector (setupVsAgent, lua/agent_link.lua).
function setupVsBot(player)
    Bot.setup_vs_bot(player, "hard")
end

---S87 (M4): the start globals beside setupVsBot: setupVsBotEasy (Easy) and
---setupVsBotHard, the menu's Normal button since S156 (level key `hard`,
---shown "Normal"). The level is chosen here only; there is no in-game change.
function setupVsBotEasy(player)
    Bot.setup_vs_bot(player, "easy")
end

function setupVsBotHard(player)
    Bot.setup_vs_bot(player, "hard")
end

---S99: the Tutorial button under the three levels. A guided first game: the
---Easy vs-Bot start with fixed seekers and the tips panel (lua/tutorial.lua).
function setupTutorial(player)
    Tutorial.start(player)
end

---S244: Learn to Play -> Lessons (start here). The scripted lessons
---(lua/lesson.lua): an Easy vs-Bot start with fixed seekers, then chapter 0.
function setupLessons(player)
    Lesson.start(player, 0)
end

---S99: the tips panel's "Hide tips" button.
function onTutorialHide(_player)
    Tutorial.on_hide_click()
end

function showDeckSpawner(player)
    if player and player.color then
        Setup.show_deck_spawner(player.color)
    else
        _stub("showDeckSpawner (no player)")
    end
end

-- The "DECK IMPORTER" button on deckNewSpawnerPanel opens the New Importer
-- tiles, as the official mod's own showNewDeckSpawner does (owner, 2026-12-07:
-- "it should work the same as in official mod").
-- Measured 2026-12-07: the official deck builder moved to
-- malediction.gg/play-network/decks. Its Export Deck window copies a full
-- "JSON URL" (https://malediction.gg/wp-json/malediction/v1/deck/<id>/tts) and
-- the reply carries word card types ("unit", "spell", "attachment", "legacy",
-- "terrain"). The New Importer tiles pass the pasted link verbatim to
-- WebRequest.get and read word card types, so they import it; the OLD tiles
-- build an op-api.carde.io address from the pasted text and read hash-form
-- types, so they cannot. From 2026-09-05 until this change the button opened
-- the old tiles, because the old builder then still issued bare hashes. The
-- old tiles stay reachable through showDeckSpawner.
function showNewDeckSpawner(player)
    if player and player.color then
        Setup.show_deck_spawner(player.color, "new")
    else
        _stub("showNewDeckSpawner (no player)")
    end
end

-- The PLAY AGAIN pair. Both were `_stub`s, so the PLAY AGAIN button on the
-- table did nothing at all — which is how the engine came to have no new-game
-- reset in the first place: there was no way to start a second game without
-- reloading the save, so nothing ever exercised the path.
--
-- The mod's own XmlUI already carries the whole dialog: `playAgainPanel`'s
-- button calls `playAgain`, `playAgainConfirm` asks "Are you sure you want to
-- start a new game?", and its Yes/No call `confirmPlayAgain` / `cancelPlayAgain`
-- — of which only the No half was implemented. Nothing here is invented; the two
-- missing halves are filled in.

---Open the "are you sure?" dialog. Resets nothing by itself — the Yes button
---does that, and `cancelPlayAgain` below closes the dialog with no effect.
---
---S47 F1 (found live): the engine XML is appended AFTER the mod's, so the
---opaque 500x300 `gameOverOverlay` at MiddleCenter is drawn OVER the mod's
---540x160 `playAgainConfirm` at the same centre -- on the game-over screen the
---confirm was invisible. The overlay goes down first; Cancel puts it back.
function playAgain()
    UI.setAttribute("gameOverOverlay", "active", "false")
    UI.show("playAgainConfirm")
end

---Reset the engine and hand the seat back to the main menu.
---
---Since S46 the reset is PHYSICAL as well as logical: `Setup.reset_for_new_game`
---opens with `Setup.teardown_previous_game()`, which destroys the previous game's
---derivatives (the relic deck clone and display, the tracked clones including the
---husks, the dealt and docked cards, the piles, the placed terrain) and bags
---pool-sourced standees back into the Miniature Pool. Off-table sources
---(|x| >= 100 and every GUID in the setup tables / Config.GUIDS) are never
---destroyed. Without it a second game in one VM bound game 1's four display
---cards, held eight husks and absorbed game 1's piles into game 2's decks (CA-7).
function confirmPlayAgain()
    UI.hide("playAgainConfirm")
    -- S244: a new game ends a running lesson (its holds and pointers go).
    if Lesson and Lesson.stop then
        Lesson.stop()
    end

    Setup.reset_for_new_game()

    -- Take the in-game surface down before the menu comes up, or the menu opens
    -- underneath a HUD reporting Round 1 of a game nobody has started.
    if UI_Engine and UI_Engine.hide then
        UI_Engine.hide()
    end
    -- gameOverOverlay is NOT written here any more: it names the game that just
    -- ended, so it belongs to the reset, which is a public entry point the
    -- bridge and a Stage-3 bot loop call without ever passing through this
    -- button. These two are menu chrome rather than game state and stay.
    UI.setAttribute("deckNewSpawnerPanel", "active", "false")
    UI.setAttribute("playAgainPanel", "active", "false")

    UI.setAttribute("mainMenu", "active", "true")
    if UI_Engine and UI_Engine.set_vs_bot_menu then
        UI_Engine.set_vs_bot_menu(true)
    end

    printToAll(
        "[Engine] Game reset — the previous game's pieces have been cleared. Pick a game mode to start a new one.",
        { r = 0.2, g = 1, b = 0.2 }
    )
end

function cancelPlayAgain()
    UI.hide("playAgainConfirm")
    -- Only a finished game had an overlay to restore (S47 F1).
    if State and State.game_result then
        UI.setAttribute("gameOverOverlay", "active", "true")
    end
end

---Routed "both" by EngineMode, like closeMainMenuMenu: the author's runs first,
---this one brings the vs-bot panel back with the menu.
function cancelSoloPlay()
    UI.show("mainMenu")
    if UI_Engine and UI_Engine.set_vs_bot_menu then
        UI_Engine.set_vs_bot_menu(true)
    end
    UI.hide("soloPlayConfirm")
end
