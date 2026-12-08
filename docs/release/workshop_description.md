# Workshop description (player-facing)

The text of the Steam Workshop page of item 3850136294. It is edited on the Steam page itself (Edit title &
description), not in Tabletop Simulator. Paste everything below the line. The page is plain text: no markup.

Change note for the update of 2026-12-07:

> Loading screen at the opening menu: it now appears together with the game-mode menu and goes when the engine's
> part is ready. The wait is about 4 seconds shorter. The Hard opponent now installs with a double-click (see the
> description).

---

A fanmade add-on to the Malediction Official Mod: an automated rules engine and AI opponents for Clash.

This is a fan project, not an official Malediction product. It is published with the permission of Malediction's representatives. The game, its cards, its rules and the original mod belong to their owners.
Official mod: https://steamcommunity.com/sharedfiles/filedetails/?id=3408533548
The game's site: malediction.gg

WHAT IT ADDS
One switch on the main menu, "Rules engine", on when you open the table. With it on, Clash (Standard Duel) runs on the engine:
- setup, guided: seekers, terrain and husk placement (with keep-out zones shown), mulligan, the setup bid, deployment;
- every round: refresh, the initiative bid, activations and AP, movement ranges and paths, line of effect and engagement, attacks with real dice, damage, reactions and swift spells, terrain, husks and relics, mastery and the win;
- a prompt on screen for every choice;
- hot seat at one computer, or online 1v1 with players in the Red and Blue seats: each player sees only their own prompts and cards;
- a Tutorial: a guided first game with a tip for every step;
- Easy: a bot that makes mistakes and never counters your spells;
- Normal: the standard bot; it weighs exact odds, mastery and husks;
- Hard: an AI opponent you pair with. Claude plays Blue from the Claude desktop app; you pair it by typing the code it shows in the chat. It is unofficial and not an Anthropic product.

SETTING UP HARD (Windows and macOS)
Download the installer from https://github.com/rafaljanwojcik/malediction-engine/releases, double-click it (on Windows, double-click the helper file beside it) and click Install in the Claude desktop app. The page has the steps for each system. No Python or terminal is needed. Without it, play Easy or Normal.

TESTED ON WINDOWS AND MACOS
Hot seat, online 1v1 and all three bots.

VIDEOS
The project's YouTube channel, Malediction Engine Lab, shows the engine in play: trailers, a walkthrough of what it does, and full narrated games against the bots.
https://www.youtube.com/@male-lab

KNOWN LIMITS
- Clash only. Allegiance, Nemesis, Dominion, Precon and the Intro always play by hand, exactly as in the official mod.
- Built on the official mod's version of 11 November 2026. Newer official content arrives here after a rebuild.
- Seekers: the ten before Fury and Dread, and Nar'Tak Bluebane. Mad Jonru is not in the engine yet; play him by hand (engine off).
- In a two-player game you can hand a running game back to manual play at any time, but not during setup.
- Work in progress: if the engine gets a rule wrong, the card text and the official rulebook are right.

REPORTING BUGS
On the GitHub issue tracker: https://github.com/rafaljanwojcik/malediction-engine/issues
Please say which seeker decks were in play, the round, and what you clicked last.

SOURCE CODE & CONTRIBUTIONS
https://github.com/rafaljanwojcik/malediction-engine (GPL-3; see the NOTICE file there for what belongs to others)
