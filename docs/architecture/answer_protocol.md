# The answer protocol — how a seat composes a spell's targets

> **Status: EIGHT slot kinds implemented** — `unit`, `mode`, `item` (S29), `card_name` (**S31**),
> `context` (S33, engine-filled), and (**S34**, 2026-09-05) `position` (drag the anchor unit's
> standee), `roll` (a die rolled mid-walk on the `Combat.roll_die` seam) and `number` (an integer
> from `[min..max]` on the shared panel). S31 also added `candidate_filter`, `answered_by`,
> `mandatory`, a `max_targets` clamp, and `optional` on mode slots.
> **S35 added NO ninth kind.** It added four shared *capabilities* on the kinds that already
> existed — `pk` as the fourth argument to every function-valued slot field, a `peek` card
> **source**, the optional-slot toolkit (`skip` / `skip_value` / `decline_skips`, and
> function-valued `mandatory`), and `reveal_hidden` — plus `free = true`, a **variant flag** on
> `position` rather than a kind of its own ([§2](#2-the-shape), [§6](#6-the-per-card-demand--what-closed-it)).
> **ALL NINE cast doors walk** as of **S32** — see [§5](#5-the-doors-all-nine-walk); **ALL ELEVEN
> emitters reach a seat** as of **S33**; and as of **S34** `SpellsSwift.SUPPRESSED_REACTIONS` is
> **EMPTY** — every reaction-only swift both opens and can collect its answers.
> S32 also added the reaction-window rules ([§9](#9-the-reaction-window-s32)) — a per-seat prompt
> toggle, a liveness test before a swift is offered, and a proactive-cast gate.
>
> **37 defs now carry `target_slots`** (counted in `effects/spells.lua`): `Shatter` and
> `Rites of Healing` (S29), the **13** S31 migrated (§5), and the rest through S32–S35. Every one
> of the S31 13 read *blocked — no picker* entering that session.
> ⚠️ **The seat-castable count is [verification_spells.md](../progress/verification_spells.md)'s to
> keep, not this file's.** Its summary read **38 of 75 working from a seat** entering S31 and is
> being recounted alongside this session; cite that table, do not re-derive one here.
> Stage 3's bot binds against this contract.

## 1. The mismatch this exists to close

The seat could compose exactly **three** answer shapes for a spell:

| Site | Shape | Carries targets? |
|---|---|---|
| card drag (`_handle_action_card_drop`, main.lua) | `{ action = "spell", card_name = … }` | **no field at all** |
| `onSpellTargetClick`, the `max_targets <= 1` arm | `{ target_id = <unit id> }` | one unit id |
| `onSpellTargetClick`, the accumulating arm | `{ targets = { … } }` | N unit ids, **one filter** |
| swift reaction click (`ui.lua`) | `{ card_name = … }` | **no field at all** |

⚠️ **Cited by FUNCTION, not by line.** `main.lua` moves under this table: the three line numbers it
carried until S31 (`:729`, `:1439`, `:1452`) had drifted onto `_handle_deploy_drop` and into
`onUnitTargetClick` — a different handler with the same two answer shapes.

The resolver layer was authored expecting **eight** kinds: unit id, mode string, item name, board
position, card name, player key, terrain guid, die value. That is **one architectural decision, not
N card bugs**.

A resolver never receives `nil` — `Spells.play_spell` normalises `targets = targets or {}` on its
first line. That is why the failure is silent: every `if not targets[1] then return end` guard
returns cleanly, with no Lua error, no chat line and no `[Engine]` print.

🔴 **And the seat is charged either way.** `Spells.play_spell` deducts echo *before* the resolver
runs and moves the card hand→discard in its tail regardless of whether the resolver did anything.
So a filter-less multi-slot spell is **castable but inert: full price, zero effect**.

### The cruellest shape — "charges and lies"

A card that *does* open a picker, takes the player's answer, charges them and delivers nothing,
because the resolver reads slot 1 as something other than a unit id. Two of the three filed here were
real; the third is cleared:

| Card | Echo | `targets[1]` is really | Needs |
|---|---|---|---|
| **Rites of Healing** | 4 | a **mode string** `"single"` / `"multi"` | `mode` ✅ fixed S29 |
| **Trample Through** | 3 | ally, then `targets[2]` = a **destination position** | `position` ✅ fixed S34 — the anchored variant ([§6](#6-the-per-card-demand--what-closed-it)); S35 re-cut both layers onto `Combat.effective_stat` for SPD and gated the trample line on **terrain** alone (units are waived by the card's own words) |
| **Disembody** (swift) | — | reads no targets at all | ✅ nothing owed — `graze_and_move` reads `trigger_context` only, so a bare card click is a complete answer |

`Dilemma of Fate` was the same mode shape at 3 echo (`"heal"` / `"damage"`) and carried no
`target_filter` at all, so it was not even castable. Migrated in S31, with its mode slot routed to
the opponent and **compelled** — [§8](#8-four-rules-rulings-by-the-session-owner-2026-08-16),
ruling 2.

## 2. The shape

An ordered `target_slots` list on the def. `target_filter` / `max_targets` remain the **one-slot
sugar** and are untouched, so none of the 34 spells that already worked change — the same
discipline that let S28 add `resolver_done` as a *fifth* parameter and touch none of 23 resolvers.

```lua
["Shatter"] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "shatter",
    target_filter = "enemies",          -- KEEP: has_target and the Spell Recall listing read it
    target_slots = {
        { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
        { kind = "item", on_slot = 1, exclude_relics = true, optional = true,
          prompt = "Shatter -- destroy which item?" },
    },
},
```

The walk flattens each slot's answer into the positional array the resolver already expects:
`{ enemy_id, item_name }`. A slot may contribute **more than one** entry (Rites' multi mode
contributes up to three allies into `targets[2..4]`).

### Slot fields

| Field | Meaning |
|---|---|
| `kind` | `unit` \| `mode` \| `item` \| `card_name` \| `context` \| `position` \| `roll` \| `number` (implemented). Anything else **aborts** rather than casting. `position` takes `on_slot` (anchor, default previous slot) + `position_filter(dest, answers, per_slot, pk, trigger_context) → ok, reason` (mirror the resolver; refusals re-prompt pre-charge, bounded) — **or `free`, below**. `roll` raises a real `die_roll` (honours `Combat._die_override`; the value also lands in `trigger_context.extra_die_value`, the §9 engine copy). `number` takes `min` (default 1) / `max`, literals or functions of the answers; bounds floored; NaN/±huge refused. |
| `filter` | unit slots only: `enemies` \| `allies` \| `any_unit` \| `owned_allies` — the whole vocabulary. Literal or a function of the answers so far. **No def-level fallback, deliberately** — see R4. |
| `candidate_filter` | unit slots: an arbitrary predicate `(unit_id, answers, per_slot, pk) -> boolean`, for narrowing the four strings cannot express ("an ally other than the caster", "an enemy adjacent to the unit slot 1 named"). **Composes with a def-level one, does not override it** — see R3. A non-function value aborts by name before the scan. |
| `max_targets` | literal, **or a function of the answers so far**. Rites: `answers[1] == "multi" and 3 or 1`. Clamped: anything that is not a number ≥ 1 becomes 1. |
| `options` | mode slots: `{ { value, label }, … }` — `value` is what resolves, `label` decorates. On a **card_name** slot it is the escape hatch and **replaces enumeration outright**: `source` / `source_owner` / `card_filter` are not read when it is present. Literal or a function; a function that **throws** aborts rather than passing as an empty list. Entries whose `value` is nil are dropped — the panel can neither paint nor resolve them. ⚠️ On a card_name slot answered by another seat it must be a **literal** table — see R1. |
| `source` | card_name slots: `deck` \| `hand` \| `discard` \| **`peek`** (S35) — the pile to enumerate, de-duplicated by name. Any other value aborts by name. `peek` is a SOURCE, not a kind: the top `peek_count` of the **caster's own** deck via the pure `Phases._peek_top`. |
| `peek_count` | card_name slots with `source = "peek"`: how many cards of the top to enumerate. Rides `resolve_field`, so it may depend on earlier answers. Faulted, non-number, **NaN** or `< 1` **aborts by name** — each of those would otherwise read to the seat as "the deck is empty". |
| `source_owner` | card_name slots: `caster` (default) \| `opponent`. Validated by name — `"enemy"` is the plausible typo, because the sibling field spells the other seat `opponent`, and it used to silently enumerate the caster's pile. |
| `card_filter` | card_name slots: `(CARD_DB[name], name, answers, per_slot, pk) -> boolean`, run **once per distinct name**. pcall'd — a throw costs that one option, not the prompt. |
| `answered_by` | `opponent` routes this slot's prompt to the OTHER seat (it is a `player_key` swap on the pending decision, nothing more; the walk still owns the continuation). Honoured on `mode`, `item`, `card_name` and a **`free` position** slot (S35 — Mind Harvest's compelled deploy); **aborts on a `unit` slot and on an ANCHORED position slot** — see R2. The anchored refusal is the same ownership argument one kind over: the anchor is some seat's own standee. A free slot's marker is neutral and engine-spawned, so the argument does not apply. |
| `on_slot` | item slots: which earlier slot holds the bearing unit. Defaults to `i - 1`. |
| `exclude_relics` | item slots: the card text says *items*; the resolver would happily destroy a relic. |
| `optional` | an empty candidate list **skips** the slot instead of aborting. Engine-side only — see R5. |
| `mandatory` | the slot a seat may not decline. Paints **no** Decline/Cancel, and a decline *answer* **RE-RAISES the same prompt** instead of aborting the walk. Supported on **every kind that prompts** — the original four, and
`position` (both variants) and `number` since S34. Bounded by the engine's shared consecutive re-prompt cap (`_bounded_reraise`, 3), after which it falls through to the ordinary cancel teardown — except on a slot that is both `mandatory` and `free`, where the give-up **forfeits to the battlefield centre** instead (a compelled seat must not stall its way out of somebody else's cast: Mind Harvest). Orthogonal to `optional`, which governs an *empty candidate list* — see R6. **S35: may be a FUNCTION** of the answers so far (Chaotic Bargain — compelled only on an odd roll); a throw aborts loudly rather than guessing at compulsion. |
| `skip` | **S35, any kind.** A function of the answers so far, consulted BEFORE the kind branch: truthy → the slot is skipped outright, with no prompt and no candidate scan, contributing `skip_value`. Chaotic Bargain's even roll never asks the discard question. A **throw aborts, it does not skip** — skipping on a fault casts one answer short with nothing printed. |
| `skip_value` | **S35.** The single placeholder a SKIPPED slot contributes to the answers array, so every LATER answer keeps its authored index. Absent → a skip contributes nothing (byte for byte the old behaviour), which is only safe on a **trailing** slot. The shipped convention is `""`. |
| `decline_skips` | **S35, `card_name` slots ONLY.** A decline *skips* the slot instead of aborting the walk — the "you MAY" channel. Three shapes are refused **by name** at raise: any other kind; `decline_skips` + `mandatory` (a contradiction); and `decline_skips` **without `skip_value`** — with no placeholder a single-slot def's declined walk reaches the empty-answers guard and annuls the cast free, re-opening the free browse the flag exists to close. An empty candidate window takes the same skip. |
| `reveal_hidden` | **S35, `card_name` slots.** The one named exemption to R1 — see R1 for the three guards and the argument. |
| `free` | **S35, `position` slots.** No anchor unit and no standee: the engine spawns a neutral marker (`MALEDICTION_TARGET_MARKER`, cloned from the deploy-flag template with a `BlockSquare` fallback) and the answering seat drags **that**. A **variant flag, deliberately not a ninth kind** — same decision type, same `ui.lua` arm, same Cancel row, and no new `slot.kind` string for a source scan to miss. `main.lua`'s drop door matches the marker **by NAME, never by guid** (a TTS clone initially reports the SOURCE object's guid) and, when `State.hot_seat` is false, checks the DROPPING seat's colour by `_prompt_owner_ok`'s own three arms. |
| `prompt` | per-slot label. Carried in `context.prompt`, **never** written over `context.card_name`. |
| `faction_filter` / `rank_filter` / `card_type_exclude` | unit slots + defs: **legality** filters, not UI sugar. Precedence is slot first, def as the fallback, so a slot may narrow and can never widen. |

⚠️ **Eleven fields may be a function of the answers so far** — every field the walk passes through
`resolve_field`: `filter`, `max_targets`, `options`, `faction_filter`, `rank_filter`,
`card_type_exclude`, `min` / `max` (S34), and `skip`, `mandatory`, `peek_count` (S35).
**Everything else is read as a bare literal**, so a slot still cannot decide *which pile* or
*which seat* from an earlier answer. And the three ways that goes wrong are not the same: a
function in `source` / `source_owner` **aborts** by name, one in `answered_by` is `~= "opponent"`
and so silently reads as **caster**, and one in `optional`, `decline_skips`, `reveal_hidden` or
`free` is **truthy** and so silently reads as that flag being set. Only the first is loud.

⚠️ **S35 handed every one of those functions a FOURTH argument, `pk`** — the seat whose walk this
is, which is **not** `State.active_player`: a quickened channel or a reaction walk runs at a
non-active seat, so a field function that needs the answerer must take the argument rather than
read the active player. The liveness mirror (`Phases._slot_has_candidates`) passes the same four,
so the scan that decides whether to OFFER a card and the walk that decides what to PAINT cannot
answer the question differently. Arity-safe: Lua ignores extra arguments, and no slot field is
variadic.

### Six rules an author will hit — each one measured in S31

*(R1, R2 and R5 were amended in S35; each amendment is marked in place and none of the six was
withdrawn. R7, the committing slot, was added in S273.)*

**R1. 🔴 A hidden pile is never enumerated to the seat that does not own it.** A card_name slot
paints **one button per distinct card in the pile**, so pointing it at the caster's own deck or
hand and routing the prompt elsewhere hands that seat the decklist. `source_owner` defaults to the
*caster* while `answered_by` routes to the *opponent*, so
`{ kind = "card_name", source = "deck", answered_by = "opponent" }` is exactly that shape — and it
is **refused at raise time**, not filtered, because the panel's whole job is to show the list. The
mirror case is refused too: a caster may not be shown the opponent's `deck` or `hand`.
A **`discard` is public** and is the only source either seat may be shown **by default** — see the
`reveal_hidden` exemption below.
An author who wants a genuinely blind naming supplies `slot.options` — and on a slot answered by
anyone but the caster it must be a **literal** table. An options *function* is refused by name: a
literal cannot read a pile, an arbitrary function can read anything and has the walk's `answers` in
scope, and one that returned `State.players[caster].deck` painted the whole decklist at the
opponent's seat with nothing printed — the blocker above with zero refusal.

🔑 **R1 IS NOT ABSOLUTE ANY MORE — `reveal_hidden` (S35) is a named, argued exemption, and it is
the only one.** Mind Harvest is printed *"Look at an opponent's hand. You may choose a unit from
their hand"*: the reveal **is** the card. A slot may declare `reveal_hidden = true`, and the
refusal above then lets it through **only when all three guards hold**:

1. **HAND-only.** A `deck` source stays refused unconditionally even with the flag set. No printed
   card browses a deck, so a decklist cannot leak through this flag even from a careless def.
2. **CASTER-answered only** (`asker(slot) == pk`). An *opponent-answered* reveal slot stays
   refused — that shape is the caster's own hand routed to the other seat, which is the exact leak
   R1 exists for, wearing the exemption's name.
3. **Publicly announced, exactly once**, before enumeration and before the empty-window check:
   *"Player 2 is looking at Player 1's hand (Mind Harvest)"*. Printing it unconditionally is what
   keeps "announced" from becoming a function of the hidden hand's contents. There is no quiet
   browse.

⚠️ **Two residuals, both filed rather than fixed** ([deferred_interactions.md](deferred_interactions.md)
S-10, S-11, S-12): the guards bind the **declarative `source =` path**, so a caster-answered
`options` *function* can still enumerate a hidden pile — def code is trusted, and `reveal_hidden`
is a *declaration*, not the only door; the liveness mirror has no model of the refusal at all; and
`reveal_hidden` without `decline_skips` is authorable, which would make the browse free. Mind
Harvest pairs them (**looking IS casting**: a decline skips into a full-price cast that takes
nothing), but nothing forces a future def to.

**R2. `answered_by` works on the kinds whose answer is not somebody's own geometry.** `mode`,
`item`, `card_name` and — since S35 — a **`free` position** slot raise through the walk's
file-local `asker(slot)`; a `unit` slot and an **anchored** position slot **abort** with a named
reason. It is not an
oversight: `Phases._prompt_spell_target` spends one key twice — `_get_valid_spell_targets` reads
`allies`/`enemies` *relative* to it — so handing it the opponent's key would also invert which units
are legal. Splitting the two is a signature change on a function with EIGHT call sites (six before S31 added doors 7 and 8), and no shipped def
needs it — Dilemma of Fate routes its MODE slot and deliberately leaves its unit slot alone (the
opponent names the effect; the caster names the units).
**The anchored position slot aborts for the same family of reason, one kind over**: the answer is
supplied by dragging *some seat's own standee*, and that geometry belongs to the seat that named
the unit. **S35 relaxed the refusal for `free = true` and only for it** — the marker there is
neutral and engine-spawned, so the ownership argument has nothing to bite on, and Mind Harvest's
printed *"your opponent must deploy it"* needs exactly that shape (`free` + `answered_by` +
`mandatory`; the decision's `player_key` is `asker(slot)`, so every ownership gate in `ui.lua`
follows the routing, and `main.lua`'s marker drop door enforces the same routing physically).
Before all this the field was honoured by two kinds and silently dropped by the other two: the
prompt appeared at the caster's seat and `_prompt_owner_ok` then rejected the opponent's clicks —
the authored rule inverted, with nothing printed.

🔴 **S32 added a SECOND refusal on the same field, at a different layer: a REACTION slot.** Cast door
9 walks a swift's slots on behalf of a *responder*, and refuses `answered_by` on any of them by name
before raising anything. The reason is not R2's — nothing is computed relative to the asking seat
there — it is that the field has no referent: "opponent" is defined relative to the CASTER, the
responder's choice is private, and the actor whose action is being interrupted has no standing to
answer it.

**R3. `candidate_filter` COMPOSES; it is the one field in that block that does.** The three legality
strings substitute (slot `or` def); two arbitrary predicates are conjuncts, so substituting would let
a slot **widen past its def** — measured: a def predicate rejecting `u1` plus a permissive slot
predicate offered `u1`. Both conjuncts are called with the same four arguments, and
`_get_valid_spell_targets` calls a bare def-level predicate with that shape too (the two
walk-dependent arguments are nil there), so a predicate promoted from slot to def keeps working.
⚠️ **It is called at least twice per candidate per slot** — the walk scans once to tell an empty
list from a faulted one, and `_prompt_spell_target` scans again to decide what to paint. **A
predicate must be PURE.** Anything that counts, spends or mutates in there does it twice.

**R4. `filter` has no `or def.target_filter` tail, and that asymmetry is load-bearing.** A slot
filter that **resolves to nil** is how an optional slot skips itself —
`_get_valid_spell_targets` returns `{}` on a nil filter, which is the empty candidate list the
`optional` arm reads. A shipped def depends on it: Call to Arms' second slot is
`filter = function(answers) … "allies" or nil end` with `optional = true`, so the "hand" mode skips
the equip slot rather than aborting the cast. A
def-level fallback would break that silently the day the def gained a def-level `target_filter`.
A slot that is NOT `optional` and has a nil filter aborts with its own message, so the authoring
mistake stays distinguishable from "a real filter matched nothing".

**R5. `optional` is an ENGINE-side skip, never a player-facing one.** It fires only when the
engine's own candidate/option list computes cleanly and comes out empty — never when it throws
(that aborts), and never on the player's say-so. **There is no "None" button on any of the four
kinds:** the three card-pick types register a single `decline` HUD button that cancels the *whole
walk*, and the multi-target picker's Done button is a no-op at zero picks. A programmatic driver
*can* skip an `optional` **unit** slot by submitting `{ targets = {} }`, and cannot skip the other
three at all — any answer that is not one of the offered `value`s takes the cancel branch.
**That asymmetry is a Stage 3 bot concern**, not a UI gap: it is the one place where the bot's
reachable answer set differs from a human's by kind.

⚠️ **S35 added the player-facing skip R5 says does not exist — `decline_skips`, on `card_name`
slots only.** It does not weaken R5: `optional` is still engine-side, and the Cancel button on a
`decline_skips` slot is not a "None" button bolted onto the picker but the *existing* cancel row
re-read as an answer for that one slot. The pair is what makes it safe — a skip must contribute
its `skip_value`, so the walk's answer arity is unchanged and the resolver reads a placeholder
(`""`) rather than a hole. Separately, `slot.skip` skips a slot with no seat involved at all: it is
the def's own condition on the answers so far, evaluated before any prompt is raised.

**R6. `mandatory` compels an ANSWER — never a question nobody can answer.** Two rulings produced it
([§8](#8-four-rules-rulings-by-the-session-owner-2026-08-16): Dilemma of Fate's opponent may not
decline; Barter is past its point of no return once the item is picked). The decline button is not
painted and a decline answer re-raises, bounded at three consecutive rejections by the same counter
the unrecognised-answer path uses. **Two things are what make that safe, and both are load-bearing:**

* an **empty candidate/option list still aborts (or, with `optional`, skips) BEFORE the prompt is
  raised** — on all four kinds — so a compelled slot always has at least one legal answer. Barter on
  a board with no qualifying ally aborts with "No valid targets for Barter" and charges nothing;
* **a raise whose buttons did not paint drops the compulsion.** For the three list kinds
  `_show_pick_prompt` repaints its Cancel when the panel returns false; for a unit slot
  `Phases._prompt_spell_target` reads the COUNT `Bridge.show_spell_target_buttons` returns and clears
  `compelled` at zero. 🔴 That second half is **a measured freeze, found and fixed in S31's
  consolidation verifier**: the paint call was already pcall'd, but it *skips* a unit whose GUID
  resolves to no live object silently and without throwing — so a scan that painted NOTHING still
  returned ok, and a suppressed Cancel over zero buttons is a prompt with no live control at all. A
  truthy pcall is not evidence that a picker is answerable.

A decline on a compelled slot asked BEFORE the payment costs the caster nothing while it is being
re-asked: the walk does no engine work until the last slot resolves (contract 1, §3), so even the
bounded give-up unwinds before `Spells.play_spell` — card back to hand, echo untouched. A compelled
slot asked AFTER the payment (a committing slot, R7) is different: the cast is paid, so it cannot
unwind. A list slot (mode, item, card_name, number) the **other seat** answers takes its **first
printed option** when its answer never comes — declines until the bounded give-up, a junk answer, a
prompt that cannot render — and the chat and the game log say "<seat> did not choose for <card>, so
the first option was taken by default: <option>" (S273 fix round; developer's ruling under
delegation, in docs/decisions.md). It is the option the built-in bot answers first. Any other abort
after the payment (the caster's own slot, nothing to pick, a fault) ends the cast with the answers it
has, and the card and the echo are spent. Mind Harvest's opponent-answered deploy point keeps its own
forfeit to the default point.

**R7. A slot that asks the other seat or reveals a hidden pile is asked after the payment (S273).**
Rules 7.3: "1. Declare spell and spend echo. 2. Declare targets for the first sentence." A slot with
`answered_by = "opponent"` (Dilemma of Fate's mode) or `reveal_hidden = true` (Mind Harvest's look at
the opponent's hand) gives the caster information, and asked before the payment it could be walked
away from for free — the next prompt's Cancel, or a Soul Sacrifice decline with too little echo
(Griza run 4, b4p s17). `Phases.slot_commits_cast` names those slots. The walk stops in front of the
first one and hands its door the answers so far, as if it had finished; the door checks and pays as
it always does; the cast's paid stage — `_cast_after_payment` for every door that ends in
`Spells.play_spell`, the `spell_recall` resolver for Spell Recall — calls
`Phases.resume_deferred_walk`, which asks the rest **committed**: every prompt is compelled (save a
`decline_skips` slot, whose decline is a printed choice), the answers are appended to the same targets
table, and an abort resolves the cast with what it has (an opponent-answered list slot takes its first
option instead, see above). Order for Dilemma of Fate since S276 (owner rulings of 2026-12-21): the
payment (Catalyst, Soul Sacrifice), `on_spell_played` (at payment, as for every cast: the cast line
names no unit yet), the spell-played reactions, the counter window, and only then -- not cancelled --
the opponent's choice and the caster's target. A countered cast asks nobody (its record is dropped).
A fully pre-answered cast (`opts.fixed`, a composed targets array) asks nobody and is unchanged; a
replay passes `no_defer`.

**S276 widened the scope** (owner, 2026-12-21, "pay first everywhere"): a look at the caster's **own**
deck top (a `peek` source: Hunter's Sense, Choice of Brutality; a slot declaring `looks_at_deck`:
Rewrite Destiny) and a **die roll** (a `roll` slot: Chaotic Bargain, Fortune's Favor) commit the cast
too. A look at an empty deck is not held (nothing to show; refused unpaid as before). The reactive
swift door resumes a held roll or deck look (Fortune's Favor) and still refuses a `reveal_hidden` or
routed slot before the echo.

**Which paid stages resume, and what the others do.** `_cast_after_payment` (every door ending in a
channel's `Spells.play_spell`), `_proactive_swift_after_payment` (a swift resolver's paid stage,
whichever door reached it — the hand, the proactive window, Echo of Sarstan) and the `spell_recall`
resolver resume, and since S276 the reactive swift door (`_play_reactive_swift`) resumes a held roll or
deck look (Fortune's Favor). A skill's `def.slots` walk cannot; it passes `no_resume = true`, and a
committing slot there aborts the walk through the door's `on_cancel` before anything is spent, with no
record kept; the reactive door passes a `no_resume` predicate that still refuses a `reveal_hidden` or
routed slot the same way. Records are keyed by the cast's answers table (S276 fix round), so several
held casts of one seat coexist (a paid one waits on its counter window). An UNPAID held cast blocks a
second deferral by its seat while its door is still dispatching or a prompt other than the action menu
is up (its payment may take several prompts: a reducer offer, then Soul Sacrifice); that deferral is
refused, nothing spent and the pending prompt left alone. A refused cast forgets its record
(`Phases.drop_deferred_walk`: `Spells.play_spell`'s refusals, the swift wrapper's, Liastrum
Transmuter's own, the doors' cancels and payment failures); a door that returns with its record neither
paid nor waiting on a prompt has it dropped by the walk, and the seat's next deferral purges any unpaid
record of the seat that is not live.

## 3. Contracts the walk obeys — each of these cost something to learn

1. **Collect every answer, commit once.** Between slots the decision slot is empty
   (`State.resolve_decision` nils it *before* invoking the callback — that is what makes the chain
   legal at all). But anything that raises a decision **mid-walk** plain-clobbers the next slot
   with no callback, no `on_refused` and nothing printed. So the walk does **no engine work** until
   the last slot resolves — or until it stops in front of a committing slot (R7), which is its last
   slot before the payment.
2. **Compute each slot's candidates in the walk, before delegating.** `_prompt_spell_target` pcalls
   the target scan and coerces a throw to `{}` — the same branch as a legitimately empty list. A
   transient fault is indistinguishable from "no valid targets" unless the caller looked first.
3. **Own the refusal.** Each slot's `on_refused` calls the walk's own `abort`. Threading a caller
   value was dead — the sole caller passes no opts — and a refused render at slot 2 stranded a
   walk the player had already half-answered.
4. **One-shot the terminal across slots.** `_resolved` / `_refused` are per-decision-life; the
   chain-level guard (`settled`) is the walk's own.
5. **Never hand an empty array to the default `on_targets`.** `_action_spell` tests `target_slots`
   *before* `target_filter`, so an empty array re-enters the walk **synchronously** — a stack
   overflow, not a re-prompt.
6. **An empty pick on a slot that is not `optional` is a cancellation**, not an answer. An empty
   table is truthy in Lua; without this, `{ targets = {} }` cast a half-composed spell at full price.
   Not reachable by a human click — reachable by any programmatic driver, i.e. **the bot**. On a
   `mandatory` unit slot the same empty array is a DECLINE and re-raises instead (R6).
7. **Fresh context per slot.** `main.lua` mutates `context.selected` in place, so a reused table
   inherits the previous slot's accumulation.

## 4. The UI half — no second picker

- **unit** slots reuse `action_select_spell_target` verbatim via `Phases._prompt_spell_target`. Free.
- **mode**, **item** and **card_name** slots get one decision type each, all three raised through
  `Phases._prompt_spell_slot_choice` and rendered by the existing **paginating** card-pick panel —
  never the 6-slot discard picker, since a deck is 30 cards and a truncated legal choice is a
  correctness bug (G4). The click plumbing (`onSwiftReactionBtnNClick` → `CARD_PICK_TYPES` →
  `{ card_name = value }`) needs **no `main.lua` edit**.

🔴 A new decision type must enter **four** registries or it is silently lost:

1. `UI_Decision.show`'s `if/elseif` chain — otherwise the prompt is **refused and lost**, not hung.
2. `DECISION_BTN_CHOICES` — without a row **both** HUD buttons are dead, leaving a panel with no
   exit. (A dead button has shipped twice in this project.)
3. `CARD_PICK_TYPES` — automatic via `opts.decision_type`, *if the panel actually rendered*.
4. `main.lua` click handlers, **only** if the type wants unit clicks.

⚠️ A new type **cannot** reuse `Bridge.show_spell_target_buttons`: those buttons hard-wire
`click_function = "onSpellTargetClick"`, which gates on both `State.current_phase == "action"` and
`d.type == "action_select_spell_target"`.

⚠️ The answer envelope key from the card-pick panel is hardcoded `card_name` whatever the semantic.
That is a naming wart, not a constraint — unit ids and opaque keys already travel in it.

**Verified live 2026-08-17 (Convoke, a `deck` / `caster` card_name slot):** the picker offered
exactly the basic units, **de-duplicated** — the deck held two Arcane Sentinels and painted one
button — with elites and spell cards excluded by `card_filter`. Answered through the real
`onSwiftReactionBtn1Click` global: echo 20 → 18 charged once, deck 5 → 4, the named card to hand,
Convoke discarded, seat handed back.

## 5. The doors: all nine walk

`target_slots` was honoured by exactly ONE door when S29 shipped it. A door that does not walk gates
on `def.target_filter` alone, so a spell reached through it silently drops every slot after the
first — **one card obeying two different rules depending on the door it came through.** S30 closed
five, S31 closed the two nested ones, **S32 closed the ninth.** S79 added a tenth that walks from birth.

| # | Door | Site | Walks |
|---|---|---|---|
| 1 | normal cast | `Phases._action_spell` | ✅ S29 |
| 2 | Spell Recall | `Phases._prompt_recall_spell_target` | ✅ S30 |
| 3 | Runefold Acquisition | the pick callback in `phases.lua` | ✅ S30 |
| 4 | Liastrum Transmuter | `effects/legacies.lua` | ✅ S30 |
| 5 | Chaotic Impulse | `effects/legacies.lua` | ✅ S30 |
| 6 | Echo of Sarstan | `effects/spells_swift.lua` | ✅ S30 |
| 7 | Spell Plunder — the nested cast | `_resolvers["spell_plunder"]`, `effects/spells.lua` | ✅ **S31** |
| 8 | Rippling Potential — the nested cast | `_resolvers["rippling_potential"]`, `effects/spells.lua` | ✅ **S31** |
| 9 | the reactive-swift window | `SpellsSwift.check_timing_window`'s answer callback, ABOVE `_play_reactive_swift`, `effects/spells_swift.lua` | ✅ **S32** |
| 10 | the opponent's quiet-point window (R-28) | `_proactive_window_cast`, `effects/spells_swift.lua` (`Phases._walk_target_slots` / `_prompt_spell_target` at the CASTER's seat, then `Spells.play_spell`) | ✅ **S79** (G45) |

### ✅ The ELEVEN EMITTERS — all of them reach a seat (S33)

🔴 **A door and an emitter are two different gates, and S32 learned that the hard way.** Door 9
walking changed nothing a player could see, because `check_timing_window`'s §52 guard
short-circuits any caller that passes no continuation:

```lua
if on_done == nil and not State._decision_auto_resolver then
    deliver({ responded = false }); return sync_result
end
```

Every spec installs that hook, so eight windows resolved **in tests and nowhere else**. S33
converted them. Each conversion is a latch plus a named tail closure, dual-armed on the caller's own
async flag, and **bare callers keep the EXACT two-argument call** — not a third argument that happens
to be nil, which `select("#", ...)` can tell apart and a spec pins for both arms.

| Window | Emitter | Reaches a seat |
|---|---|---|
| `spell_play` | `effects/spells.lua`, `effects/spells_swift.lua` | ✅ pre-S28 |
| `damage_about_to_be_dealt` | `Combat.apply_damage` | ✅ S28 |
| `enemy_defeated` | `Combat.process_defeat` | ✅ S32 |
| `attack_declared` | `Actions.perform_attack` | ✅ **S33** |
| `after_attack_roll` | `Actions.perform_attack` | ✅ **S33** |
| `hit_scored` | `Actions.perform_attack` | ✅ **S33** |
| `action_resolved` | `Actions.perform_attack` (honest `ap_cost` since S57), `Phases._action_move`'s tail (paid moves) and `Phases._action_skill`'s callback (1-AP skills) — three emitters since **S57** / CA-39 | ✅ **S33** (attack), **S57** (move, skill) |
| `first_activator_declared` | `Actions.begin_activation` | ✅ **S33** |
| `enemy_activation_start` | `Actions.begin_activation` | ✅ **S33** |
| `action_phase_any` | `Actions.begin_activation` | ✅ **S33** — *S79 (R28-h): no card names it any more (Endless Rage is proactive), so it never prompts; the emitter is kept* |
| `ally_lethal_damage` | `Combat.apply_damage` | ✅ **S33** |

Three of them were not copies, and the reasons generalise:

* **`begin_activation`'s three** — that function RETURNS SYNCHRONOUSLY and its caller reads the
  return inline (a seize comes back as `{valid=false, seized=true}`). It is dual-armed on `on_done`
  so every existing caller keeps the synchronous shape. `enemy_activation_start` and
  `action_phase_any` are **sequential, not parallel**: one decision slot, so window 1's continuation
  opens window 2.
* **`ally_lethal_damage`** — it fired three lines AFTER `cur.health` was written, so converting it
  meant MOVING THE FIRE onto the prediction (`pre_damage_health - amount <= 0`). That is what lets
  Price of Devotion "prevent the damage that would be dealt" rather than simulate prevention by
  restoring health afterwards.
* **the ordering against `on_activation_start`** — the two activation-start windows fire BEFORE that
  event. Handlers on it raise their own prompts (Relentless Surge, Everkeep), and with the windows
  after, the reaction painted over the legacy prompt and the legacy prompt's chain-back painted over
  the reaction. **Both were lost.** Measured live.

⚠️ **CONVERTING AN EMITTER IS NEW CODE.** Every conversion moves reads across a player decision, and
a value read on the far side of one can have changed. S33 shipped four nil-dereferences and one
stale snapshot this way, all caught by review or by driving the game; and it turned seven inert cards
into cards that charge for nothing. Budget for that, and see §9's register.

**What doors 2–6 were:** a *recalled* Shatter dealt its 2 damage and silently kept the item. Shatter
is `rank = "basic"`, so it is listed by both Spell Recall and Runefold.

**Verified live 2026-08-16** through the real chain (activate -> skill -> discard picker -> target):
a recalled Shatter raised `action_select_spell_slot_item` reading *"Shatter -- destroy which item?
on Thundersteps (1)"*, and answering it took Thundersteps 20 -> 18, emptied its attachments, sent
Scout's Boots to **player2's** discard and banished Shatter from player1's.

### What S30 also had to fix to make that true

* **`opts.on_refused` was documented but never read.** `abort()` consulted `opts.on_cancel` only,
  and every slot passed `on_refused = function() abort(nil) end`. Harmless while the sole caller
  passed no opts — but the five doors have on_cancel and on_refused teardowns that genuinely
  DIFFER (Chaotic Impulse's on_cancel puts the revealed card back on the deck and discards it; its
  on_refused merely finishes), so routing a refusal into on_cancel would run the wrong teardown.
  There is now an `abort_refused()` that prefers `opts.on_refused` and otherwise falls through to
  the previous behaviour byte for byte.
* **Def-level legality filters were dropped on the walk path.** The per-slot `synth` carried only
  `slot.faction_filter` / `slot.rank_filter` / `slot.card_type_exclude`, while
  `_get_valid_spell_targets` reads them off the DEF. A def declaring one at def level therefore kept
  it on the sugar path and lost it on the walk — the same "one card, two rules" shape one level
  down. Precedence is now **slot first, def as the fallback**. No shipped def hits it yet; this is a
  fence, not a repair.
* **The Runefold door had no `on_refused` at all** on its `_prompt_spell_target` call, and the
  **Spell Recall door's sugar branch** had none either, plus two bare TTS calls before
  `set_pending_decision`. Both are freezes, measured on the real chain.

🔴 **Still do not "fix" a door by deleting `target_filter` from a migrated def.** Removing it flips
`has_target` false, which is what the Spell Recall and Runefold listings read. `has_target` now
counts `target_slots` too, so a slots-only def *is* listed correctly — the trap is narrower than it
was, not gone. Every shipped def still keeps its `target_filter`, and until a slots-only def has
actually been driven from every door, keeping it is the cheap side of the bet.

⚠️ The function that computes `has_target` is the **file-local** `_valid_discard_spells` in
`phases.lua`, not `Phases._valid_discard_spells`. It is unreachable from a spec; fence it through
its caller `Phases._prompt_skill_discard_spell`, which publishes the result as
`State.pending_decision.context.valid_spells`.

### ✅ Doors 7 and 8 — the nested cast walks the INNER card's slots (S31)

S30 booked these as "armed, not closed": both nest `Spells.play_spell(player_key, <inner card>,
spell_targets, …)` and consulted neither `target_slots` nor `target_filter`, and both were inert only
because their own defs declared no target shape. S31 gave both defs a `card_name` slot **and** routed
both resolvers in the same change — the rule S30 wrote here was "migrate those two defs and route
those two resolvers in the same change, or not at all". Each now:

* **short-circuits on a scripted slice.** `targets[2..]` supplied by a driver, a spec, or Spell
  Recall is the nested cast's positional array and is passed through untouched. Only an EMPTY slice —
  which is what a seat's own walk produces, since both wrappers' `target_slots` stop at the card
  name — reaches a picker;
* routes that empty case through `Phases._walk_target_slots` when the inner def carries
  `target_slots`, through `Phases._prompt_spell_target` when it carries only `target_filter`, and
  casts at `{}` when it declares neither (Death's Call reads no targets at all);
* supplies **its own `on_cancel` and `on_refused`** rather than taking the walk's defaults. The
  wrapper is DRAGGED, so `Bridge.capture_spell_drop` is armed for it while the inner picker is open,
  and the walk's default abort calls `Bridge.release_spell_drop()` — which would fly the outer card
  home mid-resolution while the outer cast still logically discards it: the stranded-card bug with
  the sign flipped.

**Verified live 2026-08-17 (door 7):** the picker offered only the opponent's basic/elite spells;
naming `Shatter` walked the inner card's slot 1 (*"Shatter -- choose an enemy"*) **and** slot 2
(*"Shatter -- destroy which item?"*). Resolved: target 8 → 6 HP, attachments emptied, Scout's Boots
to **its owner's** discard, Shatter banished, 3 echo charged with the inner cast free.

### ✅ Door 9 — the reactive-swift window (S32)

**Where the walk goes, and why not one function lower.** `_play_reactive_swift` deducts the echo in
its first few statements, so a picker raised from inside it charges the responder before they have
answered and a cancelled pick costs 2–4 echo for nothing. The walk therefore sits in
`SpellsSwift.check_timing_window`'s answer callback, **between naming the swift and entering
`_play_reactive_swift`** — which is what keeps contract 1 ([§3](#3-contracts-the-walk-obeys--each-of-these-cost-something-to-learn))
true at this door too: nothing is spent and no card moves until the last slot resolves.

The routing is the door-7 template, verbatim:

1. **`_default_reaction_targets(window_type, context, def) → targets, arm`** — the two hardcoded
   synthesis cases, extracted into one **pure** helper, and it runs FIRST:
   * `arm = "damage_ward"` — a `damage_about_to_be_dealt` window, a live `context.target_id`, and a
     def whose `target_filter == "allies"` → `{ context.target_id }`. A **default**: a scripted
     answer beats it;
   * `arm = "counter"` — a `spell_play` window and a `counter_spell` / `reversion` effect →
     `{ context.card_name, context.player_key }`. An **override**: it beats a scripted answer, which
     is what this window has always done and what a counter-spell means — the cancelled card and its
     owner are facts of the trigger, not a choice;
   * otherwise `{}, nil`.
2. **a scripted slice short-circuits** — `choice.targets` from a bot, a replay driver or a spec
   passes through untouched. Only the genuinely empty case reaches a picker.
3. `def.target_slots` → `Phases._walk_target_slots(responder, …)`;
   `def.target_filter` alone → `Phases._prompt_spell_target(responder, …)`;
   neither → cast at `{}`, exactly as before.

🔴 **THE HELPER IS ONE PREDICATE WITH TWO CALLERS, and that is the design rather than a tidy-up.**
The availability scan ([§9](#9-the-reaction-window-s32)) calls the SAME function to decide whether a
swift is worth offering. A scan that asked a different question from the callback would offer a card
and then have nothing to do with it — the Barter rule ([§8](#8-four-rules-rulings-by-the-session-owner-2026-08-16) ruling 1)
one level down. The trap is specific and it bites: the four wards declare `target_filter = "allies"`
and then take their target from `context.target_id`, so a scan that evaluated the FILTER would stop
offering them.

🔴 **The walk is given its OWN `on_cancel` and `on_refused`, both delivering `{ responded = false }`.**
The walk's defaults call `Bridge.release_spell_drop()` and `Phases._prompt_action()`, and both are
wrong here: the responder never dragged anything (a reaction is answered off a HUD panel, so the only
captured drop belongs to the INTERRUPTED player's cast, and flying it home mid-resolution is the
stranded-card bug with the sign flipped), and the responder is not the active player, so re-raising
the action menu would paint it at the wrong seat. Cancel therefore declines the whole window: card in
hand, echo untouched, interrupted action resumes exactly as on a Pass.

🔴 **`answered_by` is refused on a reaction slot, by name** — the same shape R2 refuses on a unit
slot, for a different reason. The "opponent" a slot can be routed to is defined relative to the
CASTER; at this door the caster is a *responder* whose whole choice is private, the actor whose
action is being interrupted is not the person that field means, and there is no second seat with
standing to answer.

⚠️ **A NOTE, NOT A DEFECT, and it constrains any FUTURE window.**
`Phases._prompt_spell_target` paints its answer buttons on real standees and they resolve through
`onSpellTargetClick`, which gates on `State.current_phase == "action"` (`main.lua`). Every window in
the emitter table below fires during the action phase, so no unit slot is unreachable today — but a
window opened outside it (an end-phase or upkeep reaction) would need that gate widened before a unit
slot behind it could be answered at all.

**The remaining gate is the EMITTERS, not the door.** Routing the walk changed nothing a player could
see until an emitter actually opened. ⚠️ **SUPERSEDED — this table is the S32 snapshot, kept for the
record: every 🔴 row below was converted in S33** (see *The ELEVEN EMITTERS* in §5 above, which is
the live table). At the time, only three windows reached a seat:

| Window | Emitter | Reaches a seat | Cards |
|---|---|---|---|
| `damage_about_to_be_dealt` | `combat.lua`, `Combat.apply_damage` (`async_ok` arm) | ✅ S28 | Ward of Valcaris, Shield of Andravos, Diehard, Resonant Guard, Retribution, Echo of Sarstan |
| `spell_play` | `effects/spells.lua` + the nested one in `_play_reactive_swift` | ✅ | Neutralizing Ward, Runefold Ward, Reversion |
| `enemy_defeated` | `combat.lua`, `Combat.process_defeat` (`async_ok` arm) | ✅ **S32** | **Back for More** |
| `attack_declared` | `actions.lua` | 🔴 bare | Shifting Winds, Rush of Salvation |
| `after_attack_roll` | `actions.lua` | 🔴 bare | Brewing Fate, Fortune's Favor |
| `hit_scored` | `actions.lua` | 🔴 bare | Disembody |
| `action_resolved` | `actions.lua` | 🔴 bare | Arcane Mirroring |
| `enemy_activation_start` | `actions.lua` | 🔴 bare | Curse of Lethargy, Dreadheart's Presence |
| `action_phase_any` | `actions.lua` | 🔴 bare | Endless Rage (*S79: no longer — a proactive swift, R28-h*) |
| `first_activator_declared` | `actions.lua` | 🔴 bare | Seize the Initiative, Landshift (S78: two passes, both seats) |
| `ally_lethal_damage` | `combat.lua` | 🔴 bare | Price of Devotion |

A **bare** emitter is a two-argument call, and `check_timing_window`'s §52 guard short-circuits any
caller that passes no continuation — so the window resolves in specs (which install
`State._decision_auto_resolver`) and **nowhere else**. Converting one is the dual-armed shape
`combat.lua` uses twice now: a continuation when the caller passed `on_complete`, the **exact**
two-argument call otherwise, because `select("#", ...)` can tell a missing third argument from a nil
one and a spec pins it. The eight that remain are S33.

⚠️ **Four cards were overstated in the verification tracker on the strength of "their resolver reads
no targets".** True, and irrelevant: Curse of Lethargy, Dreadheart's Presence, Seize the Initiative
and Disembody sit behind bare emitters, so their windows never open at a table. Re-verdicted in
`../progress/verification_spells.md`.

## 6. The per-card demand — what closed it

**Counted 2026-08-16 (S31) off `verification_spells.md`'s per-slot column; DISCHARGED across S32,
S34 and S35.** This section is now mostly a record of *how* each row closed, because two of them
closed **without a new slot kind** and a later session that reads only the demand column would
build the kind anyway.

| Kind | Demand | What closed it |
|---|---|---|
| `card_name` | **16 defs / 20 slots** | ✅ **discharged.** **19 card_name slots across 16 defs** ship today (`kind = "card_name"`, `effects/spells.lua`): 6 defs / 8 slots S31 (Convoke, Death Undone, Decree of Valcaris, Barter, Spell Plunder, Rippling Potential ×3), Back for More S32, and **nine defs in S35** — Hunter's Sense, Choice of Brutality, Consume Carcass, Nature's Wrath, Answer the Call, Chaotic Bargain, Deadly Bargain ×2 (Stage C) plus Dimension Breach and Mind Harvest (Stage D). Two shapes in the demand column closed as something other than a card_name slot and should not be hunted for: Rebounding Throw's unequip name is an `item` slot with `on_slot`, and Barter's swap-out was **deleted** by ruling 1 |
| `position` | **7** *(S92 recount: **8** — Landshift's husk destination, `spells_swift.lua`, S78, is the eighth; reaction-only like Rush of Salvation)* | ✅ **all seven ship, on two variants** *(eight since S78 — Landshift[2] is a FREE slot whose `position_filter` is `SpellsSwift.landshift_destination_ok`, within 6" of the husk slot 1 named)*. **ANCHORED** (S34 Stage H — drag the standee of the unit an earlier slot named; `position_filter` mirrors the resolver, so a bad drop re-prompts pre-charge): Rush of Salvation[2], Telekinesis[2], Trample Through[2], and **Answer the Call[3]** (`on_slot = 2` — the engaged ally, with a RIM-TO-RIM ≤ `Config.REINFORCEMENT_RANGE` + no-overlap filter mirrored resolver-side — S58 / CA-21; it was centre-distance until then). **FREE** (`free = true`, S35 Stage D — a neutral engine-spawned marker, a variant flag and not a ninth kind): Cataclysmic Blast[1], Dimension Breach[2], Mind Harvest[2] |
| `die_value` | 3 | ✅ **the `roll` kind shipped S34 Stage G** on the `Combat.roll_die` seam (whose renderer registers the physical waiter via `Combat.await_player_roll`; `_die_override` drives it in specs). All three defs carry a roll slot now — Fortune's Favor and Brewing Fate (S34), **Chaotic Bargain** (S35 Stage C: `roll` then a `card_name` slot that fn-skips on even and is fn-mandatory on odd). The `number` kind shipped the same S34 stage (Somber Surrender[3], amount 1..source health) |
| card_name + placement **pair** | **1 def / 2 pairs** | ✅ **CLOSED BY REWRITE, not by adding a kind.** `Rewrite Destiny` used to read *two* `{card_name, "top"/"bottom"}` pair tables — not an array of scalars at all. S35 Stage C replaced that shape with **one composite `mode` slot enumerating the whole arrangement space** (5 values for 2 cards, 2 for 1), whose options function labels the real peeked names and whose values are **positional over the resolver's own re-peek**. The resolver validates before it removes anything, so the old destroy-two-cards hazard is structurally impossible. The rejected alternative — two per-card mode slots plus a conditional order slot — is three prompts and an optional-middle positional-shift hazard for the same information |
| `terrain_guid` | 1 | ✅ **closed WITHOUT a new kind.** `Nature's Wrath` rides an ordinary `card_name` slot whose `options` **function** walks `State.terrain_pieces` — `value = e.guid`, `label = <card name> #<i>`. A first-class `terrain_guid` kind was **rejected on cost**: every kind carries a per-kind tax — a walk branch, a `SpellsSwift.BUILT_SLOT_KINDS` row, an arm in `Phases._slot_has_candidates`, and, if it wanted a panel of its own, the four registries of [§4](#4-the-ui-half--no-second-picker) — and that is a lot for exactly one card the escape hatch already expresses. ⚠️ The answer is therefore an opaque **guid string travelling in the `card_name` envelope**; that envelope's key is hardcoded whatever the semantic (§4) |
| a nested spell's own targets | 1 | ✅ **routed S31** — `Spell Plunder` is door 7, `Rippling Potential` door 8 ([§5](#5-the-doors-all-nine-walk)) |
| arity > 2 | — | ✅ **both ship at three slots.** `Answer the Call` = [card_name, unit, position]; `Consume Carcass` = [**mode**, card_name, unit] — its **slot 1** is the player key (the mode options' `value`s *are* `"player1"` / `"player2"`), and the resolver was reordered owner-first to match. `Barter` read three until ruling 1 cut its third ([§8](#8-four-rules-rulings-by-the-session-owner-2026-08-16)) |

### The six source domains a card_name slot is asked for — all six served

| Domain | `source` / `source_owner` | Served by the `source` vocabulary? |
|---|---|---|
| caster's deck | `deck` / `caster` | ✅ `Convoke`, `Barter`, `Rippling Potential` ×2 |
| caster's hand | `hand` / `caster` | ✅ `Answer the Call`, `Chaotic Bargain`, `Decree of Valcaris`, `Dimension Breach` |
| caster's discard | `discard` / `caster` | ✅ `Deadly Bargain` ×2, `Back for More`, `Death Undone` |
| opponent's discard | `discard` / `opponent` | ✅ `Spell Plunder`. ⚠️ `Consume Carcass` reads **either** discard and `source_owner` is literal-only, so no one `source` slot can express it — **S35 took the `options` branch of the choice recorded here**: an earlier `mode` slot names the pile (its values are player keys) and slot 2's options function reads `State.players[answers[1]].discard`, doing its own dedupe because the escape hatch replaces enumeration |
| **opponent's hand** | `hand` / `opponent` + `reveal_hidden` | ✅ **SHIPPED S35 Stage B (A4).** No longer "refused by R1 — needs `slot.options` or a reveal mechanic": the reveal mechanic is the flag, with R1's three guards (hand-only, caster-answered, publicly announced). `Mind Harvest` is the one def on it |
| **a top-N peek set** | `peek` (+ `peek_count`) | ✅ **SHIPPED S35 Stage B (A2)**, which retracts the old claim here that *"none is possible in this walk"*. It is a SOURCE, not a kind: `Phases._peek_top(pk, n)` is **pure** and reads only the caster's own deck (an opponent-deck peek is refused by name), so it composes with contract 1 rather than fighting it. `Hunter's Sense` (top 3) and `Choice of Brutality` (top 2) ship on it, each **compelled** — a decline would otherwise be a free, repeatable scry — and each resolver **re-peeks and validates BEFORE it removes anything** |

⚠️ **A ✅ above means the source vocabulary can express the slot, NOT that a door will walk it.**
The specific gap this warning was written for is closed — all nine doors walk, all eleven emitters
reach a seat, and `SUPPRESSED_REACTIONS` is empty — but the general one is structural and stands:
`SpellsSwift.BUILT_SLOT_KINDS` withholds any def naming an unwalkable kind, and
`Phases._prompt_spell_target`'s buttons resolve through `onSpellTargetClick`, which gates on
`State.current_phase == "action"` — so a unit slot behind a window opened outside the action phase
would be expressible and unanswerable ([§5](#5-the-doors-all-nine-walk)).

Full per-card status: [verification_spells.md](../progress/verification_spells.md) — its
**per-card rows** are what this recount used. Every deliberate divergence and residual named in
this section also has a row in [deferred_interactions.md](deferred_interactions.md), which is
authoritative for *the decision* where the two differ.

## 7. For the Stage 3 bot

📇 **[deferred_interactions.md](deferred_interactions.md) §3, "The scripted door", is the DECISION
RECORD for everything in this section, and this section is its operational companion.** Most of
what follows has a row there (B-1 … B-18) carrying the class — ACCEPTED, DEFERRED, OPEN — and who
decided; this file carries the mechanism. Where the two disagree, that file is authoritative for
the *decision*.

The bot composes answers programmatically and therefore reaches paths a human click cannot:

- It can submit an **empty** pick — guarded now, but the guard is the only thing between it and a
  half-composed cast at full price.
- It can submit the **same unit twice** to a multi slot. The human path cannot: `onSpellTargetClick`
  ignores a repeat click on an already-picked unit. `Rites of Healing` used to heal one ally twice;
  **S35 closed that one specifically** — a duplicate id inside the read arity refuses the whole
  cast pre-mutation (ruled: refusal, not silent dedupe, because deduping resolves a cast the caster
  never legally described). **The class stands for every other multi slot**, which has no such
  guard.
- 🔴 **A PARTIAL answer casts SHORT — it does not prompt for the rest.** Every door that accepts a
  scripted slice (`Echo of Sarstan`, the door-7/8 nested casts, the reaction callback's
  `choice.targets`) tests that slice for **emptiness only**; anything non-empty is forwarded whole
  and the resolver reads `nil` at the slots nobody filled. `{ "Shatter", "e1" }` for a two-slot
  Shatter deals the damage and keeps the item, while a human answering the same card gets both
  slots — **the same card obeying two rules, decided by who is answering.** Pre-seeding the walk
  with a partial set is not a clean patch: the answers array is FLAT while a slot's arity is
  variable (`max_targets` may be a function of earlier answers — Rites' ally count is 1 or 3
  depending on its mode slot), so a flat prefill cannot be split across slots unambiguously.
  Fixing it means a **per-slot answer envelope**, a protocol change — **REGISTERED, NOT BUILT**
  ([deferred_interactions.md](deferred_interactions.md) B-4, listed in that file's §6 as Stage 3
  opening scope).
- It can **skip an `optional` unit slot** by submitting `{ targets = {} }`, and cannot skip an
  `optional` mode or item slot at all — the place the bot's answer set differs from a human's
  *by kind* (R5, §2). **S35 narrowed this for `card_name` only**: a slot carrying `decline_skips`
  is skippable by either side, and both channels land on the same value — a decline through the
  decision slot resolves to the slot's `skip_value`, and a scripted array composes that `""`
  positionally. **Omitting the entry is not the same thing**; that is the short cast above.
- `answered_by = "opponent"` is the **first prompt whose point is that the choice be made AGAINST
  the caster**, and `_prompt_owner_ok` falls open when nobody occupies the owner's colour — the
  bot's own seat, or a disconnect — so the caster answers their own penalty. Tightening that
  predicate would deadlock four other prompts; what it owes instead is disclosure, and `ui.lua`'s
  `_paint_seat_cue` keeps the badge and broadcasts "SEAT EMPTY — … not seated". **That cue is
  online-only**; in hot seat `_prompt_owner_ok` short-circuits true on its first line and no cue is
  painted at all.
- `answered_by` and `mandatory` both change what the bot must COMPOSE, not just what it may answer.
  A slot routed to the opponent means the bot may be the seat answering a prompt raised *by* an
  opposing cast, mid-walk, on a decision whose continuation belongs to the other player; and on a
  compelled slot "decline" is not an available move at all — it re-raises, three times, and then
  falls through to the walk's cancel. A bot that treats every prompt as declinable will spin that
  bound and land on a teardown it did not choose.
- 🔴 **The walk interrogates EVERY slot before `Spells.can_play_spell` ever refuses the cast.**
  `Phases._action_spell` walks first and `can_play_spell` is reached only inside `Spells.play_spell`,
  at the end — nothing pre-validates on the drag or the menu path. *(Superseded since S31: `_action_spell`
  now pre-checks `can_play_spell` before the walk, phases.lua ~3970; the paragraph is kept as the record
  of why. S82 correction.)* Measured live in S31: a second
  channel in one activation made the OPPONENT answer a Dilemma of Fate mode prompt for a cast that
  could never happen. Nothing is charged (contract 1, §3), but the opponent's time and information
  are spent, and a bot that queues casts speculatively will spend them repeatedly.
- The reactive-swift callback accepts a `targets` field that **no human seat ever fills** — the
  swift-reaction panel's slot click resolves `{ card_name = … }` and nothing else. Since S32 that is
  no longer a dead end for a human (door 9 walks the def's slots when the field is empty), but it
  stays the bot's fast path: supplying `choice.targets` **short-circuits the picker entirely**, and
  it is the only way to answer a reaction without a round trip through the decision slot.
- 🔴 **The responder of a reaction window is DERIVED, never chosen.** `check_timing_window` computes
  it from the window type — the damaged unit's owner, the opponent of the caster, the opponent of the
  activating unit's owner, the non-initiative player (*S78: `first_activator_declared` then asks the initiative seat
  too, for `timing.any_seat` cards only — Landshift*). A bot cannot elect to answer a window; it can
  only be handed one. It also cannot answer on behalf of the other seat: the scan reads exactly one
  hand.
- **The quiet-point window (S79, G45) is the one swift offer a bot is never given.** `offer_proactive_window`
  returns false for a bot seat, so a bot never casts on the opponent's turn. `check_timing_window` has no such
  gate: it still raises `swift_reaction` at a bot seat (pre-S79; recorded, not changed). *(S85: superseded both ways —
  a bot seat is now ASKED silently at the quiet point and in every reaction window, never prompted; §9 and G45/G47.)*
  Answers:
  `proactive_swift_window` takes `{card_name=}` (then the card's own target prompts, e.g. `{target_id=}`), or
  `"pass"` / `nil`; `enforce_balance_discard` takes `{card_name=}` or `{auto=true}` (mandatory — junk takes the first
  sorted name). A Pass holds until the state changes (R28-f), so re-polling an unchanged quiet point raises nothing.
- **A seat can switch reaction prompts off** (`State.players[pk].swift_prompts`, S32). A bot seat
  with it off is never asked, and the window closes as a decline *(S85, BOT3-ctl-9: no longer — the toggle and its
  "could have played" notice are for human seats only; a bot seat is asked regardless)*. Read it through
  `State.swift_prompts_on(pk)` — the field is absent in every save written before S32 and `~= false`
  is what makes that read as ON.
- **A swift is only OFFERED if it could do something** (`SpellsSwift.is_reaction_live`). The
  available list a bot receives is already filtered by slot-1 candidates, so an empty pick downstream
  means the board changed under the prompt, not that the offer was junk.
- `context.card_name` is guaranteed to be a **CARD_DB key** on every raiser of
  `action_select_spell_target`; the per-slot label lives in `context.prompt`.

### The frozen answer vocabulary (S35)

**These are contracts a bot codes against, not implementation details.** The answer envelope's key
is hardcoded `card_name` whatever the semantic (§4), so a bot's only handle on what a slot *means*
is the set of values it accepts. Renaming any of the strings below silently breaks every scripted
answer that names them.

| Slot | Accepted values | Note |
|---|---|---|
| `Rewrite Destiny` slot 1 (`mode`) | `both_top`, `both_top_swap`, `bottom_first`, `bottom_second`, `both_bottom` — and, when the deck holds exactly **one** card, `top` / `bottom` instead | The whole arrangement space of the peeked top two, as one composite answer. **Positional over the resolver's own re-peek**, so duplicate names are safe. The two-card set and the one-card set are disjoint: a bot must read the deck size, not assume five values. `both_bottom` fixes the first peeked card above the second — the one arrangement the vocabulary cannot express is "both to the bottom, swapped" ([deferred_interactions.md](deferred_interactions.md) R-18, accepted) |
| `Consume Carcass` slot 1 (`mode`) | `"player1"` / `"player2"` — **player keys, as the option `value`s** | Names which discard is banished from; the resolver reads `targets[1]` as the owner. A pile with no unit/seeker card is not offered at all, so the value set is board-dependent |
| any slot with `skip_value` | `""` — the skip placeholder | `Deadly Bargain` slots 2 and 3, `Mind Harvest` slot 1. It occupies the slot's index so later answers do not shift, and each resolver reads it as its own clean no-op path (`mind_harvest`: nothing was stolen; the fn-`skip` on slot 2 then never asks the opponent to deploy nothing). A bot skipping such a slot must send `""`, **not** omit the entry — omitting it is the partial-answer short cast above |
| `card_name` slots with `source = "peek"` | one of the deduped top `peek_count` of the **caster's own** deck | `Hunter's Sense` (3), `Choice of Brutality` (2). The window is computed by the pure `Phases._peek_top`; both slots are **compelled**, so `"decline"` re-raises rather than skipping. The resolvers **re-peek and validate before removing anything**, so an answer naming a card that is no longer in the window is refused, not acted on |
| `position` slots, both variants | a board point as a **table** — the walk composes `{ x, y, z }`, and `mind_harvest` reads either the `x`/`z` fields or the `[1]`/`[3]` indices | The `free` variant answers the same shape as the anchored one — the marker is an affordance, not part of the protocol, and the scripted path spawns none. ~~⚠️ **A scripted position is NOT bounds-checked** by `mind_harvest` or `dimension_breach`; the walk's battlefield-bounds clause protects the seat path only ([deferred_interactions.md](deferred_interactions.md) B-17)~~ *S62 (B-17): both resolvers now refuse a point whose deployed base is not fully on the battlefield (`Movement.base_in_bounds(dest, Spells._unclaimed_base_radius())`), mirroring the slot's `position_filter`; Dimension Breach's resolver still has no overlap / terrain check. **S92:** the live decision's `context.check(dest) → ok, reason` runs exactly the checks the walk will run on that answer — use it (or `Phases.spell_position_check`) instead of guessing; see below* |

### A position decision carries its own checker — `context.check` (S92, contract G48)

A position answer used to be a guess: the prompt offered no candidate points, and a refused point re-prompted (a
spell slot up to `MAX_UNRECOGNISED_REPROMPTS` times, then abort or — compelled free slot — forfeit to the centre; a skill
point re-arms WITHOUT counting). Since S92 both position decisions carry a pure checker in their context:

| Decision | `context.check(dest)` returns | Runs exactly | Exported twin |
|---|---|---|---|
| `action_select_spell_slot_position` (anchored and free) | `ok, reason` | the free slot's bounds envelope, then `slot.position_filter(dest, answers, per_slot, pk, trigger_context)` bound to the walk's REAL state, under pcall (`Phases._spell_position_status` → `"ok"` / `"bounds"` / `"throw"` / `"refused"`) | `Phases.spell_position_check(slot, dest, answers, per_slot, pk, trigger_context)` |
| `action_select_skill_position` | `ok, reason` | finite point → the no-overlap nudge refusal → the edge pull and room → `APSkills.position_check` (`Phases._skill_position_status`) | `Phases.skill_position_check(uid, skill, dest)` → `ok, reason, final_dest` |

It never mutates (no nudge is committed) and never throws, and the decision's own callback judges the answer with the
same status function, so `check(p)` true ⇔ the resolver accepts `{ destination = p }` (pinned by the agreement grids in
`spec/s92_bot_position_spec.lua`). A grid search over a lattice of candidate points filtered by `context.check` is how
the bot answers (G47 S92); a driver should do the same instead of probing `position_filter` by hand (the S72 recipe,
`driving_the_game.md` §4.0.bd). A closure in the pending context is safe: `pending_decision` is neither serialized
nor in Undo, and a reload drops it. The human flow is unchanged — the context only gained a field.

## 8. Rules rulings by the session owner

Recorded because a later session reading only the code would read them as arbitrary. Each changed a
def or a table in `effects/spells.lua`; the reasoning is the part that has to survive.
Rulings 1–4 are from **2026-08-16**, 5–7 from **2026-08-17**.

**1. Barter — cancellable until the item is picked, then it runs to the end.** The owner: *"After
playing it you should be able to cancel it before you pick the item. After you pick the item it
should execute till end."* So slot 1 (the deck search) is the cancellable one, and slot 2 (the ally)
carries `mandatory`. **The printed third slot is GONE:** the seat no longer chooses which item is
returned — the swap is automatic on the ally picked. The printed *"of the same rank or higher"* moved
into that ally slot's `candidate_filter`, which calls `_barter_swap_plan` — **the same function the
resolver calls**. One predicate on both sides, because a bearer the picker paints is a bearer the
resolver is committed to serving, and any disagreement between them is a full-price cast that does
nothing (measured on the deleted slot 3).

> **OVERRIDDEN IN PART, S130 (2026-11-15).** The automatic return contradicts the card text ("You may
> return an item you own in play of the same rank or higher to your deck. If you do, play the revealed
> item without spending echo and equip it to any ally you own.") and July 2026 FAQ p16 ("If I do not
> return an item ... do I reshuffle the revealed item into my deck? A: Yes."), and the owner's "FAQ is
> above my rulings" applies. Barter is now item (cancellable) → return (`mode`, `"none"` or
> `"<unit>|<item>"`, mandatory) → ally (`unit`, only after a return, mandatory). `_barter_swap_plan` is
> gone (`Spells.barter_return_options`, `_barter_return_ok`, `_barter_ally_can_take`). The "runs to the
> end" half of this ruling stands.

**2. Dilemma of Fate — the opponent may not decline.** The card reads *"an opponent CHOOSES an effect
for you to resolve"*, not *may* choose. A Decline would hand the non-caster a free annulment of a
3-echo elite — strictly better for them than either printed option, and therefore the only button any
opponent would ever press. The mode slot carries `answered_by = "opponent"` **and** `mandatory =
true`; a decline re-raises. Verified live 2026-08-17: raised at **player2**, HUD badge "P2 Blue", the
line *"…you must choose; this one cannot be declined"*, **no Cancel on screen**; a programmatic
decline re-raised the same prompt at the same seat with echo untouched, and answering "damage"
returned slot 2 to the **caster** at `max_targets = 2`.

**3. Spell Plunder — a COUNTERED plundered spell is not banished, and rests in the OPPONENT's
discard.** The card reads *"after resolving its effects, banish that spell"*; a countered cast
resolves none of them, so the clause never triggers — the identical reading
`Legacies.play_runefold_spell` already applies to its own card, detected the identical way off
`result.cancelled`. It goes one pile FURTHER than Runefold's does, because the card is not the
caster's: leaving it in the caster's discard is a permanent, re-shuffleable theft, and their hand is
worse. `_return_plundered_uncast`. ⚠️ The ruling covered the **countered** case only. A plundered
card whose picker was CANCELLED also resolved nothing and is still banished; that asymmetry is
flagged in the code rather than silently widened.

**4. Spell Immunity — `dilemma_of_fate` and `rites_of_healing` unfiled from `ANCHOR_TARGET_EFFECTS`.**
The owner: *"unfile both, continue for other targets."* Neither has a real anchor — their `targets[1]`
is a **mode string**, and ignoring a spell is something a UNIT does; a string cannot ignore anything.
Both tails are flat victim lists (up to three allies healed, up to two enemies damaged), so
game_rules.md:530's *"multi-target spells continue for other targets"* applies, and one immune victim
voiding the whole card was the wrong outcome. `Spells._filter_immune_targets` keeps every non-unit
entry, so the mode string stays at index 1 whatever is dropped behind it.

**5. Back for More — a relic that is TAKEN was never DROPPED.** The card reads *"the deployed unit
equips any relic the defeated unit had"*, and the `enemy_defeated` window fires BEFORE the relic
return-to-deck. Left alone that puts the relic in two places at once: on the new bearer AND at the
bottom of the relic deck, claimable a second time, with a husk on the board for a relic nobody
dropped — and it breaks the relic-dominance win check. Put to the owner as three options; they chose
to **suppress §11's Losing Relics sequence entirely**: no husk, no return to the deck bottom, no −10
mastery to the owner, and the relic's echo cost is not part of the killer's mastery award either.
Implemented as a genuine TRANSFER — `equip_attachment` on the new unit FIRST, `unequip_attachment_at`
on the dying one only when that succeeded, then `Bridge.attach_relic_to_unit` to slide the card
across. Everything downstream reads `unit.attachments`, so taking the name off it *is* the whole
implementation of the ruling. ⚠️ The equip-first order is the S31 Call to Arms shape: a caller that
discarded `equip_attachment`'s failure return would have taken the relic off the dying unit, given it
to nobody, and — with the defeat sequence now switched off — **destroyed the card**.

**6. A reaction-only swift may not be cast proactively.** Live defect, not a migration hazard: a
DRAGGED Curse of Lethargy resolved against `State.current_activation`, which on your own turn is
*yours*, so 3 echo bought the caster −1 of their own AP. `Spells.can_play_spell` now refuses one
unless its own window is open. 🔴 **Window-aware, not blanket, because a blanket gate breaks Echo of
Sarstan**: Echo calls `can_play_spell` directly on the swift it tutored, and the cards it exists to
fetch are reaction-only swifts from Echo's own window (its deck filter already restricts the search
that way). The engine therefore tracks the open window in `spells_swift.lua`'s `_open_reaction_window`
— **save/restore, not set/clear, because windows nest**, the same discipline `restore_free` uses for
`_free_next_spell` — set both across the prompt (`check_timing_window`) and across the dispatch
(`resolve_swift_effect`), the latter being where Echo asks. `Legacies.get_runefold_spells` carries the
seat's half of the same rule, matching the exclusion Spell Recall has had since S28.

**7. A reaction that cannot do anything is not offered, and a seat may switch reactions off
altogether.** Two separate pieces of one ruling. `SpellsSwift.is_reaction_live` requires a swift to be
answerable before it reaches the available list — the window's own default arm, else slot 1's
candidates via `Phases._slot_has_candidates`, else the `target_filter` candidates. And
`State.players[pk].swift_prompts` lets a seat stop being interrupted at all, with a HUD button
(`Reactions  P1:ON  P2:ON`) showing **both** seats, because the setting changes what the OPPONENT
sees and a player whose reactions are never asked for has no other way to find out why.
⚠️ **The suppressed seat is told privately, and only the toggle raises that notice** — "you held a
card with no legal target" is not a lost opportunity, and saying it every window would be noise.

## 9. The reaction window (S32, extended S33)

The shape of a reaction, stated once because every part of it is a decision somebody could have made
differently.

* **The responder is DERIVED from the window type, never offered to both seats.** The damaged unit's
  owner; the opponent of the caster; the opponent of the activating unit's owner; the non-initiative
  player. `check_timing_window` computes it and scans **only that seat's hand**.
* **The prompt is a single-slot, untimed block.** `state.lua` has no timers at all, and the engine
  has exactly one `pending_decision` slot — so a reaction window stops the game until it is answered,
  and there is no clock that answers it for you.
* **Answering it is the only reactive path.** There is no "hold priority" and no stack the seat can
  respond into at a moment of their choosing.
* **Playing a reaction re-checks the same window once** (the chain re-check), so a second reaction to
  the same trigger is possible; **and the reaction can itself be counter-spelled** —
  `_play_reactive_swift` opens a nested `spell_play` window against it.
* **The dying/damaged unit stays on the board across the prompt.** Removal is on the far side of the
  window. For `enemy_defeated` that means two coincident standees for the length of one prompt once
  Back for More answers; deliberate, because the alternative is removing the unit before the window
  that reads its position, attachments and card name.
* 🔴 **A chat line must never be able to strand a window.** TTS's `broadcastToColor` THROWS —
  *"Player Blue does not exist"* — whenever nobody is seated at the colour, which in **hot seat is the
  usual state of the seat that is not currently acting**. Measured live in S32: the suppressed-reaction
  notice threw out of `check_timing_window`, which `Combat.process_defeat` calls from
  `_finalize_defeat` OUTSIDE the continuation drain's pcall, and the whole defeat unwound — the victim
  left on the board at 0 HP with `_defeating = true`, no card in the discard, no mastery, nothing
  pending. `Bridge.whisper` is the repair: it whispers only to a colour someone is sitting at, falls
  back to the public chat in hot seat only (one human, no hidden information between the two seats),
  says nothing online when the chair is empty, and swallows its own failures end to end.
* **A bot responder is never PROMPTED (S85, BOT3-ctl-8; contract G47).** *S92: still true for every reaction window, and now enforced for the cast's payment too — a bot is prompted (Catalyst, Soul Sacrifice) only for its OWN menu channel cast with no window open (`Spells.bot_may_ask`); inside a window it pays automatically. Outside the windows a driven bot IS prompted for the optional "may" prompts the engine used to skip for it (M5-ctl-3, G47 S92).* All eleven windows share one raise,
  `_check_timing_window_once`, and its prompt callback is one shared `answer` (the offered-card screen, the window
  defaults, door 9, the chain re-check). Just before `set_pending_decision` (`spells_swift.lua` ~:3898), when the
  responder is a bot and `SpellsSwift.bot_reaction_chooser` is registered (`Bot.reaction_choice`, nil-safe), it is
  called under `pcall(hook, responder, {window_type, trigger_context, available_swifts})` in the same frame: nil, a
  fault, a non-string or the driver being off delivers `{responded = false}` synchronously — no decision, no
  "thinking" paint, no pace delay; a name runs `pcall(answer, {card_name = name})`, an unoffered name is refused by
  the window's own screen, and a throw releases the caller once with `{responded = true}`. No hook registered → the
  prompt is raised as before. **The Reactions toggle and its notice apply to human seats only** (BOT3-ctl-9).
  **`available_swifts` holds one entry per FREE copy** (`SpellsSwift.free_copies`, BOT3-ctl-10): a card already being
  cast by that seat is not offered again in a nested window — for a human too.

### Pre-answered slots: `opts.fixed` (S73, contract G39)

`Phases._walk_target_slots(pk, card_name, def, opts)` takes `opts.fixed = { [slot_index] = value }`. A fixed slot is
not prompted: its value is validated by the slot's OWN filter (the same synth, `position_filter` and option list the
prompt reads) against the answers so far, then enters `answers` / `per_slot` like any answer, so every LATER slot's
filter sees it (Trial of Stone's defender filter reads the fixed attacker; Trample Through's `position_filter` the
fixed mover). An illegal fixed value refuses the walk (abort → `on_cancel`). ⚠️ The fixed arm sits above `skip` /
`decline_skips` / `mandatory` and the unit branch's `answered_by` refusal, so it is not every gate the prompt path
has — unreachable today, because the two `skip` slots are refused by kind. `Spells.slot_accepts(card_name, pk,
slot_index, uid, prior_targets, trigger_context)` is the same check as a predicate. The one caller is Mystic
Reverberation's Class 2 replay (`lua/effects/mystic_reverberation.lua`).

### The slot-kind register, and the cards held back (S33)

A reaction is only worth offering if the walk can collect its answers. **Two registers say so, and
they catch different shapes:**

* **`SpellsSwift.BUILT_SLOT_KINDS`** — the slot kinds `Phases._walk_target_slots` can actually walk:
  `unit`, `mode`, `item`, `card_name`, (S33) `context`, and (S34) `position`, `roll`, `number`. A
  def naming any other kind is **not live**: not offered, no echo spent. Checked on **every** slot,
  not just slot 1 — an unbuilt kind in slot 3 is worse than one in slot 1, because the responder
  has answered two prompts before the walk aborts on it.
* **`SpellsSwift.SUPPRESSED_REACTIONS`** — a named list, with reasons, for the shape the first
  register cannot see: a def with **no slots at all** whose resolver nevertheless reads `targets`.
  `is_reaction_live` calls such a def "trivially live", which is right for the four that read only
  `trigger_context` and catastrophic for one that needs an answer nobody can give it.

🔴 **Why the second register exists at all.** Before S33 these cards sat behind bare emitters that
never prompted, so a card with no way to collect its targets was merely INERT. Converting the
emitters made every one reachable — and an inert card that is now offered **charges echo, reaches the
discard, and does nothing.** Measured live: Price of Devotion, offered at the exact moment an ally
would die, cost 2 echo and the card, and the ally died anyway with the sacrifice untouched. Seven of
the eleven cards were in that state.

A card leaves the register by being given the slots it needs — one line deleted, nothing else.
**Rush of Salvation left exactly that way in S34 Stage H** (the anchored `position` kind) and
**Fortune's Favor in S34 Stage G** (the `roll` kind's roll-then-offer), each driven live through
its real window the same session. **The register is now EMPTY** — the table and its doctrine stay,
because the mechanism is the deliverable: the next def whose answers the walk cannot collect goes
back in with a reason, and `is_reaction_live` withholds it.

⚠️ **The `roll` kind's §9 wrinkle, ruled in S34:** the rolled value is stashed on the trigger
context as `extra_die_value` (the engine's own copy, which the resolver prefers over the
positional answer) and **cleared by the resolver that consumes it**. On a STACKED second cast of
Fortune's Favor in one window, option 1 is labelled from the EFFECTIVE standing die
(`new_die_value or die_value`) and "original" means *keep the standing result* — the card's
"either of the die results" on a second copy means {standing result, fresh extra}. Also ruled in S34
and **overruled by the owner on 2026-12-21**: picking "original" was dominated by a free cancel
(roll before echo). Since S276 the echo is paid before the extra die and the choice after it is
compelled (`docs/decisions.md`, "Pay before looking, everywhere").

### ⚠️ A slot's answer is a PAYLOAD, and the engine's own value beats it (S33)

`targets[N]` arrives inside the decision payload. From a seat the walk fills it, but a driver, a
replay or Stage 3's bot composes that payload itself — so any slot whose value the engine ALSO knows
must prefer the engine's copy and treat the slot as a fallback.

Measured: Price of Devotion wrote `targets[3]` straight into an ally's health. Answering with
`targets = { "v", "friend", 9999 }` set the saved ally's health to 9999 and then healed 5 on top. The
authoritative number was in the trigger context the resolver already receives. It now reads that,
falls back to the slot only when no context is supplied, and clamps to `max_health`.

🔑 **The in-code comment called that line "dead", and the mutation round showed why that was the
wrong word.** DELETING it is green — it has no observable effect on the shipped path. Writing a
*wrong value* there turns two specs red, so it executes every time. **"Unreached" and "has no
observable effect" are different claims**, and only the second was ever true. Mutate to a wrong
value, not only to nothing.

### `trigger_context`, threaded (S33)

Four reaction cards write their filter in terms of the event that opened the window — Shifting Winds
("within 6″ of the ORIGINAL TARGET"), Arcane Mirroring, Rush of Salvation, Price of Devotion. The
context is now an explicit parameter down the whole chain:

| Consumer | Where it arrives |
|---|---|
| `candidate_filter(unit_id, answers, per_slot, pk, trigger_context)` | 5th |
| `card_filter(card, name, answers, per_slot, pk, trigger_context)` | 6th |
| a slot field function `(answers, per_slot, trigger_context)` | 3rd |
| `Phases._slot_has_candidates(pk, def, slot, trigger_context)` | 4th |
| `Phases._get_valid_spell_targets(pk, def, trigger_context)` | 3rd |

⚠️ **NOT via `SpellsSwift.open_reaction()`, and that accessor is the trap.** It looks like the seam
and it is mutable module state: until S33 it was assigned AFTER the availability scan, so a filter
reading it saw nil while the scan decided whether to OFFER the card and the real context while the
walk decided what to PAINT — the two sides answering the same question differently, which is exactly
the failure `is_reaction_live` exists to prevent. The assignment was hoisted above the scan **and**
the value is passed explicitly, so the two can no longer drift apart.

⚠️ `candidate_filter` is now called **three** times per candidate per slot (walk scan, prompt paint,
liveness probe). **Purity is load-bearing, not a convention** — which is also why Fortune's Favor
cannot roll its extra die inside an `options` function.

### The engine-filled `context` slot (S33)

Not every positional answer a resolver reads is a choice. Price of Devotion's `targets[3]` is the
victim's pre-damage health — a fact of the trigger, known to the engine and to nobody else.
`{ kind = "context", field = "pre_damage_health" }` is filled from the trigger context and **never
prompts**: it cannot be declined, cannot fail to render, and cannot abort the walk. It occupies a
real slot rather than being read inside the resolver because resolver signatures are positional —
slot 3 is `targets[3]` whether a human filled it or the engine did.

## Cross-references

- [The deferred-interactions register](deferred_interactions.md) — **the decision record.** §3 is
  the scripted door this file's §7 is the operational companion to; §5 carries the residuals S35
  opened (`reveal_hidden`'s trust boundary, the peek two-read, the free-position bounds hole)
- [Driving the game](../dev/driving_the_game.md) — Step 0 and the per-step drivers
- [Engine contracts](engine_contracts.md) — G1–G9, the decision-never-throws rule
- [Spell verification tracker](../progress/verification_spells.md) — per-card status for all 75
- [Phase 2P](../progress/phase_2p.md) — the S29 session record
- [Phase 2Q](../progress/phase_2q.md) — the S30 session record (the five doors, the drop paths)
- [Phase 2R](../progress/phase_2r.md) — the S31 session record (the `card_name` kind, doors 7 and 8)
- [Phase 2S](../progress/phase_2s.md) — the S32 session record (door 9, the reaction window)
- [Phase 2T](../progress/phase_2t.md) — the S33 session record (all eleven emitters, the registers)
- [Phase 2W](../progress/phase_2w.md) — the S35 session record (the four shared walk capabilities,
  the eight Stage C migrations, the free-position variant)
