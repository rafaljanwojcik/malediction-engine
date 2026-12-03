# Malediction Engine

A fanmade rules engine and AI opponents for the Malediction mod on Tabletop Simulator.

This is a fan project. It is not an official Malediction product. It is published with the permission of
Malediction's representatives; the game, its cards, its rules and the original mod belong to their owners (see
[NOTICE](NOTICE)).

## What it does

The official mod is a table you play on by hand. This project adds one switch to its main menu, **Rules engine**,
which is on when you open a fresh table. Switch it off and the mod behaves as the official mod.

With it on, Clash (Standard Duel) runs on an automated rules engine:

- **Setup:** seekers, terrain and husk placement with keep-out zones, mulligan, the setup bid, deployment.
- **Every round:** refresh, the initiative bid, activations and AP, movement ranges and paths, line of effect,
  engagement, attacks with real dice, damage, reactions and swift spells, terrain, husks, relics, mastery and the win.
- **Prompts on a HUD** for every choice a player has to make. Hot seat and online both work.
- **Opponents to learn against:** an Easy and a Normal bot, and a Hard opponent that is an AI model playing through
  a connector to the Claude app (experimental, see below).

Videos: the Malediction Engine Lab channel on YouTube has a trailer and full battle reports.

## Status

Work in progress. The engine covers Clash with the standard seeker decks; the other modes always play by hand. The
Hard opponent is the youngest part and still changes after every recorded game.

Built on the official mod's update of 11 November 2026 (Fury and Dread). **Not implemented yet:** the two seekers
that update added, Nar'Tak and Mad Jonru. With the engine on they cannot be picked; play them by hand with the
engine off. Adding them is open work: 64 cards with their skills and spells, the seeker list, and what the bots know
about the decks.

## Layout

| Path | What |
|---|---|
| `lua/` | The engine, the bots and the mod-side half of the connector. Lua 5.2, no `require`: the build joins the modules into one script (`lua/_build_order.txt`) |
| `spec/` | The test suite (busted), with a mock of the Tabletop Simulator API |
| `mod_extracts/` | The official mod's own scripts and UI, unchanged. The build ships the author's Global script beside the engine, which is how "engine off" stays the official mod |
| `data/` | Card database and tags the engine and the tools read |
| `scripts/` | Build, the bridge to a running game, headless bot matches (`bot_match`), a console for playing one seat by hand (`play_console`), editors |
| `scripts/agent_bridge/` | The Claude connector: an MCP server and the code behind it |
| `docs/` | Architecture, rules reference, developer guides. Start at `docs/index.md` |

## Quick start for contributors

You need Python 3.11+, Lua 5.4 with [busted](https://lunarmodules.github.io/busted/) and
[luacheck](https://github.com/lunarmodules/luacheck), and [StyLua](https://github.com/JohnnyMorganz/StyLua). No
Python packages are needed for the build, the tests or the connector.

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
a live game.

## The Claude connector (experimental)

The Hard opponent is an AI model that plays one seat through its own chat window. The connector is a small local
program (`scripts/agent_bridge/mcp_server.py`, Python standard library only) that the Claude app starts; the mod
talks to it on your own machine. Nothing is sent anywhere except between the game, the connector and your chat.

It currently supports Claude only. It is unofficial and is not an Anthropic product.

Setup needs Python and a copy of this repository, then one command: `python scripts/agent_bridge/install.py`.
Details: [scripts/agent_bridge/README.md](scripts/agent_bridge/README.md).

## Licence

The code is licensed under the GNU General Public License, version 3: see [LICENSE](LICENSE). That licence covers
this project's code only. See [NOTICE](NOTICE) for what belongs to others.
