-- Bidding: initiative bidding, setup bidding, and mulligan.
-- Depends on: State, Events, Config, Phases, Combat (optional).

Bidding = {}

-- Test hook: set to function() returning a number to override tiebreaker die rolls.
Bidding._die_roll_fn = nil

---How long the revealed bid cards stay face-up and untouched on the
---battlefield before the presentation moves them. The RESULT is already
---settled by then -- see Bidding._reveal_and_pause. S98 (owner, after a
---vs-bot video): 3 s, up from 1.5, so the face-up comparison can be read.
Bidding.REVEAL_PAUSE_SECONDS = 3.0

-- =========================================================
-- The one initiative writer (S51 CA-36)
-- =========================================================

---THE ONLY production writer of `State.initiative`. Every transfer -- the two
---initiative-bid outcomes, the setup-bid choice and Seize the Initiative --
---goes through here so the `on_initiative_changed` event (which moves the
---physical Initiative token, `Bridge._on_initiative_changed`, and repaints the
---HUD) cannot be skipped by a path that forgot to fire it. Before S51 the two
---setup-bid branches and Seize wrote the field raw and fired nothing, so the
---token never learned who held initiative. `spec/s51_initiative_write_fence_spec.lua`
---fails on any raw write of `State.initiative` or `State.initiative_assigned`
---outside this body, `lua/state.lua` (init / deserialize: no event on load, by
---design) and `lua/test_harness.lua` (fixture seeds).
---
---Every write also sets `State.initiative_assigned` (S51 F1): the one
---"somebody holds initiative" predicate, false from `State.init` until the
---setup bid, read by the HUD `[INIT]` marker and `Bridge.sync_initiative_token`.
---
---No-op (returns false, NO event) when `new_holder` already holds initiative,
---unless `force` is set. `force` exists for the setup bid ONLY: `State.init`
---seeds "player1", so a setup bid that hands initiative to player1 is not a
---change of the FIELD, but it is the first moment anybody holds initiative
---(game_rules §3.7) and the token -- still on its neutral home at (-22, 1, 0)
----- must go to that seat. A forced event carries old_holder == new_holder.
---@param new_holder string "player1"|"player2"
---@param reason string Carried in the payload: forfeit / contest / tie_challenger /
---setup_bid_choice / setup_bid_remainder / seize
---@param force boolean|nil Fire even when the holder is unchanged (setup bid only)
---@return boolean changed true when the event fired
function Bidding.set_initiative(new_holder, reason, force)
    if new_holder ~= "player1" and new_holder ~= "player2" then
        return false
    end
    local old_holder = State.initiative
    if old_holder == new_holder and not force then
        return false
    end
    State.initiative = new_holder
    -- F1: from here on somebody HOLDS initiative (the HUD marker and the token
    -- sync read this). Written BEFORE the fire, like the holder itself: the
    -- listener repaints from State.
    State.initiative_assigned = true
    Events.fire("on_initiative_changed", {
        old_holder = old_holder,
        new_holder = new_holder,
        reason = reason,
    })
    return true
end

-- =========================================================
-- Bid resolution
-- =========================================================

---Echo cost of a card, or 0 when CARD_DB has never heard of it.
---
---Shared by `_resolve_bid` and the reveal announcement so the number a player
---reads in chat cannot drift from the number the comparison actually used.
---@param card_name string|nil
---@return number
function Bidding._echo_cost(card_name)
    -- S78 F2 (LD-d): a printed "X" (Liastrum Decimation) bids as 0 -- the raw
    -- string used to reach `cost_a > cost_b` and throw out of the bid.
    return Config.printed_echo_cost(card_name)
end

---Resolve a bid between two cards by comparing echo costs.
---@param card_a_name string Card name for side A
---@param card_b_name string Card name for side B
---@return table {winner="a"|"b"|"tie", cost_a=number, cost_b=number}
function Bidding._resolve_bid(card_a_name, card_b_name)
    local cost_a = Bidding._echo_cost(card_a_name)
    local cost_b = Bidding._echo_cost(card_b_name)

    local winner = "tie"
    if cost_a > cost_b then
        winner = "a"
    elseif cost_b > cost_a then
        winner = "b"
    end

    return { winner = winner, cost_a = cost_a, cost_b = cost_b }
end

-- =========================================================
-- The simultaneous reveal (game_rules.md:102, :117)
-- =========================================================

---Turn the face-down bid cards face-up, announce them in chat, SETTLE the
---result, and only then hold the table still before running `present`.
---
---DECIDE IMMEDIATELY, PRESENT SLOWLY. The bid is decided the instant both cards
---are face-up; the pause is purely so a human can read the comparison before
---the cards fly away. So the two callbacks are split along that line:
---
---  * `settle` runs SYNCHRONOUSLY, in the reveal's own frame. Everything
---    LOGICAL belongs here — `State.initiative`, `on_initiative_changed`, the
---    hand and banish lists, whichever player won.
---  * `present` runs after the pause, and owns only the presentational tail
---    (the physical cards flying to the banish piles, via
---    `Bidding._banish_card_physical`) and the FLOW CONTINUATION — the
---    caller's `callback()`, which raises the next prompt. That one must still
---    wait, or the pause is pointless: the next prompt paints over the reveal.
---
---WHY THE SPLIT IS NOT COSMETIC. This whole function used to run one deferred
---tail with `State.initiative` inside it. For the pause (~1.5 s then, 3 s since S98) the bid
---was over and the engine had not decided who won, so every reader of
---`State.initiative` in that window got the stale holder. The in-TTS suite
---caught it at 106/1/107 — `s25ui.blind_bid_holder_prompt`, "forfeit hands
---initiative to the challenger", expected player2, actual player1 — while
---busted stayed at 3555/0, because `spec/tts_mock.lua` ran `Wait.time` inline
---and collapsed the pause to zero width. (That blindness is closed:
---`_tts_mock.wait_time_defer(true)`.)
---
---WHY THE PAUSE EXISTS AT ALL. `Bridge.reveal_bid_cards` only issues
---setRotation. The presentational tail reaches `Bridge.banish_bid_card`, which
---issues setPositionSmooth and setRotation in consecutive statements. TTS
---renders ONE frame after the whole call chain returns, so a reveal with no
---real time after it is pixel-for-pixel identical to no reveal at all — the
---cards become face-up at the exact instant they start flying to the banish
---piles, which is the state the reveal was added to prevent. TIME is the fix;
---statement order is not. That is why `present` still exists at all: making
---the LOGIC immediate must not make the PICTURE immediate too.
---
---WHY THE CHAT LINE. It carries the same information through a channel that
---does not depend on render timing: it survives a headless VM, a player who
---looked away, a `Wait` that never fires, and the scroll-back. It is what
---makes this a real "reveal simultaneously" rather than a rendering trick.
---
---SAVING INSIDE THE PAUSE. `State.pending_decision` is not serialized
---(`State.serialize`), and TTS does not serialize pending `Wait`s either, so a
---reload during this window loses whatever `present` was going to do. With the
---split that costs the PICTURE and the next prompt: initiative has already
---moved and both cards are already out of hand and into the banish lists, so
---the reload comes back with the bid correctly resolved and two physical cards
---left face-up on the battlefield instead of in the banish piles. Before the
---split it cost the RESULT — the reload came back with the bid unresolved,
---which is the same class of loss as the live staleness above, just persisted.
---Neither is a NEW failure class: a reload anywhere in the bid already strands
---it, because the pending decision does not survive the save at all (see
---`docs/architecture/game_sequence.md` — "a reload mid-setup strands the
---game"). Given that the flow is stranded either way, the tie breaks toward the
---window that is entered on EVERY bid (the live one) rather than the one that
---is entered essentially never.
---
---@param entries table[] `{{player_key=..., card_name=...}, ...}` — two cards
---in a contest, one on a forfeit.
---@param settle function|nil The logical resolution. Runs immediately, once.
---@param present function The presentational tail plus the flow continuation.
---Runs exactly once, after the pause.
function Bidding._reveal_and_pause(entries, settle, present)
    if Bridge and Bridge.reveal_bid_cards then
        Bridge.reveal_bid_cards()
    end
    if rawget(_G, "Cues") and Cues.bids_revealed then
        pcall(Cues.bids_revealed, entries)
    end -- S264 table cue

    local parts = {}
    for _, e in ipairs(entries) do
        local player = State.players[e.player_key]
        local who = (player and player.color) or e.player_key
        table.insert(
            parts,
            who .. " bid " .. tostring(e.card_name) .. " (echo " .. tostring(Bidding._echo_cost(e.card_name)) .. ")"
        )
    end
    if #parts > 0 then
        printToAll("BID REVEAL — " .. table.concat(parts, "   vs   "), { r = 1, g = 1, b = 0.7 })
    end

    -- After the flip and the chat line, before anything waits.
    if settle then
        settle()
    end

    -- G1: `present` owns the caller's `callback()`, which must fire exactly
    -- once on every path — whether the pause was scheduled or the VM had no
    -- Wait.time to schedule it with.
    local done = false
    local function once()
        if done then
            return
        end
        done = true
        present()
    end

    -- 🔴 EPOCH-GUARDED, because `present` is not merely presentational -- its
    -- own @param says so: "the presentational tail PLUS the flow continuation".
    -- `playAgainConfirm` is a modal that stays open until Yes or No, so a player
    -- can leave it open across the reveal and press Yes inside this pause.
    -- Demonstrated: capture the callback, reset (round 5 / action -> round 1 /
    -- setup), invoke it -- the game-1 continuation ran against the fresh game
    -- and moved it to phase = deploy.
    --
    -- The guard wraps `once`, not `present`, so the one-shot latch is unchanged:
    -- on the no-Wait path below `once()` still runs inline in the same epoch it
    -- was created in, and a guarded-away call leaves `done` false -- which is
    -- correct, because nothing is going to call it again either.
    if Wait and Wait.time then
        Wait.time(State.epoch_guard(once), Bidding.REVEAL_PAUSE_SECONDS)
        return
    end
    once()
end

-- =========================================================
-- Card banishment
-- =========================================================

---Banish a card from a player's hand: the LOGICAL half only — remove it from
---the hand, credit the banish list, fire `on_card_banished`.
---
---⚠ THE PHYSICAL CARD IS NOT MOVED. This used to do both halves in one call,
---and was split so a bid can settle its logical state in the reveal's own frame
---while the card's flight to the banish pile waits out
---`Bidding.REVEAL_PAUSE_SECONDS` (see `Bidding._reveal_and_pause`). Every
---caller owes a matching `Bidding._banish_card_physical(player_key)` at
---whatever moment the card should actually move; skipping it strands the
---physical card face-up on the battlefield for the rest of the game while the
---logical side believes it is banished.
---@param player_key string "player1" or "player2"
---@param card_name string
---@return boolean success
function Bidding._banish_card(player_key, card_name)
    local hand = State.players[player_key].hand
    for i, c in ipairs(hand) do
        if c == card_name then
            table.remove(hand, i)
            -- S215 fix round: the one banish writer, unreported -- a bid is a cost, never in the action phase
            -- (the banish seam's exemption); it fires its own per-card `on_card_banished` below.
            State.banish_cards(player_key, player_key, card_name, { report = false })
            -- S27-D4: stamp the reload record, so the recovery knows THIS bid
            -- resolved rather than having to infer it from the hand. See
            -- Bidding._recover_bid_card.
            Bidding._mark_bid_card_banished(player_key, card_name)
            Events.fire("on_card_banished", {
                player_key = player_key,
                card_name = card_name,
                source = "bid",
            })
            return true
        end
    end
    return false
end

---Send the stored physical bid card to its owner's banish pile: the
---PRESENTATIONAL half of `Bidding._banish_card`.
---
---`Bridge.get_bid_card` both reads and CLEARS the slot, so this is idempotent
---by construction — a second call finds nothing and does nothing, which is what
---makes it safe to sit behind a `Wait` whose one-shot guard is the only thing
---promising it runs once.
---@param player_key string "player1" or "player2"
function Bidding._banish_card_physical(player_key)
    -- S27-D4: the bid is over for this player, so the reload record has nothing
    -- left to recover. Cleared BEFORE the Bridge guard: a headless VM still has
    -- to stop carrying a stale GUID into the next save.
    Bidding._clear_bid_card_record(player_key)
    if not Bridge then
        return
    end
    local card_obj = Bridge.get_bid_card(player_key)
    if card_obj then
        Bridge.banish_bid_card(player_key, card_obj)
    end
end

-- =========================================================
-- Reload recovery for the physical bid card (S27-D4)
-- =========================================================
--
-- THE STRAND, and it is the opposite of how it was first written down. A bid
-- card is dropped on the shared bid zone, turned face-down by
-- `Bridge.conceal_bid_card`, and confirmed -- and NOTHING removes it from
-- `State.players[pk].hand` at any point in that sequence.
-- `Bidding._banish_card` is the only remover in the engine, and it does not
-- run until BOTH players have answered. Measured live: after
-- `State.resolve_decision("Great Shield")` for player1, `#State.players.
-- player1.hand` was still 7; both hands only fell to 6 once player2 had
-- answered too.
--
-- So across the whole window in which a reload can land, the logical hand
-- still lists the card while the physical card sits face-down on the
-- battlefield -- and the only pointer to that object, `Bridge.
-- _bid_card_objects`, is MODULE state that `State.serialize` does not carry
-- and no load-path code rebuilds. After the reload the engine cannot name the
-- object at all: the card stays face-down on the table for the rest of the
-- game, unreadable by either player (D12 made it face-down at drop time), while
-- its owner is prompted to bid again out of a hand that still claims to hold
-- it.
--
-- WHY A SERIALIZED GUID RATHER THAN A BID-ZONE RESCAN ON LOAD. A rescan has to
-- know the trigger volume, and this board's bid volume does not agree with
-- itself: `BID_ZONE_SCALE = { 15, 4, 15 }` and the outline builder halves it,
-- so the gold rectangle a player SEES is +/-7.5, while `zone_of` splits
-- ownership at z < -5 / z > 5. The band between those two edges is
-- simultaneously inside the bid rectangle and inside a deck-scan zone -- the
-- same overlap that makes `Setup.populate_decks_from_table` double-count. A
-- rescan would then have to re-derive WHOSE card it found from that
-- disagreeing mapping, and still could not distinguish a bid card from any
-- other card someone left lying in the volume. A GUID recorded at the instant
-- the bid was confirmed needs none of it: it names exactly one object, it
-- already carries the owner and the card name, and it stays correct if the
-- zone geometry is ever retuned.
--
-- WHY THIS COSTS NO state.lua CHANGE. The record lives on the player table, and
-- `State.serialize` already deep-copies `State.players` wholesale, so it rides
-- along for free; `State.init()` rebuilds those tables, so a reset clears it.
--
-- WHY THE LOGICAL HAND IS THE ARBITER ON THE WAY BACK. `_banish_card`
-- (logical) and `_banish_card_physical` (presentational) are deliberately
-- split across `Bidding.REVEAL_PAUSE_SECONDS`, so a reload can land between
-- them. Asking "is this card still in the owner's hand?" distinguishes the two
-- halves without needing to know which one ran:
--   * still in hand -> the bid never resolved -> hand the card back, and the
--     re-run of the bid chain finds both sides agreeing again;
--   * not in hand   -> `_banish_card` already credited the banish list -> send
--     the card on to the banish pile.
-- The second case closes the residual that `Bidding._reveal_and_pause`
-- documents under "SAVING INSIDE THE PAUSE" ("two physical cards left face-up
-- on the battlefield instead of in the banish piles").

---The physical bid card in `player_key`'s slot, WITHOUT consuming it.
---
---`Bridge.get_bid_card` CLEARS the slot as it reads -- that is what makes
---`_banish_card_physical` idempotent -- which is exactly wrong here: recording
---the GUID must not disarm the banish that comes later. This used to reach at
---`Bridge._bid_card_objects` directly and call that "the smaller evil", the
---alternative being "a new Bridge accessor, i.e. a hand-off into a file this
---change does not own". S28 #15 owned both files and made the accessor.
---
---THE FIELD FALLBACK IS NOT BELT-AND-BRACES. Several Bridge mocks in
---spec/bidding_spec.lua predate `Bridge.peek_bid_card`: one supplies
---`_bid_card_objects` and nothing else, two supply neither. A bare
---`Bridge.peek_bid_card(player_key)` throws on all three, and those mocks are
---deliberately partial (their blocks measure call ORDER, and a fuller Bridge
---would change what they measure). So: accessor when there is one, field when
---there is not, nil when there is neither -- and never a throw, because this
---is reached from the bid decision callbacks.
---@param player_key string "player1" or "player2"
---@return userdata|nil
function Bidding._peek_bid_card(player_key)
    if not Bridge then
        return nil
    end
    if type(Bridge.peek_bid_card) == "function" then
        return Bridge.peek_bid_card(player_key)
    end
    local slots = Bridge._bid_card_objects
    if type(slots) ~= "table" then
        return nil
    end
    return slots[player_key]
end

---Remember which physical card `player_key` just bid, so a reload can find it.
---
---Called from the bid decision callbacks, i.e. at CONFIRM time -- the point at
---which the engine first knows both halves of the answer (which object, which
---card name) and the point from which the long, reload-exposed window runs.
---Records nothing when there is no object to name; a record without a GUID
---could not be acted on anyway.
---@param player_key string "player1" or "player2"
---@param card_name string The card the player bid
---@return boolean recorded
function Bidding._record_bid_card(player_key, card_name)
    local player = State.players and State.players[player_key]
    if not player then
        return false
    end
    local obj = Bidding._peek_bid_card(player_key)
    if not obj then
        return false
    end
    local ok, guid = pcall(function()
        return obj.getGUID()
    end)
    if not ok or type(guid) ~= "string" or guid == "" then
        return false
    end
    player.bid_card = { guid = guid, card_name = card_name }
    return true
end

---Stamp `player_key`'s bid-card record as already banished LOGICALLY.
---
---The exact answer to the question `Bidding._recover_bid_card` has to ask.
---Inferring it from the hand instead is wrong whenever the player held a
---SECOND copy of the same card: the name is still in the hand after
---`_banish_card` removed one copy, so a reload inside the reveal pause would
---hand a card back that the banish list has already been credited for.
---@param player_key string "player1" or "player2"
---@param card_name string The card just banished
function Bidding._mark_bid_card_banished(player_key, card_name)
    local player = State.players and State.players[player_key]
    local rec = player and player.bid_card
    if type(rec) == "table" and rec.card_name == card_name then
        rec.banished = true
    end
end

---Forget `player_key`'s bid-card record. Safe on a player who has no record.
---@param player_key string "player1" or "player2"
function Bidding._clear_bid_card_record(player_key)
    local player = State.players and State.players[player_key]
    if player then
        player.bid_card = nil
    end
end

---Is `card_name` still in `player`'s logical hand?
---@param player table
---@param card_name string|nil
---@return boolean
local function _hand_contains(player, card_name)
    if not card_name then
        return false
    end
    for _, c in ipairs(player.hand or {}) do
        if c == card_name then
            return true
        end
    end
    return false
end

---Act on one recovered record. See the section header for the hand/banish
---split.
---@param player_key string
---@param rec table `{ guid = string, card_name = string|nil }`
---@return string outcome "hand" | "banished" | "missing"
function Bidding._recover_bid_card(player_key, rec)
    local obj = nil
    if getObjectFromGUID then
        local ok, o = pcall(getObjectFromGUID, rec.guid)
        if ok then
            obj = o
        end
    end
    if not obj then
        -- The player deleted the card, or the save was moved to a table that
        -- never had it. Nothing to move, and the record must not outlive the
        -- object it names.
        return "missing"
    end

    local player = State.players[player_key]
    -- `rec.banished` is the exact answer and is preferred whenever it is there.
    -- The hand check behind it is the fallback for a record written before the
    -- stamp existed, and for a `_banish_card` that never ran at all -- and a
    -- record with no card_name cannot be checked against the hand, so it takes
    -- the hand branch too. Handing a card back is the recoverable mistake of
    -- the two: the owner can always bid it again, whereas a wrongly banished
    -- card cannot be un-banished from the seat.
    if rec.banished ~= true and (not rec.card_name or _hand_contains(player, rec.card_name)) then
        if Bridge and Bridge.return_bid_card_to_hand then
            Bridge.return_bid_card_to_hand(player_key, obj)
        end
        return "hand"
    end

    if Bridge and Bridge.banish_bid_card then
        Bridge.banish_bid_card(player_key, obj)
    end
    return "banished"
end

---Load-path entry point: re-converge the physical bid cards with the logical
---state that came back with the save.
---
---Idempotent by construction -- every record is consumed whether or not it
---could be acted on, so a second call (a re-push, a second onLoad) finds
---nothing and moves nothing.
---
---⚠ Does NOT restore `Bridge._bid_card_objects` and continue the bid. It
---cannot: `State.pending_decision` is not serialized and TTS does not persist
---pending `Wait`s, so there is no bid left to continue -- a mid-setup reload
---re-raises setup_ready and re-runs the whole mulligan/bid chain from the top
---(see `Bidding._mulligan_round`'s resume note). Converging the CARD with the
---hand it is still logically part of is what makes that re-run start from a
---consistent table.
---@return table outcomes player_key -> "hand"|"banished"|"missing", for the
---players that had a record. Empty when no bid was in flight.
function Bidding.rehydrate_after_load()
    local outcomes = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        local player = State.players and State.players[pk]
        local rec = player and player.bid_card
        if type(rec) == "table" and type(rec.guid) == "string" then
            outcomes[pk] = Bidding._recover_bid_card(pk, rec)
        end
        Bidding._clear_bid_card_record(pk)
    end
    return outcomes
end

-- =========================================================
-- Initiative Bid (per-round, during refresh)
-- =========================================================

---Start initiative bidding. Challenger (non-initiative) may bid; holder responds.
---@param callback function Called when bidding is complete
function Bidding.start_initiative_bid(callback)
    -- Determine challenger (player WITHOUT initiative) and holder
    local holder = State.initiative
    local challenger = (holder == "player1") and "player2" or "player1"

    -- S50 W16: both prompts re-raise themselves on a refused bid, so each is a
    -- function of its consecutive-refusal count.
    local ask_challenger

    -- Step 1: Challenger decides whether to bid
    ask_challenger = function(refusals)
        State.set_pending_decision({
            type = "initiative_bid_challenger",
            player_key = challenger,
            context = { holder = holder },
            callback = function(choice)
                if choice == "pass" then
                    callback()
                    return
                end
                -- S50 W16: the bid must be a card the challenger HOLDS. It used
                -- to be used verbatim, so a composed answer won initiative with
                -- a card the bidder never had. Past the bound: a pass (legal).
                local why = Bidding._bid_answer_refusal(challenger, choice)
                if why then
                    Bidding._refuse_bid_answer("initiative_bid_challenger", why, refusals, ask_challenger, callback)
                    return
                end
                Bidding._initiative_holder_step(holder, challenger, choice, callback)
            end,
        })
    end
    ask_challenger(0)
end

---Step 2 of the initiative bid: the holder contests or forfeits. Split out of
---Bidding.start_initiative_bid (S50 W16) so a refused holder answer can
---re-raise THIS prompt with the challenger's card still in hand.
---@param holder string
---@param challenger string
---@param challenger_card string Validated: held by the challenger
---@param callback function The bid's completion callback
---@param refusals number|nil Consecutive refused holder answers (internal)
function Bidding._initiative_holder_step(holder, challenger, challenger_card, callback, refusals)
    if not refusals then
        -- S27-D4. The same strand, and the widest window in the engine: the
        -- challenger's card lies face-down for the whole of the holder's
        -- prompt, which has no time limit. Recorded once, on the first raise
        -- (a refused holder answer re-raises with `refusals` set).
        Bidding._record_bid_card(challenger, challenger_card)
    end
    -- Step 2: Holder decides whether to contest.
    --
    -- S25 Stage C (D12). The context deliberately does NOT carry
    -- `challenger_card`. It used to, and `UI_Decision._show_initiative_
    -- bid_holder` printed it verbatim into the prompt ("Challenger bid:
    -- Flame Strike") -- an unconditional, text-based breach of
    -- game_rules.md:102 and :117, which say the bid is placed FACE-DOWN
    -- and revealed simultaneously. That is strictly worse than a
    -- face-up card on the table: a player can decline to look at the
    -- table, but not at their own prompt.
    --
    -- `challenger` (the player key) stays: who is challenging is public
    -- the moment they drop a card on the shared bid zone. The engine
    -- itself never needed the field either -- everything below reads
    -- `challenger_card` from this enclosing local.
    State.set_pending_decision({
        type = "initiative_bid_holder",
        player_key = holder,
        context = { challenger = challenger },
        callback = function(holder_choice)
            local function forfeit()
                -- Challenger wins by forfeit. Only ONE card was ever
                -- placed, and game_rules.md:102 makes its identity
                -- public the moment it is banished, so this is
                -- presentation rather than a fidelity question -- but
                -- it used to be the one branch that never revealed at
                -- all, flipping and flying the card in a single
                -- statement. It goes through the same pause as a
                -- contest so the challenger's bid is legible before it
                -- leaves the table.
                Bidding._reveal_and_pause({
                    { player_key = challenger, card_name = challenger_card },
                }, function()
                    -- Decided. A forfeit has no comparison to make, so
                    -- the transfer is settled the moment the single
                    -- card is on the table face-up.
                    Bidding._banish_card(challenger, challenger_card)
                    Bidding.set_initiative(challenger, "forfeit")
                end, function()
                    Bidding._banish_card_physical(challenger)
                    callback()
                end)
            end

            if holder_choice == "forfeit" then
                forfeit()
                return
            end

            -- S50 W16: a contest must name a card the holder HOLDS (the seat's
            -- drop is already hand-checked by Bridge.detect_zone_card). Past
            -- the bound the answer counts as the holder's pass -- a forfeit.
            local why = Bidding._bid_answer_refusal(holder, holder_choice)
            if why then
                Bidding._refuse_bid_answer("initiative_bid_holder", why, refusals, function(n)
                    Bidding._initiative_holder_step(holder, challenger, challenger_card, callback, n)
                end, forfeit)
                return
            end

            -- Contest: both cards are on the table face-down. Turn them
            -- face-up IN PLACE, say what they were, and hold the
            -- PICTURE still long enough for both players to read the
            -- comparison they just bid blind on -- the "reveal
            -- simultaneously" half of game_rules.md:117.
            --
            -- The comparison itself, the banish lists and the
            -- initiative transfer are settled immediately: the bid is
            -- decided by the reveal, and an engine that has not decided
            -- who won is a bug for every reader of State.initiative in
            -- the pause. Only the card flight (Bridge.banish_bid_card
            -- issues setPositionSmooth and setRotation in consecutive
            -- statements, so it IS the fly-away) and the next prompt
            -- wait for the pause to elapse.
            local holder_card = holder_choice
            -- S27-D4: reached only on a contest, so holder_choice is a
            -- card name and not the "forfeit" verb.
            Bidding._record_bid_card(holder, holder_card)
            Bidding._reveal_and_pause({
                { player_key = challenger, card_name = challenger_card },
                { player_key = holder, card_name = holder_card },
            }, function()
                local result = Bidding._resolve_bid(challenger_card, holder_card)

                -- Banish both cards (logical half)
                Bidding._banish_card(challenger, challenger_card)
                Bidding._banish_card(holder, holder_card)

                -- Tie goes to challenger
                if result.winner == "a" or result.winner == "tie" then
                    Bidding.set_initiative(challenger, (result.winner == "tie") and "tie_challenger" or "contest")
                end
                -- If winner == "b", holder keeps initiative (no event)
            end, function()
                Bidding._banish_card_physical(challenger)
                Bidding._banish_card_physical(holder)
                callback()
            end)
        end,
    })
end

---S50 W16: how many times a refused bid / zone answer is re-prompted before a
---prompt that HAS a legal pass gives up into it (challenger: pass; holder:
---forfeit). Mirrors phases.lua's MAX_UNRECOGNISED_REPROMPTS (file-local there).
Bidding.MAX_BID_REPROMPTS = 3

---S50 W16: why a bid answer is refused, or nil when it names a card the bidder
---holds. A seat's bid reaches the callback only through onObjectEnterZone ->
---Bridge.detect_zone_card (which resolves the dropped card against the
---players' LOGICAL hands) -> UI_Decision.resolve_bid_confirm, and the card is
---still in the logical hand then (it leaves at _banish_card, after the
---reveal; nothing removes a hand card when its object leaves the hand zone), so
---every real bid passes. MUST NOT THROW.
---@param player_key string
---@param choice any
---@return string|nil why
function Bidding._bid_answer_refusal(player_key, choice)
    -- A hand holds card-name strings only, so the membership test alone
    -- refuses a nil / number / table answer too (_hand_contains never throws).
    local player = State.players and State.players[player_key]
    if not player or not _hand_contains(player, choice) then
        return "not a card in " .. tostring(player_key) .. "'s hand"
    end
    return nil
end

---S50 W16: the refusal terminal shared by every bid / zone callback. ONE
---REFUSAL_AMBER line naming the decision type, then `reraise(n)` with the new
---consecutive count. When `give_up` is given (the prompt has a legal pass) the
---answer past MAX_BID_REPROMPTS is handed to it instead, with a red line. When
---it is nil (setup_bid, deployment_zone_choice: compulsory, no pass exists) the
---prompt is re-raised every time -- that cannot hang the VM: live, each answer
---is a separate resolve (no recursion), and an inline test auto-resolver is
---stopped by state.lua's auto-resolve depth cap with the give-up signal set.
---@param decision_type string
---@param why string
---@param refusals number|nil Consecutive refusals so far on this prompt
---@param reraise function Called with the new count
---@param give_up function|nil The legal pass, or nil for a compulsory prompt
function Bidding._refuse_bid_answer(decision_type, why, refusals, reraise, give_up)
    local n = (refusals or 0) + 1
    if give_up and n > Bidding.MAX_BID_REPROMPTS then
        if printToAll then
            printToAll(
                "[decision] "
                    .. decision_type
                    .. ": still refused after "
                    .. tostring(Bidding.MAX_BID_REPROMPTS)
                    .. " re-prompts ("
                    .. why
                    .. ") — treated as a pass.",
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
        give_up()
        return
    end
    if printToAll then
        printToAll("[decision] " .. decision_type .. ": " .. why .. " — re-prompting.", { r = 1, g = 0.7, b = 0.4 })
    end
    reraise(n)
end

-- =========================================================
-- Setup Bid (pre-game)
-- =========================================================

-- Diagonal-opposite pairs on the battlefield. Config.DEPLOYMENT_CORNERS:
-- 1 = (+X, +Z)   2 = (-X, +Z)   3 = (+X, -Z)   4 = (-X, -Z)
-- Mirroring through the center gives 1↔4 and 2↔3.
local OPPOSITE_ZONE = { [1] = 4, [2] = 3, [3] = 2, [4] = 1 }

---The one decision type every roll-off raises, for every caller.
---
---Deliberately a constant and not a caller-supplied `opts.decision_type`
---override. That override existed, was passed its own default by the only test
---that touched it, and was a live trap: per contract G4 a decision type reaches
---a player only if `UI_Decision._show_<type>` exists AND `UI_Decision.show`
---branches to it. A genuinely alternate type has neither, so `show` returns
---false, `main.lua`'s `_on_pending_decision` reads that as a refusal (G1), the
---roll callback never fires, and whatever the roll gates — terrain placement
---under the S25 Stage B order, or the setup-bid tiebreak — silently never
---begins. Callers discriminate with `opts.label` instead, which rides in
---`context` and prefixes the chat announcement.
local ROLL_DECISION_TYPE = "setup_bid_tiebreak_roll"

---Run a two-player d20 roll-off. Recursive on tie. The one place in the
---engine that asks "these two players roll, highest wins".
---
---Players roll their actual physical d20 on their side of the table; the
---engine detects the die coming to rest and reads the value. A
---`setup_bid_tiebreak_roll` decision announces whose turn it is to roll —
---no button, the decision resolves with the rolled value when the UI
---layer detects the physical roll via `Combat.await_player_roll`.
---
---BOTH players are always prompted to roll, in turn (hot-seat play
---seat-swaps between the two prompts; two-human online play does not need
---to). The question this flow asks is "is there a second person who can roll
---pk2's die?", and today the answer is always yes: hot seat means one human
---rolling both dice, and State.hot_seat == false means TWO seated humans.
---
---This used to branch on State.hot_seat and auto-roll pk2 via
---`Combat.roll_die` in the else. That branch was written for "the opponent
---is not a human who rolls" -- bot play -- and was dead code while
---State.hot_seat was pinned true. Once a real writer made false reachable it
---became actively wrong, because false now means the exact opposite
---population: a genuine second human, routed down the no-human-opponent
---path. Stage 3 bot play needs its OWN predicate (e.g. a per-player
---"controlled by bot" flag) and must NOT reuse State.hot_seat, whose meaning
---is "one human at the table", not "no opponent to roll".
---
---S25 Stage B generalised this out of `_setup_bid_tiebreak` so `Placement`
---can reuse it for the D2 terrain-order roll (`game_rules.md:73`, `:713`).
---Under the Stage B setup reorder, terrain is placed BEFORE the setup bid, so
---initiative does not exist yet and cannot decide who places first.
---
---@param pk1 string First player key
---@param pk2 string Second player key
---@param opts table|nil {label=string} — the ONLY knob. See ROLL_DECISION_TYPE
---for why the decision type is not caller-settable.
---@param callback function Called with winner player_key
function Bidding.roll_off(pk1, pk2, opts, callback)
    opts = opts or {}
    local label = opts.label

    local function compare(r1, r2)
        if r1 > r2 then
            callback(pk1)
        elseif r2 > r1 then
            callback(pk2)
        else
            Bidding.roll_off(pk1, pk2, opts, callback)
        end
    end

    -- _die_roll_fn is the deterministic test hook; bypass the prompt flow.
    if Bidding._die_roll_fn then
        compare(Bidding._die_roll_fn(), Bidding._die_roll_fn())
        return
    end

    local function announce(pk, value)
        local color = (State.players[pk] and State.players[pk].color) or pk
        local prefix = label and (label .. " — ") or ""
        printToAll(prefix .. color .. " rolled " .. tostring(value), { r = 1, g = 1, b = 0.7 })
    end

    local function prompt_physical_roll(pk, cb)
        State.set_pending_decision({
            type = ROLL_DECISION_TYPE,
            player_key = pk,
            context = { roll_for = pk, label = label },
            callback = function(value)
                announce(pk, value)
                cb(value)
            end,
        })
    end

    prompt_physical_roll(pk1, function(r1)
        prompt_physical_roll(pk2, function(r2)
            compare(r1, r2)
        end)
    end)
end

---Setup-bid tiebreaker: a thin wrapper over `Bidding.roll_off` kept so every
---existing caller and spec keeps its entry point.
---@param pk1 string First player key
---@param pk2 string Second player key
---@param callback function Called with winner player_key
function Bidding._setup_bid_tiebreak(pk1, pk2, callback)
    Bidding.roll_off(pk1, pk2, nil, callback)
end

---Winner of setup bid chooses deployment zone or initiative.
---@param winner string Player key of winner
---@param callback function Called when choices are made
function Bidding._setup_bid_winner_chooses(winner, callback)
    local loser = (winner == "player1") and "player2" or "player1"

    State.set_pending_decision({
        type = "setup_bid_choice",
        player_key = winner,
        context = { options = { "deployment_zone", "initiative" } },
        callback = function(choice)
            -- S51 CA-36: FORCED (third arg). State.init seeds "player1", so a
            -- setup bid that lands initiative on player1 is no change of the
            -- field -- but it is the first time anyone HOLDS initiative, and
            -- the token must leave its neutral home for that seat.
            if choice == "initiative" then
                Bidding.set_initiative(winner, "setup_bid_choice", true)
                -- Loser picks deployment zone
                Bidding._ask_deployment_zone(loser, winner, winner, callback)
            else
                -- Winner chose deployment zone
                Bidding.set_initiative(loser, "setup_bid_remainder", true)
                Bidding._ask_deployment_zone(winner, loser, winner, callback)
            end
        end,
    })
end

---Raise `deployment_zone_choice` for `chooser`; the other player gets the
---diagonally opposite corner. Factored out of the two branches of
---Bidding._setup_bid_winner_chooses (S50 W16) so a refused answer can re-raise
---the same prompt.
---@param chooser string The player picking a corner
---@param other string The player who gets the opposite corner
---@param winner string The setup-bid winner (State.deployment_player)
---@param callback function Called once the zones are stored
---@param refusals number|nil Consecutive refused answers (internal)
function Bidding._ask_deployment_zone(chooser, other, winner, callback, refusals)
    State.set_pending_decision({
        type = "deployment_zone_choice",
        player_key = chooser,
        context = {},
        callback = function(zone)
            -- S50 W16: only the four corners exist. The seat answers through
            -- the four corner buttons (setup.lua _route_deployment_zone_click),
            -- which resolve 1..4; any other value used to be stored verbatim
            -- (with a made-up "opposite"). Compulsory: no give-up (see
            -- Bidding._refuse_bid_answer).
            if OPPOSITE_ZONE[zone] == nil then
                Bidding._refuse_bid_answer(
                    "deployment_zone_choice",
                    "not a deployment corner (1-4): "
                        .. (
                            (type(zone) == "number" or type(zone) == "string") and tostring(zone)
                            or ("<" .. type(zone) .. ">")
                        ),
                    refusals,
                    function(n)
                        Bidding._ask_deployment_zone(chooser, other, winner, callback, n)
                    end,
                    nil
                )
                return
            end
            -- `x = x or {}` is NOT enough: a save written by a build
            -- that stored a bare integer here comes back with a
            -- number, which is truthy, so the guard keeps it and the
            -- next line throws "attempt to index a number value".
            -- The throw is swallowed by the decision layer (contract:
            -- decision callbacks never propagate), so the symptom is
            -- not an error — it is the setup silently stopping dead
            -- at the corner choice. Same `type(...) ~= "table"` form
            -- setup.lua's writer uses, so the two cannot drift.
            if type(State.deployment_zone) ~= "table" then
                State.deployment_zone = {}
            end
            State.deployment_zone[chooser] = zone
            -- The other player gets the opposite zone
            State.deployment_zone[other] = OPPOSITE_ZONE[zone]
            State.deployment_player = winner
            if Bridge and Bridge.show_deployment_zones then
                Bridge.show_deployment_zones(true)
            end
            callback()
        end,
    })
end

---Start the setup bid sequence: both players bid a card, resolve, winner chooses.
---@param callback function Called when setup bid is complete
function Bidding.start_setup_bid(callback)
    -- S50 W16: each bidder's prompt re-raises itself on a bid naming a card the
    -- bidder does not hold. A setup bid is compulsory (no pass), so there is no
    -- give-up: see Bidding._refuse_bid_answer for why that cannot hang the VM.
    local ask_p1, ask_p2

    -- Step 1: Player 1 picks a card
    ask_p1 = function(refusals)
        State.set_pending_decision({
            type = "setup_bid",
            player_key = "player1",
            context = {},
            callback = function(card1)
                local why = Bidding._bid_answer_refusal("player1", card1)
                if why then
                    Bidding._refuse_bid_answer("setup_bid", why, refusals, ask_p1, nil)
                    return
                end
                -- S27-D4. The long window opens HERE: player1's card is face-down
                -- on the battlefield and still in player1's logical hand, and stays
                -- both until player2 has answered too. Name the object now, while
                -- Bridge still holds it.
                Bidding._record_bid_card("player1", card1)
                -- Step 2: Player 2 picks a card
                ask_p2(card1, 0)
            end,
        })
    end

    ask_p2 = function(card1, refusals)
        State.set_pending_decision({
            type = "setup_bid",
            player_key = "player2",
            context = {},
            callback = function(card2)
                local why = Bidding._bid_answer_refusal("player2", card2)
                if why then
                    Bidding._refuse_bid_answer("setup_bid", why, refusals, function(n)
                        ask_p2(card1, n)
                    end, nil)
                    return
                end
                -- S27-D4: player2's card, same window -- narrower, but the
                -- reveal pause below is inside it.
                Bidding._record_bid_card("player2", card2)
                -- S25 Stage C (D12): the simultaneous reveal
                -- (game_rules.md:102). Both cards are face-down on the
                -- battlefield here -- player 1 dropped theirs blind and
                -- player 2 answered blind. Turn them face-up IN PLACE,
                -- announce them, settle who won, and hold the PICTURE still
                -- before the cards fly off or the winner is prompted; see
                -- Bidding._reveal_and_pause for why the banish path cannot
                -- double as the reveal, and for the split between what is
                -- decided now and what is shown later.
                --
                -- `winner_pk` crosses that boundary: who won is decided by
                -- the reveal, but ASKING them to choose is a prompt, and a
                -- prompt raised in the reveal's own frame paints straight
                -- over the two cards it is asking about. nil means the
                -- comparison tied and the roll-off (also a prompt) decides.
                local winner_pk = nil
                Bidding._reveal_and_pause({
                    { player_key = "player1", card_name = card1 },
                    { player_key = "player2", card_name = card2 },
                }, function()
                    local result = Bidding._resolve_bid(card1, card2)

                    -- Banish both cards (logical half)
                    Bidding._banish_card("player1", card1)
                    Bidding._banish_card("player2", card2)

                    if result.winner ~= "tie" then
                        winner_pk = (result.winner == "a") and "player1" or "player2"
                    end
                end, function()
                    Bidding._banish_card_physical("player1")
                    Bidding._banish_card_physical("player2")

                    if winner_pk then
                        Bidding._setup_bid_winner_chooses(winner_pk, callback)
                    else
                        Bidding._setup_bid_tiebreak("player1", "player2", function(tie_winner)
                            Bidding._setup_bid_winner_chooses(tie_winner, callback)
                        end)
                    end
                end)
            end,
        })
    end
    ask_p1(0)
end

-- =========================================================
-- Mulligan
-- =========================================================

---Execute one round of mulligan for a player.
---@param player_key string
---@param mulligan_count number How many mulligans taken so far
---@param callback function Called when mulligan is complete
function Bidding._mulligan_round(player_key, mulligan_count, callback)
    local player = State.players[player_key]

    -- Reload resume. Under the S25 Stage B setup order, a mid-setup reload
    -- re-raises setup_ready (pending_decision is not serialized) →
    -- Setup.commit_start_game → Phases.start_game, which re-runs the whole
    -- mulligan/bid chain against a hand that was already dealt and came back
    -- with the save. The draw below used to be unconditional, so the resume
    -- dealt a SECOND full hand (7 restored + 7 drawn) and — with Bridge loaded,
    -- i.e. in the actual game — moved seven more physical cards into the hand
    -- zone.
    --
    -- KEEP the restored hand rather than returning it and redealing:
    --   * it is intact on both sides of the reload (player.hand is serialized;
    --     the physical cards never left the zone), so the correct amount of
    --     work here is none;
    --   * a redeal would hand the player a full-size mulligan the rules never
    --     gave them, which is a real advantage, not a cosmetic one;
    --   * Bridge.return_hand_to_deck can legitimately fail (locked deck) and the
    --     failure path keeps the hand — so a redeal could diverge the logical
    --     and physical sides over a step that only had to do nothing.
    --
    -- The ladder position is recovered from the hand size rather than from a new
    -- serialized counter, because after k mulligans the hand holds
    -- STARTING_HAND_SIZE - k — the size IS the counter, and it already survives
    -- the save. Without this the resume also refunds every mulligan already
    -- spent: a player who had mulliganed down to 5 would be offered a redraw
    -- of 6.
    local resumed = (mulligan_count == 0 and #player.hand > 0)
    if resumed then
        local spent = Config.STARTING_HAND_SIZE - #player.hand
        if spent < 0 then
            spent = 0
        elseif spent > Config.MAX_MULLIGANS then
            spent = Config.MAX_MULLIGANS
        end
        mulligan_count = spent
    end

    if mulligan_count > 0 and not resumed then
        if Bridge then
            local hand_n = #player.hand
            local returned, reason, put_back = Bridge.return_hand_to_deck(player_key)
            if not returned then
                -- The hand could not be put back physically (locked deck), so
                -- it is still intact on BOTH sides. Shuffling now would bake in
                -- a divergence: Bridge.shuffle_deck rebuilds the logical deck
                -- from the physical deck's contents, erasing the cards still
                -- sitting in the player's hand. Keep the existing hand instead.
                printToAll(
                    "Mulligan unavailable for " .. player_key .. " (" .. tostring(reason) .. ") -- keeping this hand.",
                    { r = 1, g = 0.6, b = 0.3 }
                )
                callback()
                return
            end
            if type(put_back) == "number" and put_back < hand_n then
                -- Some cards did not go back into the box (a putObject
                -- faulted). Bridge.shuffle_deck would rebuild the engine's
                -- deck from the box and delete them from the game; shuffle
                -- the engine's list alone instead. The two decks now
                -- DISAGREE: the box lacks the cards left in the hand zone
                -- and is not shuffled. Draws take by name, so most still
                -- deal the right card; a later draw of a missing name finds
                -- no such row and deals the box's top card instead (with a
                -- chat line -- see Bridge.draw_card).
                printToAll(
                    "[Setup] only "
                        .. put_back
                        .. " of "
                        .. hand_n
                        .. " cards were put back into "
                        .. player_key
                        .. "'s deck box -- the engine's deck keeps all of them.",
                    { r = 1, g = 0.6, b = 0.3 }
                )
                Phases._shuffle_deck(player_key)
            else
                Bridge.shuffle_deck(player_key)
            end
        else
            -- Fallback for tests without Bridge loaded
            for i = #player.hand, 1, -1 do
                table.insert(player.deck, player.hand[i])
                table.remove(player.hand, i)
            end
            Phases._shuffle_deck(player_key)
        end
    end

    -- Draw cards: starting hand minus mulligans taken. Skipped on a resume —
    -- the hand is already in front of the player.
    if not resumed then
        local draw_count = Config.STARTING_HAND_SIZE - mulligan_count
        if Bridge then
            Bridge.draw_cards(player_key, draw_count)
        else
            for _ = 1, draw_count do
                Phases._draw_card(player_key)
            end
        end
    end

    -- Check if further mulligans are possible
    local next_draw = Config.STARTING_HAND_SIZE - (mulligan_count + 1)
    if mulligan_count >= Config.MAX_MULLIGANS or next_draw <= 0 then
        -- Auto-keep: no more mulligans allowed
        callback()
        return
    end

    -- Ask player: keep or mulligan?
    State.set_pending_decision({
        type = "mulligan",
        player_key = player_key,
        context = { mulligan_count = mulligan_count, hand = player.hand },
        callback = function(choice)
            -- Either answer is acted on only once the hand it is about has
            -- physically landed (Bidding._after_hand_lands).
            if choice == "keep" then
                Bidding._after_hand_lands(player_key, callback, callback)
            else
                Bidding._after_hand_lands(player_key, function()
                    Bidding._mulligan_round(player_key, mulligan_count + 1, callback)
                end, function()
                    -- The hand is intact on both sides (nothing was returned),
                    -- so keeping it loses nothing.
                    printToAll(
                        "Mulligan unavailable for "
                            .. player_key
                            .. ": not all of the hand's cards are in the hand zone -- keeping this hand.",
                        { r = 1, g = 0.6, b = 0.3 }
                    )
                    callback()
                end)
            end
        end,
    })
end

---Seconds the mulligan waits for a dealt hand to land before giving up.
Bidding.HAND_LAND_TIMEOUT_S = 10

---Run `go` once `player_key`'s dealt hand is physically in the hand zone
---(`Bridge.hand_has_landed`); `on_timeout` instead if it has not landed within
---`Bidding.HAND_LAND_TIMEOUT_S`.
---
---2026-12-08, measured live (Clash vs Bot, Normal, the bot on Blue): the bot
---answered "mulligan" on its next tick while the seven dealt cards were still
---flying to the hand zone, so `Bridge.return_hand_to_deck` found none to put
---back and the resync in `Bridge.shuffle_deck` deleted all seven from the
---engine's deck (deck 17 + hand 5 after the bid; 12 cards in the hand zone).
---A keep waits too, so the setup bid that follows never looks for a card that
---has not arrived. Runs `go` at once when there is nothing to wait for: no
---Bridge (headless, scripts/bot_match, most specs), a Bridge without the
---predicate (spec stubs), no `Wait.condition`, or the hand already down.
---Neither runs after a new game (epoch). A reload during the wait loses the
---registration with the VM; the hand is then intact (nothing was returned) and
---the resume at the top of `_mulligan_round` asks again at the same rung.
---@param player_key string
---@param go function
---@param on_timeout function
function Bidding._after_hand_lands(player_key, go, on_timeout)
    local landed = Bridge and Bridge.hand_has_landed
    if type(landed) ~= "function" or not (Wait and Wait.condition) then
        go()
        return
    end
    local function is_landed()
        local ok, res = pcall(landed, player_key)
        -- A predicate that faults cannot be waited on; the refusal in
        -- Bridge.return_hand_to_deck is the backstop.
        return not ok or res == true
    end
    if is_landed() then
        go()
        return
    end
    -- TTS runs exactly one of the two; a new game meanwhile runs neither.
    if
        not pcall(
            Wait.condition,
            State.epoch_guard(go),
            is_landed,
            Bidding.HAND_LAND_TIMEOUT_S,
            State.epoch_guard(on_timeout)
        )
    then
        go()
    end
end

---Start the mulligan sequence for a player.
---
---S51 CA-37: the deck is shuffled ONCE here, before the opening hand is drawn.
---Shipped-box seats arrive in bag order and Deck-Importer seats in DECKLIST
---order, and nothing else shuffles before the opening seven. It lives here and
---not in `_mulligan_round`, which shuffles once per MULLIGAN taken (its
---count is pinned by bidding_spec's ladder and by spec/bridge_spec.lua, which
---calls `_mulligan_round` directly and so cannot see this call at all -- the
---exactly-once pin for THIS shuffle is spec/s51_ca37_opening_shuffle_spec.lua),
---and it is gated on an EMPTY hand: a reload mid-setup re-enters here with the
---dealt hand restored -- 7 cards, or fewer after a mulligan (see
---`_mulligan_round`'s resume note) -- and that deck was already shuffled before
---the hand came off it -- the correct amount of work on a resume is none.
---Routed through the guarded `Phases.shuffle_deck_if_synced`, which refuses
---(with a chat line) rather than rebuilding the engine's deck from a deck box it
---does not match, and falls back to a logical Fisher-Yates when there is no
---physical deck. `_mulligan_round`'s own post-return reshuffle
---(`Bridge.shuffle_deck` after `return_hand_to_deck`) is the UNGUARDED resync
---and is deliberately left as-is: if this opening shuffle refused on a
---mismatched deck, a mulligan then silently "fixes" the mismatch by rebuilding
---the logical deck from the deck box, dropping the extra cards (pre-existing).
---@param player_key string
---@param callback function Called when mulligan is complete
function Bidding.start_mulligan(player_key, callback)
    local player = State.players[player_key]
    if player and #player.hand == 0 then
        Phases.shuffle_deck_if_synced(player_key, "[Setup] opening shuffle")
    end
    Bidding._mulligan_round(player_key, 0, callback)
end
