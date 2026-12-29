<div align="center">

<img src="docs/img/logo.png" alt="Malediction Engine Lab" width="150" />

# Malediction Engine

**The Malediction table that knows the rules, and fights back.**

A fanmade rules engine and AI opponents for the Malediction mod on Tabletop Simulator.

[![Watch the release trailer](https://img.shields.io/badge/Release%20trailer-Watch-ff0000?logo=youtube&logoColor=white)](https://youtu.be/bQA9intcQXQ)
[![Play it on Steam Workshop](https://img.shields.io/badge/Steam%20Workshop-Play%20it-1b2838?logo=steam&logoColor=white)](https://steamcommunity.com/sharedfiles/filedetails/?id=3850136294)
[![Watch on YouTube](https://img.shields.io/badge/YouTube-Malediction%20Engine%20Lab-ff0000?logo=youtube&logoColor=white)](https://www.youtube.com/@male-lab)
[![Checks](https://github.com/rafaljanwojcik/malediction-engine/actions/workflows/ci.yml/badge.svg)](https://github.com/rafaljanwojcik/malediction-engine/actions/workflows/ci.yml)
[![Licence: GPL-3.0](https://img.shields.io/badge/licence-GPL--3.0-c9a23a)](LICENSE)
![Lua 5.2](https://img.shields.io/badge/Lua-5.2-2c2d72?logo=lua&logoColor=white)

<img src="docs/img/battle_1.jpg" alt="A Clash game in progress on the rules engine" width="820" />

</div>

---

Sit down, pick a Seeker, and play. The engine runs the whole game of **Clash (1v1)**: setup, bids, activations,
movement, line of effect, real dice, reactions, relics, mastery and the win. No rulebook open on the side, no
arguing about ranges, and an opponent ready whenever you are.

This is a fan project, not an official Malediction product. It is published with the permission of Malediction's
representatives; the game, its cards, its rules and the original mod belong to their owners (see [NOTICE](NOTICE)).

## What you get

| | |
|---|---|
| **A table that plays by the rules** | Every step of a Clash game is run and checked for you: terrain and husk placement, the bids, AP, movement ranges and paths, engagement, line of effect, damage, swift spells and reactions, relic claims and mastery. A prompt on screen for every choice. |
| **Opponents at three levels** | **Easy** to learn against, **Normal** for regular play, and **Hard**, the real fight: an AI model that plays the other seat from its own chat window and can talk about its moves. |
| **Lessons and a guided game** | Step-by-step lessons on a scripted game (a pointer shows every click and drag), then a guided first game with a tip for every step. |
| **Your own way to play** | Hot seat and online 1v1 both work, on Windows and Mac; online, each player sees only their own hand and prompts. One switch on the menu turns the engine off, and the table is the official mod again, played by hand. |
| **Your deck, your way** | Before each game, pick each side's deck: the box deck, a Malediction Stats community list, the Male Lab pick (started from the best community deck we found for that Seeker, continuously tuned on AI vs AI games), or your own deck from a deck-builder link. Against Hard, pick its style: Base, Strategist (Malediction Stats) or Strategist (Male Lab pick). |

<div align="center">
<table>
<tr>
<td><img src="docs/img/menu.jpg" alt="The main menu: Rules engine on, Easy, Normal, Hard and the Tutorial" width="270" /></td>
<td><img src="docs/img/setup.jpg" alt="Setup: the engine asks for the terrain-order roll" width="270" /></td>
<td><img src="docs/img/battle_2.jpg" alt="Late in a game: units engaged around the terrain" width="270" /></td>
</tr>
<tr>
<td align="center">Pick a level and go</td>
<td align="center">Setup, step by step</td>
<td align="center">The fight, refereed</td>
</tr>
</table>
</div>

## Play it

1. Subscribe to **[Malediction + Rules Engine](https://steamcommunity.com/sharedfiles/filedetails/?id=3850136294)** on
   the Steam Workshop.
2. In Tabletop Simulator: Create, Singleplayer (or Multiplayer), Workshop, and load it.
3. The menu opens with **Rules engine: ON**. Click **Easy**, **Normal** or **Tutorial**, or **Clash** to play another
   person.

<a href="https://youtu.be/bQA9intcQXQ"><img src="docs/img/release_trailer.jpg" alt="Watch the release trailer on YouTube" width="560" /></a>

Watch the **[release trailer](https://youtu.be/bQA9intcQXQ)** first. More trailers, a walkthrough and full narrated
games are on the [Malediction Engine Lab](https://www.youtube.com/@male-lab) channel.

### The Hard opponent (experimental)

Hard is an AI model (Claude) playing one seat through its own chat window. It needs a small connector on your
computer, installed into the Claude desktop app (Windows or macOS) without a terminal, Python or git:

1. Download `malediction.mcpb` from the
   [latest release](https://github.com/rafaljanwojcik/malediction-engine/releases/latest); on Windows also download
   `Install-on-Windows.cmd` into the same folder.
2. On a Mac, double-click `malediction.mcpb`. On Windows, double-click `Install-on-Windows.cmd`.
3. Click **Install** in the Claude app, then quit the app completely and start it again.
4. In the game click **Hard**, ask Claude to play Malediction *with you in Tabletop Simulator*, and type the pairing
   code it shows into the game.

You do not have to reinstall after every update of the Workshop mod; if the game says the connector is out of date,
install the newest file the same way. The connector runs on your own machine, supports Claude only for now, is
unofficial and is not an Anthropic product. The install screen warns that the extension is not verified by
Anthropic: the app shows that for every extension from outside its own directory.

Setting it up from a copy of this repository instead (git and Python 3.11 or newer; also for Claude Code), and
everything else about the connector: [scripts/agent_bridge/README.md](scripts/agent_bridge/README.md).

## Where it stands

- It runs **1v1 Clash**. The other modes are on the table too, played by hand.
- It is **under active development**. You may meet a bug, and the bots can misplay. When the engine and a card's
  text disagree, the card and the official rulebook are right.
- Fixes and new features land regularly. What is being worked on is in [docs/TODO.md](docs/TODO.md).

Found something wrong? [Open an issue](https://github.com/rafaljanwojcik/malediction-engine/issues) and say which
Seekers were in play, the round, and what you clicked last.

## For contributors

You need Python 3.11+, Lua 5.4 with [busted](https://lunarmodules.github.io/busted/) and
[luacheck](https://github.com/lunarmodules/luacheck), and [StyLua](https://github.com/JohnnyMorganz/StyLua). No
Python packages are needed for the build or the tests; the connector needs `lupa` (its installer puts it in its own
environment, `.connector-venv`).

```bash
stylua lua/ spec/                       # format
luacheck lua/ spec/ scripts/bot_match scripts/play_console scripts/agent_bridge
python scripts/busted_parallel.py       # the test suite, split across your cores
python scripts/build_lua.py --build-dir # writes build/global.lua and build/global.xml
```

To see your build in the game: start Tabletop Simulator, load the mod, then

```bash
python scripts/tts_test_bridge.py push --script build/global.lua
```

[CONTRIBUTING.md](CONTRIBUTING.md) has the full workflow, including the checks a change must pass and how to test in
a live game. Open work is in [docs/TODO.md](docs/TODO.md); deliberate choices that should not be "fixed" are in
[docs/decisions.md](docs/decisions.md).

| Path | What |
|---|---|
| `lua/` | The engine, the bots and the mod-side half of the connector. Lua 5.2, no `require`: the build joins the modules into one script (`lua/_build_order.txt`) |
| `spec/` | The test suite (busted), about 14,900 tests, with a mock of the Tabletop Simulator API |
| `mod_extracts/` | The official mod's own scripts and UI, unchanged. The build ships the author's Global script beside the engine, which is how "engine off" stays the official mod |
| `data/` | Card database and tags the engine and the tools read |
| `scripts/` | Build, the bridge to a running game, headless bot matches (`bot_match`), a console for playing one seat by hand (`play_console`), editors |
| `scripts/agent_bridge/` | The Claude connector: an MCP server, its installer and the code behind it |
| `docs/` | Architecture, rules reference, developer guides. Start at `docs/index.md` |

The play-test records and the learned-policy studies live in a companion repo,
[malediction-engine-research](https://github.com/rafaljanwojcik/malediction-engine-research): games played against
the scripted bot (code key `hard`, today's Normal) with every decision recorded, and what was tried and measured on a learned opponent. Nothing there is
needed to build, test or play the engine.

## Licence

The code is licensed under the GNU General Public License, version 3: see [LICENSE](LICENSE). That licence covers
this project's code only. See [NOTICE](NOTICE) for what belongs to others.
