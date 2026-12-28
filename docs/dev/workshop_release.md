# Workshop release: the item and the update routine

The release is Steam Workshop item `3850136294`, "Malediction + Rules Engine (fanmade)". It is the save that
`scripts/make_release.py` writes: the unmodified official mod, the mod-side patches
([mod_patches.md](mod_patches.md)), and the release build of the Global script (no dev modules, the author's
script verbatim inside). First uploaded 2026-12-03 on the official mod's version of 11 November 2026.

## The scripted release (Tabletop Simulator 2.0)

`python scripts/workshop_release.py --yes-upload` does a whole release from the checked-out commit; without
`--yes-upload` it stops before the upload, and `--stage build|load|audit|upload|verify` runs one part. It needs
the game running with its command-line tool (`~/.tts/tts.exe`). First used on 2026-12-16 for main `ad7b0d2`.

| Stage | What it does | What stops it |
|---|---|---|
| build | `make_release.py` twice, then stamps the commit into the Global script (`ENGINE_BUILD`) and writes `Saves/Malediction_release_<sha>.json` | uncommitted changes; a commit that is not on `origin/main` (`--allow-unmerged` overrides); two builds that differ |
| load | loads that save and waits for the table | |
| audit | reads the running table | a different stamp; the engine off; any unit, round or prompt; an object that is not in the built save or is missing; a Lua error |
| upload | `tts workshop update --id 3850136294`, with no thumbnail | runs only with `--yes-upload`, and only right after a clean audit |
| verify | compares the installed item file with the built save (Global script, XmlUI, every object's script, contents and place), loads the item from the Workshop list, starts a game against Easy through the menu chain, hands Red to a second Easy bot, confirms the Decks screen (`onConfirmDecks()`, both box decks) and lets the game play into round 2 | any difference; a Lua error; a network permission prompt left waiting; the Decks screen not confirmed (at once), or still waiting for its decks after about a minute; a game that does not reach round 2 |

What the comparison has to allow for, measured on the first run:

- The official mod's four aura objects (off the table at x = -151) destroy and re-make themselves on load, so
  their GUIDs differ on every load and the game saves the re-made ones without a script.
- `getAllObjects()` does not list the four hand zones.
- The game rewrites line ends and trailing blanks in object scripts, and writes the engine's saved state on upload
  (a fresh setup state: no units, round 1, `engine_mode.enabled` true).
- `tts status` can read "ready" a moment before a newly requested table starts to load.

Still by hand: the change note. Steam's page for it opens signed in inside the Steam client
(`steam://openurl/https://steamcommunity.com/sharedfiles/filedetails/changelog/3850136294`, then Edit beside the
new entry); the command-line tool has no field for it.

## What the game's upload dialog does (the route before the script)

Modding, Workshop Upload, with the release save freshly loaded (the dialog stores the running game, so never
upload after starting a game or changing anything on the table).

- **Upload Workshop** tab: title, description, thumbnail (a local path works), tags from Options, Info. It creates
  a new item, hidden; visibility and screenshots are set on the item's Steam page.
- **Update Workshop** tab: the item id and an optional thumbnail. It replaces the mod file and leaves title and
  description alone; those are edited on the Steam page.
- The mod's own menu covers the dialog. Hide the two menu panels (`UI.setAttribute("mainMenu", "active", "false")`,
  same for `engineVsBotMenu`), drag the dialog aside, then reload the save: the dialog keeps its position and the
  loaded state is clean again.
- On an update, clear the thumbnail field unless the picture changes. With a path in it (the dialog remembers the
  last one) the game answered "Error Steam share thumbnail: k_EResultFileNotFound" three times and uploaded
  nothing, although the file existed; with the field empty the update went through and the item kept its picture.
  The result is only in the chat, which may be collapsed: open it, or check that
  `Mods/Workshop/<id>.json` has a new modified time.
- The Save and Load list is ordered by time and autosaves keep moving the tiles: read the confirmation dialog's
  name before pressing Load.
- After an upload, load the item from the game's Workshop list and start a Clash game through the normal menu chain
  before telling anyone.

## Routine for each official mod update

How to notice: the official item's change notes page; check it before each of our own releases.

1. Let the game fetch the new file (open its Workshop list). The game skips the download while the local file
   looks newer than Steam's: set the file's modified time and its `UpdateTime` in `WorkshopFileInfos.json` back,
   restart the game and open the list again. The download overwrites `Mods/Workshop/3408533548.json`.
2. Copy it at once to `Mods/Workshop/3408533548.json.pristine.YYYYMMDD`.
3. Compare with the previous pristine copy: the Global script, the XmlUI (`onClick` names without a global in
   `lua/` need a stub in `lua/setup_compat.lua`), new or changed cards, CardIDs that now collide or name nothing
   in `lua/card_id_map.lua`, replaced objects whose GUID the engine names (`Config.GUIDS`, `lua/setup.lua`).
   Cards carry no names in the file: read re-issued or new cards from their images before deciding what they are.
4. Refresh `mod_extracts/global_script.lua` (raw) and `mod_extracts/xml_ui.xml` (LF) from the new file.
5. Run the reconcile runbook in [mod_patches.md](mod_patches.md). Check each patcher's printed counts against the
   last run: a count of 0 means the author changed the code the patch looks for.
6. Full gates, and the in-game suite on a game loaded from the patched mod file.
7. Point `PRISTINE` in `scripts/make_release.py` at the new copy and run it (two runs give the same bytes).
8. Check the build log: step 7 (the loading overlay is in the save's own XmlUI) and step 8 ("mod-patch check ... clean"). A release build does not run the mod-patch check in the game, so step 8 is the only check; a missing patch fails the build.
9. Load the release save from disk: "Loading the engine..." is up together with the game-mode menu and goes when the engine's part appears (about 2 s), then the menu with "Rules engine: ON".
9. Update the Workshop item by its id, then load it from the Workshop list and start a game.
10. Add a change note on the Steam page: the official version it is built on and what changed on our side.

Our own releases with no official change are steps 6 to 10.
