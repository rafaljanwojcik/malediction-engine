# Malediction Rules Engine: hand-off notes for the mod's author

This is an optional **rules engine** for the official Malediction Tabletop Simulator mod (Workshop 3408533548,
v14.2.2). It sits on top of the mod. **When it is off, which is the default, the mod is your mod.** When a player
switches it on in the main menu, Clash (Standard Duel) runs on an automated rules engine, and players can learn the
game against an Easy or a Normal bot, or (Hard) a chat agent they pair with.

"Your mod" means: every mode, button and object behaves as yours does. The few small changes to the mod file are
listed under "Changes to the mod file itself" below. The hand-zone fix and the name corrections are visible with the
engine off. The two standee-script changes are not.

## What a player sees

- **The main menu.** Your six buttons are unchanged. Under them is one row: **"Rules engine: OFF"** and an
  **About** button. Clicking the switch turns it ON, and an extra row appears: *Clash vs Bot (you are Red): Easy /
  Normal / Hard*. The About text: "Easy and Normal start a game against a bot; Hard pairs Claude, which plays Blue
  through the connector. You play Red." Hard's panel ("Hard: Claude plays Blue") asks the player to start the agent
  bridge in their chat app and type the code it shows.
- **Engine OFF.** Every button runs your code, untouched: Intro, Precon, Clash, Allegiance, Nemesis, Dominion, End
  Round, Play Again, Deck Importer, tooltips, dialog boxes.
- **Engine ON, Clash.** The engine runs the whole game:
  - setup: seekers, terrain and husk placement with keep-out zones, mulligan, setup bid, deployment;
  - every round: refresh, the initiative bid, activations with AP, movement ranges and pathing, line of effect,
    engagement, attacks with real dice, damage, reactions and swift spells, terrain effects, husks, relics, the
    mastery count and the win check.

  Every choice a player has to make appears as a prompt on a HUD. Hot seat and online (Red and Blue seated) both work.
- **Switch to manual play.** In a game between two humans, a HUD button hands the game in progress over to
  your hand-played flow, after a confirm. The table stays as it is, the round tracker continues from the current
  round, and HP clicks and End Round work by hand again. It cannot be undone for that game.

## How it is built: your Global script is untouched

The mod's single Global script is assembled from two parts:

1. **Your Global script, verbatim** (`mod_extracts/global_script.lua`, v14.2.2). It is wrapped as
   `do local _ENV = EngineMode.author_env() <your script> end`. Your functions and variables live in their own table,
   so nothing in the engine can overwrite them, and yours cannot overwrite the engine's. Reads fall through to the
   normal globals: the TTS API, `UI`, `Wait`, `Player`.
2. **The engine** (about 40 Lua modules). It runs only while the switch is ON.

Dispatching (`lua/engine_mode.lua`, the `EngineMode.ROUTES` table):

- **Names only you define** (`chooseDeploymentZone_1`, `setupBasic`, …) are exported to the global table under the
  same name, so XmlUI `onClick` and `createButton` lookups find them.
- **Names both sides define** go through a small dispatcher (`EngineMode.ROUTES`):
  - **Clash and its session buttons** (`setupVeteran`, the deck spawners, Play Again, the zone-entry event) run yours
    when the switch is OFF and the engine's when it is ON.
  - **`onLoad`, `onSave` and `onPlayerConnect`** run both sides. With the switch OFF the engine's half is silent: it
    installs its (hidden) panels and nothing else.
  - **Your menu chrome** always runs yours: splash, tooltip, Learn buttons, dialog boxes, the precon dropdown.
  - **Allegiance / Nemesis / Dominion / Precon / Intro** always run yours, and they switch the engine off first.
- **`onSave`** writes `{ engine_mode, author = <your onSave string>, engine = <engine state> }`. **`onLoad`** passes
  your part to your `onLoad` unchanged. A save holding only your old format (e.g. the mod file's own
  `LuaScriptState`) loads as "engine off".
- **The one variable your objects read from Global**, `dialogBoxVersion` (the deck importer tiles use
  `Global.getVar`), is mirrored to the global table whenever your code writes it.

**Updating to a new version of your mod** is mechanical: keep the new mod file as the pristine copy and run
`scripts/make_release.py --pristine <file>`. It reads your Global script straight out of that file. Any new XmlUI
`onClick` names need one line each in the routing table, and the specs list every name so a missing one shows.

## Changes to the mod file itself (outside the Global script)

| Change | Why | Effect with the engine OFF |
|---|---|---|
| Standee scripts: `ModifyMaxHealth` raises current HP only `if not Global.getVar("engineEnabled")` | The engine pairs max-health changes with its own HP change, so a relic like Everlasting Heart would otherwise double-bump current HP (22/17) | **None.** Your behaviour runs as written |
| Standee scripts: the HP text's `onClick` goes through `UI_ModifyHealthGuarded`, which ignores the click while the engine is ON | A click on the HP number would change HP behind the engine's back | **None.** Clicks work as before |
| 13 card / standee Nicknames corrected (`Muq'Tovar` → `Muq'Tovor`, `Efigy` → `Effigy`, `Fasrsight` → `Farsight`, `Twinblade Skirmisher` → `Twinblades …`) | Typos | Cosmetic; names read correctly |
| The 28 Reinforcement Pack cards moved to CustomDeck sheets 900–927 / CardIDs 90000–92700 | 13 of the pack cards' CardIDs (15000–17700) were already used by other physical cards (seeker sheet tiles and 1×1 cards), so a CardID could not identify a card | None visible; the same images, on new sheet keys. **You may want this fix anyway.** |
| Red and Blue hand zones: `Hands = true` | With `false`, the hand bar at the bottom of the screen shows hidden cards instead of the owner's card faces | Players see their own hand cards in the hand bar. **Probably wanted anyway** |

## Files

| File | What it is |
|---|---|
| `Saves/Malediction_Rules_Engine.json` | **The ready release:** your v14.2.2 mod, plus the patches above, plus the release engine (dev tooling stripped, about 6.0 M characters of Lua). It loads from TTS's Saves menu like any save |
| `scripts/make_release.py` | Rebuilds that file from your pristine mod file, every step scripted and idempotent |
| `lua/` | The engine sources; `lua/engine_mode.lua` is the integration layer |
| `docs/dev/mod_patches.md` | Each mod-side patch, its cause and its exact text |

## Known limits (honest list)

- **Online, two players on two computers, has not yet been tested at a real table.** The per-seat prompt
  visibility was built for it and is covered by automated tests only.
- The engine script is large (about 6 M characters). Loading takes a moment longer than the plain mod.
- The bots and the chat agent play Clash only, and you always play Red against them.
- The chat agent (Hard) has not yet played a whole game in a live TTS session.
- Only Clash (1v1) is engine-driven. The 2v2 and free-for-all modes stay hand-played.

## Contact

[the owner fills in]
