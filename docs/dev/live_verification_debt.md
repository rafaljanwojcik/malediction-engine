# Live-verification debt — what only a human at the table can settle

**This is the standing list of open questions that a probe, a screenshot and a busted spec
structurally cannot answer.** It exists because almost everything else can now be self-verified:
the bridge drives the same globals the buttons call, `scripts/screenshot_tts.ps1` captures what a
player would see, and the suite runs 5,300 specs. What is left is small, specific, and all of one
kind — **perception, feel, and physical affordance**.

**Written 2026-09-06 (S35)** from a sweep of every doc and code comment carrying "only a human",
"not yet confirmed", "taste", "legibility", "discoverability". Kept here rather than in
`CONTINUE.md`, which is rewritten every session — these items must survive.

## How to use it

Work through items when you are at the table anyway. Each row says **what to do**, **what settles
it**, and **what it costs if it fails**. When you answer one, move it to §7 with a date — that
section exists so a later session does not hand you the same question twice (six items had already
been answered when this file was written, and two docs were still asking).

**None of these blocks Stage 3.** A bot answers a position slot with `{destination = {x,y,z}}` and
never touches a marker; it does not read prompts, notice hand-offs or find toggles. This is a
table-quality backlog, roughly thirty minutes of play plus one mod restart.

---

## 1. Physical — does it work under a hand?

| # | Item | What to do | What settles it |
|---|---|---|---|
| P1 | 🔴 **The free-position target marker has never been touched by a hand.** It is brand new in S35 and every test of it was scripted | Cast **Cataclysmic Blast**, then grab the spawned marker with the mouse and drop it somewhere legal | Is it **grabbable at all** — it spawns at y = 1.0 while the mat top is y = 1.15 and standees sit at 1.1, so its pivot starts *below* the play surface. Then: does it drop where you point, and does it vanish the instant you release? |
| P2 | **The anchored position drag: release, teleport home, then glide out.** On accept the engine snaps the standee home *instantly* (a smooth snap was silently swallowed by TTS — the S34 trap) and the resolver then moves it | Cast **Telekinesis**, or Rush of Salvation at a real attack window, and drag the named standee by hand | Does the snap-back read as a **rejection** — do you flinch and think the drop failed, before the move lands? |
| P4 | **The husk arbitration seat swap has never been seen**, and may be unreachable in a shipped game (it needs a husk dropped on terrain with no authored regions) | Only if you want it closed: force it from the bridge, then drop a husk by hand and answer as the opponent | Does the seat swap read, and does the opponent understand they are being asked to judge someone else's drop? |

## 2. Legibility — can it be read and understood?

The **pixel** half of each of these was measured with a font-metric harness, so none of them
clips. What is open is *comprehension*.

| # | Item | What to do | What settles it |
|---|---|---|---|
| L1 | **The compelled free-position prompt** concatenates three clauses (def text, the renderer's drag instruction, the "cannot be declined" suffix). S35 removed one redundancy after seeing it in a capture | Read the Mind Harvest deploy line once at your normal zoom | Does it read as **one instruction**? And does the def's literal `--` beside the renderer's em-dashes read as a typo? |
| L2 | **The knockback cap note** — "up to 5″ (panel caps at 5″; damage was 9)" | Trigger **Thunderous Devastation** on a big hit and read the line | Does it read as a **UI limitation**, or as a rule you just lost 4″ of push to? |
| L3 | **The amount panel paginates at 6**, and the sixth slot becomes "More >> (1/2)" | Cast **Somber Surrender** on a 7+ HP ally and try to pick 8 | Is "More >>" read as a second page, or as "there are options I can't have"? |

## 3. Discoverability — would a player find it unaided?

You cannot un-know where you put these. That is exactly why they are here.

| # | Item | What to do | What settles it |
|---|---|---|---|
| D1 | **The Reactions ON/OFF toggle** is a 190×36 panel at the far upper-left, reading "Reactions P1:ON P2:ON". A seat with it OFF is *silently never asked* | Without looking at the code, find the control that stops the game asking you about reactions | How long it takes — and whether "P1:/P2:" reads as *the two seats' settings* |
| D3 | **"roll your d20" names no die and paints no button.** The prompt has no affordance at all; the detectors are `onObjectRandomize` and `onObjectDrop`, and the die is identified by tint | Reach the TERRAIN ORDER roll as a fresh player | Is the seat's tinted d20 within reach and obviously the one meant — and does a plain hand-toss (no right-click randomize) advance the prompt? |
| D4 | **"Start the Game" is also the mid-setup RESUME button** | Reload the save halfway through terrain placement and try to carry on without being told what to press | Do you press it, or conclude the game is stuck? |

## 4. Timing and noticeability — a still frame has no duration

| # | Item | What to do | What settles it |
|---|---|---|---|
| N1 | **The opponent-routed compelled prompt** (Mind Harvest) is the first slot where the seat that *must* answer is the seat that wants the cast to fail. It is provably on screen — the open question is attention | Have Mind Harvest cast against you while you are doing something else | Do you notice you are being asked, **before the forfeit fires**? |
| N2 | **The hot-seat hand-off at modern frequency.** It passed once on back-to-back prompts, but reaction windows are far more frequent now | Play three or four rounds of real combat with reactions on for both seats | Do the seat flips stay legible, or blur into prompt-spam — and does the badge still disambiguate two prompts arriving back to back? |
| T2 | **A reaction window on every damage instance** — including terrain ticks and each AoE target | One full combat round with an AoE attack and a Hazardous tick | How many prompts you answer per attack, and whether it stops feeling like a game |

## 5. Procedural — things the scripting API cannot do at all

| # | Item | What to do | What settles it |
|---|---|---|---|
| Pr1 | ⭐ **One fresh from-disk mod load.** Nothing in the TTS scripting API can load a game, so this is the one item literally impossible to automate — and it answers **three** open questions at once | Quit TTS entirely, reopen, load the Workshop mod from the menu | (a) any red **"mod patch missing"** banner in the first seconds; (b) whether `roundTrackerPanel` overlaps the engine HUD; (c) then repeat with a menu-only reload to settle whether the full quit is actually required |
| Pr2 | **The online (`hot_seat == false`) configuration has never run at a real table.** Four panels carry per-seat visibility that only exists in this mode — and S35 added the first seat-gated *physical* door | Needs a second human on a second client: seat both colours, drive one reaction prompt and one bid | (a) does the non-owner's client genuinely not render the prompt; (b) can the opponent read the bid card mid-drag; (c) does the new wrong-seat marker refusal behave for a real second player? |

## 6. Found in code, not in any document — worth knowing before Stage 3

| # | Item | Why it is here |
|---|---|---|
| N4 | 🔴 **A bot opponent will physically yank you into the bot's seat — and show you the bot's hand.** `State._on_pending_decision` calls `Bridge.switch_seat_for_player` unconditionally for every decision carrying a `player_key`. That is correct for hot-seat play between two humans and wrong the moment one seat is a bot | This is an **engine fix Stage 3 must make** (a suppression arm on the bot predicate), not a table question — but you would discover it as one, in the worst way, three rounds into the first bot game |
| H1 | **Five chat lines instruct a human to repair the table by hand** (an orphaned physical relic, a card to return to the deck, …). A bot has no hands | For a long unattended run these accumulate silently. Either close each path or add them to the bot's "the engine wants a human" signal. *S92: the signal exists — every such line raises `State.note_attention` (RP-10 CLOSED, G48), the HUD hint shows it for 10 s and the bot prints one `[Bot] table check` line and plays on; what is owed live is whether a human NOTICES the 10 s hint (`phase_3e.md` §8)* |

## 7. Already answered — do not re-ask

Kept so a later session does not hand you these again. Two documents were still listing the first
two as open when this file was written; both have been struck.

- **Amber keep-out arcs vs assigned-zone arcs** — answered 2026-08-10, twice, with your own wording
  driving the final values. The design changed as a result.
- **Standee facing, claimed-vs-unclaimed models, the reserve grid** — passed 2026-08-10.
- **The six S25→S26 table checks**: terrain drag in large→medium→small order (refusal legible at
  the moment of the drop); husk drags near edges and short terrain (overlay matches where drops are
  refused); and the S30 glance questions.
- **The hot-seat hand-off on back-to-back reaction prompts** — passed once (S28). N2 above asks the
  *frequency* question, which is different.

---

## Cross-references

- `docs/dev/driving_the_game.md` — how to drive everything that *can* be automated, and §7's bot
  delta.
- `docs/architecture/deferred_interactions.md` — the engine-divergence register. Distinct from this
  file: that one records decisions about *behaviour*, this one records questions about *perception*.
