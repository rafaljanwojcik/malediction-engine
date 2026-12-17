# GitHub release notes (v0.2.3, 2026-12-17; v0.2.2 was published 2026-12-17, v0.2.1 on 2026-12-16, v0.2.0 on 2026-12-11, v0.1.0 on 2026-12-07)

Title: **Malediction Hard opponent: installer for the Claude desktop app**

`malediction.mcpb` lets Claude play Blue against you in the Malediction + Rules Engine mod for Tabletop Simulator
(Steam Workshop item 3850136294). It is one file: no terminal, Python or git.

## New in v0.2.3

Built for the second Workshop update of 17 December 2026. Fixes to what Claude is told, found in a test game:

- After answering a reaction, it is told the health that results, not the health before the opponent's play.
- The echo line no longer mixes an earlier step's gain with a spell's cost.
- A planned move that stops for leaving a husk now shows the danger at the landing point at once.
- Divine Retribution's prompt says the damage was fully prevented.
- Call to Arms shows the revealed item before the choice, and Caldera's Fist shows the damage that will land.

If you installed an earlier version, install this file the same way; it replaces the old one. Older versions still
work with the updated game, without these fixes.

## New in v0.2.2

Built for the Workshop update of 17 December 2026. Claude is told more, and more accurately, about what is
happening at the table:

- It is told when the built-in bot had to take one of its decisions, when a discard was forced on it, and when a
  unit was healed.
- A planned move that would step away from a husk it is holding now stops and asks first.
- "Move toward" no longer walks into a dead end when no route exists.
- It finds attack positions it used to miss behind terrain, and compares a shot with a charge by the chance to
  kill.
- Prompts show the damage a skill attack will really deal, the die that stands after Fortune's Favor, and what is
  at stake when Reaper's Edge meets Everlasting Heart.
- The end-of-game text says when mastery was checked.

The mod itself now lets the defender react to every attack (see the Workshop change note). If you installed an
earlier version, install this file the same way; it replaces the old one. Older versions still work with the
updated game, without the improvements above.

## New in v0.2.1

Pairing no longer needs a trip back to the chat. Claude writes the 6-digit code and then waits by itself: type the
code into the game and it carries on within a few seconds. Before, it asked you to come back and say the code was
typed. If you installed an earlier version, install this file the same way; it replaces the old one. The game
works with the older versions too, so this update is optional.

## New in v0.2.0

Built for the Workshop update of December 2026. Claude can now play with and against the two new Seeker decks,
Nar'Tak Bluebane and Mad Jonru, Starving Maw. If you installed v0.1.0, install this file the same way; it replaces
the old one.

Also in this update of the mod:

- Husk rings show the claim range and what would happen in the end phase: gold when no unit is near, green when a
  unit there can claim, red when units are there and none can (contested, engaged, or already carrying a relic).
- New relics no longer land on top of relics already in the display.
- Regeneration from two sources no longer adds up; only the highest applies.
- A bot can play an imported deck: choose the custom-deck tile for its seat.
- Seeker menu portraits that fail to download are asked for again.

## Install

1. Download `malediction.mcpb` below. On Windows also download `Install-on-Windows.cmd` into the same folder.
2. Open it with the Claude desktop app:
   - **macOS:** double-click `malediction.mcpb`.
   - **Windows:** double-click `Install-on-Windows.cmd` (Windows may ask whether to run it). A double-click on the
     `.mcpb` itself does nothing on Windows.
3. Click **Install**. The first install downloads what it needs, so stay online for a minute or two.
4. Quit the Claude app completely and start it again.

## Play

1. In Tabletop Simulator load the mod and click **Hard** under **Clash vs Bot** (the **Rules engine** switch is on
   when the table opens).
2. In the Claude app ask: "Play Malediction with me in Tabletop Simulator". Claude writes a 6-digit code.
3. Type the code into the pairing panel in the game. Claude sees the pairing by itself: you do not have to go
   back to the chat. Claude plays Blue; you play Red.

## Good to know

- It runs on your computer and reads the game's code from the Workshop mod.
- Claude sees only what a player in its seat could see: never your hand, the deck order or a face-down bid.
- You do not have to reinstall after every update of the Workshop mod. If the game says the connector is out of
  date, install the newest file from this page the same way.
- The install screen warns that the extension can access your computer and is not verified by Anthropic. Claude
  shows that for every extension from outside its own directory. This one is open source (this repository) and
  talks only to the game on your own computer.
- Clash 1v1 only. The project is in development: report problems under Issues.
