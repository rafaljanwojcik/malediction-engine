# To do

The one list of open work, carry-overs and open questions. Every pull request updates it: remove what it finished,
add what it left or found. Deliberate choices that must not be "fixed" are in [decisions.md](decisions.md).

## State

- **Tabletop Simulator 2.0 (v20.0, 2026-12-15).** 2.0 stopped the Global script at setup (the standees' range
  ring wrote a script; decisions.md). The fix is on the Workshop since 2026-12-16 00:11. Measured on v20.0.6 with
  the fixed build: Lessons, Easy, Normal, Hard through the connector and a hot-seat start, all to the end with no
  Lua error. The owner played an online game on 2026-12-15 and reported it was OK (no findings given). Not checked
  on 2.0: the key names in the Lessons' captions against 2.0's bindings, a human's sidestep charge (the bots made
  44 without an error), and whether the "Allow for This Mod" question for the connector comes back after a
  Workshop update. Known on 2.0 and left: the main menu covers part of the game's own Permissions panel (the Allow
  button stays clickable); bot decisions are no faster than before. The official mod has the same fault and needs
  the same fix from its author.
- The release is on the Steam Workshop as item 3850136294 ("Malediction + Rules Engine (fanmade)"), built on the
  official mod's version of 11 November 2026 (Fury and Dread).
- Two test games were played on the Workshop copy on 2026-12-03: bot against bot (Normal beat Easy 40-6, round 7)
  and an Opus player on Red against Normal (Red won 54-4, round 4). No crash, freeze or wrong score.
- The Workshop item was last uploaded on 2026-12-04: the player count 1-4 (the release script writes it; the
  official file says 2-4, but one player can play a whole game against a bot). The 2026-12-03 upload brought the
  engine on by default, the relic display fix, the move preview's yellow range and the granted-move take-back.
  After the update the item was loaded from the Workshop list and a Clash game against Normal set up.
- The Deck Importer works with the official deck builder's new home (malediction.gg/play-network/decks) since
  2026-12-07: the DECK IMPORTER button opens the New Importer tiles, and an unnamed sideboard pile is not counted
  into the deck (decisions.md).
- The Workshop item was uploaded twice more on 2026-12-07 with the two importer fixes; the last upload is built
  from main `e9e97d1` (19:32). Not re-checked after it: loading the item from the Workshop list.
- The Workshop item was uploaded again on 2026-12-07 (built from main `2ab8bd1`): online 1v1, the loading overlay
  from the first frame, the mod-patch check moved to build time. Not re-checked after that upload: starting a game
  from the Workshop list.
- The Workshop item was uploaded on 2026-12-11 at 18:01 (built from main `496e2f9`): the two new Seeker decks
  (Nar'Tak Bluebane, Mad Jonru), the portrait Seeker menu, the husk rings, relic refills to a free spot, one
  Regeneration per unit, a bot on an imported deck, and a new thumbnail. Before it: 17/17 CI checks and the in-game
  suite 190/190. After it: loaded from the Workshop list, Nar'Tak against Mad Jonru picked with real clicks, both
  decks unpacked, "Setup ready". The connector for it is GitHub release v0.2.0, published the same evening. Not
  done by this session: the change note on the Steam page.
- The Workshop item was uploaded again on 2026-12-11 at 19:54 (built from main `7414b00`): Hard is the highlighted
  level, and its pairing panel has the "Need help?" block. No connector change (v0.2.0 stays). Before it: the full
  suite 17,230/0 and the in-game suite 190/190. After it: loaded from the Workshop list, Nar'Tak against Mad Jonru,
  both decks ready, "Setup ready". Not checked: copying an address out of the help block's text fields.
- The Workshop item was uploaded again on 2026-12-12 at 01:10 (built from main `25d7b46`): the landing menu (Learn to
  play, Play vs Friend, Play vs Bot; level cards) with its music. No connector change (v0.2.0 stays). Before it: CI
  17/17 and the in-game suite 190/190. After it: loaded from the Workshop list, Play vs Friend by real clicks,
  Nar'Tak against Mad Jonru, both decks ready, "Setup ready", music paused. Seen during the upload: Tabletop
  Simulator's own windows (Games, Workshop) open behind the landing menu, which is 1180 wide. Open: let the
  player move or close the menu (a plain drag was tried live and shows the mod's old menu underneath).
- GitHub release `v0.1.0` (2026-12-07) carries the Hard opponent's installer: `malediction.mcpb` and
  `Install-on-Windows.cmd`.
- The release trailer, the release overview and the bots trailer were re-cut on 2026-12-07 (online 1v1, the Hard
  install steps) and are on YouTube; the README links the new release trailer. The Steam page text is the one in
  `docs/release/workshop_description.md`.
- This repo and the research repo are public (2026-12-04). Development happens here, by pull request.
- The older diary (progress logs, session notes) stays behind in a private archive and is not needed to continue.
- The player-report and rulings round was merged on 2026-12-13 (main `69cd85e`, PR #93): the one-attachment swap,
  Martyr's Vexillum, spell kills, the Spell Immunity cases, hidden triggers. It went to the Workshop on 2026-12-13 at 01:08
  (built from main `d4d15aa`; in-game suite 190 of 190 on that build; the item loaded from the Workshop list and a
  Clash game started with both decks and four display relics). No connector release was made. Checked live on the dev build: a relic-for-relic exchange and a
  one-item hand-over through the real prompts; Bloodboil offered and its attack raised when the opponent played
  Barter with Nar'Tak beside the active enemy; the Vexillum gate off for a lone bearer and on with an ally 1.3"
  away. Not checked live: the bearer's heal at activation start, Bloodfruit Ritual on a granted attack, several
  relic claims in a row, the Spell Immunity prompts, Swap Spellbound behind a wall.
- The Workshop item was uploaded on 2026-12-16 at 00:11 (built from main `ad7b0d2`, the build stamp
  `ENGINE_BUILD = "ad7b0d2a6"` is in the item): Tabletop Simulator 2.0 support, the Lessons, the charge landing rule
  with its traced line, the 2.0 button labels and Hard pairing. First release made by
  `scripts/workshop_release.py`. Before it: CI 17/17 and the in-game suite 193/193. After it: the installed item
  matched the built save, the item loaded from the Workshop list, and a game with both seats on Easy bots played
  setup, deploy and round 1 into round 2 with 0 Lua errors and no permission prompt waiting. The change note is on
  the Steam page. Not checked from the item: the Lessons, online play, the Hard opponent's pairing.
- The Workshop item was uploaded again on 2026-12-16 at 07:14 (built from main `2e48c74`, stamp `2e48c7418`): the
  Lessons' WATCH / YOUR TURN banner and narration (131 clips), and the bots charging with the charge aid's landings.
  After it: the installed item's Global script equals the built one, the item loaded from the Workshop list, two
  Easy bots played into round 2, then both seats on Normal played on into round 4 (22-20) with 0 Lua errors and
  no permission prompt waiting. Not checked from the item: a Lesson played, the narration heard (the owner has
  not listened to it yet), online play. No change note written on the Steam page for this upload. The verify
  stage ran before the game had rewritten the installed file and reported a false difference; it now waits for
  a file newer than the build.
- The Workshop item was uploaded again on 2026-12-16 at 11:57 (built from main `acc1da9`, stamp
  `acc1da9b3`): the Lessons' spoken "Watch this part." / "Your turn." off, and the loading bar. The release script
  ran end to end in one go (its new wait for the installed file held). After it: two Easy bots from the Workshop
  copy played into round 2; then a jump to Lesson chapter 4 on that copy showed the bar from 0 to 99% over 52 s
  with the banner on LOADING, the voice was asked only for step lines, 0 Lua errors. Not checked from the item:
  the sound heard, the Mac, chapters 5 to 7 as jump targets. No change note written on the Steam page.
- The Workshop item was uploaded again on 2026-12-16 at 16:34 (built from main `b3429a5`, stamp
  `b3429a53c`): the seeker picking panel with the picked cards and its vortex background, and the husk tray label.
  The release script ran end to end. After it: the installed item matched the built save and two Easy bots from
  the Workshop copy played into round 2 with 0 Lua errors and no permission prompt waiting. Not checked from the
  item: the seeker panel captured on that copy (it was seen on the dev build of the same code with the hosted
  image), the Mac or a screen narrower than 16:9, online play. Its change note was added on the Steam page that evening.
- The Workshop item was uploaded again on 2026-12-16 at 18:13 (built from main `32d29b5`, stamp `32d29b59a`):
  Rushdown's Charge buttons, the Quicken reason in the cast line, the Deck Importer layout. The release run was
  stopped for low memory after the upload, so its audit output was lost; the verify stage was run again by itself
  after a restart of the game: the installed item matched the built save (85 objects) and two Easy bots from the
  Workshop copy played into round 2 with 0 Lua errors and no permission prompt waiting. Not checked from the item:
  the three fixes themselves (each was seen on a dev build of the same code), the Mac, online play. The change
  note is on the Steam page.
- The Workshop item was uploaded again on 2026-12-16 at 20:05 (built from main `3408565`, stamp `3408565a2`):
  the relic display rescan, reactive and granted charges round the side, the finer charge landing search, Knockback
  with no room. The release script ran end to end: audit clean (engine on, 81 objects, round 1, 0 units), the
  installed item written with 85 objects, two Easy bots from the Workshop copy into round 2 with 0 Lua errors and
  no prompt waiting. Not checked from the item: the four changes themselves, the Mac, online play. The change note
  is on the Steam page.
- The owner listened to a Lesson with sound on 2026-12-16: "its ok". The narration is no longer unheard.
- Seen once on 2026-12-13, not reproduced in four more starts: on the first game start after loading the release
  save, "[Setup] Relic display scan gave up after 10 attempts: found 2 of 4 display cards". After that line relic
  claims do not move a card, which matches a player's report of the relic deck not dealing. Cause not found.
  Tried again on 2026-12-16: eight fresh loads of the release save built from `b3429a5`, the game mode button
  pressed each time: four cards found and bound in all eight, no pile. Thirteen starts now, one fault.
  Safety net built the same day (cause still not found; on the Workshop since 20:05): a scan that gives up is tried
  again about ten seconds later and once more when the first end phase opens, before any claim, and it is dropped
  once a relic has left the display or the deck (`Setup.retry_relic_display_scan`, `spec/s254_relic_rescan_spec.lua`).
  Not seen live: the fault could not be produced, so the recovery ran only in specs.
- Hotfix (2026-12-13; on the Workshop since 2026-12-13 19:56, built from main `6f45914`). Three changes:
  - Target buttons: since the 15:46 build every unit Target button was created at zero scale (invisible), because a
    nil `scale` field in `createButton` reaches Tabletop Simulator as a zero vector. Fixed; seen on the Workshop copy.
  - Terrain skip by agreement (rules 3.2): a skip only proposes; the other seat's placement cancels it. Bot and agent
    seats are offered it only when no piece fits. Seen on the Workshop copy and against the Hard seat.
  - Equip aid: rings, the reason on hover or click, the count in the prompt (deploy equip and Reforge). Seen on the dev
    build with real clicks; opened by a direct call, so the card-drag path is covered by specs only.
  - Checks: suite 17,405 / 0; in-game suite 190 of 190; a full game with an Opus pilot on the Hard seat through the
    connector (won 43-18 in round 5, 80 decisions, no stall, no error).
  - Done 2026-12-14 (was: later, new scope): the equip aid on Barter, Call to Arms, the relic claim and the swap
    pickers. See the next entry.
- Equip aid, second round (2026-12-14; on the Workshop since 2026-12-14 13:58, built from main `f0a3fcb`):
  - The aid covers the swap source and partner pickers, the relic claim, Barter and Call to Arms.
  - After the owner's review: no "Why?" button. A blocked unit carries an invisible area the size of its red ring;
    hovering shows the reason, a click prints it. Swap source marks only units that carry an attachment; swap partner
    rings the chosen unit amber.
  - Checks: suite 17,446 / 0 plain and shuffled; in-game suite 192 of 192; real mouse clicks on the dev build (ring
    click changed nothing, the Target beside it swapped). On the Workshop copy: the area was read back on a blocked
    unit (alpha 0, the reason as tooltip, no other button on that unit); the blocked row there was seeded by script.
  - Not captured live this round: Reforge, Barter and Call to Arms (same painter; specs only).
  - Known limits: the area is as wide as the ring, so a click just outside a blocked unit's base still shows its
    reason; a blocked standee cannot be picked up by its base while the picker is open.
  - Connector, next release: the terrain prompt wording (a skip only proposes) is in `core.py`; players' installed
    connectors still print the old sentence, which is harmless now that the option is not offered.
  - From the pilot's game, not fixed (agent interface, none new today): the exposure guard missed a `move to reach`
    that expanded into Dash plus a move (carrier at 94% kill, sent without `!`); `move to reach` gives up after one
    blocked destination; a plan stops when the enemy activates between its steps; `summary` reports 0 refusals
    beside NOT CARRIED OUT replies; a `?` for an arrow in a standing-order line; a stale piece label at terrain_2;
    duplicate cleave options; husk options marked "not evaluated" inside the listed 14.
- Charge aid (2026-12-13; on the Workshop since 2026-12-13 15:46, built from main `62cde6a`, with the confirm step and the base-contact landing for a click; in-game suite 190 of 190 on that build; the item loaded from the Workshop list and a Nar'Tak against Mad Jonru bot game played through setup into the action phase with four display relics): in Charge mode each enemy in charge range has a ring and a
  Charge button, green or red; a green click arms the charge (lane held, Confirm on the target and in the prompt
  row) and Confirm charges with the engine's landing, the standee gliding there; a red click spends nothing, prints
  the reason and shows the red lane; a drag shows the lane and the reason as it moves. Design in
  `docs/decisions.md` ("Charge aid"). Seen live: rings and buttons, both click outcomes, both drag lane colours.
- The dev save "first game" has no Nar'Tak or Mad Jonru deck box: choosing either there starts a seat with no
  deck. Use the save "Malediction + Rules Engine" for those two Seekers.

## Owed by the owner (release checks)

The repo, the research repo and the Workshop item went public on 2026-12-04. These checks are the owner's,
run when he chooses; nothing to do for anyone else.

**Online re-test on two computers: done.** The first two-machine test was played on 2026-12-05; its findings were
fixed (decisions.md, "Online play", and `docs/dev/online_play.md`). The owner played online again on 2026-12-15, on
Tabletop Simulator 2.0, and reported on 2026-12-16 that it was OK. He gave no item-by-item result for the list
that was owed (own prompts and hand only, the bid card unreadable while dragged, no acting for the other seat, the
waiting panel, a spectator and manual mode, the Game log tab, a leave-and-return).

**Known online limits (no fix planned).**
- A remaining player can still change colour to an empty seat's colour in TTS and see that seat's hand. The engine
  cannot stop TTS's own colour change; it only stops itself moving anyone.
- The loading overlay closes on the host's ready point, not when a client's model download finishes; the host cannot
  see a client's downloads.
- HP bars repaint when a reaction chain closes, not at the damage line. Expected, not a lost sync.
- After a reload a hidden card (staged deploy, bid) may show to the opponent until it is picked up again: whether TTS
  keeps `setHiddenFrom` across a load is not measured.

## Connector (the Hard opponent)

- **Husk tray cue read as a thin yellow line (owner's screenshot, 2026-12-16). Fixed 2026-12-16, on the Workshop
  since 16:34 that day.** The owner saw it in normal games and in Lessons. Two faults: the text was inside its own block, and
  it was stretched by the block's scale. The label is now "HUSKS: drag one onto the battlefield" below the tray's
  last husk, turned to read from Red's side. Seen in a normal game (bot seats) and in a Lesson. From Red's default
  view it is small, like the other table labels; the prompt box says the same thing.
- **Per-seeker instructions for the Hard opponent (owner's idea, 2026-12-13). Not built.** A dedicated guide per
  seeker in the connector, so the agent understands how to play each one in detail (its deck's plan, key cards and
  combos, what to protect, how its legacy changes the turn), given to it for the seeker it plays.

**Explore: the Hard opponent from ChatGPT, not only Claude.** Owner's request, 2026-12-12, for after the round of
player-report fixes. To find out first: which ways the ChatGPT apps accept a tool server (the connector is a local
MCP server packaged for the Claude app), whether a local one is accepted or only one reached over the network, and
what the install would look like for a player. Nothing built.

**Windows helper: its launch step is not tested.** The packaged Windows Claude app (6.x) registers no file type,
so `malediction.mcpb` does not open by double-click there (macOS does). `packaging/windows/Install-on-Windows.cmd`
(owner's decision, 2026-12-07; copied to `dist/` by `build_mcpb.py`) runs `claude-desktop.exe "<the .mcpb beside
it>"`, the command the owner installed with by hand. Checked: the file-missing message and that the launch name
resolves. Owed: one real double-click of the downloaded helper by the owner (does Windows warn, does the install
screen open). Source: 2026-12-07.

**The Mac check against the 2026-12-07 Workshop release.** The upload this item waited for is done (2026-12-07); the
Mac check below is still owed. Before it: The release of 2026-12-04
(`3850136294`, code `312f428f4ee3445b`) was built before `MIRROR_PROTOCOL` existed, and its modules on today's
mirror host do not reproduce its stamp, so a connector from this branch refuses it (the player is told to update
the mod). Upload a release built from this branch, then run the Mac check: on the Mac, `git pull`,
`python3 scripts/agent_bridge/install.py`, `--check` shows the mod "can play it", restart the Claude app, a game
against Hard with no freeze on AI turns. Source: connector setup, 2026-12-05.

**A route with no Python at all.** The installer still needs Python and a copy of the repository. The owner
leaned to an extension file with no `.exe`; options in `docs/dev/agent_distribution_options.md`. Source: owner,
2026-12-03 (the one-command installer he asked for is built).

**Live checks still owed.** One real Save and Load of an agent game by a person (the reload driver could not prove
it); the fixes for bids refused as unchanged, CLI timeouts and query timeouts on a slow table. Source: the connector's
third live drive (2026-11-22). And a slow-game plan in a live game: a plan whose step the game confirms late reads
`PAUSED` and the next wait carries the rest out (`RESUMED`), never "the opponent decides" (live_g3 fix, 2026-12-06;
docs/dev/agent_bridge.md "Live game live_g3").

**Stale bot plans force the slow path.** `Bot._m6_plan` (`S2.plan`) and `Bot._tether_plan` (`M5.tether_plan`) are
not cleared between activations, so a leftover plan of the built-in bot can trap the agent's own relic, skill or
tether prompt, and that decision falls back to the slow live path. Text stays right; it costs speed. A one-line
clear is exact only if, at each of the ten prompts that read them, the prompt's seat owns the active unit (least
clear: Everkeep's `chain_back`, `runefold_pick`). Needs a spec per field like `spec/s187_charge_plan_mirror_spec.lua`.
Source: found 2026-11-29.

**Agent text faults still open** (from games 3, 4 and the game 4 re-take; check each against the code first):
- Exposure missed a mover: a Totem's EXPOSURE named one ranged shot while a Crossbowman moved 5.6 in and shot it
  dead the same round (6 in move + 8 in range).
- `reach` counted a Dash plus a move to a point the plain `move` then refused (one step cannot get there).
- `move toward` walked a Seeker into a dead end between a husk, terrain and its own unit; it also stops 0.6 to
  1.1 in short with speed left. Wanted: the route that ends closest by path, and a word when the target cannot be
  reached this activation.
- Enforce Balance: no line that the second discard went by itself (two identical cards).
- A second channel card offered after one was cast (Quicken made it legal) with no word why.
- Health shown to the agent did not follow heals (10/12 right after 5; "12 -> 8" then "12 -> 9" with Healing
  Light and a Heal in between, no heal line in EVENTS).
- The `concurrent_trigger_order` menu (Relentless Surge / Regeneration) comes up at every Thundersteps activation
  and refuses "2" and "decline". Wanted: a standing answer or one line that takes both.
- No fact line that an attack on a Knight with Andravon's Protection + Divine Retribution is answered while the
  enemy holds cards (the agent fed three units in one at a time).
- The ONE DEFEAT line does not count the seat's own -10 when the unit it names is the seat's relic carrier.
- From game 3: a Hunter's Sense card pick answered by a plan step meant for something else after a Ward swift
  interrupted the plan (it took a card off the deck); the Everkeep Reliquary trade prompt on every attack; the
  warning about leaving a husk's 1 in only after the move; the last unit left auto-activated into Hazardous at 2 hp.
- Agent-facing end text: "GAME OVER: YOU WON" arrived while a unit still showed as active, with no End Phase text.
- Multi-second pauses in the mod during agent games, with TTS in front too (live_setup_g2: tick.other 9.8 s, encode
  4.8 s, an idle poll reply 5.6 s; docs/dev/agent_bridge.md "Live game live_setup_g1"). The timers are wall clock;
  a CPU clock beside them (if MoonSharp's `os.clock` is one) would tell a slow step from a VM-wide stall.
- A `move toward husk_2` stop (live_setup_g1 #35) said "the way round is 17.0" (11.7" in a straight line,
  blocked); your own M2, M3 make the way 5.3" longer: move M2 first", and the next two moves took 5.7" and 6"
  (`AB.route`'s lattice was longer than the way the engine's move check allowed past M2). Not traced.

**One Lua error in a live agent game, not traced.** "Object reference not set to an instance of an object" (a dead
object handle, no stack). Suspects: a deploy that claimed a standee, or a walk on a standee defeated meanwhile.
Source: game 3, 2026-11-30.

**Two design calls for the owner to confirm or overrule** (made while he was away, 2026-12-01): the
`!!! YOUR 42 IS NOT SAFE` line when one own carrier's defeat would drop the seat below the win total; the plan stop
for a planned shot an own unit would block.

**Deferred by the owner:** agent tuning (the later-tuning list, first item: Unstoppable Rush's grant offering no
charge) and the Opus against Fable comparison. Ask before running either.

## Bots and the Hard agent

- **Bots use the charge aid's side landings. Built 2026-12-16 (S250); see `docs/decisions.md`, "The bots charge
  with the charge aid's landings".** Open: a Hard against Hard game on the first build showed one deployment
  decision of 9.1 s (`deploy_place`), with no side-landing search in it; not compared with main, so its cause
  is unknown. The budget of 6 searches can drop a side landing a follower would have had on a crowded board.
- Target aimed at the pick and sub-cell reach: shipped 2026-12-06 (see `decisions.md`). Tuning left: the corner
  pick still sometimes takes a corner with one husk at its edge over one with two husks 4-8" out (judged boards
  P00359-01, -07, -08); Boosting pieces are not part of the terrain value; a board the bot reads as near-even gets
  its cheapest bid (also at a 10" edge).
- The agent's options at seed 7's decision 5 on the new default setup board offered a move with the S186 keys off
  but not on (`spec/s177_agent_options_spec.lua` now plays that game on the old setup's board). Not investigated.
- Live agent games with setup play: three played 2026-12-06 (agent won 41-21 and 42-33, lost 21-43). The judge
  rated game 2's Normal setup good on all three and the agent's corner pick "not good" (0.55).

**The agent boxes in its own units.** Owner, 2026-12-01: in game 4 Thundersteps (base radius 1.18) hardly moved in
round 1, blocked by its own husk, a terrain piece and its own units deployed in front. To build, as facts in the
agent's text: (1) at deployment, each offered point says how far the unit gets in its first activation by a real
path for its base, towards each husk and the nearest enemy, and flags points it can barely leave; (2) after a
placement, a warning when an already placed unit is now blocked; (3) `move toward` by path (above); (4) last and
least certain: which lanes out of each corner a husk or terrain piece narrows for a large base.

**The agent's Seeker wastes an activation, then leaves the fight alone.** Owner, 2026-12-01 (game 4 re-take): a
planned charge stopped by loss text and answered with `end!`, both AP unspent; next round a disengage that took a
free hit and left its units alone. The push to attack was on screen and lost to louder loss text. To build: (1)
when a plan ends with AP unspent and an attack in reach, name it once (target, kill chance, mean damage, exposure
there); (2) a move that leaves an engagement shows the free hits in its OPTIONS row (check first why decision #56
showed none); (3) when a unit leaves a fight, name the units it leaves in reach and their exposure after; (4) one
loss line per carrier, and never write a score where it reads as a chance ("the enemy would have 41 mastery"); (5)
say the exposure figure is the worst case, with the number of enemy activations left; (6) the trigger-order menu
fault above. Re-check with the same seating and the same "aggressive" instruction.

**Normal bot misplays** (for a refinement round; the owner called the S187 game "solid"):
- A lone flank run by a relic carrier with nothing to follow it (the two-round flank role is not built).
- Weak lone attackers into a unit with prevention plus Divine Retribution (Raider, Tarok Beast; in the Workshop
  test game Auric charged Thundersteps on 3 health and died to Retribution). Price the defender's known answer.
- A relic carrier that backs off 12 in or more for three rounds; a wounded Seeker that walks to the corner after a
  kill with the game open; a unit deployed alone in front of the enemy group.
- Primal Totems that only pray, giving free hits and free kills; a Battlemaster that activated and stayed put.
- Normal lost 4-54 in four rounds to a careful player on 2026-12-03.

**Bot judgement from the 2026-12-09 hand-played Nar'Tak and Mad Jonru games** (seed 7, the play console; not
changed, tuning needs the owner):
- Mad Jonru never uses the skills Necrophage gave it (Fervor and Stance, Invigorated and Energy Drain): it moved or
  shifted after the banish, and the Necrophage pick does not weigh whether a gained skill can act this activation.
- Demand Spell: the bot discarded Expropriate (and once Body Harvest) to it after seeing the roll, for +2 damage.
- The bot kept attacking the Tormented Head bearer while Unnerve milled its own deck down to 3 cards.
- The Epitaph Librarian and Mad Jonru shifted instead of acting with AP and targets in reach.
- Lobotomy was only ever seen as a bid card.
- Three bot heuristics read `Movement.validate_charge` without the landing (`H.unit_order`, `PP.s177_strike_raw`,
  `PP.s177_charge_lines`), so they can rate a charge that has no landing point (a husk or Deathshroud Mire blocking
  every landing). Legality is not affected: every door, the bot's enumerator and the agent view pair it with
  `Movement.charge_landing_point` / `charge_door_landing`.

**Play console gaps from the same games** (`scripts/play_console/`):
- `ans()` omits a legal charge (the Scenthound on hybrid_4 with Spotter) while `chg()` refuses an unlisted one, so
  only a raw send could make it.
- The unit line shows printed accuracy, not effective: collector_6's "acc=4" was its Everkeep Reliquary (Accuracy 2).
- The opponent's `deploy_place` is logged twice for one unit (Dead-at-Arms; a third "place Jonru's Collector (plan
  1)" with no deploy line); an opponent attack was logged twice with one result line (Prowler, Jonru game R3).
- The Nar'Tak game left no transcript (only `out/N.txt` and `cmd/N.lua`); a transcript should always be written.
- Replays are not deterministic across processes (Lua string hashing), so a game cannot be re-run to a decision.

**The bot never casts Rebounding Throw** (`Bot.SPELL_EXCLUDED`: "the ally's item returns to hand", a value
call, not a legality one). Since the owner's ruling of 2026-12-06 any ally with an item can throw it (6 inches,
line of sight), so the card is live for every deck with items. Teaching the bot when the throw is worth the item's
return (and its re-play echo) is a tuning change: ask the owner. Source: 2026-12-06.

**Learned policy: parked.** The owner parked it on 2026-11-19 for the connector. No learned variant beat the
built-in bot (see decisions.md, dead ends). Data and code are in the research repo. Pick up only with the owner.

## Engine and table behaviour

- **Rushdown's button gave no Charge buttons until a unit was moved (owner, live, 2026-12-16). Fixed 2026-12-16,
  on the Workshop since 18:13 that day.** The skills panel's door drew the overlays before it raised the menu again, and the charge
  aid (rings and Charge buttons) is on only while the menu is the live decision. It now draws after. Seen live:
  Nar'Tak activated, an enemy in reach, the Rushdown button pressed and nothing moved: one green Charge button
  on that enemy in the same call. The enemy was put in reach by hand for the check (round 1, no enemy was).
- **Seeker picking panel shows the chosen seekers' cards (owner's idea, 2026-12-15). Built 2026-12-16, on the
  Workshop since 16:34 that day.** Red's card is in a wing on the left of the panel and Blue's on the right (the owner's choice:
  design "A2, duel frame"). No outlines; a red and a blue vortex in the background, the card on its vortex's
  centre; the pointer on a card enlarges it. The portraits went from 84 to 76 to keep the panel under a 16:10 screen's width. Seen
  on the PC at 1920 x 1080 only: not seen on the Mac or on a narrower screen, and not seen by a second player
  online.
- **Visual and sound cues for effects and actions (owner's idea, 2026-12-13). Not built.** Damage numbers, small
  animations and sound effects on the table for different effects and actions, like the ones added in the shorts.
  Repeated by the owner on 2026-12-14: a sound and an animation per effect type (channels, swifts, attacks, charges
  and so on).
- **2v2 Clash (owner's idea, 2026-12-14). Not built.** Teams of two in these line-ups: four humans; two humans
  against two bots; one human and one bot against one human and one bot. Today the engine plays 1v1 Clash only.
- **Lessons, after the owner's playtest of 2026-12-16. Built; on the Workshop since 2026-12-16 11:57.** The spoken "Watch this part."
  and "Your turn." are off; a loading bar shows while the table is prepared (decisions.md, same section as the
  banner). Open: the owner has not seen either; the bar was measured on the PC only; chapters 5 to 7 as jump
  targets were not run (their bar uses the same count); whether the "the lesson answers this for you" lines also
  sound odd is the owner's call; a jump to a late chapter still takes about a minute.
- **Lessons: watch or act, and narration (owner's playtest on 2.0, 2026-12-15). Built 2026-12-16; see
  `docs/decisions.md`, "Lessons: the WATCH / YOUR TURN banner and the narration".** Open: nobody has listened to
  the 131 clips in the game (the PC was muted that night), so pacing and pronunciation are unheard; the owner's
  play of the chapters with the banner.
- **Tutorial revamp (owner's request, 2026-12-14). Built 2026-12-15 as "Lessons"; open points below.** Learn to
  play now offers "Lessons (start here)": eight chapters on one scripted game (the table, setup, deploy, an
  activation, charge, cards, end of round, hand-over), with a pointer, an input picture, a step list, Skip step and
  refused wrong clicks. Design and measurements: `docs/decisions.md`, "Lessons: the scripted tutorial".
  Still open:
  - **Voice clips.** Captions only; no narration is recorded (`Lesson.AUDIO_BASE` is empty).
  - **A newcomer has not played it.** Only the builder's own real-mouse run and a self-playing test exist.
  - **Not taught:** line of sight, critical rolls (20 and 1), reinforcing beside your own units, a defeated seeker
    returning to its zone, retaliation when walking out of engagement (said in a caption only).
  - **Pacing** (how long a watched beat stays up) was not judged by a person.
  - The zoom step completes on time, because TTS cannot report the camera.

**Everlasting Heart's defeat: partly looked at live.** Since 2026-12-08 a Heart carrier is defeated by the ordinary
defeat and its card returns to hand there (decisions.md; `spec/s220_everlasting_heart_defeat_spec.lua`). Seen live
on 2026-12-09: a carrier killed by an attack, the defeat line, Echoing, the mastery and the card in its owner's hand.
That scene gave the relic by script without a husk claim, so the relic's way back to the deck and the husk were not
seen (with all four husks on the board no relic returns; `s220` F-D). Still owed: the same kill after a real claim, by
a carrier wearing an item, with a capture of the husk, the item in the discard and the standee in its tray.

**Loading overlay: live check owed.** Built and specced (`lua/loading.lua`, `spec/loading_overlay_spec.lua`);
not yet seen in a live game: that it covers the menu on a fresh load and lifts when the menu is usable, covers the
table from Confirm Seekers until Start the Game, that the bar moves, that clicks on the table and on panels under
it are blocked for both seats, and that TTS's own UI (chat, top bar, hand) stays usable. The tutorial's welcome tip
is under the overlay during the unpack. Source: owner's request, 2026-12-05.

**The move indicator past the limit: live look owed.** Built with specs (`spec/s191_move_preview_beyond_range_spec.lua`):
three colours (decisions.md). Within range green; held past the limit where the drop is still accepted and shortened
(a basic move up to 0.5 in past its SPD, a capped grant at any distance) amber, with `Beyond range: the move will
stop at 6"`; refused red, as before ("Too far" past the clamp tolerance, by the owner's decision). While the route
is still being checked or the search gave up, the hold keeps "Checking route..." / "Long detour: drop to check".
Owed: one live drag of a basic move and of a capped grant (Relentless Surge) past the limit, with a capture of the
amber line and ring.

**Take back a granted move: live look owed.** Built with specs (`spec/s191_granted_move_undo_spec.lua`): after a human
seat's plain granted move (Liastrum Stride and other drained grants, Relentless Surge, Command Beast) the menu's
"Undo Last" puts the unit back and re-opens the same grant; the card or ability stays spent (decisions.md). A granted
move the engine refused offers no take-back. Owed: one live take-back of a Liastrum Stride move, with a capture of
the board and the re-opened prompt. Still final, by choice of scope: granted charges and shifts, Battle Cry's
attack-or-move, the granted AP sub-activation's move (Adrenaline / Unstoppable Rush), Hit and Run (inside an
attack), out-of-turn grants (Arcane Mirroring, spell grants outside the active seat's menu), and Disembody's
end-of-activation move.

**Known limit: a take-back does not re-run activation-start offers.** After taking back Relentless Surge's or
Command Beast's move, activation-start triggers that already ran are not offered again. Example from the S191
review: Relentless Surge moved a unit out of Command Beast range, so the Command Beast offer was skipped; after the
take-back the unit is back in range, but Command Beast is not offered.

**A Channel spell cast in the opponent's activation says why. Fixed 2026-12-16, on the Workshop since 18:13 that day.** Owner,
2026-12-03: the Normal bot cast Consume Carcass during his activation and it read as a rule fault (it was legal, by
the card's Quicken). The cast line now ends "(Quicken: a unit card entered a discard pile this activation)"; the
same for Ravenous Swarm (an ally was defeated) and For Hate's Sake (an opponent played a channel). Read from a
running game with the condition set by script; a real quickened cast by a bot was not waited for.

**Relic display after a claim: drive it with a real claim.** The slot list no longer shrinks while a refill is in
flight (two relics had merged into one unclickable pile in a live game; fixed with a spec, and checked live with
a relic taken off the display by script). Still owed: the same check through a real claim by a unit against a bot,
and through an Everkeep Reliquary trade.

**The push prompt of a unit that also has Pull** (Momentum Weaver) now says the pull is asked after. Owed: one
live look with a real ranged hit.

**The faults from Workshop test game B (2026-12-03) were checked against the code of 2026-12-16** (three read-only
checks with probes in a scratch copy; the game's positions were never recorded, so none is a replay). Gone or by
design, entries removed: deploy and reinforcement points for the wrong base (0 of the offered points refused, for
bases 0.59 and 0.89, single and staged together, round 1 and reinforcement); a move across Hazardous terrain with
no warning (rows walk round the piece or carry the warning, and the damage taken equalled the damage stated);
"now pending: nil for nil"; bid, Ward of Valcaris, Andravon's Protection and Battle Cry rows missing from the
agent's lists; Wild Strike and Relentless Surge rows that do nothing (still listed, each now says so). What is left:

- **The charge search missed some landings. Fixed 2026-12-16, on the Workshop since 20:05 that day.** In 4,000 random placements
  (3,601 valid charges) every open-field charge was offered; with blockers or a wall by the target 72 got no row,
  and a finer grid found a landing for 23 of those. The search now runs a second pass when the first accepts
  nothing (48 directions; contact, half reach, just inside reach; at most 24 points reach the door,
  `Movement.CHARGE_RING_FINE_CAP`). Same probe after: 46 with no row, 3 of them findable by the grid. Bots and the
  click aid read the same search. Not measured: the bot's thinking time in a game (the extra work is at most 24
  door checks per blocked target); husks as blockers; rotated terrain. Not seen live.
- **Reactive and granted charges took the straight-in landing only. Fixed 2026-12-16, on the Workshop since 20:05 that day.**
  Sentinel / Unleash and a granted charge with no destination now read the ordinary charge's set
  (`Movement.charge_door_landing_any`: straight in, else round the side). Cases RC1-RC6 in
  `spec/s172b_frenzied_flank_spec.lua`; `spec/s92_charge_loe_spec.lua` R1 amended (the stop with no line of effect
  is still never offered; a side landing the door accepts now is). Not seen live.
- **Knockback was offered when the push could not move. Fixed 2026-12-16, on the Workshop since 20:05 that day.** With a base or
  an obstacle right behind the target (`Movement.push_room` under 0.05 in) there is no prompt and chat says
  "Knockback: <unit> cannot be pushed (a base or an obstacle is right behind it), so no push is offered."
  (owner: the message must be there). Cases KB1-KB2 in `spec/s205_heavy_spec.lua`. Pull was not changed. Not seen
  live.
- **Open, could not be decided without the game record:** a Cleave row naming a target 7.7 in away (the list is the
  engine's melee targets, possibly served from the per-query cache); a granted-move row "move toward X (31.4 in
  left)" for an enemy 15 in away (the number is the walking distance round blockers, and the row does not say so).

**FAQ features not built** (each needs a design choice first; `docs/reference/faq_july2026_engine_check.md` §1g):
Soul Tethering offered "any time ... in response to any game step"; Shadow Shroud's Ambush when equipped at
staging; Brutal Outburst letting the activation continue after its unit is defeated; Last Wail with Battle Cry or
the picker skills (Teleport, Relocate, Necromancy).

**Headless husk radius.** The match harness falls back to 0.4 in for a husk's base
(`Placement.HUSK_BASE_RADIUS or 0.4` in `scripts/bot_match/`) against a measured 0.59 in. Small; check before
any harness measurement that involves husk claims.

**Built-in bot frame time.** The Normal bot's own decisions still take frames of 1 to 3 s in TTS (worst measured
2.95 s after the path-search speed-up). Only exact speed-ups are wanted (see decisions.md).

## Content

**Fury and Dread: the two new seekers.** The official update of 11 November 2026 added two seeker decks. Nar'Tak is
on the engine's seeker list since 2026-12-08, Mad Jonru since 2026-12-09.
- Nar'Tak Bluebane: deck box `c6c7e7`, CardIDs 18100 to 19700, terrain Astarian Pathways. Units: Knight of the
  Takras, Hunter's Scenthound, Striga Hunter, Helena Bane of the Striga, Anga Pummeler, Anga Ravager, Ka'Raa Eyes
  of Avakra. All 17 cards built and the seeker selectable (stage 15, [dev/nartak_deck_plan.md](dev/nartak_deck_plan.md)).
  Owed, live, by the session owner: start a Clash with Nar'Tak on a seat (the panel row, the unpack: 30 cards in the
  deck, Guise of the Videre and 20 echo, the 16 standees, the five Astarian Pathways tokens). The terrain capture is
  done (2026-12-08, merged with `gen_terrain_fixture.py --keep-existing`; `Game.TERRAIN_STAND_INS` is empty). Then
  the card playtest, Normal bots on the deck, and games against Hard.
- Mad Jonru, Starving Maw: deck box `ec27f7`, CardIDs 18000 to 18031 in the official file, 92800 to 92831 after
  `fix_pack_card_ids.py`; terrain Deathshroud Mire. Units: Jonru's Collector, Abyssal Hybrid, Chimer
  Fleshgrafter, Experiment 2 Alekia, Corpseleech, Preserved Atrocity, Epitaph Librarian. All 17 cards built and the
  seeker selectable (stage 13, [dev/jonru_deck_plan.md](dev/jonru_deck_plan.md)). Done live on 2026-12-09: a Clash started with Mad Jonru from the menu (30 cards, Malwat Cauldron and 20 echo,
  the standees, the five Deathshroud Mire tokens), one whole bot game on the table with no stall, the terrain capture
  (`Game.TERRAIN_STAND_INS` is empty again), each card by hand in set-up scenes, and Normal bots headless. Left: the
  owner's hot-seat game of Nar'Tak against Mad Jonru before any Workshop upload.
- Work: card data for the 64 cards (names and texts are on the card images only), `CARD_ID_MAP` rows, both seekers
  in `SEEKER_LIST` and the selection panel, every new skill and spell (order: equipment, unit skills, legacies,
  spells), bot deck knowledge, and the harness's `seeker_decks.lua`.
- Scoped 2026-12-07 in [dev/new_seeker_decks_scope.md](dev/new_seeker_decks_scope.md): 34 different cards (the
  texts are in the deck builder's data, copied there), 25 skills new to the engine, proposed stages. The
  Reinforcement Packs are not part of the gap: all 28 of their cards are built. Since 2026-12-07 the deck scan names, per seat, the
  cards it has no row for (a player's In'Gor deck with Anga Ravager, Anga Pummeler, Anga-Kith Fangs and Expropriate
  found the gap); the cards stay in the deck and their rules are not applied. Three data differences on older cards are listed there to check against the card faces. Order (owner,
  2026-12-07): the warning first, then Nar'Tak before Mad Jonru. Data is in since 2026-12-07 (34 rows marked
  `unsupported`, 25 skill texts, both bags' CardIDs); next is the Nar'Tak deck's rules (17 cards, 15 new skills).

**Deck rules not built.** The side deck; deck sigil legality (`CARD_DB` holds one faction per card, and Auric is
wrong by RB p26); the precon sigils question (waits on sigil data).

**The importer's instructions sat under the SETUP READY prompt. Fixed 2026-12-16, on the Workshop since 18:13 that day.** With a
seat on "custom deck" the window is now below the prompt, titled "Deck Importer", tall enough for the whole text,
and the DECK IMPORTER button holds its label on one line (owner's choice of layout, from live captures). Seen live
from a clean load at 1920 x 1080. Not seen: a narrower screen; the hand-played modes, which use the same window
for their own tips (it keeps the new size and place once an engine game has shown the importer text).

## Rule questions open for the owner

Standing behaviour is kept on each until answered (see decisions.md for the authority order).
- Brewing Fate / Fortune's Favor say "a player", but only the defender's seat is asked.
- Reaper's Edge ("banished") against an Everlasting Heart carrier ("return it to its owner's hand"): today the
  card returns to hand (standing behaviour, decisions.md).
- Entrap the Mind: free hits by the owner's units on their controlled-away unit, and who scores its defeat.
- Duplicate finding no copy: the "no copy left" line is public. Private instead?
- Confirm the delegated rulings on reaction windows (which attacks open the declared, roll and hit windows; the
  retaliation-provoked free hit is the uncertain half) and Warding Insight's placement being public. Listed in
  `docs/reference/game_rules.md` and `docs/dev/agent_bridge.md`.

### Built on 2026-12-12, not yet on the Workshop

The owner's answers of 2026-12-10 and the player reports of 2026-12-12 are built (decisions.md, the three sections
dated 2026-12-12). Open from that round:
- **Warana and Break the Striga have no Spell Immunity question.** They add damage the way Rites of Might does, and
  Rites of Might now asks an immune defender. Not named in the owner's ruling; ask.
- **Rites of Might's Spell Immunity question is asked late**, when the damage is about to land, so an ignore takes the
  bonus off after Resistance. A redirected attack (Shifting Winds) does not ask the new target.
- **Player reports not reproduced:** Ritual of the Bloodfruit's +1 POW missing on a bot's granted attack (the log
  showed neither the +3 ACC nor the +1 POW on that attack); the relic display not refilled after a claim; Bloodboil
  never offered to the owner (it is offered only when an ally can make a melee attack on the active enemy).
- **Charge aid (player idea):** show the swept band of a charge and name the unit that blocks it. Not built.
- **Connector text:** `scripts/agent_bridge/core.py` still describes `deploy_swap_target` as "choose the unit that
  swaps with it"; reword with the next connector release.
- **The standard deck list the agent reads** is the seat's deck as it stood at the start, so a box deck altered by
  hand before the start is shown as altered.

## Release routine and checks

**macOS fixes (2026-12-05): owed checks.** `fix_stray_zero_scale_object.py` and `fix_table_render_artifacts.py`
(`docs/dev/mod_patches.md`) were measured on a Mac only. Owed: a look on Windows at the table without the hidden
parts (the Kraken Table legs, the centre Board Cabinet's board-mat, inner board and metal), and a live game on the
Mac from the rebuilt release. Not measured: the Board Cabinet's "Drawn" state. Neither patch has a
`ModIntegrity` detector yet, so an unpatched mod does not warn on load; add one per patch if the reconcile runbook
proves easy to forget.

**State of the Workshop item (2026-12-03, second update).** It carries: the relic display fix, the push prompt
that announces the pull, and the engine on by default. Checked on the copy loaded from the Workshop list: fresh
menu shows "Rules engine: ON" with the bot buttons, no missing patch.

**README: make it attractive.** Owner, 2026-12-03: a visually stronger front page (banner, badges, screenshots or a
short clip, clear sections), with the engine trailer linked once it is re-cut and on the channel.

**Engine trailer re-cut** (in the trailer repository; listed here so it is not lost). Owner, 2026-12-03: more
energy, like the bots trailer, with battle music; honest about the limits; opens on a title screen, not on the
bot; shows the item as its own mod in the game's Workshop list and the engine on by default.

**Never exercised on the release:** items and attachments played by a person, a hand-played setup, a game past
round 7, the Tutorial, a full online game to the end (the re-test above).

**Live checks owed from earlier features:** Answer the Call / Dimension Breach / Mind Harvest drags through the
Deck Importer path, with a counter, a declined Catalyst or a reload between drop and resolution, and the marker
fallback; drag-preview hints for routed moves; all of these on two seats online.

**Each official mod update:** follow `docs/dev/workshop_release.md`. The local dev save is still made from an
older official version than the release; rebuild it on the current one when convenient.

**Engine on by default: follow-ups.** Built 2026-12-03 (`EngineMode.DEFAULT_ENABLED`). Owed: the Workshop page
text still describes the switch as off by default (edited on the Steam page by the owner), and one look by a
person who wants the hand-played table (is the switch easy to find and is its OFF state clear).