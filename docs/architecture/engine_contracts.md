# Engine contracts (G1–G15)

The invariants every engine change must hold. These were written as the "Global Constraints" of the
S23 Phase C plan, where they bound one feature; each one exists because a specific bug shipped
without it. They are promoted here because they bind **all** engine work, not one plan, and because
the plan file that held them lives in an untracked directory.

Reviewers check each of these. When a contract turns out to be wrong or incomplete, update it here —
it should reflect lived experience, not aspiration.

---

## G1 — The `on_refused` contract (the governing rule)

`State.enqueue_decision`, `State.set_pending_decision` and `State.resolve_decision` **MUST NOT
THROW**, must never leave an *unrendered* decision occupying `State.pending_decision`, and must never
strand a queued entry.

They are called from `Events.fire` handlers (fired **bare**, no `pcall`) and from **four**
advance-on-failure continuation drains:

1. `on_damage_about_to_be_dealt` — `Combat.apply_damage`
2. `on_lethal_damage` — `Combat.apply_damage`'s lethal branch
3. `on_unit_defeated` — `Combat.process_defeat`
4. `on_attack_hit_pre_damage` — `Combat.resolve_retaliation`

Throwing across that boundary makes the **next** continuation run twice (the S19 double-application).
Swallowing silently makes it run zero times (frozen chain, dead prompt on screen). `on_refused` makes
it run exactly once.

> A raiser needs `on_refused` if **(i)** it runs as a continuation under an advance-on-failure drain
> **and (ii)** its completion function is reachable only from inside its decision callback.

`on_refused` must call the same `done()` the callback calls. The one-shot `_resolved` / `_refused`
flags are managed by `state.lua` / `main.lua` — do not add your own.

An unrenderable decision does **not** freeze the game: `UI_Decision.show` returns `false` and
`main.lua`'s decision hook (the `rendered == false` branch) treats that as a refusal. The failure
mode is a *silently lost* reaction, not a hang.

**A one-shot guard proves *at most once*; only `on_refused` proves *at least once*.** Two
independent mechanisms that each claim to make a raise safe are a smell, not belt-and-braces: unless
each is shown load-bearing **alone**, one silently masks the other's bug. S25 Stage A put
`rescue_on_clobber` on the Overwatch raise on top of its one-shot guard, and review deleted it: an
earlier measurement — recorded in `Combat.apply_damage`'s `amount <= 0` branch, against a Divine
Retribution raise — had already shown a rescued entry does not come back at all. The queue only
promotes into an *empty* slot and every production callback re-prompts, so that reaction surfaced a
whole round later. The callbacks were made throw-safe instead. Deliberate redundancy is fine when
both halves are known sufficient **and the code says so** — `Phases.start_game` and
`Placement.activate` each carry the completed-placement reload guard, with a comment stating neither
alone is load-bearing.

## G2 — Continuation shape

Never raise a decision bare from an `on_unit_defeated` / `on_lethal_damage` handler. The defeat/damage
pipeline would carry on underneath it and the attack tail's `Phases._prompt_action()` would clobber
the prompt one statement after it went up. Use this shape:

```lua
local function run(done)
    State.enqueue_decision({
        type = "...",
        player_key = player_key,
        context = { ... },
        revalidate = function(e) ... end,   -- optional
        on_refused = function() done() end,
        callback = function(choice)
            ...
            done()
        end,
    })
end
if data.continuations then
    table.insert(data.continuations, run)
else
    run(function() end)   -- sync fallback: spec harness / 2-arg process_defeat
end
```

`enqueue_decision` (not `set_pending_decision`) because several handlers can fire on the same
`on_unit_defeated` and must not race for the single slot.

**`done()` must be called on every path**, including early returns inside the callback. A continuation
that never calls `done()` freezes the game with **no error printed** — `pcall` catches throws, not
silence.

**Nothing parked behind a `Wait` survives a reload.** TTS serializes neither `State.pending_decision`
nor a pending `Wait`, so a deferred tail is simply lost if the player saves, reloads, or the Global
is re-pushed inside that window — and if the tail owned the flow continuation, the game comes back
with nothing clickable. Split every deferred tail on the logical/presentational line: settle state
**synchronously, in the callback's own frame**, and defer only the picture and the next prompt.
`Bidding._reveal_and_pause` is the worked example — it used to defer `State.initiative` along with
the rest, so for the 1.5 s of `Bidding.REVEAL_PAUSE_SECONDS` the bid was over and no winner was
decided. busted was 3555/0; only the in-TTS suite saw it, at 106/1
(`s25ui.blind_bid_holder_prompt`, expected player2, actual player1).

The same shape applies to any handler that mutates its payload asynchronously. A handler on
`on_damage_about_to_be_dealt` that raises a decision and then mutates `payload.amount` **in the
callback** is broken under a real (asynchronous) UI: `Events.fire_pipeline` returns as soon as the
handler returns, so the player answers *after* the damage has been applied. Such a handler is green
under busted only because the spec harness's `_decision_auto_resolver` answers inline.

## G3 — UI in the same change

Never route a prompt onto the queue without giving it UI in the same change. That converts "reaction
silently lost" into "game frozen on a prompt nobody can see".

## G4 — UI conventions

- A new decision type needs **all** of: a `UI_Decision._show_<type>(d)` function, an
  `elseif d.type == "<type>" then` branch in `UI_Decision.show`, and a
  `DECISION_BTN_CHOICES` entry if it uses HUD buttons.
- **Item events carry a `reason`, and every production call site says which (S43 / CA-50).**
  `EffectRegistry.equip_attachment(unit, name, guid, opts)`, `unequip_attachment(unit, name, index,
  opts)` and `unequip_attachment_at(unit, index, name, opts)` take `opts.reason` from
  `EffectRegistry.ITEM_EVENT_REASONS` — `play`, `destroy`, `returned`, `transfer`, `swap`,
  `rollback` (`returned`, not `return`: Lua keyword) **+ S53: `defeat`, `banish`** (G19). The
  payloads of `on_item_equipped` / `on_item_destroyed` carry it; a listener that pays out on
  "played" or "destroyed" gates on it (Hammerhaft's Heritage: draw prompt only on `play`, echo on
  `destroy` | `defeat` | `banish`), and since S53 the emitter itself pays the opponent mastery on
  `destroy` only. A bare call defaults
  to `play` / `destroy` (an unknown word defaults too, with one `[EffectRegistry]` beacon) — which is
  why **`spec/s43_ca50_fence_spec.lua` scans every production call and demands an explicit,
  known reason in the FOURTH argument** (a dropped `nil` that lands the table in the `index` slot
  is refused by arity). `EffectRegistry.fire_item_destroyed(unit, name, owner, reason)` is the ONE
  emitter of `on_item_destroyed` (relic-gated inside); the defeat sweep in `combat.lua` and Gift of
  Flesh call it directly AFTER both halves of the discard, never via `unequip_attachment`. `reason`
  is never serialized.
- **A "may" prompt an effect raises from INSIDE a flow is answered before the flow re-prompts.**
  `State.enqueue_decision` promotes inline when the slot is empty, so a prompt raised inside an
  equip is LIVE when the flow's tail runs; a plain `set_pending_decision` there displaces it
  (rescued to the queue head, surfacing an activation or a round later, possibly at the other
  seat's screen — measured S43). The flow's tail therefore re-prompts through the queue: `opts.queue`
  on `Phases._prompt_deploy_equip` (from `_deploy_equip_execute`'s success tail), on
  `Phases._prompt_action` (from the spell and skill tails and the Reforge picker sub-flow), and
  threaded through `_action_after_activation` → `_prompt_activate` for the activation-ended hand-off.
  Queue-mode entries carry a `revalidate` that recomputes context (`has_attachment` / `can_swap`)
  and re-checks the world at promotion. Do NOT convert a re-prompt to queue mode without a call-site
  walk: three deploy drop-path refusals and every other `_prompt_action` caller rely on the clobber
  (`main.lua` dispatches `onObjectDrop` on the live decision and never resolves it).
- `DECISION_BTN_CHOICES` values are passed to the callback verbatim. **Use table envelopes**
  (`{ place = "bottom" }`), and in the callback test the field, never the table:
  `if choice and choice.place == "bottom"`. A bare `if choice then` is true for `{ x = false }` —
  this shipped as the Overwatch "No" button firing the shot (S21).
- Card lists reuse `UI_Decision._show_card_pick_panel(title, entries, opts)` with
  `opts.decision_type` — do **not** stand up a new picker or new XML. It returns `false` when it
  rendered nothing; a caller that raised a decision expecting a picker must handle that.
- Every reactive prompt sets `player_key` so `main.lua` hands the seat over. Distract shipped without
  it and the attacker answered the defender's prompt.
- Prompt text: `SCREAMING NAME — <situation>`, matching `_show_persist` / `_show_overwatch`.
- `UI.setAttribute` is asynchronous: a `getAttribute` in the **same** exec returns the *previous*
  value. Don't conclude a HUD prompt is broken from a same-exec read — read in a second exec.
- **A per-player `visibility` restriction must be CLEARED unconditionally, never behind the same
  condition that set it.** Four panels carry one (`enginePrompt`, `engineSwiftReaction`,
  `engineSpellPick`, `engineDiscardPick`). If the clear is gated on `State.hot_seat == false` and
  the flag later flips back to `true`, nothing ever clears it again — and a `visibility` naming a
  seat nobody occupies is **visible to nobody**, a silent freeze that survives a Global re-push
  because the attribute lives in the runtime XmlUI. Writing `""` when hot-seat play never wrote
  anything is a harmless no-op, so there is no reason to gate it. Found S24: three of the four
  panels had gated clears, latent only because `hot_seat == false` was unreachable until S24 gave
  the flag a real writer. **The general rule: a guard that is dead today is a bug waiting for the
  day it goes live.** When you make a dormant flag live, audit every one of its readers — not just
  the ones the feature touches.
- **A dead code PATH is the same bug, and there it bites harder.** S25 Stage D made summoned units
  bind real objects, which turned four `destroyObject` calls from harmless (the guid was a synthetic
  `guid_<uid>` resolving to nothing) into **permanently destroying a shipped model** — the mod ships
  a finite number of each. Code that has been silently a no-op reads as correct in review; nothing
  about it looks wrong. When you make a previously-impossible path possible, sweep every caller of
  the thing you just made real and ask what each was actually doing before.

- **The activation guard and the queue's promotion order (S44, R-22).** `Phases._action_activate`'s
  continuation keeps `if State.pending_decision then return end` for a PLAIN raiser (which owes its
  own chain-back), but a live prompt that was promoted THROUGH THE QUEUE (`_queued`) gets the action
  menu queued behind it with `Phases._prompt_action({ queue = true, yield = true })`. Three rules keep
  that safe, and a new raiser must respect them: (1) **`Phases._flow_serial`** is bumped at the top
  of every `_prompt_action` and `_action_after_activation`; a queue-mode `action_choose_action`
  entry records the serial at enqueue and its `revalidate` declines WITHOUT a hand-off when the
  serial moved. (2) **A bump evicts stale queued menus** (`_evict_stale_action_menus`) — a resolved
  flow leaves the queue empty; the in-TTS harness asserts zero residue. (3) **`yield_to_queue`**:
  `State._drain_decision_queue` promotes the first entry WITHOUT the flag and the head only when every
  remaining entry carries it; ONLY the guard's raise sets it (a flow's own terminal must not — FIFO
  is correct there). A raiser that enqueues its next step from its own callback (Soul Tethering)
  therefore runs its whole chain before the menu; a raiser that raises its next step LATER from
  elsewhere would not — none exists. `on_refused` does not fire on eviction (an entry that never
  left the queue is the drain's plain-drop case).
- **A registry-bypassing removal of the ACTIVE unit must tear the activation down** (S44 live
  findings L-1 / L-3). Without it `Phases._prompt_action` returns silently on a dead unit and
  neither seat can act. The teardown is **`State.end_activation_if_active(unit_id, unit)`** — S45
  promoted it out of `spells.lua` — and it is called **before `State.units[x] = nil`** at every one
  of the registry-bypassing removals: `combat.lua`'s defeat-path teardown and its Cleave
  throw fallback (the Everlasting Heart's own removal is gone since 2026-12-08), and `spells.lua`'s Gift of Flesh, Deadly Bargain,
  `_return_unit_to_hand` and Decree of Valcaris. `spec/s45_teardown_fence_spec.lua` scans every
  `State.units[x] = nil` under `lua/` and demands the call within **12 lines above it, with no
  exemption list** — so a new removal site inherits the obligation instead of being remembered.
  The call ORDER is structural, not cosmetic: the fence's window walks **upward** from the removal
  row, so a call moved below the nil reads as bare and the fence fires.
- **Relic loss is one helper.** `Combat.lose_relic_on_defeat(unit_id, unit, death_pos, opts)` —
  the sweep's block (mastery penalty, GUID lookup with the `unit.relic_card_guid` fallback,
  `Bridge.return_relic_to_deck`, `Endgame.spawn_husk` / `on_husk_spawn_needed`). `opts.penalty =
  false` for a non-defeat (a banish), `opts.relic = { name, guid }` when the relic is already off
  the unit, `opts.event_label` the word the three beacons interpolate (default `"defeat"`; Decree
  passes `"return to hand"`, Deadly Bargain `"banish"`; the defeat sweep and Gift of Flesh — a
  defeat by its printed text, R-S44-3 — pass nothing). `death_pos` is an override, omitted by those
  same two callers and passed by the other two.
  🔴 **The husk comes FIRST and the physical mirror is CONDITIONAL on it** (S45, R-S45-2):
  `Endgame.spawn_husk` runs before `Bridge.return_relic_to_deck`, and the card is dispatched only
  when the spawn returned an id — that condition is the thing a future caller will get wrong. On
  the exhausted-tray abort **nothing moves**, and one beacon says the relic is out of play until a
  husk is freed and warns against a manual move (moving it by hand is what desyncs the decks). The
  `on_husk_spawn_needed` fallback stays unconditional: an event has no return value to gate on.
- **The relic display's bookkeeping has four invariants, and every one of them was written the
  day `Bridge.discover_relic_display` first found a card** (S45, CA-57 — relic cards have no
  Nicknames, so the `getName()` scan had found zero in every game since it shipped). (1)
  `Bridge.discover_relic_display(sync_logical)` rewrites the LOGICAL lists (`State.relic_display`,
  `State.relic_deck`) **only from the two setup callers**; a render-time call refreshes the GUID and
  slot bindings alone, and commits even those only when `#found <= RELIC_DISPLAY_SIZE` (a bigger
  scan is CA-7's two-game footprint — it leaves all four maps untouched and prints one beacon).
  (2) `Endgame.claim_relic` refills the logical list **at the VACATED index**, because
  `display_slot_idx` indexes `State.relic_display` and is then handed to
  `Bridge.refill_relic_display_slot` as an index into `State.relic_display_slots`: the two orderings
  must stay aligned, and an append desynchronises them permanently. (3) A prompt context holds a
  **copy** of `State.relic_display`. The hazard is IN-PLACE mutation, not replacement — the claim
  and the Everkeep swap `table.remove` + insert on that list, and `ui.lua` paints the buttons from
  `ctx.available_relics`, so an alias moves the offer under an open prompt. (4) Resolve relic card
  names **CardID-first**: `_resolve_card_obj_name(card_obj)` for a live object, `_deck_row_name(row)`
  for a `ContainedObjects` row; `getName()` is the Deck-Importer fallback, never the primary match.
- **`move_attachment_card_to_deck` on a collapsed box regroups** (D-18, R-S44-5): `false` means
  NOTHING MOVED on every arm again; after a successful `group()` it returns `true` and at most
  prints a beacon. Callers may keep treating `false` as "restore and roll back".

## G5 — Card data facts (verified against `data/card_database.json`)

- `faction` has exactly four values: `Legion of the Fallen`, `Conclave of the Spheres`,
  `Order of the Shattered Throne`, `Primal Blood`.
- **`Fallen` and `Spirit` are SUBTYPES** (`card.subtypes`, an array), never factions. Every
  `string.find(card.faction, "Fallen"/"Spirit")` is wrong: the Fallen one sweeps in all 36 Legion
  cards, the Spirit one is always false.
- `Fallen` subtype: 10 cards, of which 8 are basic/elite units.
- `Spirit` subtype: 7 cards, one of which (*Griza, Lingering Wound*) is a **seeker** — covered by the
  agreed "ally = any owned unit including the Seeker" reading.
- Stats nest under `card.stats`, never flat. Two unit cards print **no speed** (Arcane Sentinel,
  Primal Totem) — a nil speed is the "cannot move" sentinel, not missing data. Never default it.

## G6 — Rules conventions

- "within N inches" is **rim-to-rim**: `Movement.is_within(a_id, b_id, n)`, never raw
  `Movement.distance`. Collect AoE targets *before* `process_defeat` so the source still exists.
  `Movement.is_within` and `Movement.is_nearby` only measure rims **when `Bridge.within_rim`
  exists**; without it they fall back to centre-to-centre. The gap is large, not a rounding
  difference: `Bridge.get_base_radius` reads the model's TTS bounds and falls back to
  `FALLBACK_BASE_RADIUS_INCHES` (0.75") when it cannot, so up to 1.5" comes off a measurement whose
  range may itself be 1". See G8 for what that means for a stub.
- "whenever **you** defeat an enemy" gates on `data.killer_owner == player_key`, not
  `data.owner ~= player_key` (which also fires when an enemy dies to its own Death Throes).
  `killer_owner` is on the defeat payload built by `Combat.process_defeat` and **may be nil** — the
  killer can itself be dead.
- `Combat.apply_damage` only zeroes HP. Any damage path must follow with `Combat.check_defeat` +
  `Combat.process_defeat`.
- `Actions.begin_activation` sets `unit.exhausted = true` at activation **start** — its first state
  mutation, immediately after the validity check and the Seize-the-Initiative window — so reactive
  exhaust-cost skills (Persist / Distract / Protection) can never fire on the *active* bearer. That
  is by design; don't "fix" it. (Cited by function, not line: the old `actions.lua:139` reference
  rotted +14 when S25 added the first-activator logic ahead of it.)
- 2 AP per activation by default. Bonus actions come only from specific mechanics; skill overflow is
  not AP overflow.
- **A printed COST is paid, not dealt — costs are never absorbable.** Ruled 2026-08-06. An effect
  that prevents, redirects or absorbs *damage* does not touch a cost, however the card words it
  ("suffer 3 damage" is still a cost when it is the price of an ability). Concretely: Fang of the
  Damned's 3 self-damage passes through `Combat.apply_damage` **bare (2-arg)**, so no absorb
  handler can interpose. The rule exists because opening that channel let Martyr's Vexillum — which
  has no exhaust guard and no per-activation cap — negate Fang's printed cost for free, every
  activation. See `docs/progress/phase_2k.md`.

## G7 — The damage channel (see also `docs/progress/phase_2k.md`)

`Combat.apply_damage(target_id, amount, context, on_complete)` seeds the `continuations` table that
Persist / Protection / Distract defer on **only when `on_complete` is passed**
(`local async_ok = on_complete ~= nil`, near the top of the function). A 3-arg call means those
reactions never prompt — no error, indistinguishable from "the defender declined".

- **Single-target damage a defender could react to must be async** (4-arg).
- **Splash and area damage stay bare.**
- A tail moved into an `on_complete` runs inside the drain's `pcall` and **must be one-shot guarded**
  (`local tail_ran = false`), or a downstream throw re-advances the drain and re-runs the tail.
- Skill-attack resolvers route through `_apply_skill_attack_damage`, never bare
  `Combat.apply_damage(target, dmg)`; otherwise Distract/Protection don't fire and undo refunds AP.

The classification of every existing call site lives in `docs/progress/phase_2k.md`, ruled-bare rows
included. Check the row before adding a new one.

## G8 — Toolchain and tests

- Lua 5.2 (TTS/MoonSharp): no `require`, no file I/O, no `os`, no `table.unpack`, no pipe-lambdas.
  All modules concatenate into one script.
- Gate order, all must pass: **StyLua formatter over `lua/ spec/`** (the Edit tool writes CRLF here
  and `.stylua.toml` wants Unix — run the formatter first, not just `--check`) → `luacheck` →
  `busted` → `python scripts/build_lua.py --mod`.
- New engine globals go in `.luacheckrc`. Never suppress a warning.
- TDD: write the spec, watch it fail for the right reason, then implement.
- Specs mock TTS via `spec/tts_mock.lua`. Fixtures must match the **real** `CARD_DB` shape (nested
  `stats`) — invented flat fixtures hid two live bugs in S21.
- **A mock that collapses asynchrony hides an entire class of bug, and the suite cannot see it.**
  Three separate S25 live defects were invisible to busted for exactly this reason: `Wait.time` ran
  inline, so a pause had zero width and the state *during* it was unobservable; `Wait.condition` ran
  its callback ignoring both the predicate and the timeout (inverting `Bridge.conceal_bid_card`'s
  release predicate **and** blanking its `timeoutFunc` left 3511/0 green); and `getObjectFromGUID`
  returns a fresh object for **any** string, so the nil-object branch — the one that produced the
  live HP divergence — is unreachable from a spec. Two of the three are now expressible:
  `_tts_mock.wait_time_defer(true)` parks later `Wait.time` registrations for
  `wait_time_pending()` / `wait_time_seconds(i)` / `wait_time_step()`, and `Wait.condition` now
  evaluates the predicate, queueing on falsy for `_tts_mock.wait_settle()` / `wait_timeout()`
  (which fires `timeoutFunc` *instead of* `toRunFunc`, as TTS does). The nil-object gap is still
  open — stub `getObjectFromGUID` yourself when a real *absence* is the thing under test.
  **Rule: when a fix depends on real elapsed time or a real absence, make the mock able to express
  it, or the spec is theatre.**
- **A stub is not neutral — it is a different rule.** Whatever a stub omits, the engine's fallback
  supplies, and the fallback is often the reading you were testing *against*. A `Bridge` stub with
  no `within_rim` silently converts every range predicate in the engine from rim-to-rim to
  centre-to-centre: in `spec/phases_spec.lua`'s `D7 attachment swap` block, the test named
  *`measures 1" rim-to-rim through Movement.is_within`* was measuring centres, and replacing the
  production check with raw `Movement.distance` left all 3511 tests green. Before leaving a field
  off a stub, read what the caller does when it is absent.
- **Choose fixtures where the two candidate readings DISAGREE.** Two units 0.5" apart are inside 1"
  under both a rim and a centre reading, so a spec built on them measures nothing. That repaired
  spec puts the partner at 1.8" centre-to-centre with a 0.5" base each side — 0.8" of rim (in)
  against 1.8" of centre (out) — and a control at 2.4" with no base on one side. Mind the
  asymmetry: rim distance is never *greater* than centre distance, so no fixture can be
  centre-legal and rim-illegal, and a too-far unit only catches a range check that vanished
  entirely. This is the general form of the invented-fixture trap above.
- **Assert the reaction, not the action.** A spec proving an attack resolved is not evidence Persist
  could interpose; assert `State.pending_decision.type`.
- **"The suite is green" is not evidence a code path ran.** A scenario that is *registered but never
  executed* reads exactly like a passing one in the summary, and a subject that silently no-ops
  passes for free. `Bridge.claim_standee_for_card` had never once succeeded in a real game, yet
  everything downstream of it counted as covered; the three `expect_probe_survives` tests in
  `spec/integration_spec.lua` were tautologies until they were made to assert the named scenario
  existed, ran and passed *before* checking the probe. Assert that the thing happened, not that
  nothing broke.
- **A spec that seeds its own state cannot validate how that state is produced.** All 66 in-TTS
  scenarios seeded engine state directly, which is why "no legacy was ever registered in a real game"
  was invisible to every one of them. Some coverage must drive the real setup path.
- **Put `require` at FILE scope in a spec, never inside a `describe` body.** busted executes a
  describe's body when it *runs* that block, not when the file loads. So a top-level `describe` can
  run before a sibling that owns the `require`s, and the engine global it needs is simply `nil` —
  green in file order, red on most `--shuffle` seeds. Found S24 in `main_spec.lua` and
  `state_spec.lua`, both of which had grown a second top-level `describe` beside the one holding the
  requires. **The rule is ownership, and it crosses FILES**: a `require` at the head of the
  `describe` that uses it is also correct (a describe's body runs before its own `it`s); what is
  never correct is leaning on a *sibling* block — or a sibling spec **file** — to have loaded it, so
  a file-scope `require` is not optional even when the file holds a single `describe`.
  `spec/phases_spec.lua` never loaded `effects.spells` and was green only because another spec file
  did first, so `_G.Spells` was nil on the `--shuffle` seeds that reached its Call Spellbound block
  first (S25 Stage D — the second time this shape has cost a session). Require every module your
  subject reaches, **including indirectly**: `skills.lua` delegates card binding to
  `Spells._bind_summoned_card` and short-circuits silently when `_G.Spells` is nil. Note this is a
  *different* failure from the S24 suite-wide isolation sweep — that was state leaking between tests
  (fixed with `_tts_mock.snapshot`/`restore`), this is modules never being loaded at all.
- **`busted --filter` takes a single word.** With `--filter="two words"` busted reads the second word
  as a file path and the run breaks.

### In-TTS harness

Each new prompt adds a scenario to `lua/test_harness.lua` that drives the **real UI globals**
(`onDecisionBtn1`, `onDecisionBtn2`, `onSwiftReactionBtnNClick`, `onUnitTargetClick`, `onObjectDrop`)
— not the engine functions directly. Every scenario must assert the **decline** path leaves no
residue: `State.pending_decision == nil`, `#State._decision_queue == 0`,
`State._draining_decision_queue == false`.

## G9 — Any serialized list must be DENSE, with a sentinel for "absent"

Never a nil hole in a per-unit or per-entity list that round-trips through save/load.
`unit.attachment_guids` is the worked example: it runs parallel to `unit.attachments` and stores
`""` — not `nil` — for an attachment with no bound physical card.

Measured in the live TTS VM (S27), against the real `JSON`:

```lua
JSON.encode({ [1] = "a", [3] = "c" })  --> '["a",null,"c"]'   -- an ARRAY with null, NOT an object
-- after JSON.decode:  #t == 1,  ipairs visits 1,  pairs visits 2,  t["2"] == nil
JSON.encode({ "a", "", "c" })          --> '["a","","c"]'     -- after decode: # == 3, ipairs 3
```

**Why this matters more than it looks.** The hole does not produce a loud failure. It produces a
plausible-looking array that silently **truncates at the first gap**: a two-item list comes back
reading as one item, `#` says 1, `ipairs` visits 1, and nothing errors, warns or logs. There is no
moment at which the game notices anything went wrong.

That reaches a **win condition**, not just a display. `endgame.lua:424` counts relic dominance with
`for _, att_name in ipairs(unit.attachments)`; a hole at index 1 hides index 2, so a hole changes who
**wins the game**.

**No busted spec can catch this.** `spec/tts_mock.lua:143` stubs `JSON.encode` to return the literal
string `"{}"` for any table, so a round-trip through the mock proves nothing at all — this is the G8
"a stub is not neutral" trap in its purest form. The only instrument is an in-TTS scenario, and one
now exists: `s27.attachment_guids_survive_json_round_trip` in `lua/test_harness.lua`. It asserts the
dense list survives intact **and carries an inverted control** — it encodes a genuine hole and
asserts `ipairs` still visits only 1. Without that control the scenario would pass just as happily in
a world where the hazard had quietly gone away, and nobody would learn the sentinel had stopped being
load-bearing.

**This corrects a previously-recorded claim.** The record used to say TTS emits an *object*, re-keyed
`"2"`, at which point `#` reads 0 and `ipairs` yields nothing. That was wrong in every particular: it
is an array, the index is not stringified, and `#` reads 1. The conclusion it was used to justify
(dense + sentinel) is right anyway — but the real failure is **quieter** than the predicted one. A
`#` of 0 would at least have been conspicuous.

## G10 — The physical teardown between games (S46)

`Setup.reset_for_new_game` is the in-VM game boundary, and since S46 it is physical as well as
logical. **Order inside the reset, and why it is fixed:**

1. `Bridge.clear_unit_buttons()` — buttons come off standees while they are still live.
2. **`Setup.teardown_previous_game()`** — reads `State.units[*].guid / card_guid / attachment_guids /
   relic_card_guid`, `State.husks`, `State.husk_tray`, `State.terrain_pieces`, `State.terrain_trays`,
   `Bridge._card_owners`, `Bridge._deck_guids`, `Bridge._claimed_standee_return`,
   `Config.GUIDS.relic_deck_active` and the module-local `cloned_objects`. It MUST run before
   `Terrain.reset`, `State.init()` and `Bridge.reset_session_caches`, because those wipe exactly that
   state; a spec pins the call order and the standee-return example goes red if the call moves.
3. The logical reset as before (epoch bump, `State.init`, the pristine `Events` snapshot, the
   orphan target markers, the session caches).

**What it destroys** — every derivative of the previous game: the relic deck clone and the display
cards (by CardID scan: every Card/Deck at |x| < 100 whose resolved name is `card_type == "relic"`),
every tracked clone (`cloned_objects`: husks, trackers, the initiative token, boxes, extras, unpacked
decks, unpacked standees, seeker and legacy cards), untracked cards reached by GUID (dealt hand
cards, `!give` cards, the deployed row, docked items, the current deck object, anything in the two
hand zones), the piles and the deck/legacy/seeker slots by anchor, placed and tray terrain, the
husks by `State.husks` / `State.husk_tray`, and the `*_active` tracker clones. It then resets the
battlefield's corner buttons.

**What it NEVER destroys:** any object at |x| ≥ 100 (templates, seeker boxes, the Miniature Pool),
and any GUID in `SETUP_OBJECTS`, `FACTION_BOXES`, `VETERAN_EXTRAS`, `REINFORCEMENT_PACKS`,
`SEEKER_LIST` or `Config.GUIDS` other than the `*_active` clone slots. Pool-sourced minis are
BAGGED back into the Miniature Pool (`putObject` on the locked bag works — m4), never destroyed. Pile
labels, the bid zone and the hand zones are kept on purpose (they are re-used by name/GUID).

**One destroy door.** Every sweep goes through one function that refuses the refusal set, refuses
what this pass already destroyed or bagged **or LEFT on the table** (a pool model with no pool to go
back to — S47), re-resolves by GUID, refuses |x| ≥ 100 and an unreadable
position, and only then destroys the freshly resolved object. **Off a stored handle it reads ONLY
`isDestroyed()` and `getGUID()`** — the measured rule (m1: any other accessor on a handle whose
object died in an earlier frame is a CLR NullReferenceException that bypasses `pcall`).

**Same-frame semantics, measured (m3/m3b/m4/m5):** a destroyed object is unlisted and unresolvable in the
same frame and its accessors still answer; a bagged object stays listed and readable for the rest
of the frame and is dead next frame; a fresh take or clone answers `isDestroyed()` false at once. The sweeps do not rely on either — the guid-first skip covers
both.
**m6 (S47):** a card merged into an UNLOCKED deck by `putObject` behaves exactly like the bag case;
on a LOCKED deck `putObject` is a **silent no-op** (returns nil, quantity unchanged, the card stays
alive, `pcall` reads ok) — unlike the locked Miniature Pool, which accepts. Check the return value or
the quantity, never the pcall. The teardown merges into no deck, so this binds future code only.

**Idempotent and headless-safe:** a second call in the same session destroys nothing and does not
throw (`confirmPlayAgain` then `start_standard` runs the reset twice); with no `getAllObjects` /
`destroyObject` it is a no-op.

**The receipt:** one beacon (it counts the teardown's OWN sweeps; `Terrain.reset`, the orphan-marker sweep and setup's own destructs remove more, uncounted), `[Setup] Teardown of the previous game: relics=N clones=N
standees_bagged=N cards=N piles=N terrain=N husks=N buttons=reset|none`. On `TS_Save_1` the FIRST
game's teardown is not all zeros — the save carries six leftover deck objects and two trackers at
|x| < 100 that are legitimately swept.

**Between games `Config.GUIDS.relic_deck_active` is nil.** The `"d45407"` default in `config.lua`
is a stale save GUID; read the field only after `start_standard`.

**Deferred tails.** A `Wait` body that captured an object HANDLE before the reset must re-resolve
by GUID (`getObjectFromGUID` → nil means gone) before touching it — the epoch guard covers flow,
not presentation, and since S46 presentation tails can outlive their object.

---

## G11 — Game over closes the flow (S48)

**After `State.game_result` is set there is no pending decision, no live activation, no queued
entry, no undo snapshot, and every raise is refused silently.** A bot's terminal on BOTH channels
(the decision channel and the phase/activation channel) is `State.game_result`; a bot's loop is
`while not State.game_result`. `current_phase == "game_over"` is the same signal read from the
other side; the overlay is cosmetic.

**`Endgame.declare_winner` is the ONE writer, and it is idempotent.** The first call sets the result
and the phase, then runs `State.close_flow_for_game_over()` (activation, end-of-activation grants,
the slot through `clear_pending_decision`, the queue, the undo) and `Phases.close_for_game_over()`
(`_action_mode`, `_move_continuation`, the six `_pending_*` holders, `Actions._saved_activation`,
`Bridge.clear_unit_buttons` / `hide_movement_range` under `pcall`), and only THEN fires
`on_game_over` and prints — so the overlay listener's `UI_Engine.update()` paints a clean HUD. A
second call returns before anything. Before S48 a deck empty at refresh fired `on_game_over` twice
and both decks empty up to FOUR times, the last call picking the winner from the stale
`active_player`.

**The queue is dropped, not refused.** `close_flow_for_game_over` empties `_decision_queue` without
calling any entry's `on_refused` — `on_refused` exists to advance a blocked continuation (G1), which
is exactly what must NOT happen for a game nobody is playing. It also leaves the drain latch and the
same-pass marker alone: an outer `_drain_decision_queue` frame may own them, and the emptied queue
makes its loop exit on its own.

**The raise-side gate.** `State.set_pending_decision` and `State.enqueue_decision` return bare (no
slot write, no auto-resolver call, no `on_refused`) once `game_result` is set, and print ONE amber
`[State] decision <type> refused: game over` per game, latched on
`State._game_over_refusal_beaconed` (cleared by `State.init` and
`TestRunner.clear_decision_residue`). No production raise happens after a result today — both
`declare_winner` sites in the end phase precede their prompts and the PLAY AGAIN trio raises nothing
— so the beacon in a live game is a finding, not noise. `State.init()` clears `game_result` before
any next-game prompt (`reset_for_new_game` → `init`; `start_standard`; `confirmPlayAgain`), so game 2
is never blocked; measured live in S48 (game 2 reached `setup_ready`).

**The site gates, each load-bearing under mutation:** `Phases.advance` returns `current_phase`;
`_do_refresh` breaks its per-player draw loop, stops the fallback loop at the first nil, and returns
before the bid; `Bridge.draw_cards` stops at the first nil (nil means ONLY an empty engine deck — a
physical miss still returns the name); `_prompt_activate` / `_action_activate` /
`_action_after_activation` / `_action_execute` return first thing (`_action_execute` releases the
spell drop, the one thing owed). `_prompt_action` and `_draw_card` carry no gate on purpose: the
first is inert on a nil activation, the second is idempotent behind `declare_winner`.

**Both short (one rule, three sites; S153, owner ruling 2026-11-20, replaces R-S48-1).** When BOTH
players cannot complete the refresh draw, **more mastery wins; equal mastery is a DRAW** (R-S48-1 said
the initiative holder wins; the rulebook and the FAQ are silent). `_do_refresh` decides it BEFORE
either seat draws (`#deck < CARDS_DRAWN_PER_REFRESH` for both), and `check_immediate_loss` /
`check_win_conditions` apply the same rule to the both-flags case — all three through ONE helper,
`Endgame.both_short_winner()` (`"player1"|"player2"|"draw"`; `Endgame.resolve_both_short()` declares
it). A draw is `State.game_result = { winner = "draw", reason = "empty_deck" }`, declared through the
same idempotent `declare_winner` (`Endgame.declare_draw(reason)` is its alias), so `on_game_over`
fires once with `winner = "draw"`; `Endgame.is_draw()` reads it. Every `State.game_result` reader
treats `"draw"` as no winner: the overlay reads `Draw!`, the HUD strip `Draw`, the chat line
`The game is a draw: both decks ran out on equal mastery (N-N).` (never `wins!`), and the headless
harness reports outcome `"draw"` with a nil winner.

**`UI_Decision.show_game_over`** takes the prompt panel, the action panels and the bid-zone
highlight down before it raises the overlay, and paints the strip LAST.

**The harness.** `TestRunner._execute` nils `State.game_result` before a scenario body and gives the
stashed value back after — `State.deserialize` writes the field only when the snapshot carries one,
so a leaked result would otherwise make every later scenario's prompts refused. Since S49 it also
stashes and restores the two SESSION properties a scenario's `State.init()` wipes and the snapshot
cannot give back: `State.bot_players` (not serialised) and `State.hot_seat` (the restore keeps the
live, post-init `true`).

**Phase changes (S49, CA-4).** `Phases.advance` announces a transition ONCE, BEFORE the phase's own
automation runs, with the phase just entered: `on_phase_change(old, new_phase)` fires, THEN
`_do_refresh` (whose bid continuation may run a nested `advance`), and the endgame step is gated on
the same captured `new_phase` — never on a re-read of `State.current_phase`, which a nested inline
chain may already have carried further. So the refresh deck-out announces `("end_phase","refresh")`
and **game over is announced by `on_game_over` alone**, as on every other `declare_winner` path;
`declare_winner` fires no phase change. A listener on "refresh" entry sees the PRE-refresh state
(echo, exhaustion, hands), and `Events.fire` does not pcall its handlers, so a throwing refresh
listener would now stop the refresh — no listener acts on "refresh" today. `Phases.advance` returns
`State.current_phase` at its end: the phase actually reached, which a nested advance may have moved
past `new_phase`.

**Stated limitation.** A resolver that suspends on a prompt refused by the gate strands its
`ResolutionStack` frame until the next game's `clear_stranded("new game")`. The three draw sites
that can end a game mid-action (Trial of Stone, Chaotic Bargain, Death's Call) reach
`resolver_done` synchronously, so none does today.

## G12 — A decision answer is validated against its own prompt before anything is spent (S50)

Every decision callback that takes unit ids, positions, card names, items or claims from the answer
checks them against the prompt's OWN context (`valid_targets`, `max_targets` / `min_targets` /
`distinct`, `claimable`, the seat's hand, the offered relics, a finite `{x, y, z}`) BEFORE any AP,
echo, grant budget, once-per-activation flag or physical move is committed. A refused answer
PRINTS one `[decision] <type>: <subject>: <reason> … re-prompting` line in `REFUSAL_AMBER` and
re-raises the same prompt through `_bounded_reraise` (`phases.lua`; `bidding.lua` and
`endgame.lua` keep their own counters because the helper is file-local); when the bound gives up
the flow reaches its own terminal exactly once (the normal picker rejoins the action prompt's
streak; a granted prompt closes the grant — `entry.closed`, which the Actions door refuses; a claim
passes; a compulsory bid re-prompts without a bound). Three rules fall out of it:

- **A human click or drag is never counted toward a forfeit.** Every seat handler produces an
  answer from the painted list, so the checks accept it by construction; a misdropped drag
  re-prompts uncounted. Only a run of EXACT-identical refused destinations counts.
- **The action prompt forwards no targets.** `{ action="skill", skill_name }` and
  `{ action="spell", card_name }` open their own validating picker; a composed `targets` field
  is dropped.
- **Doors validate before they spend.** `Actions.perform_attack` (attack_type), the granted attack
  and `use_fang` (target), `Actions.execute_granted_ap_action` (sub-action, attack_type, skill
  ownership + grant rule + targets, finite destination, closed grant), `Movement.validate_move`
  (NaN / ±inf) all refuse with `valid=false` and nothing changed.

Reasons are stable substrings (`not a valid target`, `wrong number of targets`, `repeats a target`,
`not a position {x, y, z}`, `unknown attack type`, `no branch handles this answer`, `not one of this
player's claimable`, `not a card in <pk>'s hand`), but a caller keys on `valid == false` and the
prompt that is up — the Actions door and the prompt name the same miss differently (`sub-action
cost exceeds AP budget` vs `over budget`). Fences: `spec/s50_*_spec.lua` pin one example per
accepted seat shape and per refused shape, through the real `main.lua` handlers where the mock
allows. Undo's companion rule (R-S50-1, only a move's own footprint is undoable) lives in
`deferred_interactions.md` D-1 and `driving_the_game.md` §7.w.

## G13 — Initiative has one writer and one "assigned" predicate (S51)

**Amended S66 (G35):** `State.initiative` now also ORDERS every event -- `Events._sorted_handlers` puts the
initiative seat's handlers first within a priority (the rule's "initiative player", not the active player) and
`Events._choose_concurrent_order` raises the section 14.4 side prompt at that seat. The dead `State.initiative_player`
alias (read with a fallback by Placement, written nowhere) is gone (G8).

`Bidding.set_initiative(new_holder, reason, force)` is the ONLY production writer of
`State.initiative` (`spec/s51_initiative_write_fence_spec.lua` fences the dot, bracket and `rawset`
forms across `lua/`, exempting `state.lua`'s init/deserialize and the harness's fixture seeds). It
refuses a non-seat, is a no-op on the same holder unless `force`, else writes, sets
`State.initiative_assigned = true` and fires `on_initiative_changed { old_holder, new_holder,
reason }`. Reasons: `forfeit`, `contest`, `tie_challenger`, `setup_bid_choice`,
`setup_bid_remainder`, `seize`. **`force` is used only by the two setup-bid writers**: `State.init`
seeds `"player1"` and the setup bid may hand initiative to that same seat — the seed is NOT a
holder, so the event must still fire; a forced event carries `old_holder == new_holder` and a
listener repaints from `State.initiative`, never from the delta.

`State.initiative_assigned` (serialized; `false` from `State.init`; absent in an old save reads
`false`) is the ONE predicate for "somebody holds it". The HUD paints `[INIT]` on the holder's cell
only when it is true; `Bridge.sync_initiative_token` (main.lua onLoad, the reload door) moves the
token only when it is true. Nothing else may infer "assigned" from `deployment_zone`, the phase or
the prompt (the zone proxy was wrong both ways — the legacy corner door writes zones with no
initiative, and the forced setup-bid event lands one prompt before the zone).

Listeners: `Bridge._on_initiative_changed` (registered at module load, `bridge_initiative_token`,
priority 5) unlocks → `setPositionSmooth(INITIATIVE_TOKEN_POSITIONS[new_holder])` → relocks after
60 frames, then `pcall(UI_Engine.update)`. The token is `Config.GUIDS.initiative_token_active`
(written by `start_standard`, swept by the teardown) or, after a reload, the object named
`Initiative` with |x| < 100 (the storage source sits at x = −155); positions (±2.0, 1.0, ∓16.5)
are measured, not chosen (`phase_2am.md` §2). A bot reads `State.initiative`, never the token.

## G14 — A summoned unit's physical dock waits for its card bind (S51)

`Spells._bind_summoned_card(uid, pk, name, source, on_bound)` fires `on_bound(success, card_guid)`
AT MOST ONCE from inside `Bridge.take_card_to_deployed_area`'s callback — a LATER frame when the
source is a merged Deck — and never if that callback never arrives (there is no timeout).
`_deploy_unit` forwards `opts.on_card_bound` and still returns `uid` synchronously. Any physical
act that anchors on the summoned unit's card (Back for More's relic dock) runs from `on_bound`,
re-checking the unit still exists and still holds the attachment; the ENGINE state (attachments,
win-condition counting) moves synchronously and never waits on a frame. Corollary measured in the
review: a card parked with `setPositionSmooth` alone reads its OLD position for the rest of the
frame, so any same-frame anchor read must follow an instant `setPosition` (`_park_deployed_card(…,
lift_first=true)`), and a spec fake whose `setPositionSmooth` teleports `getPosition` hides exactly
that defect.

## G15 — The opening seven are drawn from a shuffled deck, and the shuffle is guarded (S51)

`Bidding.start_mulligan` shuffles once through `Phases.shuffle_deck_if_synced(pk, "[Setup] opening
shuffle")` BEFORE the first draw, gated on an empty hand (a reload mid-setup arrives with a dealt
hand of 7, 6 or 5 and must not reshuffle). The guard REFUSES — pink `{1,0.5,0.5}` line, order left
alone — whenever the logical deck and the primary physical deck disagree as a multiset; success is
silent. So a stray Deck or loose Card in the seat's half costs that seat its shuffle, which is why
`populate_decks_from_table` and `Bridge._try_zone_scan` exclude the importer's `Side Deck` (and a
1-card sideboard left as a loose Card at the seat's sideboard spot — Red (17, −17), Blue (−17, 17),
mirrored through the origin). `_mulligan_round`'s own reshuffle stays the UNGUARDED
`Bridge.shuffle_deck` resync, deliberately.

## G16 — Every free hit and retaliation is OFFERED to its owner before the die (S52)

`Combat.resolve_retaliation(retaliator, target, cb, kind)` raises `retaliation_offer` at the
RETALIATOR's seat (`player_key = retaliator.owner`, `unit_id = retaliator_id`, `context = { kind,
retaliator_card, target_card, target_id }`) after `State.clear_undo()` (R-S50-1: the other seat was
asked) and before `Combat.roll_die`. **Polarity:** `choice.retaliate == false` or a bare `false` is
the ONLY forfeit (R-S52-9); `{retaliate=true}`, `true`, `nil`, a string, `{}` all swing — swinging is
the rules' default and what an auto-resolver that does not know the type answers. Forfeit is the
existing "no retaliation occurred" terminal: one chat line, `cb(nil)`, no `on_retaliation_resolved`,
no `resolve_attack`, no damage; the caller's chain advances. The offer's `on_refused` swings once;
the terminal is one-shot. `Combat._die_override` set ⇒ no offer (the lever skips the whole prompt
family), so anything testing the offer runs without it and answers `die_roll` via
`State.resolve_decision`. The `die_roll` is raised from inside the offer's callback — safe because
`State.resolve_decision` clears the slot first (the overwatch → attack-die shape). UI:
`DECISION_BTN_CHOICES.retaliation_offer = { {retaliate=true}, {retaliate=false} }` (G4), an OWNED
prompt (badge names the seat once, C#7): *"FREE HIT|RETALIATION: <retaliator> may hit <target>.
Retaliate?"* with Retaliate / Forfeit. Consequence for drivers and bots: every free hit is TWO
decisions, offer then die.

## G17 — A retaliator is a unit that could legally melee the provoker (S52)

`Engagement.get_retaliators(actor, action)` returns, for `move` / `charge` / `ranged_attack` /
`skill` (the four triggers of §6.6), the engaged enemies that pass `Combat.validate_melee_attack(r,
actor)` after the Nimble (Move only, R-S52-3) / NoRetaliation / Boots of Celerity exemptions.
Engaged units are adjacent, so only the Ranged Only, null-stat and LoE terms can bite. The null-stat
term is `Combat.has_melee_stats(uid)`: the CARD_DB entry has a `stats` table and EITHER `accuracy`
or `power_hit` is nil (R-S52-6; §5 — a melee attack uses both). `Combat.melee_eligibility(uid)` =
that term then Ranged Only; `validate_melee_attack`, `Movement.validate_charge` (before any AP is
spent) and the Charge button consult it; the Counterattack / Riposte queue and Trial of Stone
consult `has_melee_stats` alone, because a ranged defender's Counterattack at its `rng` is the
existing design. `resolve_retaliation` itself validates NOTHING about range — do not add it there.
Retaliators are earned at declaration (R-S52-4): a later one still swings after an earlier one
pushed the provoker away. The retaliation chain runs while `is_charging` is set, so any
"while charging" bonus must gate on the CHARGING unit (`payload.unit_id ==
current_activation.unit_id`) — Brutal Charge leaked onto the opponent's free hits until S52.

## G18 — The printed card is the null sentinel (S53)

A stat printed "–" on the card is a stat the unit can NEVER use and no effect can alter (§5 + FAQ);
a printed `0` CAN be raised (the `Range` skill from Hunter's Bow). At runtime `unit.stats` cannot
tell the two apart — `Bridge._map_card_stats` collapses a missing `range` / `accuracy` / `power_*`
to 0 — so the sentinel lives in `CARD_DB[unit.card_name].stats`: a `stats` table WITHOUT the key
(`accuracy defense speed range health power_hit power_graze`) is the null. `Combat.printed_stat_is_null
(uid, "acc"|"def"|"spd"|"rng"|"hp"|"pow_hit"|"pow_graze")` is the ONE predicate (an explicit `"-"` in
`unit.stats` also counts; a fixture whose card has no `stats` table, or a name not in CARD_DB, is NOT
null — R-S52-6; virtual / unknown names are never null). **`Combat.effective_stat` returns 0 for a
printed-null stat WITHOUT firing `on_compute_stat`**, so no modifier can touch it — that is the whole
CA-29 fix, and it covers every consumer that reads the stat (Counterattack's `defender_rng`,
Deadly Shot's half-range fall out of it; Heal's `range_stat` does NOT — a 0 there is raised to its 1"
`range_floor` (S123 owner ruling: "An ally nearby or within RNG" = max(1", RNG); the old 6" `range_fallback`
had no card text and is gone), so `APSkills.is_valid_target` refuses a printed-null range explicitly first).
Three reasons, in this order, from `Combat.ranged_eligibility(uid)`
(the one home; `validate_ranged_attack` consults it and reuses its `rng`): `"unit not found"`, then
**`"unit has no ranged stats"`** = never (RNG, ACC or POW printed null — a ranged attack uses all three,
`Combat.has_ranged_stats`), then **`"no ranged capability"`** = not now (effective rng ≤ 0; a buff
could change it). `melee_eligibility` is the melee twin (G17). Today's null cards: Primal Totem (acc,
spd, rng, pow), Murder of Shriekers and Revalis Penitent (acc, rng, pow), Paxos Gorehorn and
Discordant Voice (rng), Arcane Sentinel (spd); no card prints a null DEF or HP. Consequence: a
null-RNG unit wearing a bow is offered NO ranged target by the Attack picker (it derives from the
validator); a bot reading the reason can tell "never" from "not yet".

## G19 — An item destroyed outside a defeat pays the opponent its cost (S53)

§11: "If an item is destroyed WITHOUT the unit being defeated → opponent gains mastery = item's
cost" (FAQ: destroying your OWN item does too). `EffectRegistry.fire_item_destroyed(uid, name,
owner, reason)` is still THE ONE EMITTER of `on_item_destroyed` (S43), and it is now also the one
AWARD SITE: when the resolved reason is **`destroy`** it calls `Combat.award_item_destroyed_mastery
(owner, name)` — after the relic gate (relics have no echo cost and their own §11 path), before
`Events.fire` (a throwing listener cannot skip the rule). The award is `CARD_DB[name].echo_cost` to
the opponent of `owner`, one chat line *"<Color> <item> was destroyed — <OppColor> gains N mastery"*,
nothing on an unknown card / zero cost, one amber beacon when an award was lost to an unknown owner
(`""`). The reason vocabulary is EIGHT words: `play destroy returned transfer swap rollback` (S43) +
**`defeat`** (the defeat sweep and Gift of Flesh — the defeat already counted unit + kit in
`_after_defeat_window` / Gift's half-award; never pay twice) + **`banish`** (Deadly Bargain's
un-received kit — R-S53-3: banish collateral; FAQ "banishing without defeating does NOT give
mastery"; it is still gone to the discard). Hammerhaft's Heritage pays echo on `destroy | defeat |
banish`. R-S53-2: every `destroy` pays — Shatter, Caldera's Fist, the transfer overflow — one rule,
one listener, no special cases. Everlasting Heart: R-S53-4 (S53 Stage 4) — a defeat for §11; its
kit is `defeat`-reasoned (since 2026-12-08 through the defeat sweep, G21). The fence spec
(`s43_ca50_fence_spec`) pins the eight words, that neither `banish` nor `defeat` has a mutator site (the Heart's
own loop, the one `defeat` mutator until 2026-12-08, is gone), and the literal reason on each `pcall` dispatch. Mastery win is still checked only at end phase, so an award
needs no immediate win check.

## G20 — Bonus damage is read once, after classification, and lands on every result (S53)

§6.3 natural 1: "exactly 1 damage, no POW modifiers — BUT effects that say 'deal bonus damage'
(Smite, Rites of Might) DO still apply." `Combat.resolve_attack` classifies the die first
(acc/def/pow_hit/pow_graze/pow_mod as before), THEN reads ONE virtual stat **`bonus_damage`**
(base 0; `ctx.result_type` set for that read) and adds it to all four results — crit_graze
included. The result table carries `bonus_damage`, and the three out-of-resolver recalcs
(Disembody hit→graze in `actions.lua`, Thunderous Devastation graze→hit and hit→crit in
`spells.lua`) re-add `result.bonus_damage` rather than re-reading it (the latch is already
spent). Consume-on-read effects register on `bonus_damage` ONLY (Rites of Might) and honour
`context.preview` (S35 B-1: a preview reports the bonus and leaves the latch up; the consume point
stays inside `resolve_attack` because only 4 of the 18 production call sites fire
`on_attack_result`). Every `+N POW` effect goes through **`pow_mod`** (R-S52-5: applied ONCE on a
crit — Overwatch and Rebounding Throw gave +4 until S53). `result.bonus_damage` is only the
`on_compute_stat` channel: Smite's +5 is applied by its own resolver after the fact, and the
template effect named `bonus_damage` (Devastate / Rend) is added to the attack's own damage at its damage site
(`Templates.attack_riders`, S289; it was a separate post-hit `apply_damage` before), from the levels
`resolve_attack` read with the attack's other numbers (`result.rider_levels`).
**R-S53-5:** a Spirit Master proxy attack is the MASTER's attack — the proxy's `bonus_damage`
(additive) and `pow_mod` (replace, priority 4 so the proxy's own skills cannot stack) forward
lazily to the master with a context COPY naming the master as `attacker_id` and the proxy as
`context.proxy_id` (Swarm skips it: the proxy is the attacker, not "another ally"); all five
overrides are torn down at both teardown sites. Known pre-existing: the master's acc/pow_hit/
pow_graze are still read eagerly at registration and the proxy's own Accuracy/auras can stack
on them at priority 1.

## G21 — Everlasting Heart is a defeat (S53, user ruling R-S53-4; widened 2026-12-08)

The printed card: "When this unit is defeated, if it's not a Seeker, return it to its owner's hand." The return is
a redirect AFTER a defeat, not a bounce instead of one (FAQ p20 EVERLASTING HEART: the opponent gains mastery).

**Since 2026-12-08 the carrier is defeated by the ordinary `Combat.process_defeat`** (and by Gift of Flesh's own
defeat): `on_unit_defeated` fires once with `returns_to_hand = true`, every defeat ability answers it, the opponent
gains the unit's cost once, the owner loses 10 for the relic and one husk is placed (`lose_relic_on_defeat`), the kit
goes to the discard with reason `defeat`, the activation is torn down, and only the card's destination changes: its
owner's hand, with one chat line *"[Everlasting Heart] <Color> <unit> was defeated — <Opp> gains N mastery; the card
returns to hand."* `Combat.heart_returns_to_hand(unit)` decides it when the defeat starts and marks the unit
(`_heart_return`, serialized, so a reload mid-defeat keeps the answer). The `defeated_allies` entry carries
`to_hand = true`, which Body Harvest and Death Undone skip. A Reaper's Edge kill of a carrier keeps the card going to
hand (standing behaviour, open for the owner). **R-S53-6** (Entrap the Mind's lethal-damage owner restore at
priority 0) stays: process_defeat reads the restored, true owner. Spec: `spec/s220_everlasting_heart_defeat_spec.lua`.

Until 2026-12-08 the Heart had its own `on_lethal_damage` handler (legacies.lua) that paid the mastery, removed the
unit itself and fired no `on_unit_defeated`, so every defeat listener missed the defeat (the old "scope fence").

## G22 — A redirect is a legal target by GEOMETRY for the attacker; nothing is re-validated after a free hit (S54, rulings R-S54-1/2/3)

**One geometry clause.** `Combat.validate_attack_geometry(attacker_id, target_id, attack_type, opts)`
is the range + LoE/LoS + Obscuring test — Reach, Pinpoint (`ignore_units`) and Veilpiercer honoured,
reason strings the validators' own (`"target out of range"`, `"no line of sight"`, `"target out of
melee range"`, `"no line of effect"`, `"obscured by terrain"`). It says nothing about ownership and
nothing about the activation; it refuses an unknown `attack_type` (`"unknown attack type"`), a missing
unit, and `attacker_id == target_id` (`"cannot target itself"`). `validate_melee_attack` /
`validate_ranged_attack` add the enemy clause and the eligibility clause on top and then CALL it
(ranged hands over `{ rng = eligible.rng }`); anything ownership-free that needs "could A shoot X
from here" — Shifting Winds, a Stage-3 bot enumerating redirects — calls it directly. Two definitions
of "in range with LoS" cannot drift because there is one.

**R-S54-2 — a Shifting Winds redirect must pass that clause for the ATTACKER, any owner.**
**(overridden by the July 2026 FAQ, S126** — FAQ p23 SHIFTING WINDS: "Does the new target of the
attack have to be within range and LoS from the attacker? A: No." and "Can I redirect the attack to
the attacker? A: Yes." The 6" ring is the only clause left; `spec/s126_july_faq_spec.lua` SW.)** The
card's 6" ring (rim-to-rim from the original target) is kept; the picker's `candidate_filter` and
the `redirect_ranged` resolver both add `validate_attack_geometry(attacker, candidate, "ranged")`.
Redirecting onto the attacker's own unit stays legal (the card's point); a candidate beyond the
attacker's RNG, behind a wall, obscured, or the attacker itself is never offered, and with no legal
redirect the card is not live. There is deliberately **no post-window cancel in
`Actions.perform_attack`**: `_after_attack_declared` still trusts `new_target_id` on an existence
check, because its only writer is the gated resolver (since S55 Rush no longer writes it — G23). A scripted answer that
names an illegal redirect is refused by the resolver silently — echo spent, card discarded, attack on
the original target — the resolver-side convention for every restated clause (bot delta §7.ab).

**R-S54-1 — a pushed shooter still shoots.** A ranged attack while engaged is validated once at §6.3
step 2; the free hits then resolve, and a Knockback carried on one may push the SHOOTER out of range
or LoS. Rules-literal (§17 Retaliation Sequence 5: *"provoking action then resolves (if the provoking
unit survived)"*): the shot is NOT re-validated and resolves against its declared target. Contrast
R-S52-1 (a pushed CHARGER's charge is interrupted) — that rationale is the charge's traced LoS
trajectory, which a shot does not have. Pinned by `spec/s54_ca32_spec.lua` C1 (a re-validation
inserted after the free hits turns it red).

**R-S54-3 — Rush of Salvation's absorber is not re-validated by geometry.** A legal Rush must never
cancel the opponent's attack. Pinned by D1 (absorber finishing beyond RNG still absorbs). The open
question S54 recorded here — the engine modelled the absorb as a FULL retarget — was ruled in S55:
the absorber takes the DAMAGE only (G23).

**A cancelled attack says so.** `{ valid = true, cancelled = true }` from `perform_attack` ("target no
longer exists", "attacker no longer exists", "attacker defeated by retaliation") leaves the AP spent;
all three callers — `Phases._action_attack`, the charge's bundled attack, the Cleave free attack —
print `"Attack ended: <reason>"` / `"Charge attack ended: <reason>"` in the refusal tint. The Cleave
door also prints a refused free attack (`"Cleave attack failed: …"`), which it used to swallow.

**S64 amendment (G32).** The geometry clause's LoE / LoS is traced to ANY point of the target's base — the
centre line first, else 32 rim samples — so a redirect target peeking past a corner is legal by geometry.

## G23 — Rush of Salvation absorbs the DAMAGE, not the attack (S55, rulings R-S55-1/1a/1b/1c/1d)

**The ruling (owner, 2026-10-04): "not a full retarget — reassign the damage to a different unit."**
The card reads *"it absorbs the damage that would be dealt to the defender"*, so the attack resolves
against the DECLARED defender exactly as declared — roll vs the defender's DEF, the defender's on-hit
reactions (Counterattack / Riposte), Knockback on the defender, `melee_hits` / `hits_scored_against`
keyed to the defender, the chat line `"A vs <defender>"`, `on_attack_resolved.target_id` = defender —
and only the damage lands on the absorber. Until S55 `rush_absorb` wrote `new_target_id` and the roll
was made against the absorber's DEF. Pinned by `spec/s55_rush_damage_absorb_spec.lua` (38 examples).

**The context contract.** `rush_absorb` answers with `trigger_context.damage_absorber_id` (who
bleeds) and `absorb_for_id` (the defender it ran to); **`new_target_id` is Shifting Winds' alone.**
The defender the card reads is the CURRENT one — `ctx.new_target_id or ctx.target_id` — in both def
filters and the resolver, because the window's chain re-check lets one seat play Winds and then Rush
in the same `attack_declared` window (A6b). `Actions.perform_attack` keeps the absorber only while
`absorb_for_id == target_id` after the window (Rush then Winds → the absorb is for the OLD defender
and is dropped with one line, `"… ran to absorb for X, but the attack now targets Y — nothing
absorbed."`, R-S55-1c, A6a) and the unit still exists (gone → the damage falls back on the defender,
A5).

**(R-S55-1a overridden by the July 2026 FAQ, S126** — FAQ p22 RUSH OF SALVATION: "can the unit
absorb more damage than its health? A: Yes." The absorber now takes the WHOLE figure, the Devastate /
Rend extra included, and nothing overflows; the paragraph below is history. `spec/s126_july_faq_spec.lua`
RS, s55 amended.)**
**The split (R-S55-1a/1b), Protection's shape:** `absorb = min(damage, absorber.health)`,
`overflow = damage − absorb`, computed from the RAW figure before either pipeline. BOTH portions go
through `Combat.apply_damage` (4-arg): the absorber's own Resistance / Shielded / damage-window swifts
meet `absorb`, the defender's meet `overflow` only (A7, A7b). Neither portion can be absorbed AGAIN
(`game_rules.md` §514/§526: *"absorbed damage cannot be absorbed again; all damage from one instance
goes to one absorber"*): both applies carry `source_context.absorbed = true` (+ `absorbed_for`), and
the Protection and Martyr's Vexillum handlers return early on it (F3, F3b, F3d). Protection never
fires for its own bearer, so "the absorber's own prevention" never meant Protection.

**Order: the absorber's defeat is processed BEFORE the overflow lands.** Inside the absorber's
`apply_damage` on_complete: `check_defeat(absorber)` → `process_defeat(absorber, attacker_id, …)` →
then the overflow apply → then `_post_damage`'s ordinary defender check. Were both applies run first,
a dead absorber would sit at 0 HP on the board while the defender bled (its Protection offered for the
overflow, a second `on_lethal_damage`), and its Death Throes would meet a defender already at 0 HP
from the overflow and "kill" it with killer = absorber. Ordered this way the AoE meets a live defender
and the overflow kill is the attacker's (F1, F1b). The damage site is one-shot (`damage_applied`) —
it is `_fire_pre_damage`'s after_drain and a sync continuation plus a downstream throw would re-enter
it (F5).

**The event.** `on_attack_resolved` carries `defeated` = "this attack killed something" (defender OR
absorber — a kill is a kill for Cleave / Hit and Run), plus `defender_defeated`, `absorber_defeated`,
`damage_absorber_id`, and `defeated_nearby` (was any unit this attack killed within 1" of the attacker
when it fell — measured before the body left the board). Readers: **Pull** wants "the DEFENDER died"
and reads `defender_defeated` first, falling back to `defeated` for emitters that do not send it (F2);
**Cleave**'s `defeat_melee_nearby` refuses on `defeated_nearby == false` (an absorber killed on the far
side of the defender is a melee kill that is not nearby — F6; emitters that do not send the key keep
the old reading). A kill of the absorber is credited to the attacker (`killer_id`, mastery, Reaper's
Edge) exactly as a kill of the defender (A4).

**R-S55-1d (session reading of R-S55-1, owner to confirm): Devastate / Rend extra damage follows the
base damage onto the absorber.** (S289, December 2026 FAQ ATTACK p12: Devastate / Rend are now part of the
attack's damage -- one apply with it, absorbed with it, `Templates.attack_riders`; the rest of this paragraph is
history.) Rites of Might's bonus is folded into `result.damage` and is
absorbed; Devastate / Rend were a separate post-hit `apply_damage` on `data.target_id`, which until S55
followed the retarget onto the absorber. Splitting one hit's damage across two units has no reading
in the card, so `bonus_damage` routes to `data.damage_absorber_id` when that unit still stands — same
up-to-current-health split, overflow to the defender, same no-re-absorb marker — and to the defender
when the absorber already died to the base damage (F4, F4b); nowhere once the defender itself is dead, as for any kill (F4e); the extra apply carries the marker too (F4d). Rend's TRIGGER (second melee hit against
the same enemy) stays keyed to the defender (F4c): that is the ruling.

**Chat.** `"<Blue> <absorber> absorbs N damage for <defender> (Rush of Salvation)"` (+ `"; M overflows
to <defender>"`), printed with the RAW split before the absorber's own reduction runs — the same
convention as the roll line's `damage=N`. The slot-1 prompt says *"choose the ally that absorbs the
damage"*.

## G24 — A printed skill the engine has no code for is DECLARED, and an attachment made only of such skills is refused at every play door (S56 / CA-38, owner choice: LENIENT)

**The declaration.** `EffectRegistry.UNIMPLEMENTED_SKILLS` is an explicit set — the item-side twin of
the twelve bare `effect = "unimplemented"` spell defs (*S78: all twelve BUILT, G44; the stubs are deleted*) — of every printed skill name with ZERO engine
code: the S29 three (Mystic Reverberation, Necrophage, Soul Sacrifice — *Soul Sacrifice BUILT S72 (G38), Mystic Reverberation BUILT S73 (G39), Necrophage BUILT S74 (G40); none remain*), the S34 seventeen pack
placeholders (Arcane Precision … Unleash, Relocate re-measured in S56), and the three only attachments
carry (Penance, Clean Strike, Reap -- *S75: Clean Strike and Reap BUILT, with Arcane Precision, Expertise, Aura of Swarm, Mockery, Repelled and Triumphant; 12 names remain declared: Catalyst, Command Beast, Convoke Fallen, Feign Opening, Fervor, Focused Blast, Overrun, Penance, Relocate, Sentinel, Soul Tithe, Unleash; S76: Feign Opening, Fervor, Focused Blast, Overrun, Penance, Relocate and Soul Tithe BUILT (G42); 5 remain: Catalyst, Command Beast, Convoke Fallen, Sentinel, Unleash; S77: those five BUILT (G43) — the set is EMPTY; it stays as the place a future dead printed name goes*). `EffectRegistry.BUILTIN_SKILLS` is the complement's other half:
implemented skills no DEFINITIONS table names, read by `has_skill` checks or a handler keyed elsewhere
(Clumsy, Man-at-Arms, Flying, Nimble, Reach, Ranged Only, Pinpoint, Reload, Frenzied, Knockback,
Dual Spell, Rally, Undertaker, Death's Whisper; *since S72–S77 also Soul Sacrifice, Mystic Reverberation, Necrophage, Catalyst, Convoke Fallen* — NOT Phasing / Pull / Witchcraft, which Templates owns,
nor Veilpiercer, which is a relic name). **Implementing a declared skill later = delete its line**: the
fence (`spec/s56_ca38_equip_gate_spec.lua`) walks every unit / seeker / attachment / relic skill in
CARD_DB and demands `is_skill_implemented(sn)` XOR `UNIMPLEMENTED_SKILLS[sn]` — none both, none
neither, no phantom names in either set, and BUILTIN names nothing a DEFINITIONS table already names.
`is_skill_implemented` is the code-truth predicate (DEFINITIONS or BUILTIN; nil-safe); **the doors and
the grant loop key off the DECLARATION**, so behaviour never depends on which modules a spec loaded
(registry_spec loads no `effects.skills` and must still grant Pray). The fence proves the two agree.

**The primitive.** `EffectRegistry.attachment_implementation(card_name)` → `{ dead, missing, granted }`:
`dead` when the card prints at least one skill and EVERY one is declared; a card with no skills is not
dead, nor is an unknown name (the doors' "not in CARD_DB" arms own that). This is the Stage-3 legality
query. `Phases._get_equip_targets(pk, item)` returns `{}, "not implemented in the engine yet"` for a
dead item — the bot's legal set is honest however many bearers have a free slot.

**The four play doors** (and only these four carry `reason = "play"` into `equip_attachment`; the
registry's `table.insert(unit.attachments, …)` is the ONE writer in `lua/`):
- **Deploy drop** — `Phases._deploy_equip_drop` refuses a dead card before the echo check and the
  picker, `_deploy_equip_execute` re-checks before the hand removal and the debit (the `play_spell`
  re-runs `can_play_spell` pattern), both via `_dead_attachment_refusal`: `"Cannot equip <X>: not
  implemented in the engine yet"` in REFUSAL_AMBER, card back to the hand, `deploy_equip_select`
  re-raised with a plain set (the drop-path clobber, S43). `compute_flags` in `_prompt_deploy_equip`
  ignores dead cards, so a hand of ONLY dead cards auto-skips the step exactly as an empty hand does —
  a panel with no legal play is never shown.
- **Reforge** — `_valid_discard_attachments` never paints a dead item (a dead-only discard says
  *"No usable attachments in discard for Reforge: every attachment there is not implemented in the
  engine yet."*, not "No attachments"); `_skill_resolvers["reforge"]` refuses `{ valid = false,
  reason = "not implemented in the engine yet" }` before `table.remove` of the discard, so
  `use_skill`'s wrapper refunds the AP. ⚠️ Reforge `provokes_retaliation`: on the SCRIPTED door the
  engagement free hits have already landed when the resolver refuses — a bot asks
  `attachment_implementation` BEFORE `use_skill` (§7.ad).
- **Barter** — slot-1 `card_filter` prunes dead items (the one pre-charge point on the seat path; a
  deck holding only dead items makes Barter uncastable before echo); the resolver refuses by name,
  **post-charge**, as its five sibling arms are, with `"[Barter] <X> is not implemented in the engine
  yet -- it stays in your deck."` and its own `shuffle_deck_if_synced` tag (the sixth refusal arm,
  seven guarded shuffles with the terminal — `s37_deck_mirror_spec` counts them).
- **Call to Arms** — a revealed dead item sets `bearer_ok = false` and falls through to the card's
  own "or add it to your hand": one `[Call to Arms]` line, the card in the hand, the physical take
  mirrored. Not a refusal; the card being read.

**The grant loop and the backstop.** In `equip_attachment`'s merge loop a declared skill is never
granted — no `unit.skills` entry, no effect — so `has_skill(u, name)` is honest for every
ATTACHMENT-granted skill (Oskarite Blade before S75: `Power == 1`, `Reap == false`, `pow_mod` +1; since S75 both are live, and the s56 fence re-declares Reap / Clean Strike / Arcane Precision / Penance per example to keep these shapes pinned on the same audited rows). On a PLAY only,
one line per skipped skill: `"[Engine] <card>: <skill> <lvl> is not implemented in the engine yet --
not granted."`; the re-equip paths (`transfer_attachments`, the deploy swap and its rollback, Barter's
rollback, `_reequip_snapshot` for Decree / Deadly Bargain) are SILENT and carry a dead item already in
play unchanged (it still fills the slot and still counts for mastery on defeat, G19). A play of a DEAD
card that reaches the registry anyway is refused `false, "not implemented in the engine yet"` with the
`"[Engine] BUG: <X> reached equip_attachment as a play -- a door skipped the equip gate."` beacon —
the mirror of `_resolvers["unimplemented"]`. A nil reason is a play (`_item_reason`'s pre-S43 default).

**Two residuals, recorded rather than repaired.** (1) A save written BEFORE S56 with a dead item
equipped keeps its stale `Penance` entry in `unit.skills` (*moot since S76: Penance is implemented*) through `rehydrate_after_load` (which replays
`unit.skills` and never calls `equip_attachment`) until that item next moves — any unequip strips by
`granted_by`, the re-equip grants nothing; no such save exists in practice (the mod is reloaded fresh
each session). (2) A UNIT's own printed dead skills (Thaumite Mercenary's Arcane Precision and
Expertise, Barrow Defiler's Necrophage, 14 other units and 2 seekers -- *re-counted S75: 10 units, no seeker, carry a still-declared name; S77: none*) are still registered inert from
the card by deploy / `register_unit_skills`, so `has_skill` answers with a level there — "has_skill
never lies" is an attachment guarantee; whether a printed name DOES anything is `is_skill_implemented`.

## G25 — Arcane Mirroring mirrors the printed text: the three 1-AP emitters are honest, the mirror is a granted action on the caster's seat, and a mirrored ability is LENT (S57 / CA-39, rulings R-S57-1)

**The rulings (owner, plan mode 2026-10-04).** R-S57-1 §1: the card covers the three 1-AP actions in
the rules — attack, move, and a 1-AP active ability — and nothing else (a charge / shift is 2 AP, a free
action 0, a channel 0). §2: the mirrored ATTACK is the caster's pick among the ally's legal targets of
the SAME attack type (it used to be forced at the actor). §3: a mirrored ABILITY may be performed by
ANY ally — the card lends it — whether or not the ally owns the skill. **§4 (ruled 2026-10-04, S58
plan mode — it was a session reading in S57):** the lent level is the level the enemy used. **§5
(ruled the same day):** R3.4's "mirrored" clause (G-era: mirrored rolls never fire `on_attack_result`)
is SUPERSEDED — the mirror is the ally's own granted attack through `_resolve_free_attack`, so CS-2
applies and a Thunderous Devastation buff on the mirroring ally is consumed by its mirrored attack.

**The emitters are honest.** `action_resolved` is raised by exactly three sites, each with the REAL
`ap_cost`: `Actions.perform_attack` (`action_ap_cost`, snapshotted at entry: 0 for `opts.free` —
Single Minded, Cleave — `AP_COST_CHARGE` while `is_charging`, else 1); `Phases._action_move`'s
`tail()` (`paid_ap`: 0 on the free-move branch; raised after `on_move_resolved`, the Overwatch yield
and the hazard drain, before `_resume_after_move`, and ONLY there — `_resume_after_move` is re-entered
by the charge, the shift and every Overwatch yield; `State.clear_undo()` when the window SUSPENDED,
keyed on the suspension rather than a prompt type so a scripted inline answer is covered); and
`Phases._action_skill`'s callback (`def.ap_cost == 1`, `result.valid ~= false`, the activation still the
actor's, before `_drain_granted_actions`; its `on_done` re-runs `_handoff_if_activation_ended` because
the reaction can kill the actor). All three carry the `is_resolving("swift")` guard — defence in depth
with no known route, since none of the granted doors the mirror resolves through raise the window.
Context fields: `actor_id`, `action_type` ("attack" | "move" | "skill"), `ap_cost`; `attack_type`
on an attack; `skill_name` + `level` on a skill. The timing filter is `ap_cost == 1 and
State.current_activation ~= nil`.

**The slot predicate is the resolver's precondition.** `Spells.mirror_candidate_ok(unit_id, ctx)` —
PURE (asked by the offer scan, the picker paint and the liveness probe) — answers "could this ally
perform that kind of action": attack → ≥1 legal target of `ctx.attack_type` (any enemy); move → not
the null-speed sentinel and `effective_stat(spd) > 0`; skill → `APSkills.grant_refusal(def, 1) == nil`
and, when the skill needs a target, `#Phases._get_valid_skill_targets(ally, …) ≥ min` (the walk never
consults `has_skill`). The resolver asks it AGAIN at resolution (the board can change while the offer
is up) and returns synchronously when it fails — the dispatcher's tail completes the cast.

**The mirror is a granted action driven by its own resolver.** ONE entry, tagged `mirror =
"arcane_mirroring"` and `label = "ARCANE MIRRORING"`, is pushed onto the ACTOR's
`State.current_activation.granted_actions` (the only list `consume_granted_action` and the ap_action
door read) and driven directly — never by `_drain_granted_actions`, which runs only at the active
seat's spell / skill tails and assumes the grantee is the active player's ally: attack → `{ action =
"attack", attack_type, roll_reason = "arcane_mirroring" }` → `Phases._prompt_granted_attack` (an
`entry.attack_type` paints ONLY that type via `Phases._get_valid_attack_targets_of_type`; the die
prompt reads ARCANE MIRRORING through `execute_granted_attack`'s new `opts` pass-through); move →
`{ action = "move" }` → `Phases._prompt_granted_move` (free hits for leaving engagement, Overwatch,
SPD clamp all apply — verbatim Relentless Surge); skill → `{ action = "ap_action", ap_budget =
def.ap_cost, skipped = true, lent_skill = { name, level } }` → `Phases._prompt_mirrored_skill` → the
granted skill-target picker (every lendable 1-AP skill needs a target) or the door. Every prompt
raises on `unit.owner` = the caster. The swift's latched `finish_swift` is each helper's `continue`;
it restores the movement ring to the active unit (the drain's terminal, which this path bypasses,
used to be the only restore) and then `resolver_done`. 🔴 **The lent entry is CLOSED on every exit**
(`entry.closed = true` in `_prompt_mirrored_skill`'s `done_once`): the ap_action door filters on
`closed` and deliberately ignores `skipped`, so a cancelled / refused lend left open was picked up by
the NEXT mirror onto the same ally ("unit lacks skill: <the second skill>", 3 echo for nothing) and was
spendable by a direct door call for the rest of the enemy's activation. Entrap the Mind relies on
`_run_granted_ap_action`'s closers for this; the mirror does not route through it.

**Lending.** `entry.lent_skill = { name, level }` satisfies the has_skill gate for THAT name only, at
two sites: `Actions.execute_granted_ap_action` (`is_lent`) and `APSkills.use_skill_from_grant` (reads
the lent level; every other grant keeps `has_skill`). `use_skill_from_grant` touches no
`current_activation` field, and the six lendable resolvers (Heal, Wild Strike, Swap Spellbound, Sweep,
Bombardment, Spirit Master) read nothing from the enemy's activation; Heal's `once_per_ally` read is
keyed on enemy-owned ids and cannot collide.

**Residuals, recorded.** (1) Four of the ten 1-AP skills are NOT mirrorable and the card is withheld
on those triggers: Curse / Pray (`cap_per_level` lives on the actor's activation), Battle Cry / Spell
Focus (`_GRANT_EXCLUDE_EFFECT`: both write onto `State.current_activation`, i.e. the ENEMY's). (2) A
granted 1-AP sub-action inside Adrenaline / Unstoppable Rush spends the GRANT's budget and does not
emit — only the active unit's own paid actions do; owner may overrule. (3) A move whose mover died, or
an action after which the activation ended, opens no window. (4) The mirrored attack through
`_resolve_free_attack` provokes no §6.6 free hit for a ranged shot while engaged — the gap every
granted attack has. (5) The chain re-check (`after_reactive`) offers a SECOND copy against the same
trigger — pre-existing, rules-plausible, driven live. (6) The physical click doors
(`onUnitTargetClick`, the `granted_move` drop, `UI_Decision.resolve`) do not check the clicker's seat
against `pending_decision.player_key` — with hot-seat off the ENEMY can answer the caster's mirror
prompt; pre-existing for every granted prompt (Disembody reached it first), not fixed here.
**S70 (register B-7 CLOSED): `onUnitTargetClick`, `onUnitActivateClick` and every standee drop door now gate
through main.lua's `_drop_owner_ok` (the HUD predicate's mirror); `UI_Decision.resolve` stays unchecked — it is
the resolution step the gated handlers call, not a door.** (7) The
`base_spd == nil or "-"` guard in `mirror_candidate_ok`'s move arm is mutation-equivalent while Combat
is loaded (`effective_stat` already returns 0 for both) — kept for the Combat-less load.
(8) `Spells.has_granted_action`'s "ownership disjointness" sentence is narrowed: a Disembody defender
can be the same unit as a later mirror's ally; ORDER (the activation list is scanned first) keeps that
correct, not disjointness.

**Pinned by** `spec/s57_ca39_mirror_spec.lua` (50 examples: the three emitters' gates, the offer per
kind, resolution through the real prompts for each kind, lending at both gates, the resolver contract,
review round 1 — closed entry / second mirror / ring / pcall'd clear / prompt titles — and the
verifier round: type narrowing, both latches, the resolution re-check), the rewritten mirror blocks of
`spec/effects/spells_swift_spec.lua` and `spec/s28_echo_sarstan_spec.lua` (the beacon pin is
card-specific again: `(arcane_mirroring): die roll could not be prompted`), `spec/s33_stage_f_spec.lua`
(any enemy, not the actor) and `spec/s33_stage_de_spec.lua` (the two new headline shapes).

## G26 — The reinforcement rule has ONE rim-to-rim predicate, and a spell that deploys "as a reinforcement" measures the same metric and refuses an overlapping point (S58 / CA-21, D-13 for Answer the Call)

**The predicate.** `Movement.validate_reinforcement(position, owner, placed_radius)` — within
`Config.REINFORCEMENT_RANGE` of an owned, previous-round, unengaged-or-Rally unit, measured RIM-TO-RIM
through `Movement.rim_distance_position(uid, position, placed_radius)` (the anchor's base off via
`Bridge.get_base_radius`, the placed base off via `extra_radius`; `placed_radius` defaults to 0.75",
the no-standee fallback). It returns `{ valid, reason, closest_uid, closest_rim }` so a door can tell
the seat which way to nudge, and the number it prints IS the number the verdict was made on. Headless
(no Bridge) the anchor's base reads 0 — stricter than live play, never looser. It is bot- and
spec-callable; until S58 it measured centres and had no caller, while the deploy door ran a private
rim copy as a bridge file-local (register S-16 then recorded the ring as "a visual approximation" of
the centre rule — backwards).

**The door delegates.** `_validate_reinforcement_rim` (bridge, file-local) only reads the dropped
standee's radius and calls the predicate; `Bridge.validate_placement` (round 2+) is unchanged in
verdict and text. Pinned by a SPY (`spec/s58_ca21_reinforcement_spec.lua` B1), not by a text match —
two copies of the same text pass a text match. `Bridge.show_reinforcement_anchors` paints the same
eligibility.

**Answer the Call.** Both doors — the def's slot-3 `position_filter` (the seat's drag) and
`_resolvers["answer_the_call"]` (a scripted array) — ask ONE helper, `Spells._answer_the_call_point_ok
(ally_id, dest)`, in this order: (1) rim-to-rim within `Config.REINFORCEMENT_RANGE` of the ENGAGED
ally via `Movement.is_within_position`'s two-sided form (the predicate above cannot be called — it
refuses an engaged anchor — so the card measures the same metric with the same `+0.001` epsilon
through the same primitive); (2) the point's base overlaps no unit's or husk's base —
`Bridge.worst_overlap(dest, radius, nil)`, public since S58 with a fourth return (the obstacle's id),
its unit loop guarded `not placed_guid or …` like its husk loop — refused by the obstacle's CARD NAME
("overlaps Citadel Crossbowman's base" / "overlaps a husk's base"; never a raw id, the `_refuse_side`
convention). The resolver refuses BEFORE the unit's echo and the hand removal (the spell's own cost is
already spent by `play_spell`; the card is discarded; the unit card stays). A picker refusal spends
nothing and re-raises the slot.

🔴 **The summoned unit has no standee when the point is judged** (`Spells._deploy_unit` claims one
asynchronously, after the resolver), so its base is ESTIMATED from the ally's live standee —
`Bridge.get_base_radius(ally.guid)`, the same model family. S58's review found a fixed 0.75" here let
the accepted band start 0.4" INSIDE the ally's real ~1.15" base and refused 0.4" of legal rim on the
far side (`bridge.lua` S30 F2 already rules that nothing may quietly substitute 0.75" for a measurable
radius). Residual, recorded on D-13: a claimed standee of a DIFFERENT model size (the Revenant's read
1.309" live beside the 1.15" class) can still overlap by the difference; and a headless ally (no
standee, 0.75") under-estimates for the same reason. Nothing nudges the model after the claim.

**What is NOT covered (unchanged):** the anchored position slot has no battlefield-bounds clause
(only the free variant does — audit CA-1's family); every other deploy-point def still has no
overlap test (D-13 stays PARTIAL); the predicate still has no bounds clause (CA-1).

**Pinned by** `spec/s58_ca21_reinforcement_spec.lua` (20: the rim predicate's metric, boundary,
placed and anchor radii, closest-anchor report, the four anchor clauses through the rim form; the
delegation spy and the dropped standee's measured base reaching the predicate (verifier M7); the summoned-base estimate at 1.15; the guid-less obstacle; and Answer the Call at
both doors on five point shapes, by name, with echo), plus the moved fixtures in
`spec/s35_channel_defs_spec.lua`, `spec/movement_spec.lua`, `spec/effects/skills_spec.lua`,
`spec/effects/spells_spec.lua`.


**S64 amendment (G32).** The anchor clause's "unengaged" is a DISTANCE read now (engagement no longer requires
line of effect): a unit within 1" of an enemy across a pillar or around a corner cannot anchor (unless Rally).

## G27 — A unit's base radius has ONE accessor, terrain measures the real base, and a charge is judged on its FINAL landing point (S59 / CA-18, CA-20)

**The accessor.** `Movement.base_radius_of(entity, headless_default)` is THE read for "how big is this
base", in inches, for a unit id or an entity table (unit / husk / anchor) with a `.guid`: (1) an explicit
positive `entity.base_radius` wins — an override for specs and headless drivers, with NO production
writer; (2) with Bridge loaded, `Bridge.get_base_radius(entity.guid)` decides — the per-guid cache Bridge
already keeps, so nothing is copied onto the unit and a re-bound standee (Gift of Flesh rewrites
`unit.guid`) can never read stale; Bridge owns the nil / empty-guid case (its own 0.75"
`FALLBACK_BASE_RADIUS_INCHES`); a ZERO read is honoured (the suite's zero-width-base fixtures in the s43 /
s44 specs put centres where the rim arithmetic must read them; every inlined site honoured it too, 0
being truthy); a nil / non-number / negative read is 0.75"; (3) without Bridge, or for a nil / unknown
entity, `headless_default` — 0.75" unless the caller's documented headless value differs:
`rim_distance_position` and Rush of Salvation's defender read pass 0 (G26: the unit's own base reads 0
headless, stricter never looser); the summon ring passes `SUMMON.BASE_RADIUS_INCHES`. Every inline
`(Bridge and Bridge.get_base_radius and Bridge.get_base_radius(x.guid)) or 0.75` read outside
`bridge.lua` was collapsed onto it — movement, phases, terrain, endgame, spells, spells_swift, legacies,
skills, templates — and `spec/s59_ca18_ca20_base_radius_spec.lua` D1 fences the shape out of every file
in `lua/_build_order.txt` except `bridge.lua` (a code line is judged whole; a pure comment line is not).
`State.add_test_unit` keeps `opts.base_radius` (it used to drop the key, so the one spec that set it was
silently reading the default).

**Two rules the accessor does NOT absorb, by design.** A HUSK with no standee sweeps at
`Placement.HUSK_BASE_RADIUS` (0.4") with or without Bridge — `Movement.has_clear_charge_path`'s husk loop
branches on the guid itself, so it agrees with `Bridge.worst_overlap`'s husk loop about one and the same
husk (`Endgame.spawn_husk` can mint a guid-less husk when the tray is empty). And bridge.lua's own rim /
overlap readers (`rim_distance_inches`, `within_rim`, `worst_overlap`, `_check_no_stacking`,
`_placed_standee_radius`) read the standee directly and never see an explicit `base_radius` override —
the override is a spec affordance, not a production value; a spec that sets it and then asks
`Movement.is_within` measures the standee.

**Terrain (CA-18).** `Terrain.is_on_terrain` and `Terrain.can_deploy_on_concealing` measure
`Movement.base_radius_of(unit)` — before S59 they read `unit.base_radius or 0.4` with no writer of
`base_radius`, a 0.4" base against standees that read 1.15"–1.53" live, so two thirds of a real base's
rim was invisible to EVERY terrain skill: Boosting's stat, both Hazardous ticks (activation start and
`on_move_resolved`), Obscuring's shooter exemption, Arcane's echo discount, Nature's Wrath's target set,
and the Ambush-on-Concealing predicate (whose only live caller, `Bridge.ambush_deploy_ok`, already
measured the standee). §9.2 ("ANY part of its base") is now the rule at every one of them. The radius is
converted inches → TTS units like the module's sibling readers (inert at `SCALE_FACTOR` 1).

**Charge (CA-20).** `Movement.validate_charge_destination(unit_id, target_id, dest)` → `{ valid, reason,
blocker }` is ONE predicate for a charge's landing point: (1) the straight-line rule
(`has_clear_charge_path`, charger and target excluded — models and husks against the rim-swept band,
tall / short regions against the CENTRE LINE only, audit CA-16), the executor's historical reason text
kept byte-identical; (2) NEW: the charger's base at `dest` overlaps no tall / short region
(`Terrain.circle_overlaps_region(dest, r, KIND_TALL_OR_SHORT)`, `validate_move`'s wording: *"destination
overlaps obstacle <card>"*). Pair it with `Movement.validate_charge` (the per-TARGET gate); a bot's
legality oracle for a charge is BOTH calls. `Phases._action_charge_execute` runs
`Bridge.clamp_to_no_overlap` FIRST and the predicate on the NUDGED point — the S59 review's MAJOR: the
raw-drop order let the ≤ 0.5" nudge away from the target push the base into a rock after the check had
passed; move and shift already clamp before they validate. The nudge is committed (standee moved, line
printed) only after the predicate accepts. `Movement.can_charge_any` (Frenzied's "if able") calls the
predicate for its direct-approach stop point, so it now answers false where that landing clips a region —
a flanking landing might still be legal (conservative, as its doc says). *S92: the predicate gained a fifth, LAST
clause — line of effect from the landing to the target's base — so a charge with no LoE is refused at the door for
every seat; see G48.*

**Flying is NOT exempted from clause 2, deliberately.** §15 / CA-19: a flyer may pass OVER an obstacle,
not END on one, so the clause is right for flyers; it is `validate_move`'s Flying bypass that wrongly
waives its destination check (CA-19's fix is on the move side; the pass-over exemption belongs in clause
1's model sweep when CA-19 lands). Until then a flyer can be refused a charge landing it could reach with
a move.

**Residuals, recorded here, not carry-overs:** a 0 cached from a zero-bounds standee read is honoured
everywhere now (Tempest's `path_radius` and the summon ring used to refuse it) — no production input
caching 0 has been constructed; `Endgame.free_husk_position_near` still spaces husk-vs-husk on the 0.4"
constant; bounds (CA-1 — closed S61, G29), swept width against terrain (CA-16 — closed S60, G28) and the
deploy door's own region test were untouched by S59.

**Pinned by** `spec/s59_ca18_ca20_base_radius_spec.lua` (29: the accessor's three rules incl. the zero
read, the nil-guid Bridge case, the headless default and `add_test_unit`; the husk no-standee rule; Rush
of Salvation's defender read at 0 headless (verifier M17); the executor's path-blocked line byte-for-byte;
terrain at a rim-only overlap by standee, by override and headless, the Hazardous tick through the real
`on_move_resolved` handler, the Concealing door; the charge predicate's two clauses and reason texts, the
executor's refusal before AP with snap-back and re-prompt, the NUDGE case, `can_charge_any` by geometry
and by spy; the D1 / D2 fences), plus two `phases_spec.lua` harness stubs that gained the new functions.

**Amended S60 (G28).** Three sentences above are superseded: the charge sweep now tests regions against
the swept BASE, not the centre line (CA-16); the TARGET is no longer excluded from the landing judgement
(clause 3 of G28, for every charger); and Flying reaches the charge path (clause 2 is skipped for a flyer,
clauses 1, 3 and 4 are not). The clause order is also now region-at-destination first. G28 is the
current statement of `Movement.validate_charge_destination`; G27's accessor, terrain and nudge-first
paragraphs stand.

## G28 — Flying passes over, it never ends on; the charge target is never crossed; a mover's swept BASE is what terrain blocks (S60 / CA-19, CA-16)

**Flying (CA-19).** `Movement.is_flying(unit_id)` is the movement layer's one read of the skill (the
Hazardous immunity in `terrain.lua` and the grant guard in `registry.lua` read it directly — different
semantics, left alone). What it buys is the PATH and nothing else: in `Movement.validate_move` and
`Movement.validate_charge_destination` a flyer skips the swept-path clause entirely
(`Movement.has_clear_charge_path(…, { fly = true })` answers true without sweeping units, husks or
regions — §15 / SKILL_DB "while moving, this unit can pass over any obstacle"; husks and short obstacles
included, §9.1 "all units and husks are obstacles") and `validate_move`'s LoE line stays bypassed. A
flyer may NOT end on anything: the destination-vs-region clause (`Terrain.circle_overlaps_region`) now
applies to everyone (before S60 it sat inside the walker branch, so a flyer could legally end its move
with its base inside a tall block), and a flyer's destination is additionally tested against every model
and husk by `Movement.position_blocked_by_model(pos, radius, exclude)` (a circle-vs-circle read with the
same radius sources as the sweep; a walker gets the same guarantee from the sweep's clamped endpoint).
`validate_charge` is unchanged: a flyer still needs LoS to its target. Frenzied's "if able"
(`can_charge_any`) inherits all of it.

**The charge target (owner's choice, S60, for ALL chargers).** The audit called the FAQ's "cannot end
charge behind the target by flying over them" moot; it was not flyer-only — the sweep excluded the
target for everyone, so a walker's straight line could cross its own target's base too. One rule now,
clause 3 of the landing predicate: the closest approach of the target's centre to the segment from the
charger's origin to the landing must not be less than `r_charger + r_target −
Config.PLACEMENT_AUTOCORRECT_TOLERANCE` (0.5"). The slack is a ruling, not an accident: §6.4 allows
"minor adjustments around obstacles", the executor nudges a drop by that same tolerance, and without it
a base-touching landing BESIDE the target (clip 0.033") — exactly the point `Bridge.clamp_to_no_overlap`
*S128 (owner call 2026-11-15, RB p12 Charge Example 2): flank landings are REFUSED now (clause 3b, `Movement.on_charge_trajectory`); the S60 sentence below about flank landings is overridden.*
nudges every side drop to — was refused (S60 review, three lenses). Straight-in, touching and flank
landings pass; a landing through or past the target does not; the reason reads *"cannot end a charge
through or behind the target (the straight line crosses <id>)"*. The target stays excluded from clause
2's model sweep so the slack applies to it and to nothing else.

**The landing predicate, in order.** `Movement.validate_charge_destination(unit_id, target_id, dest)`
→ `{ valid, reason, blocker }`: (1) the charger's base at `dest` vs tall / short regions (*"destination
overlaps obstacle <card>"*) — first, so a rim clip keeps its specific reason (the band in clause 2 sees the
same clip at the end of the capsule); (2) the swept path for walkers (*"could not draw straight line to
the point you chose (blocked by <x>)"*, byte-identical to 2H); (3) the target clause above; (4) a
flyer's base at `dest` vs models and husks (*"destination overlaps <id>"*). `validate_move` runs the
same order: region-at-destination, then the path (walkers) or the model-at-destination read (flyers).
The executor still nudges first and judges the nudged point (G27).

**The band (CA-16).** `Terrain.band_blocked_by_region(a, b, radius, kinds)` is a capsule-vs-polygon test
and is what `Movement.has_clear_charge_path`'s region arm calls (a source-scan fence keeps the centre-line
call out of that function). §6.2: a base cannot squeeze through a gap narrower than itself — the Astarian
Pathways corridor between its two tall blocks measures 2.50" live. Per region: if the origin CENTRE is
inside, the region is skipped (the unit can leave — unchanged); else if the origin BASE overlaps it (a
deploy can leave a rim clipping a block — since S62 a forced move cannot create one, only preserve it, G30),
that region is tested with the centre-line rule only, so the unit can leave but not cross; else the capsule — the segment intersects the
polygon, or the closest approach of the segment to any edge is ≤ the radius (a tangent counts, as it does
in `Geometry.circle_overlaps_footprint`). Flyers skip it. Shift keeps the centre line by rule (§6.5 grants
a shift exactly that squeeze); `has_los` / `has_loe` / `has_shift_los` stay lines. A region blocker is
reported by its CARD NAME, not its GUID — the band makes terrain refusals common and a player reads the
line (*"path blocked by Astarian Pathways"*).

**What a bot must know.** A charge's legality is still two calls (`validate_charge` +
`validate_charge_destination`); the predicate is now complete for flyers (before the S60 fix round it
accepted a flyer landing dead on a bystander). A move is judged as ONE straight capsule: a walker that
could curve round a block's corner is refused when the straight capsule clips it (the known
straight-line simplification, now widened to terrain corners — Tier Z pathing). The band's cost is still
the chord. *S80: superseded by G46 — a blocked chord is answered by a curved witness path, every segment
of which this same capsule judges; the cost is the path's length.*

**Residuals, recorded.** `Endgame.free_husk_position_near`'s "a blocker at the origin blocks every
destination" is walker-only now (a flyer escapes). `position_blocked_by_model` is CA-2's shift-endpoint
read (wired there in S61, G29). A unit already clipping a region at its origin may cut into that same region
mid-path as long as the centre line and the destination are clear (exemption 2, intended). No pool
standee is wider than the live corridor (radii read 0.591" / 0.886" this session), so the corridor case
is pinned by specs, not driven.

**Pinned by** `spec/s60_ca19_ca16_flying_band_spec.lua` (F0–F12 incl. F6b / F6c, M1–M5, B0–B10 incl.
B4b, D1–D2), the amended S59 C1 / C9 and `movement_spec`'s two blocker names; verified by the S60
mutation round (`docs/progress/phase_2av.md`).

*(S61 housekeeping: G27's two closing paragraphs — its residuals and its "Pinned by" — had been left
below this contract by the S60 edit; they are back under G27, above the S60 amendment.)*

**Amended S61 (G29).** The landing predicate has a clause 0 now (the base fully on the battlefield) and
the executor re-measures melee reach and 2×SPD on the FINAL point; `validate_move`'s order gains the
bounds clause before the LoE line. G29 is the authority for the edge.

## G29 — The battlefield edge is a tall obstacle for every destination, the doors pull a small overhang in, and a shift may not END on a model (S61 / CA-1, CA-2)

**The rule (CA-1).** §9.1: "Anything outside the battlefield is a tall obstacle." `Movement.base_in_bounds(pos,
radius)` → `inside, overhang_inches` is the strict test — the base fully inside `Config.BATTLEFIELD_BOUNDS`
(±15), a NaN or unreadable coordinate reads OUTSIDE — and it is a clause of every destination predicate:
`Movement.validate_move` (after the speed / shape checks, before the LoE line; walkers and flyers alike,
§15's "never ends on"), `validate_shift` (after the speed check), `validate_charge_destination` (clause 0,
before the region clause), `validate_reinforcement` (before the anchor scan — the round-1 door had the
test since 2H in `_full_base_in_zone`; the round-2+ door answered on the rim rule alone, so a
reinforcement 2" over the edge beside an edge anchor deployed off-board: measured live on the S60 build),
Trample Through's two layers and `Spells._answer_the_call_point_ok` (the reinforcement-by-spell door; the
generic position slot only tests the CENTRE ± 0.5" — since S62 Dimension Breach and Mind Harvest carry their
own base clause, Back for More places at the nearest in-bounds point, and a Place / a forced slide read the
edge too: `Movement.place_point_ok` / `forced_move_stop`, G30). The board is convex, so a straight
move between two fully-inside bases never leaves it: the DESTINATION is the whole rule, no path test *(for the chord; since S80 a curved witness path also keeps
every waypoint's base on the board, G46)*. The
reasons: *"destination off the battlefield"* (move / shift / charge), *"standee base not fully on the
battlefield"* (reinforcement — the round-1 door's wording; this refusal carries no `closest_uid` /
`closest_rim`, there is no direction to nudge in but "onto the board"), *"Trample Through: that point is
off the battlefield"*, *"Answer the Call … is not fully on the battlefield"*.

**The doors (owner's choice, S61: the deploy door's envelope).** `Movement.clamp_base_to_bounds(pos,
radius, tol)` → `pos, was_clamped` pulls a base overhanging an axis by at most
`Config.PLACEMENT_AUTOCORRECT_TOLERANCE` (0.5") to edge ∓ radius on that axis and leaves a deeper overhang
UNCHANGED (on either axis) for the predicate to refuse — the `clamp_axis` shape of
`Bridge.clamp_to_deployment_zone`, minus its refusal. `Phases._apply_move_clamps` (shared by `_action_move`
and the granted-run resolver), `_action_shift` and `_action_charge_execute` run it AFTER the SPD clamp and
BEFORE `Bridge.clamp_to_no_overlap` (deploy's order: edge first, residual overlap after) and print *"Move /
Shift / Charge pulled onto the battlefield"* in the clamp cyan; the UI place-confirm runs it in round 2+
when the arc clamp has given up (*"Placement pulled onto the battlefield"*). The predicates never call it:
a bot reads the strict test and aims at edge − radius itself. The charge door COMMITS its pull (standee
snap + line) only after the landing predicate accepts, like its overlap nudge; the move and shift doors
print and snap at once, like their own nudges (the deploy door has the same shape; the overlap nudge can
push a just-pulled base back over the edge, in which case the predicate refuses — recorded, cosmetic).

**Reach and 2×SPD are re-measured on the FINAL charge point (S61 review, lenses A + B).**
`_action_charge_drag` measures both on the RAW drop; the pull and the nudge move the landing afterwards.
A charger wider than its target, pulled to edge − r beside it on the same edge, used to end OUT of melee
reach with 2 AP spent and the bundled attack failing; a charger whose origin overhangs the edge (before S62 a
forced move could leave it there; since G30 only an older overhang can persist) is pulled AWAY from its
origin and could exceed 2×SPD. The executor now refuses
both on the final point, after the landing predicate (so a rules reason keeps precedence) and before any
commit or AP: *"Invalid charge: the landing is out of melee reach of <card> (x" > 1")"* / *"… the landing
exceeds 2xSPD"*. Neither is a clause of `validate_charge_destination`.

**The shift endpoint (CA-2).** §6.5: a shift "CAN squeeze through spaces narrower than its base, as long as
it ENDS in a valid position" — a position on another model or a husk is not one (§9.1). `validate_shift`
now ends with `Movement.position_blocked_by_model(dest, radius, { [uid] = true })` → *"destination
overlaps <id>"* (the read `validate_move`'s flyer arm makes); the LINE stays unit-blind (register row S-8).
Trample Through's filter and resolver mirror it (*"Trample Through: the ally cannot finish on another
model"*): the card waives units on the LINE only ("pass over"), never as a landing, and husks are not
units (S61 review, three lenses — the ally used to be parked on top of a surviving trampled unit). Live the
drag door already refused deep stacks through `Bridge.clamp_to_no_overlap` on both builds; the predicate
is what changed (`validate_shift(uid, enemy.position)` read true on S60, false on S61), which is the
bot-facing half the audit named.

**What a bot must know.** Every destination predicate is strict at the edge: aim at `edge − radius` (and
read the radius first — 1.181" on the Thundersteps standee this session). The doors' pull is a drop
convenience of ≤ 0.5"; a composed answer gets it too (the move door's `_apply_move_clamps`), but the
reinforcement answer through `State.resolve_decision({ staged_idx, position })` does NOT (no clamp on
that path) and the placed radius on that path is the 0.75" fallback (no `standee_obj`). A charge answer
should expect the final point to differ from the one sent by up to 0.5" in two ways (edge, overlap) and
reach / 2×SPD to be judged on the final point.

**Residuals, recorded here, not carry-overs.** *(Two of these closed in S62, G30: forced moves and
`Movement.teleport_unit` no longer clamp the centre — a slide stops at edge − r and a Place is refused; and
Dimension Breach / Mind Harvest / Back for More read the base against the edge — B-17 closed.)* The move / shift doors' pull line can
precede an edge refusal when the overlap nudge pushes the base back out (the deploy door's own shape).
`validate_shift` and `validate_charge_destination` refuse a NaN destination as *"not a position"*
(`Movement.finite_xz`) before any geometric clause can give it a misleading reason.

**Pinned by** `spec/s61_ca1_ca2_bounds_shift_endpoint_spec.lua` (48: A1–A7 the primitives; V1–V8 the
predicates incl. a flyer, the exact-edge control, the reinforcement pair and Trample's two layers; S1–S4 the
shift endpoint and its two controls; D1–D8 the three doors' pull / refusal pairs, the charge's deferred
commit and the granted run; F1–F4 source fences; R1–R12 the review round: every side of the board, the
deep west overhang, NaN in the clamp, the keyed shape, "not a position", the no-anchor reinforcement,
Trample on a unit and on a husk, Answer the Call off-board, the charge drag's reach and 2×SPD re-checks,
the snap spy, the UI round-2 pull; Rv1–Rv5 the verifier round: the pull by the unit's OWN radius at the
move and shift doors and by the staged standee's guid at the UI door, a short shift, no round-1 pull), the
amended S57 3a (its granted move ended at z = 15) and the amended
Trample immunity example in `spells_spec` (its trampled bystander sat 0.5" from the destination); verified
by the S61 mutation round (`docs/progress/phase_2aw.md`).

## G30 — Forced movement STOPS ON CONTACT; a Place needs ROOM; a Swap needs room both ways (S62 / CA-17, B-17)

**The rule (CA-17).** §14.5: forced moves "still respect obstacles"; a push or pull is "traced along a
straight line through both units' centres — if the pushed/pulled unit contacts any obstacle, movement stops
immediately"; a Place / Swap "uses the model's centremost point; if no room for the base, the owner places it
at the nearest valid point". §9.1's obstacles: every unit and husk, tall AND short terrain (§6.2), and the
battlefield edge. Before S62 `Movement.force_push` / `force_pull` / `teleport_unit` read none of them and
clamped the CENTRE to the bounds.

**The slide.** `Movement.forced_move_stop(uid, dir_x, dir_z, max_inches, opts)` → `{ distance_inches,
stop_pos, blocker_id, blocker_kind ("unit" | "husk" | "terrain" | "edge" | nil), requested_inches }` is THE
stop computation and the bot's oracle for where a push ends. The first contact along the ray wins: the edge
per axis (where centre ∓ r meets the bound the unit moves toward; an origin already overhanging that bound
in the direction of motion stops at 0; moving away from an overhang is free, and a base over one edge may
slide parallel to it — recorded); every unit and husk by ray-vs-circle of `r + r_other` with the radius
sources of `position_blocked_by_model` (a model the base ALREADY overlaps at the origin is skipped when the
motion is away from it — a knockback starts in contact with its attacker — and stops the move at 0 when the
motion is toward it); every tall / short region through `Terrain.first_region_contact` (a 0.05" scan plus 12
bisections; a region the centre starts INSIDE is ignored only until the base clears it; a region the rim
already clips may not be clipped DEEPER — the centre's distance to the polygon may not shrink — which is NOT
the band's centre-line rule, because 58 of the 69 shipped region polygons are concave and the centre-line
rule let a base slide into another arm). The stop is backed off 0.001" so the final base reads "touching",
never "overlapping". `force_push` and `force_pull` slide to it (the pull is min(requested, len − standoff,
stop); Pull's standoff of `r_a + r_b + 0.25` is wider than contact by design), snap the standee, update
engagement, fire `on_move_resolved` with `stopped_by` / `stopped_kind`, and print *"<card> pushed 2.5" of 4"
— stopped by <blocker>"* in the clamp cyan when the clip is at least 0.05", or *"<card> cannot be pushed —
blocked by <blocker>"* when nothing moves — in which case nothing is written and no event fires. The
Knockback / Pull PROMPT is unchanged (owner's choice, S62): the picked number is "up to", the engine clips.
Heartstab Blast pushes its victims farthest-from-the-ally first (ties by id), a stated order now that
pushes can block each other.

**The Place.** `Movement.place_point_ok(uid, dest, opts)` → `ok, reason`: a non-position; *"destination off
the battlefield"* (`base_in_bounds`); *"destination overlaps <id>"* (`position_blocked_by_model`, the mover
and `opts.exclude` skipped); *"destination overlaps obstacle <card>"* (`Terrain.circle_overlaps_region`,
tall + short). `Movement.teleport_unit` refuses through it and never clamps; the Teleport skill passes the
reason to its callback (`use_skill` refunds the 2 AP) and — because `use_skill` resolves the skill's provoked
FREE HITS before its resolver — the Teleport DOOR (`Phases._prompt_skill_position`) judges the same read
BEFORE anything is spent, after its overlap nudge and after the G29 pull (*"Teleport pulled onto the
battlefield"*): a refusal prints *"Teleport: <reason> — drop again."*, snaps the standee home and re-asks
without counting. Telekinesis' `position_filter` reads the same three clauses (its "ignoring obstacles" is
the PATH) and its resolver prints `teleport_unit`'s reason on the scripted path. The owner re-picks: no
nearest-point search is built.

**The Swap.** `Movement.swap_fit_ok(a, b)`: room for each base at the other's point, both swappers excluded.
Amblis Transposition (slot-2 `candidate_filter` + resolver, through `Spells._amblis_fit_ok`) and Swap
Spellbound (the `spellbound_allies` filter + resolver, AP refunded) refuse an unfit pair: *"<a> would not fit
at <b>'s position (<reason>)"*. The review found Swap Spellbound; the plan's inventory had seven emitters,
there are eight (Knockback generic, Thunderous Devastation, Heartstab Blast, Pull, the Teleport skill,
Telekinesis, Amblis, Swap Spellbound).

**B-17 (the scripted deploy points).** Dimension Breach and Mind Harvest carry a `position_filter` — the
deployed BASE fully on the battlefield at `Spells._unclaimed_base_radius()` (the headless 0.75": the standee
is claimed after the deploy — a wider standee can still overhang by up to ~0.78", recorded) — mirrored in
their resolvers before any charge or steal (*"<card>: that point is not fully on the battlefield"*). Back for
More, which has no seat pick, deploys at `Movement.nearest_in_bounds(pos, r)` (the centre clamped into
`[min + r, max − r]`; models at that point are not judged — the enemy just vacated it, recorded).
`Movement.clamp_to_bounds` is gone and fenced out of the whole build order.

**What a bot must know.** A knockback / pull answer of N moves UP TO N: read `forced_move_stop` first (or the
result's `moved_inches` / `stopped_by`); an answer whose push is blocked at 0 still resolves the prompt and
the attack goes on. A push from exactly the source point goes +x. A Place answer is refused with a reason
(`{ moved = false, reason }`; the Teleport door re-asks; Telekinesis' filter refuses before the echo). A
swap candidate list already excludes unfit pairs. G28's band and G30's stop apply different origin rules to
a clipping base (centre line vs "no deeper"): a bot judging a MOVE uses the band, a PUSH the stop.

**Pinned by** `spec/s62_ca17_forced_movement_spec.lua` (73: A1–A25 the stop incl. the review round's exact
back-off, the concave L, the centre-inside exemption, a husk with a guid, `opts`, the shallow slant, NaN, and
the verifier round's Av1–Av3 — a blocker's own radius, a negative distance, a U crossed arm to arm; B1–B16 +
B5b / B8b / B14b / B14c the writers and the place read; C1–C14 + C12b / C13b the emitters incl. the Teleport
door, Swap Spellbound within range and both swap directions, Heartstab's order; D1–D5 + D3b B-17 incl. Back
for More through the real `enemy_defeated` window and the Mind Harvest resolver; F1–F3 fences), the five amended fixtures (each a physically impossible board the new rule exposed:
stacked bases in `s35_thunderous_devastation_spec`, `spells_spec`'s Amblis, `s31_wave1_defs_spec`,
`movement_spec`'s teleport) and the S62 mutation round (`docs/progress/phase_2ax.md` §5).

**Amended S63 (G31).** A swap now fires two forced `on_move_resolved` events (`Movement.fire_swap_moves`,
`force_type = "swap"`), so a unit swapped onto a Hazardous piece ticks; a bot predicting the board after a swap
reads them like a teleport's.

## G31 — "Entering" Hazardous terrain is the swept BASE along the chord; a shift, a Place and a Swap are hops; every move event says where it came from (S63 / CA-22, ruling R-S63-1)

**The rule (CA-22).** `SKILL_DB["Hazardous"]`: *"non-flying units entering or starting their activation on this
terrain suffer 3 damage"*. Before S63 both handlers in `terrain.lua` read presence at one instant
(`Terrain.is_on_terrain` — the base circle vs the piece's footprint — at `on_activation_start` and at
`on_move_resolved` against the already-updated position), so a run straight across a piece that ended on clear
ground was free, and no `on_move_resolved` payload carried the pre-move position.

**The path read.** `Terrain.base_path_enters_terrain(pos_a, pos_b, radius, entry)` is true when a base of
`radius` swept along the straight chord overlaps the piece's FOOTPRINT (the card polygon — Hazardous is a skill
of the piece; the regions are the obstacles, G28) at some point it did not at the origin. Judged PER POLYGON of
the footprint (a probed footprint is one convex hull per blob, so a piece can be several disjoint polygons):
the origin base overlapping that polygon means the unit is leaving or shuffling, not entering it; otherwise the
chord intersects it, or the chord's closest approach to one of its edges is within `radius` (a tangent counts,
as it does in `circle_overlaps_footprint`). Nil / NaN positions and a piece without a footprint read false. The
chord is the path (Tier Z pathing is still open; a curve cannot be represented). *S80: superseded by G46 —
a payload carrying a witness `path` is judged per segment (`Terrain._payload_path`); leaving the piece and
coming back onto it is entering.*

**The payload.** Every production `on_move_resolved` carries `origin` (a COPY of the pre-write position —
`Movement.copy_xyz`, the one public position copy; `phases.lua` keeps a guarded delegate because its spec stubs
`Movement` partially) and `traversal`: `"base"` when the unit physically swept the chord — the paid move, the
charge's run, both granted-move doors, push / pull (`_commit_forced_move`), Rush of Salvation's run — or
`"none"` when it hopped — the shift (R-S63-1), Trample Through (its card prints "performs a shift"), a teleport
(`teleport_unit`), a swap. A bare payload (specs, the s21 harness) has neither and is judged at the landing
point, as before S63. `_action_move`'s free-hit-pushed arm emits `"none"` (the push emitted its own event for
its slide; the ledger makes the difference moot inside an activation). A source fence
(`spec/s63…` F1) holds the count at exactly ten emitter sites across the build order, and F1b holds that every
`.position =` writer outside the deploy / setup / snapshot modules sits in a function that fires the event.

**The handler.** `entered = is_on_terrain(unit, entry)`; a landing ON the piece whose `origin` base already
overlapped it is NOT an entry (a push shuffling a unit within the piece is free, exactly as a push carrying it
off is; a bare payload keeps the endpoint rule); the landing half is judged per polygon too (`Terrain.base_lands_entering_terrain`: a unit on one blob
hopping onto another entered it); otherwise with `traversal == "base"` and an `origin` the chord
is judged with the unit's real base (`Movement.base_radius_of`). Everything after is unchanged: Flying is
immune, the `(piece, unit)` ledger holds once per activation (a crossing is one more way to claim the same
slot — a move that crosses AND lands on a piece ticks once; two pieces crossed tick once each; outside an
activation every entry lands), the dual-mode sync / async arms, the defeat pipeline. The async continuation
returns at once for a unit an earlier queued tick already defeated. One chat line per tick, printed BEFORE
`Combat.apply_damage` on both arms, deep amber `{1, 0.6, 0.2}`: *"<card> crosses <piece> — Hazardous 3"*,
*"… enters …"*, *"… starts its activation on …"*.

**Ruling R-S63-1 (owner, S63).** A SHIFT is judged at its landing point only. §6.5's sentence "terrain effects
apply only if the traced shift line crosses through the terrain" is deliberately not implemented for Hazardous:
the owner reads a shift as a hop. Trample Through follows the ruling (the review's catch). A forced slide
crosses what it crosses (the owner's second choice).
**OVERRIDDEN FOR SHIFTS, S128 (owner call 2026-11-15, RB p13).** A shift (and Trample Through) now emits
`traversal = "line"` and Hazardous judges its traced centre line (`Terrain.shift_line_crosses_terrain`); a
shift that only starts on a piece does not cross it. Teleports, swaps and Places stay hops.

**The swaps and Rush of Salvation (the review's catches).** Amblis Transposition and Swap Spellbound wrote both
positions and fired nothing; they fire `Movement.fire_swap_moves` now (two sync forced events, `force_type =
"swap"`, a hop — Overwatch skips `forced`, Trapjaw Chain wants a pull). Rush of Salvation's run — a real move
("perform a move with twice its SPD") — fired nothing either; S63 made it fire a sync `"base"` event marked
`reactions = false` (register S-20, deferred). **Amended S72 (S-20 CLOSED):** the run fires with `continuations` and
no `reactions` flag, the resolver is ASYNC (`return true`, owning `resolver_done`) and yields to Overwatch the Trample
Through way with `Phases._yield_after_move(drain_then_tail, { owns_handoff = true })` — the mark makes
`_resume_after_move` run the stash even when the activation ended inside the Overwatch chain; the one-shot tail arms
the absorb only if the absorber survived (a lethal crossing tick or a lethal Overwatch shot → the attack lands on the
defender). The S-20 premise was wrong: the swift's decision is already cleared when the resolver runs. Two neighbours fixed on
the way: a granted move whose mover a free-hit Knockback pushed is INTERRUPTED at the push spot (R-S52-1, as the
move and the charge already were), and `Phases._drain_granted_actions`' terminal hands the seat off when the
active unit died inside a grant (a granted swap onto lethal Hazardous froze the turn).

**What a bot must know.** `Terrain.base_path_enters_terrain(from, to, r, entry)` over `State.terrain_pieces`
with Hazardous is the oracle for "will this move tick" (since S80 per segment of the move's witness `path`, G46) — once per piece per unit per activation, read the
ledger `State.current_activation.hazardous_applied[guid .. ":" .. unit_id]` first. A shift never ticks
mid-path; a teleport / swap ticks only where it lands; a knockback answer of N may cross a piece on the way.
The event's `origin` / `traversal` are the bot's record of what was swept. A chat line now accompanies every
tick.

**Pinned by** `spec/s63_ca22_hazardous_crossing_spec.lua` (54: P1–P10 the path read incl. the exact tangent and
a two-blob piece; H1–H14 the handler incl. the ledger, the async arm, the line order, the dead-unit line and the
origin-on-piece rule and the per-blob landing (H14b); E1–E14 + E12b / E14b every emitter through its real door incl. the pushed arms, the swaps with Overwatch
and Trapjaw quiet, Rush of Salvation, the handed-off grant; F1 / F1b / F2 fences), the amended terrain_spec
fixture, two in-TTS scenarios (`s63.*`) and the S63 mutation round (`docs/progress/phase_2ay.md` §5).

## G32 — Engagement is DISTANCE ONLY; line of effect and line of sight to a UNIT are traced to ANY point of its base (S64 / CA-23, CA-59)

**Amended S65 (G33):** `Movement.has_los` — and so `has_los_to_base`'s centre line and every rim sample — now
sees units and husks through a GEOMETRIC model layer (the tag-ray layer is gone); `has_loe` / `has_loe_to_base`
stay model-blind (§9.1); the charge declaration carries the Pinpoint opts; the cost figures below predate the
model layer — see G33 for the S65 numbers. The D-20 question is answered: range auras ignore LoE by ruling.

**The rule (CA-23).** §14.6: *"Units within 1" of an enemy are engaged with that enemy."* The §20 glossary
separates the two notions on purpose: *"Engaged: Within 1" of an enemy. (Melee attacks additionally require
LoE to the target.)"* Until S64 `Engagement.update` recorded a pair only when the rim distance was within 1"
AND `Movement.has_loe` between the two CENTRES was clear — so two bases hugging a tall pillar thinner than 1"
(Noxious Fleshgardens' smallest tall region is ~0.5" × 0.75"), or standing around a tall region's corner, were
not engaged: no free hit, a free reinforcement anchor, a free husk claim, an attachment equipped under an enemy's
nose, no Dire tick. **Since S64 a pair is engaged on `Bridge.within_rim(a, b, Config.ENGAGEMENT_RANGE)` alone**
(the centre-distance fallback when the bridge is absent, as before). Line of effect is a MELEE-ATTACK
requirement and bites where a free hit is validated: `Engagement.get_retaliators` already filtered every engaged
enemy through `Combat.validate_melee_attack` (S52), so an enemy engaged across a solid wall is offered no free
hit and one engaged around a corner is.

**The rule (CA-59, found while closing CA-23).** §8: LoS and LoE are traced *"from the center of the originating
unit's base to ANY point on the target's base"*. `Movement.has_los` / `has_loe` traced centre-to-centre, so every
building corner refused a melee swing ("no line of effect"), a shot and a charge declaration ("no line of
sight") at a target whose base was mostly in view. Two 1" bases at (−0.6, −0.8) and (0.6, 0.55) around a corner
at the origin are 0.81" rim-to-rim while the centre line passes 0.125" inside the block — engaged, and now a
legal target.

**The tracer.** `Movement.has_loe_to_base(origin, target, target_radius, exclude)` and
`Movement.has_los_to_base(origin, target, target_radius, exclude, opts)` share one local, `_trace_to_base`: the
CENTRE line first — a line that was clear before S64 is clear now and no sample is traced — and only when it is
blocked, `LOE_RIM_SAMPLES = 32` points on the target's rim (one every 11.25°, about 0.1" of rim on a 1" base),
the first clear one winning; the result carries `via = {x, z}` (the rim point that cleared) or the centre line's
`blockers`. A rim point on the far side can never be clear while the near point on the same ray is not (the near
segment is a prefix of it, and the origin-inside exemption depends on the origin only), so the rim is the whole
search space. A nil / NaN / non-positive radius is the centre line alone. `exclude` and the Pinpoint `opts` ride
every sample. **Resolution, recorded:** a visible sliver narrower than 1/32 of the rim can be missed; the
engine's answer is "blocked" in that case, the conservative side.

**Who reads the base variant (exactly four sites, fenced).** `Combat.validate_attack_geometry` melee LoE and
ranged LoS (so every attack, free hit, Counterattack / Riposte and Overwatch pick, and G22's redirect inherit
it), `Movement.validate_charge`'s declaration LoS (judged AFTER the "already engaged with target" refusal, which
costs no trace), and the `check = "engaged"` arm of `Templates._create_on_activate_aura_handler` (below). The
target radius is `Movement.base_radius_of(target)` (G27). LoS / LoE **to a POINT** — the move's destination line
(`validate_move`), the shift's and Trample Through's `has_shift_los` — stay the centre line: Tier Z (pathing)
owns them. *(S80, G46: the move's line is still a centre line, now judged per segment of its witness path;
the shift is unchanged.)* `Terrain.check_obscuring` also stays a centre line against the Obscuring footprint (a skill text,
"only units ON this terrain can trace line of sight through it"); a target cleared by the any-point LoS can
still read "obscured" — recorded, not changed.

**Dire / Draining Presence (the review's MAJOR).** §8: *"Abilities require LoE."* Until S64 the engagement
definition was these two auras' only LoE gate; with engagement distance-only the `check = "engaged"` arm traces
`has_loe_to_base(source, activating unit)` itself, so a solid wall between the engaged pair blocks the tick and
the AP cap, a corner or a thin pillar does not. The range-keyed auras (`check = "range"`: Noxious Fumes and
kin) have never traced LoE — a pre-existing gap outside this stage, recorded in the register (D-20) for an owner
ruling. Essence Burst (a legacy with no measuring source) and the engagement-keyed spell slots (Pact of Demise,
Answer the Call, Rites of Might, `target_engaged_ally`) read the engaged set as printed and trace nothing.

**What changes for the readers of the engaged set (all walked, all consistent with the printed rules).** A unit
within 1" of an enemy across a pillar or around a corner IS engaged: it cannot anchor a reinforcement (unless
Rally), claim a husk, take an attachment at the deploy door or swap one; a Frenzied unit so placed is not forced
to charge; a charge at it is refused "already engaged with target"; Dire / Draining Presence tick it (with LoE,
above); Pact of Demise, Answer the Call, Rites of Might and `target_engaged_ally` see the pair; Trapjaw Chain is
unaffected (a pull is a straight line that stops on contact, G30); Overwatch now offers a melee swing around a
corner (it picks melee through `validate_melee_attack`); Counterattack / Riposte are range-gated by
`Movement.is_within`, unchanged.

**What a bot must know.** `Engagement.is_engaged(uid)` is a distance read; "can I hit it" is
`Combat.validate_melee_attack` / `validate_ranged_attack`, whose geometry is the any-point trace —
`Movement.has_loe_to_base(from.position, to.position, Movement.base_radius_of(to), {guids})` is the oracle, and
its `via` says which rim point cleared. A blocked centre line costs up to 33 traces (each a `Physics.cast` plus
the region scan); the range test runs first, so only targets in range pay — measured live in S64 (§7 of
`docs/progress/phase_2az.md`).

**Pinned by** `spec/s64_ca23_engagement_loe_spec.lua` (40: N1–N6 engagement distance-only incl. the event and
the "never consults has_loe" spy; A1–A9 the tracer incl. the fast path's single trace, the corner's `via`, the
wall's blockers, the thin pillar, the radius guard, the radius as an input, the Pinpoint opts and the exclude list
on every sample, the ray origin and the rim end point, the position-only primitives unchanged; M1–M7 the
callers; R1–R9 one example per reader incl. Dire through a wall and across a pillar, Draining Presence both ways;
F1 / F2 fences), the inverted example in `spec/engagement_spec.lua`, two in-TTS scenarios (`s64.*`) and the S64
mutation round (`docs/progress/phase_2az.md` §5).

## G33 — Units and husks block LINE OF SIGHT through a GEOMETRIC model layer; the tag-ray layer is gone; Pinpoint sees through units, not husks (S65 / CA-14)

**The rule (CA-14).** §8: LoS is *"blocked by: other units, husks, tall obstacles"*; §9.1: *"All units and husks
are obstacles (... units block LoS but not LoE; husks block LoS but not LoE)"*; SKILL_DB Pinpoint: *"This unit
can trace line of sight through other units."* Until S65 `Movement.has_los` got its model blockers from a
`Physics.cast` ray classified by TTS tags (`tall_obstacle` / `short_obstacle` / `Unit` / `Husk`) that NOTHING on
the table carried — the mod's only tags are `CasterSocietyCard` and the two tray tags — so in the live game no
model ever blocked a line: a shot through three friendly models was legal, Pinpoint could never change an
outcome, and `Movement.validate_charge`'s declaration LoS was model-blind while `has_clear_charge_path` (the
execution path) was not, so the per-target legality oracle said "legal" to charges the executor then refused.

**The layer (owner decision S65: geometric is the source of truth; the ray layer is deleted).** A local
`_append_model_blockers(origin, target, exclude_set, opts, blockers)` in `movement.lua` reads every unit in
`State.units` and every husk in `State.husks` the way `has_clear_charge_path`, `position_blocked_by_model` and
`forced_move_stop` already do: a base disc BLOCKS when the centre-to-segment distance is under its radius (2D, in
inches, the 0.001" epsilon every sweep uses); a disc that HOLDS either endpoint never blocks — it is the origin's
or the target's own base, overlapping bases being illegal (G27 / G29 / G30) — so a position-only call between two
centres is judged by what lies BETWEEN them; a model with no position is skipped; the radius is
`Movement.base_radius_of` (G27) for a unit or a husk with a standee, `Placement.HUSK_BASE_RADIUS` (0.4") for a
husk without one (the two-branch read every sweep makes). The exclude list matches a unit / husk ID or its guid.
A blocker is reported as `{ kind = "unit" | "husk", id, name }` (region blockers unchanged). `_classify_hit`,
`_cast_ray` and every `Physics.cast` in `movement.lua` are gone (`geometry.lua`'s footprint probe keeps its own);
the terrain tags still feed `Placement.confirm_pending`'s synthetic region, a different mechanism.

**Who sees models.** `Movement.has_los` (models + tall regions) and therefore `has_los_to_base`'s centre line and
every rim sample (G32): the ranged validator (`Combat.validate_attack_geometry`, so every shot, free shot,
Overwatch pick, G22's redirect filter and the Target buttons), and `Movement.validate_charge`'s declaration.
**Who does not:** `Movement.has_loe` / `has_loe_to_base` (melee, the engaged-aura arm — §9.1, units never block
LoE), `Movement.has_shift_los` (a shift passes over models by rule; Trample Through 4b reuses it), the move's
destination line, `Terrain.check_obscuring`. Flying units block LoS like any other (no exception in §8).

**Pinpoint (owner decision S65: units only).** `opts.ignore_units` skips the UNIT loop; a husk is an obstacle,
not a unit, and still blocks a Pinpoint shot. The ranged validator passes the opts (as before); **the charge
declaration now passes them too** (found live in S65: Polinore shot Sigrith past a friendly screen but could not
declare a charge at her) — Pinpoint reads "trace line of sight through other units", every LoS trace, not the
shot alone; whether the charger can WALK past the screen is still `has_clear_charge_path`'s question, so a
walking Pinpoint unit declares and is then refused by the path, a flying one charges over.

**Tempest Scepter (the review's MAJOR, adjudicated).** The relic's text — *"a free ranged attack against each
unit through which line of sight was traced"* — read against a bearer WITHOUT Pinpoint is unreachable since
S65 (a unit on the line refuses the shot). `CARD_DB["Tempest Scepter"]` carries Pinpoint and
`EffectRegistry.equip_attachment` grants it, so a real bearer's centre line passes units: the centre line IS the
traced line and the handler's centre-line scan (`Legacies._register_tempest_scepter`) is the right set; pinned
through the equip path (C9). **Residual, recorded:** when a tall region blocks the centre line and a rim sample
clears (G32), the handler still scans the CENTRE line, so a unit beside the centre line but off the cleared
sample is struck, and one on the sample but off the centre line is not; closing it means carrying the cleared
line (`via`) from the validator into `on_attack_resolved`.

**Consequences, recorded.** A target screened on every rim point refuses a charge at declaration — the oracle
and the executor now agree for a screen; a target partly visible whose straight path is blocked still needs both
calls (`can_charge_any` documents it). Overwatch offers on distance alone and validates the shot only when the
holder accepts — a screened mover yields *"Overwatch: no legal attack — X is not spent"* (the holder loses
nothing; the same line a wall produced before S65). A husk nudged onto a unit's own centre (endgame's
`HUSK_NUDGE_*`) cannot blind that unit (the endpoint rule) — and the same rule means an enemy base that
OVERLAPS the shooter's centre (an illegal board) is exempt too, while an engaged enemy merely TOUCHING the
shooter directly between it and its target DOES screen the shot: a ranged attack while engaged is legal (§6.6)
but not through the engaged enemy. The two callers' exclude lists (`{ attacker.guid, target.guid }`) are
equivalent to the endpoint rule up to G32's sampling resolution (the verifier): kept, because a future caller
excluding a bystander is a real use and S64's F2 fence reads them. Register D-20 — the range-keyed on-activate auras
(Noxious Fumes, Bestow Regeneration: `range = 6`, the handler's `else` arm) ignore LoE — is RECORDED by owner
ruling S65, not changed. Register C-2 (the ray layer unspecced) is closed by deletion.

**What a bot must know.** `Movement.has_los(from, to, {guids}, opts).blockers` names what screens a line
(`kind` / `id`); `Combat.validate_ranged_attack` prices a screen and prices Pinpoint; `Movement.validate_charge`
is model-aware at declaration but `has_clear_charge_path` is still the walk — call both. Body-blocking a relic
carrier and breaking an opponent's screen are now real moves; every positioning weight derived before S65 was
derived on a board where screens did not exist.

**Pinned by** `spec/s65_ca14_model_los_spec.lua` (25: L1–L12 the layer — a unit and a husk on the line, the two
husk radius sources, LoE and the shift line model-blind, the exclude list by guid and by id, the endpoint rule,
the Pinpoint opts vs units and husks, the radius as an input and the epsilon's size, obstacles beyond /
behind, a model with no position, `Physics.cast` never reached, the any-point LoS past a peeking screen; C1–C9
the callers incl. the Pinpoint charge, the Target-button enumerator, the Shifting Winds filter and the Tempest
Scepter bearer through the equip path; F1 / F2 fences), the rewritten
geometric fixtures in `movement_spec`, `combat_spec`, `engagement_spec`, `s54_ca32_spec` and
`s64_ca23_engagement_loe_spec`, two in-TTS scenarios (`s65.*`) and the S65 mutation round
(`docs/progress/phase_2ba.md` §5).

## G34 — SAME-NAME abilities do not stack: stat modifiers contribute BY NAME, a non-stat skill held twice fires once at the highest passing level, `has_skill` is the max (S66 / G1)

**The rule.** §5: *"If altered by 2+ abilities with the same name, only the highest modifier applies ... add all
positives first, then subtract negatives."* §13: *"If a unit has the same ability twice (e.g. from unit card +
attachment): only the instance with the highest modifier applies. If no modifier: only one instance exists ...
Different-name abilities that alter the same stat DO stack."* Until S66 every registered effect added its level with
no name key (Great Shield + Reinforced Plate = +3), `_sync_max_health` summed, and a skill held twice registered two
live handlers (printed Counterattack + Vengeance and Retribution retaliated twice).

**Owner rulings (S66).** Same name = the same skill / ability NAME whatever the sources — item + item, printed + item,
item + relic, two different emitters' auras on one recipient (two Warfront Commanders' Inspire 2 → one +2; Aura of
Fear ×2 → one −2), two casts of one spell (Forced March ×2 → +3). A NON-stat duplicate on ONE unit fires once at the
highest level. NON-stat auras from two different emitters (Noxious Fumes ×2) apply per emitter — §13 is per bearer.
Great Shield's +1 bumps the PRINTED Shield Wall copy.

**The stat channel.** `StatMods.contribute(payload, name, value)` keeps `payload.named[name] = { pos, neg }` — the
largest positive and the most negative value seen for that name — and folds the CHANGE into `payload.value` on every
call, so the value is right at every pipeline step: a priority-4 REPLACE (Spirit Master's pow_mod) still has the last
word, the priority-50 add (Brewing Fate) still lands on top, nothing is registered, reset or rehydrated, and the 27
spec sites that fire the pipeline directly need nothing. Contributors: `StatMods.create_handler` (name = the skill;
the definition's own condition still gates), the stat aura handler (`_create_stat_aura_handler`), the spell buffs
(`damage_and_buff`, name = the spell), Boosting (`"Boosting"`). Left as bare adds, one instance per attack or per
unit: Smite / Wild Strike / Sweep, Rebounding Throw, Overwatch's pow, Brutal Charge, Rites of Might, Spirit Master
(replaces), Brewing Fate. `_sync_max_health` takes the highest Max Health entry. "Positives first, then negatives"
changes nothing (no step clamps) and is kept literal by the two slots. A skill and a spell sharing a name would
collapse together — none do today.

**The non-stat gate.** Both registry entries are KEPT (unequip / ungrant / rehydrate work on their own ids). The
live one is `EffectRegistry.primary_source(unit_id, skill_name)`: the highest-level entry whose `condition` passes
NOW (`Templates.CONDITIONS[eff.condition](eff)` — Helm of Wrath's conditional Resistance 2 does not silence a printed
Resistance 1 above half HP), ties to the earliest in `_by_unit` order (the printed copy registers first), no passing
entry → the highest overall. `EffectRegistry.is_primary(effect)` is the fire-time gate (fails open for an entry no
longer registered); `Templates.register_effect` registers every handler through one local wrapper that applies it,
keeps the handler's return (`{cancelled=true}`) and stamps `description = skill_name` / `unit_id` (G35's labels).
Unequipping the primary makes the other copy live on the next fire; a reload rebuilds both entries and the gate
decides again. No Templates type is exempt (Protection's per-unit `protection_uses` prompted twice before, once now).
`EffectRegistry.has_skill` returns the MAX level across a unit's entries (Pray / Curse caps, Knockback, Reach, every
level reader). **Great Shield** bumps the PRINTED entry (`<uid>:Shield Wall`) when present, else the first granted
one; the serialized record is marked `great_shield_bumped` and unequip reverses that record (a pre-S66 save: the
printed record above level 1). **Fevered Surge** bumps by the entry's own level, not by `has_skill`.

**Consequences, recorded.** A unit with Regeneration printed and Ring of Vitality heals the higher once; Rend 5 +
Feral Gauntlets' 3 deals 5 once; Pull 5 + Trapjaw Chain's 6 prompts once for 6"; Essence Binder ×2 gives +3 once;
Protection ×2 is one prompt. Two Boosting pieces under one base give +2 once. Two casts of one buff spell in one
activation are unreachable from a seat (one channel per activation) — the P1 example clears the flag, stated.

**What a bot must know.** `has_skill` is the highest copy; `Combat.effective_stat` already folds the rule, so no
caller has to dedupe; a second copy of a skill is worth exactly its excess level over the first; an item that only
duplicates a printed skill's name at a lower level is worth nothing on that bearer.

**Pinned by** `spec/s66_g1_same_name_stacking_spec.lua` (37: S the stat channel, A auras across emitters,
P spells, N ten non-stat duplicates incl. the conditional copy and the per-emitter aura, H `has_skill` / Great Shield
/ Fevered Surge, U / R / T unequip, rehydrate, a granted copy, F fences), the two flipped `stat_mods_spec` examples,
two in-TTS scenarios (`s66.same_name_defense`, `s66.counterattack_once`) and the S66 mutation round
(`docs/progress/phase_2bb.md` §5).

## G35 — CONCURRENT TRIGGERS: every event resolves in ONE defined order (the initiative seat, the other seat, unowned last, registration sequence); on the draining emitters the players CHOOSE (S66 / G3); the `initiative_player` alias is gone (G8)

**The rule (§14.4).** *"If triggered abilities / effects occur simultaneously: same owner → owner chooses resolution
order; different owners → initiative player chooses WHICH PLAYER resolves ALL their effects first; terrain / unowned
effects → always resolved last."* Until S66 `Events.fire` / `fire_pipeline` sorted a copy by priority and then
"active player first" with Lua's unstable `table.sort`: the rule names the initiative player, no choice existed, no
legacy handler carried an owner (a Legacy sorted with terrain), unowned handlers sorted with the non-active seat, equal
keys had no defined order, and `rehydrate_after_load` registered under `pairs` — two triggered abilities could resolve
in a different order after a reload.

**Stage A — the order (every event).** `Events.on` stamps `seq = Events._seq` (a module counter never reset, not by
`reset` nor `restore`) and `unit_id`. `Events._sorted_handlers(event)` sorts a copy by `priority`, then bucket — 0 the
seat `State.initiative` names, 1 the other seat, 2 unowned (`owner` nil or "") — then `seq`: a strict total order, so
the sort cannot permute equals and the order is the same before and after a reload (`rehydrate_after_load` walks
SORTED unit ids and seat keys — lexical, not deployment order; a serialized deploy sequence is a recorded follow-on).
`fire` and `fire_pipeline` use it; nothing reads `State.active_player` for ordering. Every legacy registration passes
`owner = player_key` (26 sites in `legacies.lua`; Undying Will, Fevered Surge, Brutal Charge in `registry.lua`;
Trapjaw Chain the bearer's seat, captured at equip; Thunderous Devastation's two handlers the caster's); the five
on-event legacies Stage B can prompt for (Call the Fallen, Liastrum Transmuter, Death's Whisper, Chaotic Impulse,
Tempest Scepter) and every Templates handler carry a `description`. Unowned by design: terrain, the generic Knockback,
Entrap the Mind's restores, every Bridge / UI / phases bookkeeping handler. An Entrapped unit's skill entries keep the
seat that registered them.

**Stage B — the choice (owner ruling: the draining emitters only).** The triggers of a fire are known only AFTER it —
a handler decides whether it fires (Armored Revenant holds Cleave and Counterattack under one owner) — and on these
events every owned trigger QUEUES its work (`payload.continuations`, `payload.retaliators`) rather than acting inline,
so the choice orders the QUEUED work. `Events.fire_ordered(event, payload, opts)`: a plain `fire` when
`payload.continuations` is not a table; else the sorted handlers run and every priority-3 OWNED handler that appended
to `continuations` (or to `retaliators`, each turned into an `opts.retaliate(rid)` thunk when the emitter gives one)
becomes a trigger `{ key, owner, source_id, label, items }` (label = `description` + " — " + the bearer's card name,
snapshotted while the dying unit is still in State). With two or more triggers their slices — contiguous, because the
owned priority-3 handlers run as one block of the sorted order — are removed and ONE order step is inserted where the
block began; when the drain reaches the step, `Events._choose_concurrent_order` raises the prompts and splices the
chosen order right after the step (found by identity in the live list; the drains re-read `#list`). Fewer than two
triggers: the lists are exactly what the handlers queued. A `{cancelled=true}` return stops later handlers as in
`fire`; the triggers already queued are still ordered. MoonSharp: `res ~= nil` is tested before `type(res)` — a
handler that returns nothing yields a void and `type(void)` throws (measured live: 18 scenarios red until the guard).

**The prompts.** Both seats hold a trigger and the initiative seat is not a bot (`State.is_bot`) →
`concurrent_trigger_side` at `State.initiative` with `context = { event, initiative_player, other_player, sides =
{{player_key, labels}, {player_key, labels}} }`: the answer is a seat key (a string, or `.player_key` of a table) —
the other seat's key puts that side first, anything else keeps the initiative side first; a refusal keeps it. Then,
per side in the chosen order with two or more triggers and not a bot, `concurrent_trigger_order` at that owner with
`context = { event, owner, step, steps, options = {{value = key, label, source_id}} }`, answered `{card_name = key}`
→ that trigger next, re-asked until one remains (n − 1 prompts); `"default"`, a junk answer (the harness answers
`{persist=true}` to everything) or a refusal settles the rest in sorted order. Both carry `on_refused`; `finish` is
one-shot. UI: the side prompt remaps `DECISION_BTN_CHOICES.concurrent_trigger_side = { init, other }` at render
("Mine first" / "Theirs first" — a HUD button holds about ten characters, measured) and prints the full lists to the
chat (the panel holds about a hundred); the order prompt is the paginating card-pick panel with a "Default order"
button. Emitters converted: `Actions.perform_attack` (the retaliate thunk behind the attacker-alive gate, calling
`Combat.resolve_retaliation`; the emitter's own retaliator drain then sees only uncaptured retaliators), the free
attack (no retaliate — a free attack provokes no counter-retaliation), Fang, `Combat.process_defeat` when async.

**Consequences, recorded (the review's).** Only the triggers that QUEUE are ordered: Energy Drain, Martyr's Blessing
and Essence Binder act inline during the fire and are never offered — a Recoil bearer with Energy Drain at full HP
wastes the heal (D-22). An Entrapped unit's skill entries keep the seat that registered them, so a stolen attacker's
Devastate sorts and is ordered under its TRUE owner. The order change itself alters one outcome on an emitter that
raises no prompt: Caldera's Fist against Andravon's Protection when the defender holds initiative (base damage 1:
0 before, 2 now). Spell-sourced player effects in `spells.lua` / `spells_swift.lua` still pass no owner and sort
last — harmless today because they commute. A reload's registration order (sorted ids, then legacies) differs from
the live order (legacies first), so the DEFAULT order a refused prompt falls back to can differ after a reload. The
attacker-alive gate in the retaliate thunks is now load-bearing (the attacker's own Recoil can kill it before the
merged retaliation) and pinned (C6). Call the Fallen no longer queues when the deck holds no match, so a prompt never
names a no-op. With no answer, a merged Counterattack runs in SEAT order — an initiative-seat attacker's
Devastate lands before the defender's retaliation (the retaliators always ran first before S66; live: Blue's "Mine
first" killed Auric at 3 HP before he could swing). The emitters that fire without a continuations table raise no
prompt and keep Stage A's order: the granted attack without a drain in `actions.lua`, the seven `skills.lua` splash
fires, `spells.lua`'s, the sync `process_defeat`, `on_activation_start` (Noxious Fumes vs the activating unit's
Regeneration — the one case where order decides a death) and `on_move_resolved` (Overwatch's own queue) — register
D-22. `State.initiative` is seeded "player1" before the setup bid, so a setup-time fire sorts Red first. **G8:**
`State.initiative_player` no longer exists — `Placement._initiative_turn` reads `State.initiative`, the one field
(G13).

**What a bot must know.** The order of handlers on any event is deterministic and readable (`Events._sorted_handlers`);
two new decision types can land at a seat — `concurrent_trigger_side` (answer a seat key) and
`concurrent_trigger_order` (answer `{card_name = <key from context.options>}`, repeated); a bot seat is never asked
and gets the sorted order; the default is "mine first, then theirs, each in registration order".

**Amended S71 (D-22 CLOSED, `docs/progress/phase_2bg.md`) — every emitter that can host a choice drains, and the
inline kinds queue.** (1) **The eight attack emitters** that still fired `on_attack_resolved` bare — the granted-AP
attack (`execute_granted_ap_action`: Adrenaline Rush / Unstoppable Rush / Last Wail) and the seven skill-attack
resolvers (Wild Strike, Smite, Onslaught, Sweep, Overwhelm, Bombardment, Spirit Master; *S76: plus `_run_skill_attack`, the one runner for Focused Blast / Fervor / Feign Opening, G42; since S258 `_run_skill_attack` runs every skill attack*) — now seed `retaliators` /
`continuations` / `defender_defeated`, call `Actions.note_hit`, fire through `fire_ordered` with
`Actions.attack_resolved_opts(attacker)` (the retaliate thunk, attacker-alive gate inside) and run their old tail as
`Actions.drain_attack_resolved(ev, attacker, on_done)`'s one-shot terminal (retaliators first, skipped once the
attacker is gone; then the pcall'd continuations). Measured before: Counterattack / Riposte appended to a list nobody
read — **a skill attack into a Counterattack bearer never retaliated**; Devastate / Rend / Recoil took their sync arm;
Pull / Tempest Scepter / Thunderous Devastation prompts were clobbered by the emitter's callback. R-13's line now runs
between FREE (no counter-retaliation) and paid / granted / skill (provokes). `perform_attack`'s own terminal gained the
one-shot latch the other drains had (a throw downstream of the callback ran it twice once Energy Drain queued into
that drain). **Rend's "second melee hit" is counted PER ATTACKER** (`Actions.melee_hits_by(attacker, target)`: the
activated unit's hits keep `current_activation.melee_hits[target]`, anyone else's — a granted ally, Spirit Master's
proxy — live in `melee_hits_by[attacker][target]`); the free attack and Fang count too; `hits_scored_against` stays
shared (Liastrum Discharge asks whether anyone hit the target). (2) **Energy Drain, Martyr's Blessing and Essence
Binder queue** their effect (gates at fire time; Martyr's Blessing's targets collected at fire time, Death Throes'
reading — pinned by a Liastrum-cast Heartstab Blast pushing an ally out of 3" before the heal) when the emitter passed a
table, inline otherwise; Cleave / Hit and Run stay inline (flags, no stake) -- **overridden: Hit and Run queues since
S130, Cleave since S132 (July 2026 FAQ p35 CLEAVE + HIT AND RUN / CLEAVE + PROTECTION + COUNTERATTACK give the order a
stake; `faq_july2026_engine_check.md` §1f)**. Liastrum Transmuter does not queue when the
hand holds no channel / swift (a no-op trigger must not raise an order prompt — the S66 C8 rule); its cost check stays
at drain time because Essence Binder's echo landing first IS the stake. (3) **`on_activation_start` drains on the
ASYNC arm** (`_fire_activation_start`: `continuations = async_ok and {} or nil`, `fire_ordered`,
`Events.drain_continuations(..., on_windows_closed)`; a bare `begin_activation` keeps the synchronous shape byte for
byte). Regeneration / Decaying, Bestow Regeneration / Noxious Fumes / Dire, the Hazardous activation tick (the move
tick's thunk, shared `queue_hazard_tick`; unowned, so last), Martyr's Vexillum, Relentless Surge and Soul Tethering
evaluate their gates at fire time and queue the effect; a level-0 effect queues nothing; flags (Dash, Single Minded,
Draining Presence, Runefold) stay inline. **Surge and Soul Tethering had to become thunks:** left inline, their prompt
was promoted into the slot during the fire and every drain prompt queued behind or displaced it (the S33 L1 collision);
in the thunk arm the chain-back is the drain's one-shot `done`, the thunk re-checks the activation / bearer / hand at
run time (an earlier thunk's kill no longer suppresses later gates by removing the unit), every silent drop calls it
(a thunk that never calls `done` hangs the drain), and both carry a `description` (as Vexillum now does). The menu is
raised ONCE, by `Phases._action_activate`'s continuation after the drain; a kill mid-drain tears the activation down
through the async `process_defeat` and that continuation hands off once. **What became reachable at an activation
start** (new code, enumerated): Protection, the Vexillum absorb (no exhausted guard — it answers Decaying / Hazardous
self-damage too), Andravon's Protection, Price of Devotion, the `damage_about_to_be_dealt` / `ally_lethal_damage` swift
windows, the `enemy_defeated` window and the ORDERED `on_unit_defeated` drain on a kill (Stage 2's queued kinds nest
inside the start drain), Last Wail on the activating Spirit itself (a sub-activation nested in its own start — walked,
coherent, no scenario). **Persist never:** the activating unit is exhausted before the fire. **Rulings:** a Protection /
Vexillum redirect that kills a heal's source does not cancel the heal (the trigger fired when the activation was
declared); heal + heal order prompts (Regeneration on a Vexillum bearer, Vexillum + Regeneration, Bestow + Ring of
Vitality) and two Fumes emitters (only the kill credit differs) still prompt — `fire_ordered` cannot know commutativity.
**Reload:** a reload while a `concurrent_trigger_*` / `damage_absorb` / swift prompt is up inside the start drain
declines and settles (B-class, G36) and the LATER start thunks are lost — Fumes / Dire / Decaying damage and the
Hazardous tick included (claimed at fire time, never re-offered) — where before S71 they had all landed inline; a seat
can dodge a Fumes hit by reloading at the side prompt (recorded in `reload_recovery_design.md`, accepted). **Not
converted, ruled:** `on_move_resolved` (R-29: Overwatch's FIFO holder queue stands; the six draining emitters — seven since S72, Rush of
Salvation's run among them — would capture nothing) and the sync `process_defeat` arms (R-30: reachable only when the outer fire was itself sync — Gift of
Flesh, Trapjaw Chain; Essence Burst was on this list until S72, when it moved to `on_spell_resolved`'s drain and the
async `apply_damage_seq` arm). **The bot's standing answer** is the sorted order (`State.is_bot` skips the
prompts): its measured costs — a live game registers legacies at setup and unit skills at deploy, so the default puts
Liastrum before Essence Binder and a bot loses the echo for the discount; an Energy Drain attacker at 1 HP facing a
Counterattack dies under "theirs first", which a bot never picks — are recorded in `driving_the_game.md` §7.as; a bot
that wants the choice answers the two decision types and Stage 3 lifts the gate. Energy Drain's heal lands after the
Arcane Mirroring window on `perform_attack` and before it on the skill emitters (Devastate / Recoil already differ the
same way since S66). Pinned by `spec/s71_attack_emitters_spec.lua`, `spec/s71_inline_triggers_spec.lua`,
`spec/s71_activation_start_spec.lua`, three `s71.*` in-TTS scenarios and the S71 review / verifier rounds.

**Pinned by** `spec/s66_g3_concurrent_triggers_spec.lua` (42: A the order, the owners, the reload order,
G8; B `fire_ordered` and the prompts; C `perform_attack` Devastate vs Counterattack both ways, the defeat emitter,
the emitter fence; U the HUD), the three flipped `events_spec` examples, the `legacies_spec` two-trigger defeat
example, one in-TTS scenario (`s66.devastate_vs_counterattack`) and the S66 mutation round
(`docs/progress/phase_2bb.md` §5).

## G36 — MID-GAME RELOAD RECOVERY: a reload re-raises exactly one prompt, derived from State; a mid-resolution prompt is declined and settled (S68 / D-21 / CA-G4)

**The defect.** Every pending decision is a closure, `State.serialize` carries neither the slot nor the queue, and
`onLoad` re-raised only the two setup windows — so a reload anywhere in the rounds came back with the HUD painted and
nothing to click (measured S68 BEFORE, all three drives: `pending = nil`, queue empty, the activation and its AP
restored, no prompt panel).

**The record.** `onSave` (`main.lua`) writes `State.serialize()` plus one key, `flow` — `Flow.capture()` under a
`pcall`, dropped if it will not encode. It is NOT in `State.serialize` (that is also `State.snapshot` / `push_undo`; an
undo or test snapshot never carries it). Shape: `{ v = 1, pending = { type, player_key, unit_id, class, context,
resume?, stripped }, queue = {…informational}, module = { saved_activation, saved_activation_owner,
pending_spell_drop, open_reaction, overwatch_queue, move_continuation } }`. `Flow.sanitize` copies a context to strict
JSON: functions dropped (named in `stripped`), objects become `<key>_guid`, aliases copied by value, depth 4, cycles
and sparse arrays dropped. `Flow.capture` proves its own encode and falls back to the minimal record `{ v, pending =
{ type, player_key, unit_id, class } }`. Until the loaded record has been consumed it returns that record unchanged, so
an autosave inside the 5-frame window cannot overwrite it.

**The census.** `Flow.CLASS` classifies all 76 decision types (78 since S72: `essence_burst`, `soul_sacrifice`, both B) (C 6 setup, A 15 re-enter the same step from State, A\*
18 re-enter the parent step — nothing spent, B 37 mid-resolution — decline and settle; *94 since S79: C 6 / A 16 / A\* 18 / B 54 —
the per-session additions are listed in `reload_recovery_design.md` §2 and at the head of `lua/flow.lua`*). A source fence
(`spec/s68_reload_recovery_spec.lua`) collects every raised literal plus `ROLL_DECISION_TYPE` and the slot-choice
literals and asserts set equality with `Flow.CLASS` both ways: a new decision type cannot ship unclassified.

**The load, in order (`main.lua` `onLoad`).** `State.deserialize` → `Flow.load_record(data.flow)` (nil when there is
no save, and nil when the 5-frame block will not run — pre-start setup) → the existing rehydrates
(`EffectRegistry.rehydrate_after_load` first, so listeners exist before any re-entry) → `Flow.settle_logical()`
synchronously (State writes only: end a live Last Wail sub-activation; clear `is_charging`; mark door-driven grants
`skipped`; re-arm Entrap the Mind's restore from the unit's `_entrapped_true_owner`) → inside the 5-frame block, LAST,
`Flow.rehydrate_after_load()` under a `pcall` (the HUD restore and Placement each have their own `pcall` above it).

**`Flow.rehydrate_after_load`** returns at once in setup, at game over, or with a game result. Otherwise: the
zero-health sweep; the per-type B / A\* settles; `Flow.reenter_from_state(record)`; a red `[Flow]` beacon if nothing
could be raised; then the record is consumed. **`Flow.reenter_from_state`** returns if anything is pending or queued
(the exactly-one-prompt guard) and otherwise derives the step from State alone — refresh → the initiative bid (or
`Phases.advance()` if the saved bid cards are already banished: a save in the reveal pause); deploy → the order /
staging / placing / equip step from `deploy_state` (never `start_deploy_phase`, which wipes `staged`); action → a live
Cleave right, an open grant, or the action menu, else an owed end-of-activation grant, the first-activator prompt, or
`Phases.start_action_phase()`; end phase → `Endgame._claiming_round` from the `relic_claim` record's `resume`, else
`process_end_phase`. A save written with nothing pending (a `Wait` gap) recovers the same way.

**Class B losses, by ruling (decline and settle).** The prompt counts as refused and the engine settles to the
owner's action menu or the hand-off. An attack's `die_roll` refunds exactly what the engine's own refusal refunds
(`actions.lua` `on_refused`): a paid attack `+Config.AP_COST_ATTACK`, a charge or a free attack 0 (owner Q1, S68), with
the line `[Engine] Attack: die roll lost on reload — <attacker> does not attack <target>.`; other B types print
`Reloaded: <Seat>'s <what> was abandoned.` and door-driven grants `Reloaded: <Seat>'s <Door> grant was abandoned.`
(the seat named once). A suspended pre-damage pipeline applies no damage (Q2 — so a reload at the Persist prompt leaves
the bearer alive); a dropped attachment returns to hand (Q4); only the record's own standee is snapped (Q9).

**The zero-health sweep.** Units are classified at sweep time by the serialized `_defeating`: a unit whose defeat had
STARTED (any HP — five production callers defeat above 0 HP) goes through
`Combat.process_defeat(uid, nil, done, { reload_settle = true })`, which skips `on_unit_defeated`, the
`enemy_defeated` window and a second `defeated_allies` entry (their triggers were already raised and lost — Q5); a unit
at <= 0 HP whose defeat never started (a lethal-stage prompt: Last Wail's offer) gets an ORDINARY `process_defeat`,
exactly what declining that prompt does. Kill credit is lost either way (`killer_id = nil`; owner ruling D4).

**What does not survive, recorded.** ~~Spell-registered effects other than Entrap's restore (channel buffs, frailty —
D-23)~~ — **survive since S69 (G37)**; the queued work of a concurrent-trigger prompt; a closed reaction window does not resume the interrupted
action; Last Wail's remaining sub-activation AP; Undo.

**Pinned by** `spec/s68_reload_owner_changes_spec.lua` (21), `spec/s68_reload_recovery_spec.lua` (the census and
context fences, the per-class settles, 22+ `onSave` → `onLoad` round trips, idempotence, capture-before-rehydrate, old
saves both ways), `spec/s68_harness_scenarios_spec.lua`, three in-TTS scenarios (`s68r.*`), and the S68 mutation
rounds (`docs/progress/phase_2bd.md`). Design and census: `docs/architecture/reload_recovery_design.md`.

## G37 — ACTIVATION EFFECTS ARE STATE: every spell / legacy effect scoped to an activation is a serialized record rebuilt on load, and every route that ends an activation ends them (S69 / D-23, D-8, S-1)

**The defect.** Effects scoped to "this activation" were `Events.on` closures listed only in the VM-local
`Spells._activation_effects`; nothing about them was in State. A reload mid-activation silently dropped them with no
prompt pending (measured S69 BEFORE: Forced March SPD 8 → 5 across a reload), Soul Tethering's copied skill became
**permanent** (its grant is in `unit.skills`, its ungrant was a closure), and Trapjaw Chain's handler was lost on reload
and never removed on unequip (unequip + re-equip stacked two: 6 damage per pull). Separately, an activation ended
WITHOUT `on_activation_end` (`State.end_activation_if_active`) left every such effect live into the NEXT activation
(register S-1's class).

**The record.** `State.activation_spell_effects` = a dense list of `{ kind, sid, data }` (strict JSON: `data` holds
ids, numbers, strings, booleans), serialized beside `end_of_activation_grants` (an old save keeps `{}`). It is also in
the undo snapshot (`snapshot` / `push_undo` are `serialize()`), so `State.undo_is_clean` refuses an undo across any
record change. **`Spells.arm_activation_effect(kind, data)`** appends the record, runs
`Spells._effect_builders[kind](rec)` and lists the sid in `Spells._activation_effects`; it never throws (unknown kind /
throwing builder → `[Spells]` warning, nothing half-registered). The first record of a kind on a target keeps the
pre-S69 source id exactly (`spell_buff:<stat>:<id>`, `spell_frailty:<id>`, …); duplicates get `#2`, `#3`. Mutable
latches live on the record and are read through `Spells._live_effect_record(rec)` (an undo or snapshot restore swaps
in a copied list). One-shots (Ward / Shield, Resonant Guard) and Reversion drop their own record
(`Spells.drop_activation_effect(sid)`).

**Kinds.** `damage_and_buff` (Forced March, Brutal Outburst — the S66 G1 same-name rule names the buff after the
spell), `apply_frailty` (Writhing Pain), `rites_of_might`, `thunderous_devastation` (`push_armed` is closure-local: it
spans one attack, and a reload mid-attack is G36 class B), `prevent_damage`, `floor_health` (Diehard),
`resonant_guard`, `reversion` (priority 3 — returns the card before the spells cleanup at 4), `soul_tethering` (only
the ungrant; the grant rebuilds from `unit.skills`). Entrap the Mind keeps its own G36 path
(`_entrapped_true_owner`).

**The load.** `Flow.settle_logical` (G36) calls `Spells.rehydrate_activation_effects()` and
`Legacies.rehydrate_soul_tethering()` after the Last Wail unwind and the Entrap re-arm. With a live activation each
record is `Events.off`'d and rebuilt once (idempotent; a record whose target is gone is dropped); with none, every
record is ABANDONED — `Spells.abandon_activation_effects()` offs it and runs `Spells._effect_abandon[kind]` (Soul
Tethering ungrants, Reversion returns the card). A pre-S69 save carrying a Soul Tethering grant without a record is
settled by `rehydrate_soul_tethering`. `EffectRegistry.rehydrate_after_load` re-arms Trapjaw Chain
(`EffectRegistry._arm_trapjaw`) and is now safe to run twice (it no longer heals a damaged Max Health unit).

**Every route ends them.** `Actions.end_activation` fires `on_activation_end` (the spells cleanup); every other route
ends the activation through `State.end_activation_if_active`, which — for a non-sub activation — calls
`Spells.abandon_activation_effects()` and `Legacies.restore_entrap_on_abandon()` (Entrap control returns at once; the
granted-action budget is zeroed so a mid-action restore cannot prompt the opponent; owner ruling S69). Last Wail's
parent-died branch does the same. A Last Wail sub-activation ending never drops the parent's records.

**Damage amplifiers read the dealt amount.** Frailty, Empower Spell and Witchcraft add nothing to a hit prevented to
0 ("whenever this unit **is dealt** damage").

**Entrap re-seats.** At the flip and at the restore the controlled unit's registry effects, their handlers
(`Events.set_owner`, copy-on-write), its relic-keyed legacy handlers and its Trapjaw handler move to the controlling
seat (S66 G3 ordering; aura sides): a controlled unit acts for its controller (owner ruling S69, KEEP).

**Trapjaw Chain (D-8).** Armed from equip and from the reload rehydrate, offed on unequip and in
`Combat.lose_relic_on_defeat` (and self-removing if its bearer is gone). It fires only for a pull made BY its bearer
(`puller_id`, threaded through `Movement.force_pull` from the Pull skill — the only pull emitter) onto an enemy that
was NOT already engaged with it (`was_engaged_with_puller`, read before the move with the engine's engagement geometry).

**Pinned by** `spec/s69_activation_effects_spec.lua`, `spec/s69_trapjaw_rehydrate_spec.lua`, `spec/s69_fix_a_spec.lua`,
`spec/s69_fix_b_spec.lua`, `spec/s69_harness_scenarios_spec.lua`, three in-TTS scenarios (`s69r.*`) and the S69
mutation rounds (`docs/progress/phase_2be.md`).

## G38 — THE CAST-COST SEAM: a cast's cost is paid in ONE place, and the cast's record on its `ResolutionStack` frame carries what the cost and the heals were (S72 / RP-11, D-9)

**Statement.** Every cast pays its CHARGED cost through `Spells.pay_cast_cost(player_key, card_name, cost, async_ok,
on_paid)` — the channel door (`Spells.play_spell`), the reactive swift and the proactive swift (`spells_swift.lua`)
are the three sites, and everything after the deduction (the activation flags, `on_spell_played`, the frame push, the
counter-spell window, the resolver, the tail) runs in `on_paid`'s continuation. `on_paid(ok, reason)` runs exactly once;
synchronously whenever no prompt is raised; an echo shortfall reports `(false, "insufficient echo")` and every caller's
existing refusal path releases the card. Liastrum Transmuter, Runefold and the free casts pay OUTSIDE the seam and
reach it at cost 0.

**The frame.** Each cast's `ResolutionStack` frame (pushed at the three sites; Spell Recall pushes its own around the
recalled resolver) carries `context.cost` (charged), `context.printed_cost` (`Spells.DEFINITIONS[name].echo_cost`,
else the card's printed cost) and `context.healed` (the allies a `source == "spell"` heal reached, recorded by
`Combat.recover_health` on the TOP frame inside its `actual > 0` branch — a counter-swift nested on top records on its
own frame). Every `on_spell_resolved` emitter carries `spell_cost` (the PRINTED cost — ruling E1) and `healed_ids`
(a copy). The swift heals (Somber Surrender, Price of Devotion) pass `{ source = "spell" }`.

**Soul Sacrifice** (Griza, Lingering Wound) is the seam's first client: `Spells.soul_sacrifice_unit(pk, cost)` names
the bearer when the cost is positive, she is the ACTIVE unit (a Last Wail sub-activation names another), the caster
owns her, she is not mid-defeat and she SURVIVES the payment (`health > cost`, ruling E2). `pay_cast_cost` then
raises `soul_sacrifice` at the caster's seat (never over an occupied slot, never without a continuation, ~~never to a bot
— a bot pays echo when it can and sacrifices when it cannot, since E4 made the cast legal~~ *S92: a DRIVEN bot is asked
for its own menu channel cast with no reaction window open (`Spells.bot_may_ask`, G47 S92); every other bot payment —
a swift, a cast inside a window, an undriven bot seat — keeps the automatic rule: echo when it can, else sacrifice*); Yes, re-checked against a
fresh eligibility read, is a DIRECT health write (ruling E3, the Somber Surrender "a card's own self-damage is a cost"
reading: no prevention, wards or damage windows); anything else pays echo. `Spells.can_play_spell` and the reactive
offer scan accept a cast echo cannot cover while she could pay (E4). Reload: class B, `LOST_WHAT = "spell cast"` —
nothing spent, the card returns to the hand.

**Essence Burst** (Ihreniv) is the frame's first reader: on `on_spell_resolved`, once per spell, when the caster is the
owner, the spell was not cancelled, `spell_cost > 0` and a healed ally still stands; the candidates are the enemies
engaged with the healed allies AT RESOLUTION (E6); one strikes without a prompt, two or more raise `essence_burst` at
the owner's seat (the `jinx_discard` mandatory shape: Auto, a junk answer or a refusal take the first sorted; a bot
owner is never asked); the damage goes through the async `apply_damage_seq` arm with no killer credited (E7); the
listener queues on the emitter's `continuations` and chains back to the owning flow the Dreadful Command way when it
raised a prompt. Reload: class B (the prompt lost = no damage).

**Consequences.** A per-heal listener on `on_health_recovered` is the wrong shape for "whenever one or more allies
recover health from a spell" — it fires per ally; the frame is the cast-scoped record such a card needs. A new
cost-modifying effect belongs at `pay_cast_cost` (a replacement cost) or at `get_echo_cost` (a discount), never at a
deduction site. Not converted, ruled: `on_spell_resolved` is not ordered (E8 — one legacy per seat, no same-event
pair today).

**Pinned by** `spec/s72_essence_burst_spec.lua`, `spec/s72_soul_sacrifice_spec.lua`, `spec/effects/legacies_spec.lua`
(a real Healing Light), the s56 / s68 / s37 fences, `spec/s72_harness_scenarios_spec.lua` and three in-TTS scenarios
(`s72.essence_burst_once`, `s72.soul_sacrifice_pays`, `s72.griza_ihreniv_combo`), the S72 review and verifier rounds (the verifier completed in S73: 60 mutations, 7 cover gaps closed red-first —
S-p2 / S-p3 / S-a2 / U-s1c / P6b / P9b / R11 / registry A15)
(`docs/progress/phase_2bh.md`).

**S74 amendments (`phase_2bj.md`).**
- **Spell Focus** is one spell's discount for its OWNER: `Spells.spell_focus_applies(pk)` holds only while the activating unit is owned by `pk`, and `Spells.consume_spell_focus(pk)` clears it after payment at all three doors (channel, proactive, reactive). Before, the swift path never cleared it, so one Focus discounted two spells, and the discount applied to the other seat's spells too.
- **Liastrum Transmuter** prices as `max(0, get_echo_cost - 2)`, so modifiers stack (delegated ruling), with an outer free-cast flag lowered for that read.
- **The resolution's reserve.** `pay_cast_cost(..., reserve)` takes the echo the RESOLUTION will still spend (a def's `echo_reserve(targets, pk)`: Dimension Breach and Answer the Call, the unit's cost).
  - It is refused up front (`insufficient echo`, nothing spent) when `echo < reserve`, or when there is no Soul Sacrifice bearer and `echo - cost < reserve`.
  - At the `soul_sacrifice` prompt, No / junk / refused cancels (reason `cancelled`, a neutral "cast cancelled" line, the button reading "Cancel cast") when echo would then be short.
  - A bot pays echo when it can still cover the reserve, and otherwise sacrifices. *(S92: only when it cannot be
    asked — see the Soul Sacrifice paragraph above and `Spells.bot_may_ask`.)*
  - The unit filters offer what the sacrifice makes affordable, the same for bots and humans.

## G39 — THE REPLAY FACILITY: a spell's effect can be REPEATED on a substitute without being cast again; Mystic Reverberation is its one client (S73 / RP-11)

**Statement.** `Spells.replay_effect(opts)` (`opts = { card_name, player_key, targets, trigger_context?,
substitute_id?, atom?, done? }`) repeats a resolved spell's EFFECT. It is **not a cast**: no cost, no
`on_spell_played`, no counter window, no `on_spell_resolved` — so nothing that listens to a resolution (Essence
Burst, Dreadful Command, Warding Insight, Mystic Reverberation itself) chains off it. Spell Immunity on the substitute
DOES apply (it is the spell's effect): with `substitute_id` only that unit is asked, and an ignore voids the replay.
The dispatch is Spell Recall's: `def.effect` in the swift table first (`SpellsSwift.resolve_swift_effect`), else the
channel `_resolvers`. It pushes a `type = "spell_replay"` `ResolutionStack` frame, so the replay's damage and heals
record on its own frame, never on the cast beneath; a full stack refuses rather than writing into the cast's frame.
`opts.atom = { kind = "damage"|"heal", amount }` replaces the resolver with ONE printed atom on the substitute (the
async damage arm then `process_defeat`, no killer; or `Combat.recover_health`). `opts.done(result)` runs EXACTLY
once — sync, async, voided, refused or thrown — with `{ replayed, reason, affected }`; the pcall traps the resolver,
not the caller's continuation. **A player-level clause is not repeated:** a resolver that grants echo (Resonant Guard,
Gift of Flesh) asks `Spells.is_replaying()` (the TOP frame is a `spell_replay`) and skips it; a fence requires every
replayable resolver that writes `.echo =` to ask.

**The cast's record.** Every `on_spell_resolved` payload (G38's emitters) also carries `effect` (the def's resolver
key), `dispatched_targets` (the positional array exactly as handed to the resolver, AFTER Spell Immunity — a voided
cast dispatches `{}`), `trigger_context` (reactive swifts) and `affected` (a copy of the frame's
`affected[uid] = { damage, healed, requested_damage, requested_heal }`, written by `Combat._record_spell_effect` from
`apply_damage` / `recover_health` while the cast's frame is on top; the `requested_*` fields are recorded at entry, so a
hit absorbed to 0 still reads as "struck"). The reactive emitter carries `cancelled`. **`cancelled` is not unified**
across emitters: Mystic Reverberation treats an empty `dispatched_targets` as voided.

**The slot seam.** `Spells.slot_accepts(card_name, pk, slot_index, uid, prior_targets, trigger_context)` answers
"would the picker accept this unit for this slot", with the same filters the prompt uses.
`Phases._walk_target_slots(..., { fixed = { [k] = value } })` pre-answers slot k through its own filter and asks the
others with the fixed answer visible to their filters (`answer_protocol.md`, "Pre-answered slots").

**Mystic Reverberation** (Kar-Mamok, the liena seat; `lua/effects/mystic_reverberation.lua`) is one engine-wide
`on_spell_resolved` listener (nothing registered per unit). Per bearer, it reverberates when:
- the caster owns it;
- the spell is basic or elite (it has a CLASS row; a fence puts every basic / elite def in exactly one class -- there is no separate rank test);
- the cast was not cancelled;
- the bearer stands, is not `_defeating`, and is EXHAUSTED at resolution (ruling R2; exhaustion is read at the listener only, while "alive and not `_defeating`" is re-read when the queued offer runs and again at answer time);
- the spell affected it: its id is in `dispatched_targets`, or `affected[bearer].requested_damage > 0`;
- a substitute stands within 6" rim-to-rim, other than Kar-Mamok (R1): for a SLOT role, a legal answer for that slot given the earlier answers; for a VICTIM role (an AoE or pass-over hit, no slot), any unit, an enemy included;
- the spell's own timing filter still holds;
- and the spell is not refused.

A refused spell prints `[Mystic Reverberation] <spell> cannot be reverberated` and raises nothing (R3: Rush of
Salvation, Shifting Winds, Price of Devotion, Somber Surrender, Disembody, Barter, Call to Arms, Answer the Call).

Otherwise it raises `mystic_reverberation` at the owner's seat. ~~A bot is never asked; it declines.~~ *S92 (M5-ctl-3):
a driven bot seat is asked like any seat and answers through `Bot.tick` (harmful spell → an enemy substitute, heal → a
damaged own unit); an undriven bot seat (`State.bot_undriven`) still declines.* The prompt's
context is `{ card_name, bearer_id, entries = { { label, name = uid } } }`. A pick answers `{ card_name = uid }`;
`"decline"` and anything else decline. Only the CASTER's seat decides the bot test (a bot opponent does not silence a human Kar-Mamok). The listener runs at priority 3, unowned, so an owned priority-3 trigger on the same seat (Essence Burst, Dreadful Command) is asked first. The prompt rides the drain's `continuations`, so the cast's discard waits for
the replay. The classes:

| Class | When | What repeats on the substitute |
|---|---|---|
| swap | the bearer's slot is the spell's only unit answer | the substitute takes that slot |
| rewalk | Trial of Stone, Trample Through, Telekinesis, Rebounding Throw | the substitute is fixed into the bearer's slot, the other unit answers are fixed and re-validated, and position / item slots are re-asked |
| part | Ravenous Swarm 2, Consume Carcass 3, Dilemma of Fate 8 (R4) | only the bearer's part, at the PRINTED amount |
| aoe | the bearer is the centre | the whole blast, around the substitute |
| aoe | the bearer is a victim | the printed per-victim damage, with no push |
| mirror | Arcane Mirroring | as swap, with the stashed trigger context |

"repeated on" prints only after a repeat actually ran.

**Reload.** `mystic_reverberation` is Flow class B (79 types / B 40), `LOST_WHAT = "spell effect"`: the repeat is
lost. The cast's pending-discard record (`Spells.open_cast_tail` / `settle_cast_tails`, carried by Flow's reload
record) still puts the paid card in its pile. The same record closes the reload hole for every drain prompt and every
nested-cast door (Rippling Potential, Spell Plunder, Spell Recall, Echo of Sarstan, Runefold, Liastrum Transmuter,
Chaotic Impulse). It settles innermost-first and restores each door's free-cast flags. **Since S73 F3 (owner ruling) the record opens at PAYMENT** at the four card doors (channel, reactive swift, proactive swift, Spell Recall) -- after `on_spell_played` and the frame push, before the counter window -- so a reload at ANY prompt after payment (Spell Immunity, the counter window, Persist / Protection mid-damage, a die prompt) settles the paid card into the pile resolution would have reached; the echo stays spent and the rest of the effect is lost. Every live terminal reuses and closes the same record (the card moves once). Residual: after a RESOLVER THROW a stale record could discard a second copy the player holds.

**Pinned by** `spec/s73_replay_seam_spec.lua`, `spec/s73_mystic_reverberation_spec.lua`, `spec/s73_mr_prompt_spec.lua`,
`spec/s73_f1_fixes_spec.lua`, `spec/s73_f2_fixes_spec.lua`, `spec/s73_f3_reload_tail_spec.lua`, `spec/s73_verifier_spec.lua`, `spec/s73_harness_scenarios_spec.lua`, the s56 / s68
fences and the S73 review, fix and verifier rounds (`docs/progress/phase_2bi.md`).

## G40 — NECROPHAGE: a unit gains another unit's printed skills for one activation; game over runs the full no-`on_activation_end` teardown (S74 / D-2, RP-11)

**Necrophage** (Barrow Defiler, griza; `lua/effects/necrophage.lua`):
- **Listeners.** Two `on_activation_start` listeners, one per seat, at priority 3, each owned by its seat, so it takes part in G35's order prompt. Registered at module load; the `rehydrate_after_load` re-arm is a belt.
- **When it fires.** The activating Defiler's owner, with at least one candidate ~~and a non-bot seat. A bot's Necrophage is never queued, so it never forces an order prompt on the human.~~ *S92 (M5-ctl-3 / -10): a driven bot seat is queued and asked like any seat (`Bot.SPECIFIC.necrophage`), but only when its policy would pick a card (`Necrophage.bot_would_pick`, nil-safe, set by the bot), so a bot decline never forces a `concurrent_trigger_side` prompt on the human; an undriven bot seat is not queued (the old behaviour).*
- **The prompt.** A `necrophage` decision raises a BANISH A UNIT pick plus Decline. The candidates are unit and seeker cards in ANY discard, once per pile. An entry is `{ label = "<card> (your/opponent's discard)", name = "<owner>|<card>" }`. A pick answers `{ card_name = "<owner>|<card>" }`; anything else declines.
- **The commit.**
  - The activation-effect record (G37) is armed FIRST.
  - Then ONE copy of the card is banished to its OWNER's pile, logically and then physically, with a warning line on a physical miss.
  - Then every printed skill is granted at its printed level, through `grant_skill` with a per-skill source.
- **Ending.** The copy ends at `on_activation_end`, and through the abandon hook on every other route: `end_activation_if_active` (the Defiler dying), Last Wail's `finish`, game over, and a reload with no activation.

**Delegated rulings N1-N10** (the full table is in `phase_2bj.md` §1):
- skills only, at their printed levels;
- copied activation-start triggers do not fire, including a copied Frenzied's compulsion;
- copied unimplemented skills, and a copied Necrophage, are inert;
- G34 max, with no same-name stacking;
- copied AP skills are usable this activation;
- reload: Flow class B (80 types / B 41), LOST_WHAT "Necrophage banish".

**Game over** (`State.close_flow_for_game_over`) now runs `Spells.abandon_activation_effects` and `Legacies.restore_entrap_on_abandon`, the same teardown `end_activation_if_active` runs. Both are pcall'd, and the abandon is one-shot through a module-local latch. Before, game over emptied the records bare: a Soul Tethering or Necrophage copy stayed on the unit permanently, even across a save, and an Entrap the Mind swap was never handed back. As a consequence, Reversion's abandon hook now returns its card at game over.

**Consume Carcass** now moves the physical card to the owner's banish, with a warning on a miss. Before, it moved the card logically only.

**Pinned by** `spec/s74_necrophage_spec.lua`, `s74_fn_spec.lua`, `s74_s21_spec.lua`, `s74_fs_spec.lua`, `s74_closures_spec.lua`, `s74_verifier_spec.lua`, `s74_harness_scenarios_spec.lua`, the s56 / s68 fences and the in-TTS scenario `s74.necrophage_copy`.

## G41 — ONE ATTACK-OUTCOME EVENT at every resolution path; a triggered retaliation re-checks reach when it resolves (S75 / D-3 batch 1)

**`on_attack_outcome`** fires once per resolved attack at EVERY path that calls `Combat.resolve_attack` for a real attack. `Combat.preview_attack` never fires it. The paths:
- `perform_attack`, the free attack, the granted-AP attack, Fang;
- the skill attacks, all through `_run_skill_attack` since S258 (G42);
- `resolve_retaliation`, which covers every free hit and Counterattack / Riposte;
- Trial of Stone (both swings), Rebounding Throw, Divine Retribution, Tempest Scepter.

**The payload.** It is stamped by `Combat.stamp_attack_outcome` with `attacker_id`, `target_id`, `attack_type`, `result_type`, `distracted` and `retaliation`. `distracted` is set by Distract through the `attack = result` field that every attack damage context now carries.

**How it fires.**
- At the nine `on_attack_resolved` emitters (*ten since S76*) it is MERGED into the same `Events.fire_ordered` call through `opts.also`. `Events._sorted_handlers` merges the handlers into one order (priority, bucket, sequence), so its owned priority-3 consumers share ONE §14.4 ordering block with `on_attack_resolved`'s. A Repelled push and a Counterattack are one choice.
- At the other paths it is a plain fire.
- The old events are not converted (converting an emitter is new code). `on_retaliation_resolved` now has no listener.

**Consumers:**
- **Mockery:** any enemy graze or critical graze; a Distracted hit counts as a critical graze.
- **Repelled:** the bearer's own ranged attacks, `retaliation ~= true`.
- **Sentinel** *(S77, G43)*: an enemy's non-retaliation attack; queued continuation only (not offered at the plain fires).

**The retaliation re-check (delegated ruling RT1).** A triggered retaliation (kind `"retaliation"`: Counterattack, Riposte) re-measures reach when it RESOLVES. `Combat.retaliation_range` is the retaliator's rng for a ranged unit, else melee reach; the same function gates the queueing. If the provoker is out of reach, because the order the players chose pushed it away first, the retaliation does not happen and one line is printed. `free_hit` (the ranged-while-engaged hit, and movement free hits) is not re-checked.

**Pinned by** `spec/s75_f2_spec.lua`, `s75_verifier_spec.lua`, `s75_p2_spec.lua` and the s66 C5 fence (`docs/progress/phase_2bk.md`).

## G42 — PENANCE is offered before the d20 of every attack its bearer performs; a RANGED skill attack provokes through one helper (S76 / D-3 batch 2)

**The offer.** `Combat.offer_penance(attacker_id, target_id, attack_type, proceed, on_bearer_defeated, settle)`
raises decision `penance` at the bearer owner's seat (0..min(level, health); ~~a bot declines~~ *S92: a driven bot is
asked and pays the least amount that makes a likely kill; an undriven bot seat declines*; an unrenderable
prompt declines) immediately before the attack's `Combat.roll_die` — after the declaration, the
`attack_declared` window, the ranged free hits and the target-exists check. Every attack site calls it
through **`Combat.penance_then`** (nil-safe; one helper, not per-file wrappers): `perform_attack`, the free
attack, granted-AP, Fang, retaliation / free hits, every skill attack, Trial of Stone, Rebounding Throw,
Divine Retribution, Tempest Scepter. **A new attack site must call it, or Penance silently skips it.**

**The payment** is SYNC `apply_damage` (no absorb, no Persist, no swift window). The extra is the amount
CHOSEN if at least 1 was suffered (PN-2'), held per seat and read by `Combat.resolve_attack`'s one
`bonus_damage` read (every result, the natural 1 included). A self-kill: no die, no outcome event, no
killer credited; a site's own cancel terminal runs (`valid=true, cancelled`, the cost stays spent).
`Combat.roll_die` wraps `on_refused` to drop the held amount (PN-8); every offer clears it first.

**Reload.** Flow class B (`penance`; census 81 / B 42). The bearer's own attack passes `settle`
(`perform_attack` / `free` / `reason` / `attacker_id`), so Flow settles the prompt like the die it precedes
(`_settle_attack_roll`); other sites read as a plain "abandoned" line.

**Ranged skill attacks provoke (SA-a).** `Actions.ranged_free_hits_then(unit_id, attack_type, target_id,
after, callback, dead_reason)` runs the engaged enemies' free hits (Nimble does NOT exempt a ranged attack)
before a RANGED skill attack, the granted-AP attack and Fang; a free hit that kills either side cancels.
Basic attacks keep their own inline loop. Reactive free attacks (`Actions._resolve_free_attack`) do not
provoke (SA-b). *S77 (G43): `opts.provokes` is the one exception — the reactive charge's attack can be answered by a Counterattack / Riposte (a different sense of "provoke" from these ranged free hits).*

**The AP skills** (Focused Blast, Fervor, Feign Opening, Overrun, Relocate, Soul Tithe) live in
`APSkills.DEFINITIONS`; the three attacks share `_run_skill_attack` (the S71 draining shape, G35 / G41).
*S258: every skill attack runs through `_run_skill_attack`, in a normal attack's order:
`Actions.attack_declared_then` (Rush of Salvation, Shifting Winds; a redirect moves the attack), a ranged attack's
free hits, Penance, the die, `Actions.roll_windows_then` (after_attack_roll for both seats, then the attacker's
after-roll step), `Combat.resolve_attack`, `Actions.hit_scored_then` (Disembody; the window context carries
`extra_damage` / `hit_extra`, the damage added after it), `opts.bonus` / `opts.hit_bonus`, `opts.before_damage`, the
damage (`Actions.apply_attack_damage` semantics: a Rush absorber takes the whole figure), the defeat, `note_hit`, the
ordered `on_attack_resolved` fire, the drain, a one-shot terminal. Hooks: `after_damage`, `before_event`,
`prepare_event`, `after_fire`, `on_refused`, `on_throw` (the doc block above the function).*
Overrun's pass-over damage lands BEFORE its `on_move_resolved` (OV-b'). Rulings: `phase_2bl.md` §1.

**Pinned by** `spec/s76_q1_spec.lua`, `s76_q2_spec.lua`, `s76_fm_spec.lua`, `s76_f2_spec.lua`, `s76_verifier_spec.lua`.

## G43 — The REACTIVE charge, the Catalyst seam and Convoke's successor seam (S77 / D-3 batch 3)

**The reactive charge.** `Phases.reactive_charge(uid, target_id, on_done, opts)` lets a NON-active unit
charge with no AP and no activation (Sentinel, Unleash). It reuses the drag charge's body
(`_charge_run(uid, target, dest, hooks)`), with an engine-computed landing
(`Movement.charge_landing_point`: base contact on the charge line, else the reach stop). "If able" is ONE
predicate, `Phases.reactive_charge_able` / `reactive_charge_targets`, used at the offer and re-checked when
the charge runs. The charge's attack is a **free attack** (RC-e): no swift reaction windows (S146: the after-roll proactive swift step does open, `Combat.after_roll_offer`), but `opts.provokes` lets
a Counterattack answer it. `Phases.is_charging(uid)` (the `_reactive_chargers` mark plus the drag charge's
flag) is what Brutal Charge reads, and only for the charge's own non-retaliation attack (BC-a). The mark
clears on every exit (`finish`, the early clear before the Cleave drain, `_action_after_activation`); the
yield is `owns_handoff = true`. A charge nested inside another move restores the outer `_move_continuation`,
and an Overwatch chain started inside an Overwatch chain stashes and restores the outer queue
(`_overwatch_stack`).

**The Catalyst seam.** `Spells.offer_catalyst(pk, card, cost, async_ok, reserve, on_done, opts)` is stage 1 of
`Spells.pay_cast_cost`, so every door that charges through it is reached; the two doors that charge outside
it (Liastrum Transmuter, Runefold Acquisition) call it themselves and `commit()` on success. The exhaust is
paid at commit. Affordability gates must use `Spells.catalyst_min_cost`. **A new door that charges a cast
outside `pay_cast_cost` must call `offer_catalyst` too, or Catalyst silently skips it.** *S92: `catalyst_bearers` no
longer returns `{}` for every bot — only for an undriven bot seat (`State.bot_undriven`); and a bot seat is offered only
when the caller passes `opts.bot_ask = true` (`Spells.pay_cast_cost` passes `Spells.bot_may_ask(pk, card)`), so the two
outside-the-seam doors (Liastrum Transmuter, Runefold) and every swift keep the bot's automatic payment (G47 S92).*

*S92 (M5-ctl-3): Sentinel, Unleash, Command Beast, Catalyst and Convoke no longer skip a bot seat; a driven bot answers
each through `Bot.tick`, an undriven one keeps the old decline. Convoke queues a driven bot's trigger only when
`ConvokeFallen.bot_would_pick` says it would pick.*

**Convoke's successor seam.** `process_defeat`'s async arm accepts an `in_place` successor
(`defeat_payload.in_place`), run in `_after_defeat_window` after the mastery award and before the relic /
discard sweep and teardown, so the new unit (and its `on_unit_deployed`) appears while the defeated unit is
still in `State.units`. Attachments move with reason `transfer`. Convoke's listeners are per seat and
re-armed by `EffectRegistry.reset()` / `rehydrate_after_load`.

**Reload.** `sentinel`, `unleash`, `command_beast`, `catalyst`, `convoke_fallen` are Flow class B
(census 86 / B 47; *92 / B 53 since S78, G44*); a reload at any of them declines.

**Pinned by** `spec/s77_b1_spec.lua`, `s77_b2_spec.lua`, `s77_b3_spec.lua`, `s77_f1_spec.lua`,
`s77_verifier_spec.lua` (`docs/progress/phase_2bm.md`).

## G44 — The twelve pack spells: the X cost, Landshift's two-pass window, Soul Mimicry's suppression (S78 / D-3 batch 4)

**The X cost.** A def with `x_cost = true` and `x_index = n` prices at the chosen X: `Spells.get_echo_cost(pk, name, x)`
(without X it prices X = 1), `Spells.valid_x`, `Spells.x_of(def, targets)`; `play_spell` refuses an
invalid X. **A door that prices before the slot walk must charge for the X chosen with its own modifiers**
(LD-c): Liastrum Transmuter hands `trigger_context = { x_price_discount = 2 }` to X-cost defs only, prices
after the walk, and refuses before spending its use when no X is legal. **A printed cost read outside a cast
goes through `Config.printed_echo_cost`** (`"X"` → 0, LD-d); a raw `card.echo_cost` in arithmetic is a bug.

**Landshift's window.** `first_activator_declared` runs twice on one context: the printed pass (non-initiative
seat, Seize the Initiative) then an any-seat pass at the initiative seat scanning only `timing.any_seat`
cards (`context._fad_pass`; the chain re-check stays in its pass; no re-response, LS-c). A pass with nothing
to offer raises nothing. A husk moved by an effect must call `Placement._refresh_contested_halos()`.

**Soul Mimicry.** A unit's own printed skills are exactly its UNMARKED `unit.skills` entries. The spell stashes
them on an activation-effect record (G37), deregisters them and grants copies; one idempotent restore (on
`on_activation_end` priority 3 and the abandon hook) puts them back. **An effect that changes a printed skill
in place (Great Shield's bump) must cooperate with the stash** (`SoulMimicry.sync_great_shield`); after the
restore, excess items shed (SM-e, `SoulMimicry.shed_excess_items`).

**Mystic Reverberation.** `MysticReverberation.VICTIM_SLOTS` names multi-unit slots that are victims, not bearer
roles (Crackling Trap). No MR class may be justified by bearer rank (MR-g).

**The physical mover.** `Bridge.move_card_from_discard_to_hand(pk, name[, guid])` (loose card or merged Deck
pile; true / false / nil, never throws).

**Reload.** Six class-B types (census 92 / B 53; *94 / B 54 since S79, G45*); a reload at any of them declines.

**Pinned by** `spec/s78_p1_spec.lua`, `s78_p2_spec.lua`, `s78_p3_spec.lua`, `s78_f1_spec.lua`, `s78_f2_spec.lua`,
`s78_verifier_spec.lua` (`docs/progress/phase_2bn.md`).

## G45 — The opponent's quiet-point swift window; per-seat spell flags; Quicken; Enforce Balance's discard (S79 / R-28)

**The window.** `Phases._prompt_action` (`phases.lua:1690`) is the one raiser of the active player's menu, so "the
menu is about to be raised" IS the quiet point (`:1755`). Before it raises, it calls
`SpellsSwift.offer_proactive_window(owner, uid, hooks)` (`spells_swift.lua:4414`, `pcall`'d): the NON-active seat
gets `proactive_swift_window` (Flow class A) listing `SpellsSwift.proactive_window_swifts(seat)` — proactive swifts
(no `timing`, or `any_time`) plus channels whose Quicken holds for that seat, each legal by `can_play_spell` and
live by `is_reaction_live`. A Pass raises the menu with `quiet_point_done`; a cast drains granted actions and
re-queues the menu, which asks the same seat again. A queued menu asks at promotion (`:1993`). **Nothing is
offered** with prompts off (a human seat), in a sub-activation, while a reaction window or the resolution stack is
open, or after the game ends. No window between activations (R28-b). **A new raiser of `action_choose_action` must go
through `_prompt_action`**, or the window is skipped.

**A bot seat is ASKED, silently (S85, amends R28-a's "not offered to a bot"; owner ruling "decide silently").** It is
never prompted and not governed by the Reactions toggle (BOT3-ctl-9). After the other gates,
`offer_proactive_window` (`spells_swift.lua:4514`) calls the nil-safe hook `SpellsSwift.bot_proactive_chooser(seat,
{active_pk, unit_id, available_swifts})` under `pcall` — registered by `bot.lua` as `Bot._proactive_hook`; spells_swift
never requires Bot. It returns `(name, fin)`. nil, a fault, or a name not offered → `false` with nothing raised,
printed or written (no fingerprint), and the menu follows exactly as before; no hook → `false`. An offered name runs
`_proactive_window_cast` at the bot seat under a local `pcall` and a `hooked` latch (a throw after the menu hook ran
returns true, so Phases raises no second menu); a refused or cancelled cast records the R28-f pass; `fin(cast)` is
called once on every outcome. The list itself is `free_copies`-gated (G47, BOT3-ctl-10).

**A Pass holds until the state changes** (R28-f). `SpellsSwift.quiet_point_fingerprint()` is stored on
`act._quiet_pass_fp`; the window is skipped while it still matches. The field is in the move's Undo footprint
(`state.lua:2089`) and is cleared after a successful Undo (`phases.lua:2251`). **A new kind of state change a
swift could answer must be in the fingerprint**, or a Pass outlives it.

**Activation flags are the owner's; the spell record is per seat.** `Spells.caster_owns_activation(pk)` gates
`channel_played`, `spell_played` and the Dual Spell count at every cast door — a swift the other seat casts marks
none of them. `Spells.mark_spell_played(pk)` writes `act.spells_played_by[pk]` unconditionally at all three cast
doors (SS-a); Spell Strike reads its bearer owner's entry. **A new "if you played a spell this activation" reader
reads `spells_played_by[<its owner>]`, never `spell_played`.**

**Quicken.** `Spells.quicken_holds(pk, def)` is the one reading (`ally_defeated` counts only `pk`'s own losses).
A quickened channel skips the owner check and is neither blocked by nor counted toward the one-channel limit, at
either seat (QK-a, game_rules §7.1; `spells.lua:3330`).

**Endless Rage is proactive** (R28-h). `action_phase_any` is kept as an emitter and a responder rule, but no card
names it, so it never prompts and the S33 two-window chain at activation start is unchanged. Register R-4's
rationale is superseded.

**Enforce Balance.** The opponent picks each discard (`enforce_balance_discard`, class B, at the opponent's seat;
mandatory — Auto / junk / a refused render take the first sorted name; a bot, one distinct name or a bare caller
take it unasked); the physical card moves. "Your hand" excludes the card being cast (EB-b).

**Drops.** While the window is up its owner may drop an offered card to cast it (`main.lua:1048`); the active
seat's own card drop is homed with "Wait — the opponent may cast a swift first."; a standee drag snaps back.

**Reload.** `proactive_swift_window` is class A (re-entered through `_prompt_action`; S289 fix round: at the
`activation_start` step, before the activation-start triggers fired -- `current_activation.start_triggers_pending` --
Flow re-enters the step itself, `Actions._activation_start_step`, so the triggers fire once); `enforce_balance_discard` is
class B. Census **94 = C 6 / A 16 / A\* 18 / B 54**.

**Pinned by** `spec/s79_r28_spec.lua`, `s79_f1_spec.lua`, `s79_verifier_spec.lua`, `s79_rulings_spec.lua`
(`docs/progress/phase_2bo.md`); the bot branch by `s85_bot_reactions_spec.lua` (`docs/progress/phase_3c.md`).

## G46 — A move may CURVE: the chord first, else an engine-found witness path; the path rides the payload; the standee walks it (S80 / CA-15)

**The rule (§6.2, "curves allowed").** `Movement.validate_move(uid, dest, opts)` (`movement.lua:829`) handles a move in four steps:
1. The DESTINATION clauses come first, with their own reasons: null speed, chord > bound, not a position, off the battlefield, landing on a region, a flyer landing on a model.
2. Then the straight chord is tested against the two PATH predicates (`has_loe`; `has_clear_charge_path` with the mover's base). If it passes, the answer is the pre-S80 one, with `path` = the 2-point chord.
3. A walker landing ON a model keeps "path blocked by <id>" and is not searched.
4. Otherwise `Movement.find_move_path` (`:1329`) looks for a witness.

A **legal path** (CP-b) is a polyline whose summed length is ≤ `max_inches` + 0.001". Every segment passes the chord's two predicates, and every waypoint's base is on the board and off every region, model and husk. A valid result carries `path` + `path_inches`. A refusal keeps the chord's reason as prefix plus `Movement.path_refusal_suffix` (`' -- no path within N"'` / `' -- search limit reached'`). **Charge, shift and Flying are not touched**, and neither is the overlay (still the SPD circle).

**The search (CP-c, m2, m3).**
- Lazy Theta* on a `PATH_GRID_INCHES` = 0.5" lattice anchored on the unit, ellipse-pruned.
- The goal is tried by a real segment from every expanded node.
- The result is string-pulled, then refined (`_refine_path`).
- The lattice is searched up to `PATH_SLACK` = 5% over the bound; the witness must fit the bound itself.
- **Sound, not complete:** a returned path is always legal, but a route tighter than the lattice, or within 5% of the bound, may be refused.
- Deterministic.

**Hazards first (HZ-a).** With Hazardous pieces on the board, a first pass forbids every segment that enters one (`Terrain.base_path_enters_terrain`). Only if it fails does an unrestricted pass run. `hazard_free = true` marks a clean witness, and `opts.avoid_hazards = false` skips the first pass. A clear chord across a hazard is returned as is.

**The budget (PF-a).** `PATH_NODE_CAP` = 600 expansions per CALL, shared by both passes. Measured under MoonSharp at ≈ 50 ms + 1.5 ms an expansion, so the worst stall is about 1 s. `Movement._last_path_stats` = `{expansions, cap_hit, passes, lattice_inches}` for the last call. **A new caller that searches in a loop pays this per call.**

**Bounds (CP-e, CP-h, CP-j).** `opts.max_inches` REPLACES the SPD bound and bounds the path's summed length. A capped grant ("moves up to N") passes `Movement.grant_move_opts(uid, cap)` = min(cap, effective SPD). The door (`Phases._granted_destination`) and both executors read that one helper. Rush of Salvation passes 2×SPD. **A new move door calls `validate_move`, or `grant_move_opts` + `validate_move` for a capped grant — never its own chord test.** Overrun is the one sanctioned exception (OV-a): it keeps the chord fast path, then calls `find_move_path` with every unit and husk excluded and judges its pass-over set along the witness segments, ordered by distance along the path.

**The payload (CP-g).** Every `on_move_resolved` from a validated move carries `path`: the paid move, both granted executors, Rush, Overrun. Payloads carry `path` only; `path_inches` stays on the validation result. `Terrain._payload_path` trusts it only if there are ≥ 2 finite points, starting at `origin` and ending at `destination`; otherwise the chord is used. Hazardous judges each segment, and a segment that starts on the piece is exempt, so **leaving and coming back is entering** (V-2). HZ-b extends the same reading to a straight swept move across a second blob of the same piece. **An emitter that moves a unit somewhere other than its validated path must not pass the path**, e.g. the push-interrupted arm passes nil.

**The standee walks (CP-i, V-1).** `Bridge.move_standee_along(guid, final, path)` (`bridge.lua:9677`):
- A nil or 2-point path is exactly one `setPositionSmooth(final)`.
- Otherwise it moves one leg per waypoint, each after the previous stops (`Wait.condition` on `not isSmoothMoving`, 3 s timeout). The last leg goes to `final`, and the object is re-fetched by GUID each leg.
- **Any newer call for the same GUID supersedes a running walk**, even a straight one (`Bridge._path_walk_gen`).
- Before each leg, the walk checks that the engine still has the unit at the walk's destination. If not, it makes one smooth move to the engine's position and stops; if the unit is gone, it stops.
- Not saved.
- **A new mover that animates a validated move calls this, not `setPositionSmooth`.** On a paid drop the standee visibly goes back to the first waypoint and walks round.

**What a bot must know.**
- `Movement.find_move_path(uid, dest, {max_inches, grid_inches, node_cap, exclude, skip_chord, avoid_hazards})` is the reachability oracle. `validate_move` now answers reachability (within the slack), not chord visibility.
- The engine picks the route (Q3); a bot cannot steer it.
- Budget the sweep: hundreds of probes at ~1.5 ms an expansion is seconds of stall.

**Pinned by** `spec/s80_ca15_spec.lua` (25), `s80_f1_spec.lua` (48), `s80_verifier_spec.lua` (31, incl. V1 / V2 / HZb1–3 / PF-a), amended `movement_spec` and `s35_trample_rush_bounds_spec` (`docs/progress/phase_2bp.md`).

## G47 — A BOT SEAT is a roster entry; the bot answers through the seat's own doors; the human cannot answer for it (S81 / Stage 3 M1; amended S82 / M2, S85 / M3, S87–S91 / M4, S92 / M5, S93 / M6)

**The flag.** `State.is_bot(pk)` reads `State.bot_players` (S49 roster), never `State.hot_seat`. A human-vs-bot table IS
hot seat (one human seated), so every bot arm in a seat gate sits BEFORE the hot-seat fall-open
(`_prompt_owner_ok`, `_drop_owner_ok`, `_paint_seat_cue`).

**The mode.** `Bot.vs_bot` (set by `setupVsBot` / the HUD toggle; cleared by `setupVeteran` and by a plain load) is the
only bot state that is saved: `vs_bot` / `bot_seats` ride BESIDE State in `onSave` (never in `State.serialize`, which
is Undo's snapshot). `Bot.after_load` re-arms the roster and the loop before the reload re-raise. The roster table
itself is never saved (RP-9).

**The driver.** `Bot.tick` (a `Wait.time` loop) acts on the item a bot seat owns — the pending decision's
`player_key`, or the placement turn, which raises no decision — at most once per tick, through
`State.resolve_decision` or the button handler that resolves that type. It never uses
`State._decision_auto_resolver` (the inline test hook) and never answers a human seat. Owner-less prompts are answered
only when every seat is a bot.

**Refusal.** An answer is refused only when the same question (type, seat, unit, window, target, kind) comes back
DIRECTLY from it with no other decision answered in between (`State._decision_resolve_count`, engine, never
serialized). Declines / passes / retaliate / dice are repeatable, capped. When the answers run out: one red
`[Bot] stuck on <type>` line naming the HUD toggle, and no further action on that key. **S82:** a spell or skill the
bot chose stays in the menu's answer list flagged `tried` (keyed per activation table and remaining AP) and is skipped
— never removed, so the watchdog's indices still line up; while a physical die is in the air (`Bot._rolling`) the tick
waits instead of answering.

**Answers.** `Bot.SPECIFIC` / `Bot.GENERIC` give every `Flow.CLASS` type an answer path; `spec/s81_bot_census_spec.lua`
fences the two both ways. A new decision type therefore needs a bot answer or the census goes red.

**Enumerator (Stage 3 API).** `Bot.activatable_units(pk)`, `Bot.legal_actions(uid)`, `Bot.sample_moves(uid, goal)`
(≤ 10 `validate_move` calls; stops before a call that could pass 900 expansions), `Bot.husk_points(n)`,
`Bot.deploy_points(pk, n, standee)` — all built only from engine predicates. **S82:** `Bot.castable_spells(pk, uid)`,
`Bot.SPELL_EXCLUDED`, `Bot.SKILL_KINDS`, `Bot.roll_physical(d, pk, why)`. **S85:** `Bot.granted_moves(uid, opts)`,
`Bot.sample_moves(uid, goal, {max_inches})` (judged with `Movement.grant_move_opts`), `Bot.terrain_points(guid, n)`,
`Bot.terrain_piece(pk)`, `Bot.husk_points(n, toward)`, `Bot.planned_corner(pk)`, `Bot.corner_order()`,
`Bot.opposite_zone(z)`, `Bot.carry(pk, guid, xz, yaw)`.

**S82 (M2).** Dice are the seat's PHYSICAL d20 tossed at `Bot.DIE_SPOTS[pk]`, resolved only while the same decision
table is pending; any failure falls back to the virtual d20. A spell is the card drag's menu answer
`{action="spell", card_name}` (never a composed targets array) with `Bridge.capture_spell_drop` armed; a skill is
`{action="skill", skill_name}`. A slot or picker prompt is answered only when it is `mandatory` or the bot's own plan
for that seat names that card or skill (F-7); otherwise the M1 decline stands. A compelled slot routed to the bot gets
a legal option at once (BOT2-f).

**S85 (M3) — granted actions.**
- **Doors.** A granted prompt is answered only with its own vocabulary: `action_granted_attack_target` a PAINTED
  `{target_id, attack_type}`; `action_granted_move` a destination from `Bot.granted_moves` (capped by the grant's
  `max_inches`, judged with `grant_move_opts`); `action_granted_ap_choose` ONE sub-action (an attack skill, the plain
  attack, a move, or `"end_granted"` — the grant is one action, not a balance); `relentless_surge` a dead-card discard
  `{card_name}`; `dreadful_command` an ally `{card_name = <unit id>}`; `last_wail` `{last_wail = true|false}`. None of
  them has a blind first-option fallback. `Bot.legal_actions` is never used for a granted unit (it returns `{end}` for a
  unit that is not active). The watchdog key carries `ap_budget`; a refused granted skill is tried per
  (unit, skill, budget).
- **Borrowed units.** A unit the bot controls but does not own (Entrap the Mind, a Last Wail spirit) is not the bot's:
  `_own(u, pk)` requires no other true owner. It is never moved and never the target of a friendly effect; it may only
  attack the opponent, pay a COST pick, or take Battle Cry's attack.
- **Value tiers.** The one spell per activation is chosen by tier before cost: damage / heal, then grant / control,
  then utility.
- **Engine (every seat).** A granted-AP move provokes the leave-engagement free hits unless the grant says
  `no_retaliation`, as `execute_granted_move` does; the grant stays paid through the hits, a defeated mover does not
  move, a push interrupts the move, the callback runs once.

**S85 (M3) — placement.**
- **The bot carries; it never writes `pending_drop`.** A bot terrain piece or husk is placed only through
  `onObjectPickUp(colour, obj)` (paints the rings) → a physical move → `onObjectDrop(colour, obj)`; the engine
  validates it as any drop. The piece is locked the moment the drop is accepted. The confirm is a separate answer one
  pace later. While `Bot._carrying` is set `Bot.tick` returns `"carrying"`; while a terrain search is unfinished it
  returns `"searching"`. "Skip terrain" is the bot's last answer, offered only after an exhaustive search (skip is
  permanent).
- **The seat gate order** in `Placement._handle_drop(obj, player_color)`, both branches: bounds envelope (an off-mat
  drop of the PENDING piece withdraws the drop) → channel gate → **seat gate** (on a bot seat's turn every coloured
  drop except `Bot._carrying.guid` with the carry's colour is refused, sent home — or to its pending spot if it is the
  pending piece — with one line; colourless drops pass) → ownership (terrain) / stage (husks) → **one pending drop at a
  time** (a different piece while one is pending goes home; re-dropping the pending piece moves it). Every refusal
  keeps the keep-out rings that a carry or a pending drop owns.
- **Confirm-time check** (`Placement.confirm_pending` → `_pending_piece_state`): `"here"` (within `_tolerance()`
  0.5", and for terrain within `PENDING_YAW_TOLERANCE` 3° of the pending yaw, or unreadable) registers as before;
  `"moved"` is re-judged STRICTLY (no nudge) where the piece rests, at its live yaw — legal registers there with one
  line, otherwise (illegal, not resting, off the envelope, an arbitrated husk, or a husk that would now need
  arbitration) the confirm cancels, the piece goes home, the turn stays, and an arbitration seat is handed back;
  `"gone"` (no object, or destroyed) cancels.
- A refused bot husk goes home unlocked (the shared tray); terrain is re-locked.

**S85 (M3) — reactions and the quiet point.**
- **Never prompted.** A bot responder answers every reaction window and the quiet point through the two nil-safe
  hooks (`SpellsSwift.bot_reaction_chooser` = `Bot.reaction_choice`, `answer_protocol.md` §9;
  `SpellsSwift.bot_proactive_chooser` = `Bot._proactive_hook`, G45), in the same frame, with no decision and no
  "thinking" paint. Both return nil unless `Bot._running`, so an undriven bot seat declines silently. A
  `swift_reaction` prompt raised anyway (no hook: partial load) is answered by `Bot.SPECIFIC.swift_reaction`.
- **The answer is `{ card_name }` only, with no physical capture.** The window fills a ward's `target_id` and a
  counter's `{card_name, player_key}` itself; `Bridge._pending_spell_drop` is one slot, and a counter window opens
  while the human's dragged card is captured. `_cast_plan` is armed only for a card that walks slots.
- **Policy:** a ward only against a lethal hit it saves (the hit projected with `State.activation_spell_effects` —
  Frailty records and armed wards on THIS target — and Caldera's Fist's registration); a counter only against an
  enemy spell costing ≥ 4 (printed, or the charged cost on the cast's top frame); the quiet point a kill, then a heal;
  everything else declined. A lethal ward skips the deploy reserve but needs `echo >= cost` — no Soul Sacrifice /
  Catalyst payment mid-window (BOT3-ctl-7). *S92: still true — and the engine now enforces it (`Spells.bot_may_ask`):
  a bot is prompted for a payment only on its own menu channel cast, never in a window.*
- **Engine (every seat): only FREE copies are offered** (BOT3-ctl-10). `SpellsSwift.free_copies(pk, name)` = hand
  copies − `pk`'s unresolved `ResolutionStack` frames of `name` with `from_hand ~= false`. The reaction scan lists one
  `available_swifts` entry per free copy; `proactive_window_swifts` lists a card only with one free. **A new frame
  pusher that holds no hand card sets `from_hand = false`** (Spell Recall and the Mystic Reverberation replay do). Known
  gap: a cast tail pops its frame before `on_spell_resolved` and discards the card after it (BOT3-ctl-11,
  `deferred_interactions.md` D-24).

**S87–S91 (M4) — difficulty levels.**
*Names (2026-11-20): in G47, Normal / Hard are the code keys `normal` / `hard`. The menu's Normal runs key `hard`;
the menu's Hard is Claude through the connector; key `normal` is reached by the harness only.*
- **Per seat, on `Bot`, never State.** `Bot._levels[pk]` ∈ `Bot.LEVELS` (`easy` / `normal` / `hard`); Normal is stored
  as absence. `Bot.level(pk)` validates on read (garbage → `"normal"`), `Bot.set_level(pk, lvl)` clears the seat for
  Normal or anything unknown, `Bot.level_word(pk)` is the HUD / chat word. Undo and the MG-4 State scan never see it;
  `Bot.start` never resets it.
- **Chosen at the menu only.** `setupVsBotEasy` / `setupVsBot` / `setupVsBotHard` → `Bot.setup_vs_bot(player, level)`
  sets `player2`'s level BEFORE `Setup.start_standard()`; the plain Clash button (`Bot.on_standard_mode`) clears every
  seat. No in-game cycle; the HUD toggle only shows the level ("Blue: Bot (Normal)" for key `hard`). *S156:
  `setupVsBot` and `setupVsBotHard` both start key `hard`.*
- **Saved beside State.** `Bot.save_fields` writes `bot_levels` (non-Normal seats only) only in a vs-Bot game;
  `Bot.after_load` clears every level on every load, then re-applies a vs-Bot save's levels (validated) before the
  roster is re-armed.
- **Normal is the reference behaviour.** Every policy entry point checks the level at its top; Hard and Easy
  **re-rank or filter the answers Normal builds** (Normal's bodies moved verbatim into `_X_normal` locals; ties keep
  Normal's order), and the 15 golden Normal fingerprints (`spec/helpers/s89_golden.lua`, from the pre-S89 code) fence
  Normal's identity. Where Normal's own body reads a level-dependent helper (`Bot.move_goal`, `Bot.echo_reserve`), a
  Hard or Easy seat gets its level's answer there too. Hard's evaluator reads only `{preview = true}` stats
  (`Bot.attack_profile`) — it never rolls, applies damage or rewinds. `Bot.HARD.OFF` (ablation switches) is empty in
  play.
- **The canary.** Every non-Normal branch bumps `Bot._hit(pk, tag)` → `Bot._level_hits[pk][tag]`; the match harness
  refuses an `a ≠ b` verdict when the non-Normal side never branched. A new level branch must bump it.
- **Noise.** Easy's mistakes come from `Bot.noise(...)`, a stable hash of (round, unit, AP, tag …) — **never
  `math.random`**: the watchdog re-asks and walks tried entries by index, so one decision's order must be the same on
  every re-ask (M4-ctl-1).
- **No position writes in a query.** Easy's `E.keeps_attack` asks `Combat.validate_attack_geometry` with a read-through
  overlay in the unit's `State.units` slot (`__index` / `__newindex` to the real unit), restored after the pcall, and
  `E.restore_overlay` (top of `keeps_attack` and of `Bot.tick`) puts back a slot an escaped exception left (S63 F1b).
- **The charge door traces LoE at every level** (S91, a defect at every level, not an Easy feature). ~~`_charge_door_ok`
  accepts a landing only when `Phases._charge_landing` is valid AND `Movement.has_loe_to_base` from the final landing
  to the target's base is clear (both standees excluded) — the clause `Combat.validate_attack_geometry` applies after
  the 2 AP are spent. A Frenzied unit is exempt (its compulsion is LoE-blind and End is refused while it holds). The
  engine's own drag-charge door is still LoE-blind for a human (owner question, `phase_3d.md` §10).~~ *S92 (owner
  ruling M5-own-1): the trace moved into the engine — `Movement.validate_charge_destination` clause 5 (G48) — so the
  human drag door, the pick prompt, Frenzied's `can_charge_any` and Sentinel / Unleash all refuse a no-LoE landing.
  `_charge_door_ok` is now just `Phases._charge_landing(...).valid` (same final point, same exclusions); its own trace
  and the Frenzied exemption are gone (a Frenzied unit with no LoE-legal charge is no longer compelled).*
- **Bot-side placement guard** (M4-ctl-4): Hard's D7b deploy points pass `H.deploy_point_ok`
  (`Bridge.validate_placement` + `Bridge.worst_overlap` incl. husks + `Terrain.circle_overlaps_region`) because the
  engine door does not check husks.
- **The terrain search never holds a tick** (S90): probe, coarse and fine lattice in ticks of their own; a driver
  slice stops at `TERRAIN_VALIDATION_BUDGET` calls or `Bot.TERRAIN_SLICE_MS` (120) of `Bot._clock`, never inside a
  candidate's five checks. *S92: the probe itself is cached per piece per game (G48), so only the first probe of a
  piece costs ~1.3 s.*

**S92 (M5) — what the bot now casts, uses and answers** (`docs/progress/phase_3e.md`).
- **Position-slot spells** (Normal / Hard): Cataclysmic Blast, Telekinesis, Trample Through, Dimension Breach, Answer
  the Call (`Bot.POSITION_CASTS`). A cast is offered only with a plan (`Bot.position_cast_plan`) whose points were
  judged by the engine's own checker (`Phases.spell_position_check`, G48); the slot is answered from
  `Bot._cast_plan.point_plan` — up to 3 ranked points, each re-judged by the live `context.check` — then the centre
  for a compelled slot, then cancel. Only a slot `_slot_owned` by the bot. Mind Harvest stays excluded; Rush of
  Salvation and Landshift are reaction-only.
- **Point skills** (Normal / Hard): Teleport, Overrun, Relocate are `Bot.SKILL_KINDS` kind `"point"` (19 kinds), offered
  only with `Bot.point_skill_plan`, answered from `Bot._skill_plan` with tried points tracked (a refused skill point
  re-arms WITHOUT counting, so the bot must not repeat it). Hard may provoke below `Bot.HARD.RETALIATION_RISK_P` (0.25); Normal never
  provokes while retaliators stand. Easy plans neither (tier-0 spells; M5-ctl-9).
- **Payments.** Echo → Catalyst (Normal / Hard; `catalyst_min_cost` keeps the reserve) → Soul Sacrifice (the active
  bearer keeps `SACRIFICE_MARGIN` 2 and survives the engaged enemies' printed hits). The SPECIFIC `catalyst` /
  `soul_sacrifice` answers apply only when the engine asks (below).
- **Soul Tethering** — the three decisions are answered (onto the activating unit; the most useful skill this
  activation; never the reserve card; decline when nothing helps).
- **The optional "may" prompts** — penance, sentinel, unleash, command_beast, catalyst, convoke_fallen, necrophage,
  mystic_reverberation, salvage_pick, demand_confession_reveal / _answer, choice_of_malady (engine gates lifted,
  M5-ctl-3) and persist, damage_absorb, overwatch, distract, spell_immunity, divine_retribution, hammerhafts_heritage_draw,
  call_the_fallen, andravons_protection, calderas_fist, chaotic_impulse, liastrum_transmuter, the top / bottom picks
  (previously GENERIC declines) — each by a greedy rule (kill checks: `Combat.preview_attack` over 20 faces ≥
  `Bot.MAY_KILL_P` 0.5). **Persist is always accepted, at every level** (M5-ctl-5). Easy answers the optional ones on a
  50 % `Bot.noise` coin (`Bot.EASY.MAY_P`), Persist excepted. ~~Knockback / pull distances stay 0.~~ *(S93: chosen,
  below.)* Each delivered answer bumps `Bot._answer_counts[tag]`.
- **The undriven-seat rule (M5-ctl-10).** The engine never reads `Bot.*`; it reads `State.bot_answers(pk)` (a roster
  bot seat while the loop drives it) and `State.bot_undriven(pk)` (a roster bot seat nothing answers). `State._bot_driving`
  is written only through `State.set_bot_driving(on)` — `Bot.start` true, `Bot.stop` false — and is a session property:
  never serialized, not reset by State.init. **Every lifted gate keeps the old automatic decline for an undriven bot
  seat**, so a stopped loop never stalls the game at a new prompt.
- **The swift-payment rule (BOT3-ctl-7 / -8, review M-1).** **A bot is never prompted inside a reaction window.**
  `Spells.bot_may_ask(pk, card)` is true only for a driven bot paying for a CHANNEL card while
  `SpellsSwift.open_reaction_window()` is nil — its own menu cast. `Spells.pay_cast_cost` threads it as `bot_ask` into
  `offer_catalyst` (`opts.bot_ask`) and `_pay_cast_cost_core`; every swift, every cast inside a window, the two doors
  that charge outside the seam and an undriven seat keep the automatic payment (echo when it covers the reserve, else
  sacrifice; no Catalyst). The S85 "never prompted" rule for the windows themselves is unchanged.
- **Necrophage / Convoke don't cost the human a question.** A driven bot's trigger is queued only when
  `Necrophage.bot_would_pick` / `ConvokeFallen.bot_would_pick` (set by the bot, nil-safe, pcall'd) say it would pick,
  so a bot decline never raises `concurrent_trigger_side` at the human.
- **The attention check (RP-10's bot half, M5-ctl-2).** `Bot.tick` calls `M5.check_attention()` after
  `_check_gave_up`: when `State._attention_count` passes `Bot._attention_seen` in a game with a bot seat, ONE
  `[Bot] table check: <card> -- the engine believes <believed> (<class>). The bot keeps playing.` line for the newest
  `retry_failed` / `desync` record (`gave_up` stays `_check_gave_up`'s). Re-baselined by `Bot.start` and silently when
  the count drops (State.init). The bot never stops for an attention.

**Amended S93 (Stage 3 M6, `docs/progress/phase_3f.md`) — the bot uses its whole deck.**
- **Every new bot action goes through a door a human uses (M6-ctl-1).** `_action_execute` gained two verbs,
  `{action = "relic", relic_button = <id>}` and `{action = "legacy", legacy_name = <name>}`
  (`Phases._action_relic` / `_action_legacy`), dispatched BEFORE the Frenzied / Single Minded gates exactly as the
  old HUD buttons did; the HUD relic / legacy buttons now resolve through them, so there is one path. An id not in
  the live list (`ActiveRelics.get_available` / `Legacies.get_available_actions`) is refused (amber "... is not
  available", menu re-raised, counts toward the unknown-verb limit). An item at deploy is a physical drop:
  `onObjectDrop(nil, card)` → `onUnitTargetClick(standee)` → `UI_Decision.resolve_equip_confirm("confirm")`.
- **The silent engine picks are bot choosers, never prompts (M6-ctl-2):** `Legacies.bot_essence_target`
  (Essence Burst), `SpellsSwift.bot_enforce_discard` (Enforce Balance), `Events.bot_trigger_order` (same-owner
  trigger order). Asked only when `State.bot_answers(pk)`, in the same frame, pcall'd, validated against the
  engine's own list; nil or invalid → the old sorted default. Registered by `Bot.start`.
- **Push / pull distance is clamped by the engine to `0..max_inches` for every seat (M6-ctl-3)** (`ui.lua`
  `_forced_distance`; non-number / NaN / negative → 0). The knockback context now carries `pending_damage` /
  `pending_result` (the hit about to land).
- **Levels (M6-own-2):** items at deploy at every level (Easy included); relic actives, Runefold, Spell Recall,
  Reforge, Necromancy, the relic-claim value table, push / pull distances, the choosers, mulligan and the initiative
  bid at Normal and Hard only. Easy is otherwise M5's, except two guards that stop casts the engine refuses
  (M6-ctl-6 / -7: Necromancy needs `APSkills.summon_space_ok`; a spell whose mandatory slot 2 has no candidate —
  Barter, Answer the Call — is not offered). Call / Swap Spellbound stay excluded (`Bot.M6_EXCLUDED_SKILLS`).
- **Frenzied "if able" = the charge door accepts it** (S93 debug, every seat): `Movement.can_charge_any` asks
  `Movement.charge_door_landing` (validate → landing point → `Phases._charge_landing`, pcall'd; a throw is a
  refusal), and `Bot.legal_actions` builds its charges from the same call. Enemies at 0 health no longer count.
- **A saved game never carries a runtime cache:** `State.serialize` drops terrain's `_blob_footprints` (a mixed
  table TTS's JSON refuses), so `onSave` no longer throws after a Hazardous check.
- **M6 counters count on ACCEPTANCE** (`Bot._act`'s `ans.accepted` probe); M5 (S92) tags still count on delivery.

**F-1 (engine).** `_seeker_available` refuses a seeker that is already STAGED as well as one already deployed.

**Pinned by** `spec/s81_bot_census_spec.lua`, `s81_bot_policy_spec.lua`, `s81_bot_driver_spec.lua`,
`s81_bot_flow_spec.lua`, `s81_bot_fixes_spec.lua` (52), `s81_bot_verifier_spec.lua` (22) (`docs/progress/phase_3a.md`);
S82: `s82_bot_dice_spec.lua`, `s82_bot_spells_spec.lua`, `s82_bot_skills_spec.lua`, `s82_bot_compelled_spec.lua`,
`s82_bot_fixes_spec.lua`, `s82_bot_verifier_spec.lua` (`docs/progress/phase_3b.md`); S85:
`s85_bot_granted_spec.lua`, `s85_bot_placement_spec.lua`, `s85_bot_reactions_spec.lua` (`docs/progress/phase_3c.md`);
S87–S91: `s87_bot_levels_spec.lua`, `s87_bot_match_smoke_spec.lua`, `s88_bot_hard_eval_spec.lua`,
`s89_bot_hard_policy_spec.lua` (+ `helpers/s89_golden.lua`), `s90_bot_terrain_tick_spec.lua`, `s91_bot_easy_policy_spec.lua`
(`docs/progress/phase_3d.md`); S92: `s92_bot_position_spec.lua`, `s92_bot_prompts_spec.lua`, `s92_charge_loe_spec.lua`
(the bot door), and the flipped pins in `s72_soul_sacrifice_spec`, `s73_mystic_reverberation_spec`,
`s74_necrophage_spec`, `s74_fn_spec`, `s74_fs_spec`, `s76_q2_spec`, `s77_b1_spec`, `s77_b2_spec`, `s77_b3_spec`,
`s78_p2_spec`, `s81_bot_census_spec`, `s81_bot_fixes_spec`, `s82_bot_spells_spec`, `s82_bot_skills_spec`,
`s82_bot_verifier_spec` (`docs/progress/phase_3e.md`); S93: `s93_bot_items_spec`, `s93_bot_mulligan_bid_spec`,
`s93_relic_verbs_spec`, `s93_bot_relics_spec`, `s93_bot_runefold_spec`, `s93_push_pull_spec`,
`s93_bot_choosers_spec`, `s93_frenzied_stuck_spec`, `s93_bot_refused_offers_spec`, `s93_save_terrain_cache_spec`,
`s94_bot_hard_m6_spec`, and the amended `ui_spec`, `s77_f1_spec`, `s81_bot_policy_spec`, `s91_bot_easy_policy_spec`
(`docs/progress/phase_3f.md`).

## G48 — The engine says when the TABLE needs a human; a position decision carries its own checker; a charge needs line of effect; a terrain probe is cached (S92 / Stage 3 M5, RP-10)

**The attention signal (RP-10).** `State.note_attention({source, card, seat, class, believed, hud})` is raised by every
chat line that tells a human to repair the table ("move it by hand") and by the implicit desync beacons. It writes
`State._attention_count` (monotonic — a poller compares, nothing clears it), `State._attention_last`
(`{source, card, seat, class, believed, count}`), `State._attention_log` (the last `State.ATTENTION_LOG_MAX` = 10, oldest
first); `class` ∈ `State.ATTENTION_CLASSES` — `retry_failed` (a physical move retried and still missed), `desync`
(State and the table disagree and nothing retries), `gave_up` (from `State.note_decision_gave_up`, which raises one for
every reason, `hud = false` for `clobbered`); anything else reads `desync`. Then, outside a re-entrancy latch (a nested
call still writes the fields), it calls the push hook `State.on_attention(rec)` (nil-safe, pcall'd; a SESSION property
State.init keeps, like `State.bot_players`) and `UI_Engine.show_attention(rec)`. **Never throws.** **Never serialized**
(absent from `State.serialize`'s whitelist, which is also Undo's snapshot); State.init resets the fields and
`_attention_hint`. **The caller keeps printing its chat line — chat is the record.**

**The HUD half (M5-ctl-1).** `UI_Engine.show_attention` sets `State._attention_hint = {text, count}` and paints
`engineHintText`; `UI_Engine.hint_text()` — what `UI_Engine.update` now paints — prefers a live attention over the
phase hint. The text is `UI_Engine.attention_hint_text(info)`: "Table check: <card> — <believed>" ("Engine check:" for
`gave_up`), at most `UI_Engine.ATTENTION_HINT_MAX` = 64 glyphs (the hint box is one line; the card trimmed first to
`ATTENTION_CARD_MIN`..`_MAX` = 12..26; UTF-8-safe in busted and MoonSharp). It clears after
`UI_Engine.ATTENTION_HINT_SECONDS` = 10 — tokened by `count` (an older timer never wipes a newer text) and epoch-gated
— then repaints the phase hint. With no `UI` / `Wait` nothing is left behind. **A new hint writer goes through
`UI_Engine.hint_text()`, or it overwrites a live attention.**

**The retry and the by-name primitive (`lua/bridge.lua`).**
- `Bridge.retry_physical(attempt, on_exhausted, delays)` — one immediate try, then one `Wait.time` per entry of
  `Bridge.RETRY_DELAYS` ({1, 1} s, the `park()` shape); `attempt()` answers `true` (done), `"skip"` (stop silently —
  no table to mirror) or anything else (a miss; a throw is a miss); `on_exhausted` runs once (pcall'd) and is where the
  caller prints and raises. The deferred tries are epoch-gated. Without `Wait.time` a first miss is final. Never throws.
- `Bridge.discard_hand_card_by_name(pk, name, opts)` returns `moved, why` (`why` ∈ `not_found` / `no_table` /
  `no_seat`). `Bridge.discard_hand_card_with_retry(pk, name, source, opts)` retries `not_found` only (an honest "still in
  <seat>'s hand bar after 3 tries" + `retry_failed`), stays silent on `no_table` / `no_seat`, and does NOT retry a throw
  ("it may be between the hand and the pile", `desync`). The arrival stamp is read once (`arrived_before`), so a
  same-name card drawn after the discard was asked is never the one a retry takes. **A caller of
  `discard_hand_card_by_name` must read its return value** — the three that ignored it fired their line only on a
  throw, after the card had already moved.
- `Bridge.move_attachment_card_to_hand(pk, name, anchor_pos, guid, exclude_guids)` → `moved, key` — the bound GUID first
  (`move_card_to_hand`), else the name scan at the anchor (`Bridge._scan_attachment_card`, box
  `Bridge.ATTACH_SCAN_TOL_X/Z` = 1.2 / 5.0) placed through `_place_card_obj_in_hand`. `move_attachment_card_to_discard`
  takes the same `exclude` as its 5th argument. **The exclude set is not optional in spirit:** a card mid smooth-move
  still reads at the anchor, and a replacement re-equipped at the same anchor (Decree of Valcaris) holds same-name
  copies there. Pass every GUID already moved and every GUID bound to the replacement; capture the anchor before the
  unit card flies. `key` is the GUID, or the object when its GUID is unreadable — add it to the set.
- Class (b) (Barter's deck box, the equip-swap rollback, the no-GUID relic transfers) raises `desync` and repairs
  nothing; the line names the card and what State believes. **A new "by hand" line needs a `note_attention` within 40
  lines or an exemption with a reason** — `spec/s92_rp10_attention_spec.lua`'s census fence.

**A position decision carries its own checker (`lua/phases.lua`).** Both `action_select_spell_slot_position` (anchored
and free) and `action_select_skill_position` put `context.check(dest) → ok, reason` in their context: exactly the
checks the resolver will run on `{destination = dest}` — pure (no nudge commit), never throwing.
- Spells: `Phases._spell_position_status(slot, dest, answers, per_slot, pk, trigger_context)` → `"ok"` / `"bounds"` /
  `"throw"` / `"refused"` (the free slot's bounds envelope, then `slot.position_filter` under pcall) is what both
  slot callbacks judge with; `Phases.spell_position_check(...)` → `ok, reason` (nil dest → false) for a caller with its
  own answers; `context.check` binds the walk's real answers / per-slot state / trigger context.
- Skills: `Phases._skill_position_status(uid, skill, dest)` — finite → the no-overlap nudge refusal → the edge pull and
  room → `APSkills.position_check` — rebuilt the skill callback (messages unchanged; a refused point still re-arms
  WITHOUT counting); `Phases.skill_position_check(uid, skill, dest)` → `ok, reason, final_dest`.
- `APSkills.overrun_preview(unit_id, dest)` — Overrun's pass-over set at a point, pure.
- Closures in the pending context are safe: `pending_decision` is neither serialized nor in Undo, flow's record copies
  scalars, a reload drops it. **A new position door adds `context.check` and judges its answer with the same status
  function**, or a bot (and any driver) can only guess. Pinned by the checker ⇔ resolver agreement grids in
  `spec/s92_bot_position_spec.lua`.

**A charge needs line of effect from its landing (owner ruling M5-own-1).** `Movement.validate_charge_destination`
clause 5, LAST: `Movement.has_loe_to_base(dest, target.position, base_radius_of(target), {unit.guid, target.guid})` —
the trace `Combat.validate_attack_geometry` makes after the 2 AP are spent; refusal `{valid = false, reason = "no line
of effect to <card> from the landing", blocker, no_loe = true}`. Every charge source inherits it: the human drag
("Invalid charge: …", snap back, no AP, re-prompt), the multi-candidate pick (`Phases._action_charge_drag` drops the
candidates refused only for LoE; with none left the first goes through the refusal arm so the LoE reason prints),
`Movement.can_charge_any` (Frenzied: no LoE-legal charge → not compelled, End allowed; its `travel <= 0` shortcut needs
no second trace — `validate_charge`'s LoS already traced that base and every LoE blocker blocks LoS; s92 F4), the
reactive charge's `Movement.charge_landing_point` (Sentinel / Unleash offer nothing), and the bot. The S64 F2 fence
still counts five base-variant call sites; the fifth is this clause.

**A terrain probe is cached per piece per game (owner ruling M5-own-2).** `Geometry.probe_footprint(guid, opts)` keeps
its seam; the raycast body is `Geometry.probe_footprint_raw`. `Geometry._footprint_cache[guid] = {sig, fp}`, `sig` =
resolution + `getScale()` (4 dp) + `getName()` + the custom object's mesh / diffuse / collider. A hit returns
`Geometry.transform_footprint(cached, {pos.x, pos.z}, rot.y)` — always a fresh table, zero `Physics.cast`. Never stored:
a nil / empty result; a piece tilted beyond `Geometry.PROBE_CACHE_TILT_DEG` (5°) — probed raw and not served from the
cache either; a piece with `loading_custom == true` (M5-ctl-7: a moving piece IS stored — the probe is synchronous).
Cleared by `Placement.start()` through `Geometry.clear_footprint_cache()` (specs call it too); session memory only —
never in State, never saved, a reload starts empty. This is the one documented exception to `geometry.lua`'s "pure
functions only".

**Pinned by** `spec/s92_rp10_attention_spec.lua`, `spec/s92_rp10_fixround_spec.lua`, `spec/s92_charge_loe_spec.lua`,
`spec/s92_probe_cache_spec.lua`, `spec/s92_bot_position_spec.lua` (the agreement grids), `ui_spec.lua` ("the attention
hint fits the hint panel"), the s64 F2 fence (`docs/progress/phase_3e.md`).
