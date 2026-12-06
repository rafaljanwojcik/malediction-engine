# Online play: two human seats

How a two-player game on two computers (Red and Blue both seated) differs from hot seat. Read this before touching
a gate, a prompt or a hidden card. Pointers are `file:line` at the time of writing (2026-12-05); grep the name if a
line has moved. The design calls and their reasons are in [decisions.md](../decisions.md) ("Online play").

## The flags

- **`State.hot_seat`** means "one human at the table". `false` = two seated humans. `State.hot_seat ~= false` is
  the usual test, so an unknown state reads as hot seat. It is not the bot flag (`State.is_bot(pk)`).
  `Bridge.detect_hot_seat` / `Bridge.refresh_hot_seat` (`bridge.lua:8196`, after it) recompute it on every load path.
- **`State.online_locked`** is sticky. It is set when a game in progress has had two seated humans
  (`Bridge.refresh_hot_seat`, `bridge.lua:8244`) and cleared by `State.init` (new game, Play Again, manual hand-over).
  It is saved with State (`state.lua:2232`). `Bridge.online_locked()` (`bridge.lua:8466`) is that flag and no bot seat.
- **`Bridge.seat_absent(pk)`** (`bridge.lua:8508`): locked online, colour configured, nobody seated there.

## The one seat predicate

`Bridge.seat_ok(player_color, owner)` (`bridge.lua:8401`) answers "may this colour act for this seat". Hot seat, a nil
colour (a script) and an owner with no colour or no seated player fall open. Exception: an absent seat in a locked
game refuses, so the prompt waits. Never write a second copy. Callers: `_drop_owner_ok` (`main.lua`), `_prompt_owner_ok`
(`ui.lua:2854`, refuses a nil colour on purpose: a HUD click that cannot say who clicked must not answer a seated
player's prompt), `Combat._die_roller_ok` (`combat.lua:1101`), `Placement._online_seat_refuses`
(`placement.lua:1661`). The bot arm stays in front of the call in each caller.

## Private lines

`Bridge.tell(color_or_pk, msg, rgb)` (`bridge.lua:8440`) sends a line to one seat online and to everyone in hot seat.
Use it for any refusal or line that names a hand card. Lines for debugging go behind `Config.DEBUG_BEACONS`
(`config.lua:17`), never to public chat.

## Hidden cards

`Bridge.hide_card_from_opponent(card, owner_pk)` (`bridge.lua:8608`) calls `setHiddenFrom` for every colour except the
owner's, online only. `Bridge.reveal_card` (`bridge.lua:8646`) clears it when the card goes public (pile, table as a
unit or attachment, the bid reveal, a validated spell cast). A card returning to a hand stays hidden
(`_place_card_obj_in_hand`, `return_bid_card_to_hand`). `Bridge._hidden_card_guids` tracks them; it is not saved, so
after a reload a hidden card may show until it is picked up again (not measured in TTS).
`suspend_hidden_cards` / `rehide_tracked_cards` (`bridge.lua:8733`, `8749`) cover a fall to hot seat with no bot.

## The waiting panel and absent seats

`UI_Decision.waiting_text` (`ui.lua:3309`) paints "<Colour> is <doing>" for the off-turn seat from an allowlist
(`WAITING_TEXTS`). Reaction types are in `WAITING_GENERIC` and paint only "Waiting for the other player" (owner ruling 2026-12-06:
with nothing on screen the waiting player took the game for frozen), never the card, skill or kind of reaction; a
type in neither list paints nothing. Andravon's Protection (a legacy, face up) also sends a named line,
`Legacies._tell_damage_waiting` (`effects/legacies.lua`). A prompt owned by an absent seat reads "Waiting for <Colour> to return to their seat"
(`UI_Decision.absent_text`, `ui.lua:2711`) and opens no buttons. Roll prompts are owned by the roller online
(`UI_Decision._roll_prompt_owned`, `ui.lua:3358`).

## Dice

An armed roll belongs to the roller. `Combat._on_die_number_typed` (`combat.lua:1194`, called from
`onObjectNumberTyped`, `main.lua:2665`) refuses a typed number from the other seat. A foreign pickup or re-roll bumps
`Combat._settle_gen`, which cancels the settle in flight (`combat.lua:1145`), so the roller rolls again.

## Manual-play vote

`UI_Engine.open_manual_vote` (`ui.lua:1937`): online, "Switch to manual play" opens a confirm for both seated players
and switches only when both accept. An open vote is kept on a second press; a refusal closes it
(`close_manual_vote`, `ui.lua:1932`). Hot seat keeps the single confirm.

## Game log

`lua/game_log.lua`: `State.game_log` (not in `State.serialize`; saved beside it, `main.lua:812`, loaded `main.lua:170`),
a Grey "Game log" Notebook tab, `GameLog.text(n)` for the bridge. Public lines only; hidden cards are never named.
Header comment lists what is recorded and what is not. Since 2026-12-06 every health write is logged, not only
`Combat.apply_damage`'s: absorbs (Protection, Martyr's Vexillum), Soul Sacrifice, Somber Surrender, Max Health
changes, Everlasting Heart, Last Wail; a heal reads "X recovers 2 health: 5 -> 7 (Regeneration)". Each legacy that
resolves on the table writes its own line ("Cursed Resolve: Red gains 2 Echo"), and a granted free attack's roll
line is tagged ("Divine Retribution: ...", "Tempest Scepter: ..."). Spec: `spec/s194_game_log_gaps_spec.lua`.

## Path search

`Movement.find_move_path` has a sub-cell fallback (`movement.lua:2090`). It runs only after the lattice answers "no
path", so a move the lattice finds is unchanged and only a refusal pays the extra passes (they share the node cap).

## Driving it in a test

Set `State.set_hot_seat(false)` and stub `Player[color].seated`; see `docs/dev/driving_the_game.md` (online section,
about line 1821) and `spec/s193_*_spec.lua` for fixtures. End the exec with the hot seat restored.
