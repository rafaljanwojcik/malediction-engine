-- Endgame: husk tracking, relic claiming, end phase orchestration, win conditions.
-- Depends on: State, Events, Config, Movement, Engagement, EffectRegistry.

Endgame = {}

-- =========================================================
-- Husk Tracking
-- =========================================================

---Generate a sequential husk ID.
---
---🔴 ONE COUNTER, ONE NAMESPACE (S35, MG-1). This used to increment a
---module-local `_endgame_husk_counter`, while `Placement.confirm_pending` /
---`Placement.auto_place_husks` incremented `State._husk_counter` and
---`State.add_test_husk` incremented a third counter in state.lua -- three
---generators minting `husk_N` ids into the SAME `State.husks` table, and
---`State.init()` resetting none of them.
---
---That is not an edge case: a relic can only be claimed off a husk, and
---`Endgame.claim_relic` -> `Endgame.remove_husk` deletes that entry, so every
---defeat-spawn is preceded by at least one claim. Measured on the pre-fix
---tree: with setup's `husk_1..husk_4` on the table and `husk_3` claimed, the
---first defeat-spawn minted **husk_1** -- overwriting a live husk's guid,
---dropping `State.husks` to three entries, and orphaning the standee (which,
---being no longer in `Placement.spawn_husk_at`'s `in_use` set, gets re-picked
---by the NEXT spawn). `Endgame.get_active_husks` then undercounts, which is
---what `check_win_conditions`' relic-dominance gate (`#active_husks == 0`)
---and `process_end_phase`'s short-circuit both read -- so the branch that
---decides who wins fires one or more claims early.
---@return string husk_id
function Endgame._next_husk_id()
    -- S35 MG-1: delegates to the ONE generator, which carries the collision
    -- loop. Kept as a named function because specs and the harness call it.
    return State.next_husk_id()
end

---Spawn a husk at a position and return the relic to the bottom of the relic deck.
---Pulls a free husk standee from `State.husk_tray` (rules §3.3 cap of 4 husks
---means defeat-spawn must always have one available). Tray underflow is a
---hard error: state stays unchanged and the relic is NOT returned to deck —
---the failure is surfaced via printToAll so the upstream bug (a synthetic
---5th husk leaking past §3.3) gets caught instead of papered over.
---@param position table {x,y,z} position
---@param relic_name string Card name of the relic
---@return string|nil husk_id The spawned husk's ID, or nil on tray underflow
function Endgame.spawn_husk(position, relic_name)
    local guid
    if Placement and Placement.spawn_husk_at then
        guid = Placement.spawn_husk_at(position)
        if not guid and State.husk_tray and next(State.husk_tray) ~= nil then
            -- Tray was populated but every husk is already in use. Under
            -- §3.3 (4-husk lifecycle invariant) this never happens; if we
            -- got here, something upstream double-spawned. Hard error.
            if printToAll then
                -- ⚠️ NOT "Defeat suppressed", which is what this said until S45 and
                -- which was never true: `Combat.process_defeat` carries on (the
                -- opponent has already been paid, the owner has already been charged
                -- §11's -10, the model removal and card sweep still run). It is the
                -- HUSK that failed, and this is the first of the pair a player reads
                -- -- the caller prints a second line naming the relic and the
                -- carrier.
                printToAll(
                    "[Engine] Husk spawn aborted: no free husk in tray. "
                        .. "No husk spawned and the relic was NOT returned to the deck. "
                        .. "Investigate before continuing.",
                    { 1, 0.3, 0.3 }
                )
            end
            return nil
        end
    end

    -- S35 MG-1: the collision loop lives in State.next_husk_id now, so every
    -- mint site (both placement sites, here, and add_test_husk) is guarded by
    -- construction rather than by each caller remembering to loop.
    local husk_id = Endgame._next_husk_id()
    State.husks[husk_id] = {
        guid = guid,
        position = { position[1], position[2], position[3] },
        active = true,
    }

    -- Return relic to the BOTTOM of the relic deck (user spec 2026-05-16).
    -- Engine matches Bridge.return_relic_to_deck's physical placement,
    -- which rebuilds the deck via getData/spawnObjectData and appends the
    -- relic to the end of ContainedObjects (= deck bottom).
    if relic_name then
        table.insert(State.relic_deck, relic_name)
    end

    Events.fire("on_husk_spawned", {
        husk_id = husk_id,
        position = position,
        relic_name = relic_name,
        guid = guid,
    })

    return husk_id
end

---The eight compass directions a displaced husk is tried in, in order, as unit
---{dx, dz} vectors. N first, then clockwise. The order is arbitrary but it is
---FIXED: the position a husk takes decides what a §12 claim can reach, so it must
---not depend on `pairs` order or on the phase of the moon.
local _HUSK_NUDGE_DIAG = 0.7071067811865476 -- sqrt(0.5), the 45° component
Endgame.HUSK_NUDGE_COMPASS = {
    { 0, 1 },
    { _HUSK_NUDGE_DIAG, _HUSK_NUDGE_DIAG },
    { 1, 0 },
    { _HUSK_NUDGE_DIAG, -_HUSK_NUDGE_DIAG },
    { 0, -1 },
    { -_HUSK_NUDGE_DIAG, -_HUSK_NUDGE_DIAG },
    { -1, 0 },
    { -_HUSK_NUDGE_DIAG, _HUSK_NUDGE_DIAG },
}

---Ring radii, in game INCHES, tried in order. 2" clears a full-size standee's
---base plus a husk's with room to spare (0.75 + 0.4 = 1.15" is the touching
---distance `Movement.has_clear_charge_path` blocks at) while staying well inside
---§12's 1" rim-to-rim claim range from the same ground the carrier stood on.
---3" is the fallback for a crowded ring.
Endgame.HUSK_NUDGE_RADII = { 2.0, 3.0 }

---Extra inches of clearance demanded on top of the two radii, so a candidate is
---not merely legal but visibly clear of the model beside it.
Endgame.HUSK_NUDGE_CLEARANCE = 0.2

---A point beside `pos` where a husk can stand without sitting on top of a model.
---
---🔴 WHY THIS EXISTS (S45 review, lens 2 BLOCKER-1, measured headless). A husk is
---defeat furniture, so every pre-S45 caller spawned one on a square whose
---occupant had just left. Decree of Valcaris' refused-relic arm is the first
---caller that does NOT: it hands `Combat.lose_relic_on_defeat` the ally's own
---square, and the REPLACEMENT has already been deployed there. A husk at a
---unit's own centre makes that unit immobile — `Movement.has_clear_charge_path`
---clamps its projection parameter to [0,1], so a blocker at the origin measures
---distance 0 and blocks EVERY destination for both Move and Charge (only a 2-AP
---Shift escapes, because `Movement.validate_shift` skips unit/husk hits on the
---LINE -- since S61 it judges the ENDPOINT, which excludes only the mover, so a
---shift away still escapes; since S60 a FLYER escapes too, its path sweep
---being waived -- CA-19). Since S65 (G33) the LoS model layer is geometric
---and a disc holding the line's ORIGIN never blocks, so a husk on the unit's
---own centre does not blind its shots or charge declarations -- but it still
---screens every OTHER unit's line that passes there.
---
---Candidates: `HUSK_NUDGE_COMPASS` × `HUSK_NUDGE_RADII`, first acceptable wins.
---A candidate is rejected when it is outside `Config.BATTLEFIELD_BOUNDS` (the
---bounds every deploy clamp and forced-move stop reads) or when a live
---model's base would overlap a husk standing there. The radii are
---read the way every other site reads them: `Placement.HUSK_BASE_RADIUS` with the
---0.4 fallback (endgame.lua's own `_unit_nearby_husk`, movement.lua's swept-base
---check) and `Bridge.get_base_radius(guid)` with the 0.75
---FALLBACK_BASE_RADIUS_INCHES (movement.lua's `rim_distance_position`).
---
---⚠️ NOT `Placement.husk_min_center_distance()` (10.8"). That is the §3.3 PLACEMENT
---rule for the four husks a seat lays out at setup; a defeat-spawned husk has
---never obeyed it and must not start here, or a husk would land ten inches from
---the body that dropped it and out of claim range of the ground it died on.
---
---When nothing is acceptable the ORIGINAL point is returned and one line says so:
---a husk on a model is a recoverable nuisance, a husk off the board or inside
---another husk is not, and a silent relocation nobody can find is worse than both.
---
---S46 / R-S46-3: Demanifest also calls this, on the square of the unit it is
---RETURNING to hand -- a square that is about to be vacated, not one a model
---keeps standing on. It passes `opts.vacating_unit_id`: that unit is not counted
---as a blocker (it leaves a few lines later), and the ring-full line says the
---husk is on the vacated square instead of warning about "the unit standing
---there", which would name a unit that is already in its owner's hand.
---@param pos table {x,y,z} array or the keyed {x=,y=,z=} shape
---@param opts table|nil `{ vacating_unit_id = string }` -- the unit leaving this square
---@return table position {x,y,z} array; `pos` itself when unreadable, or the same point when the ring is full
function Endgame.free_husk_position_near(pos, opts)
    local vacating = type(opts) == "table" and opts.vacating_unit_id or nil
    if not (Movement and Movement.xyz) then
        return pos
    end
    local px, py, pz = Movement.xyz(pos)
    if type(px) ~= "number" or type(pz) ~= "number" then
        -- An unreadable position is NOT this function's problem to invent a
        -- value for: `Combat.lose_relic_on_defeat` already beacons for a lost
        -- death position, and relocating a husk to the origin is the
        -- silent-wrong-data bug that comment warns about. Hand it straight back.
        return pos
    end

    local husk_radius = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
    local clearance = Endgame.HUSK_NUDGE_CLEARANCE or 0.2
    local bounds = Config and Config.BATTLEFIELD_BOUNDS

    ---@param cx number
    ---@param cz number
    ---@return boolean
    local function blocked(cx, cz)
        local candidate = { cx, py, cz }
        for uid, unit in pairs(State.units or {}) do
            local ux, _, uz = Movement.xyz(unit.position)
            if uid ~= vacating and type(ux) == "number" and type(uz) == "number" then
                local unit_radius = Movement.base_radius_of(unit)
                if
                    Movement.to_inches(Movement.distance(candidate, unit.position))
                    < unit_radius + husk_radius + clearance
                then
                    return true
                end
            end
        end
        for _, husk in pairs(State.husks or {}) do
            local hx, _, hz = Movement.xyz(husk.position)
            if type(hx) == "number" and type(hz) == "number" then
                if Movement.to_inches(Movement.distance(candidate, husk.position)) < 2 * husk_radius + clearance then
                    return true
                end
            end
        end
        return false
    end

    for _, radius in ipairs(Endgame.HUSK_NUDGE_RADII) do
        local step = (Movement.to_tts and Movement.to_tts(radius)) or radius
        for _, dir in ipairs(Endgame.HUSK_NUDGE_COMPASS) do
            local cx = px + step * dir[1]
            local cz = pz + step * dir[2]
            local out_of_bounds = bounds
                and (cx < bounds.min_x or cx > bounds.max_x or cz < bounds.min_z or cz > bounds.max_z)
            if not out_of_bounds and not blocked(cx, cz) then
                return { cx, py, cz }
            end
        end
    end

    if printToAll then
        local tail = "Placing it on the original square — the unit standing there cannot Move or Charge "
            .. "until the husk is claimed or moved."
        if vacating then
            -- The unit on this square is leaving play, so there is no one left
            -- standing there to be pinned by the husk.
            tail = "Placing it on the square " .. tostring(vacating) .. " just vacated."
        end
        printToAll(
            "[Endgame] No free ground for a husk beside ("
                .. tostring(px)
                .. ", "
                .. tostring(pz)
                .. '): every point on the 2" and 3" rings is off the battlefield or under a model. '
                .. tail,
            { 1, 0.7, 0.3 }
        )
    end
    return { px, py, pz }
end

---Remove a husk from active state. If the husk has a tracked TTS GUID,
---physically return the standee to its tray slot so the §3.3 4-husk pool
---is replenished for the next defeat.
---@param husk_id string
---@return boolean success
function Endgame.remove_husk(husk_id)
    local entry = State.husks[husk_id]
    if not entry then
        return false
    end
    if entry.guid and Placement and Placement.return_husk_to_tray then
        Placement.return_husk_to_tray(entry.guid)
    end
    State.husks[husk_id] = nil
    Events.fire("on_husk_removed", { husk_id = husk_id, guid = entry.guid })
    return true
end

---Get list of active husk IDs.
---@return string[]
function Endgame.get_active_husks()
    local result = {}
    for husk_id, husk in pairs(State.husks) do
        if husk.active then
            table.insert(result, husk_id)
        end
    end
    return result
end

-- Register handler for on_husk_spawn_needed (fired by combat.lua as fallback)
Events.on("on_husk_spawn_needed", function(data)
    Endgame.spawn_husk(data.position, data.relic_name)
end, { source_id = "endgame_husk_spawn_handler", priority = 1 })

-- =========================================================
-- Relic Display Management
-- =========================================================

---Initialize the relic deck and display from a list of relic names.
---Shuffles the list, places top RELIC_DISPLAY_SIZE in display, rest in deck.
---@param relic_names string[]
function Endgame.init_relic_deck(relic_names)
    -- Copy and shuffle
    local deck = {}
    for _, name in ipairs(relic_names) do
        table.insert(deck, name)
    end
    for i = #deck, 2, -1 do
        local j = math.random(1, i)
        deck[i], deck[j] = deck[j], deck[i]
    end

    -- Place top cards in display, rest in deck
    State.relic_display = {}
    State.relic_deck = {}
    for i, name in ipairs(deck) do
        if i <= Config.RELIC_DISPLAY_SIZE then
            table.insert(State.relic_display, name)
        else
            table.insert(State.relic_deck, name)
        end
    end

    -- Discover the physical display cards so claim flows can move them.
    -- Gated on Bridge being present and the TTS API actually existing
    -- (headless test environment skips this transparently).
    --
    -- `true` = SYNC THE LOGICAL LISTS (S45). This is one of exactly two setup
    -- callers allowed to let the table overwrite State.relic_display /
    -- State.relic_deck: the shuffle above is logical-only and unrelated to the
    -- four cards Setup physically dealt, so at THIS moment the table is the
    -- authority. Every later re-discovery (every relic prompt render) must not be.
    --
    -- ⚠️ WHAT THIS CALL FINDS IN A LIVE GAME (S45 re-review 2 corrected the
    -- fix-round-2 wording). GAME 1: `Setup.start_standard` reaches here before
    -- its five-frame-deferred `takeObject` loop has dealt the four display
    -- cards, so the scan finds ZERO and the `#found == RELIC_DISPLAY_SIZE` gate
    -- leaves both lists alone -- the effective live sync is Setup's settle hop,
    -- which re-arms until the scan is whole. GAME 2 OF A SESSION (CA-7, CLOSED
    -- S46): `Setup.reset_for_new_game` now opens with the physical teardown,
    -- which destroys game 1's relic deck clone and its four display cards by
    -- CardID scan, so this call finds ZERO on game 2 exactly as on game 1 and
    -- the settle hop binds game 2's four. That holds on EVERY reset path,
    -- including `start_standard`'s own reset running in the SAME frame as this
    -- call: MEASURED 2026-09-26 (m3), an object passed to `destroyObject` is
    -- absent from `getAllObjects()` and unresolvable by GUID immediately, in the
    -- same call. Before S46 nothing destroyed them: the
    -- scan found game 1's four, synced the lists and bindings to THEM, and the
    -- settle hop saw eight and gave up out loud. The call is kept because
    -- headless specs (and any caller that seeds a display first) reach a full
    -- scan here, and a zero-card scan is the cheap no-op the gate was written for.
    if Bridge and Bridge.discover_relic_display and getObjectFromGUID then
        Bridge.discover_relic_display(true)
    end
end

---Draw the top card from the relic deck.
---@return string|nil relic_name or nil if deck is empty
function Endgame.draw_from_relic_deck()
    if #State.relic_deck == 0 then
        return nil
    end
    return table.remove(State.relic_deck, 1)
end

---Refill the relic display up to RELIC_DISPLAY_SIZE by drawing from the deck.
function Endgame.refill_display()
    while #State.relic_display < Config.RELIC_DISPLAY_SIZE do
        local drawn = Endgame.draw_from_relic_deck()
        if not drawn then
            break
        end
        table.insert(State.relic_display, drawn)
    end
end

-- =========================================================
-- Relic Claiming Validation
-- =========================================================

---S113: THE husk base radius, in inches -- the one reading the claim check,
---its diagnostic, the contested halo and Landshift (SpellsSwift.husk_radius)
---share. A husk with a standee reads that standee's measured base (the same
---read Bridge's overlap and the charge sweep make of it); one without
---(headless, legacy data) reads Placement.HUSK_BASE_RADIUS. Before S113 the
---claim used the 0.4" constant while every physical reader measured the model
---(0.55" headless), so a unit 1" from the husk's visible rim was refused.
---@param husk table|nil a State.husks entry
---@return number
function Endgame.husk_radius(husk)
    local fallback = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
    if type(husk) == "table" and type(husk.guid) == "string" and husk.guid ~= "" then
        if Movement and Movement.base_radius_of then
            local r = Movement.base_radius_of(husk, fallback)
            if type(r) == "number" and r > 0 then
                return r
            end
        end
    end
    return fallback
end

---True when a unit is close enough to a husk to claim its relic. §12 measures
---"nearby a husk (within 1\")" rim-to-rim, not center-to-center; the placement
---halo and engine check have to agree on this or a player can move into the
---visible halo and still be rejected.
---
---TWO-SIDED: the husk has a base of its own, so its radius comes off as well
---(is_within_position's `extra_radius`). Dropping it would quietly shorten the
---claim range by HUSK_BASE_RADIUS.
---
---Without Bridge (headless tests) is_within_position cannot read the unit's own
---base, so it subtracts only HUSK_BASE_RADIUS — stricter than live play, never
---looser. The existing 0.5"-spaced specs are inside either way.
---
---Was hand-rolled here; collapsed onto the shared primitive (A7). The old local
---fallback for a guid-less unit was 0.5" while claiming to mirror Bridge's
---FALLBACK_BASE_RADIUS_INCHES, which is 0.75" — the primitive uses the real
---0.75", so a guid-less (sandbox/test) unit now claims from 0.25" further out.
---Every unit deployed in a real game has a guid, so live play is unaffected.
---
---The no-valid-claims diagnostic in process_end_phase prints the rim this
---returns via Movement.rim_distance_position. Keep both on that primitive: a
---second copy of the arithmetic is what let the dump contradict the verdict.
---@param unit_id string
---@param husk table State.husks entry (must have position)
---@return boolean
local function _unit_nearby_husk(unit_id, husk)
    local husk_radius = Endgame.husk_radius(husk)
    return Movement.is_within_position(unit_id, husk.position, Config.HUSK_CLAIM_RANGE, husk_radius)
end

---S193: a seat's word for a chat line ("Red"), the key when it has no colour.
---Module fields, not top-level locals: the build concatenates every module
---into one chunk and that chunk's local budget is shared.
---@param player_key string|nil
---@return string
function Endgame._seat_word(player_key)
    if Bridge and Bridge.seat_word then
        local ok, w = pcall(Bridge.seat_word, player_key)
        if ok and type(w) == "string" then
            return w
        end
    end
    local p = State.players and State.players[player_key]
    return tostring((p and p.color) or player_key)
end

---S193: a unit's printed name for a chat line, the id when it has none.
---@param unit_id string|nil
---@return string
function Endgame._unit_word(unit_id)
    local u = unit_id and State.units and State.units[unit_id]
    return tostring((u and u.card_name) or unit_id)
end

---S193 (online fix 6.8): a private line to one seat. Bridge.tell is the
---shared seat-private channel (S1D); guarded so a build without it says
---nothing rather than throwing out of the end phase.
---@param player_key string
---@param msg string
function Endgame._tell(player_key, msg)
    if Bridge and Bridge.tell then
        pcall(Bridge.tell, player_key, msg, { r = 1, g = 0.7, b = 0.4 })
    end
end

---S193 (online fix 6.8): how far from a husk a unit has to stand for its
---seat to be told why it cannot claim (rim to rim, inches).
Endgame.CLAIM_HINT_RANGE = 2

---S241: the seat's words for a refused claim (`check` = can_claim_relic's
---answer, `rim` = the unit's rim distance to that husk) -- the S193 private
---line's wording, moved here so the claim picker's hover text says the same.
---@param check table {valid=false, reason, no_loe?}
---@param rim number|nil
---@return string
function Endgame.claim_reason_text(check, rim)
    local reason = check and check.reason
    if reason == "unit too far from husk" then
        if check.no_loe then
            return "no line of effect to the husk (tall terrain in the way)"
        end
        return string.format(
            'too far: %.2f" from the husk, the limit is %s"',
            rim or 0,
            tostring(Config.HUSK_CLAIM_RANGE)
        )
    elseif reason == "unit is engaged" then
        return "it is engaged"
    elseif reason == "enemy unit near husk" then
        return 'an enemy is within 1" of the husk'
    elseif reason == "unit already has a relic" then
        return "it already carries a relic"
    elseif reason == "unit has Clumsy" then
        return "it has Clumsy"
    end
    return tostring(reason)
end

---S241: "<unit> cannot claim a relic: <reason>." (the S193 private line).
---@param unit_id string
---@param reason string Endgame.claim_reason_text
---@return string
function Endgame.claim_line(unit_id, reason)
    return Endgame._unit_word(unit_id) .. " cannot claim a relic: " .. tostring(reason) .. "."
end

---S241 (equip aid): the relic claim's verdict for one seat, the SINGLE source
---of the claim picker's list and of its reasons.
---
---`claims` is every valid (unit, husk) pair, Endgame.can_claim_relic per pair,
---in the order _find_valid_claims has always produced (that function is built
---on this one). `rows` (sorted by unit id): each own unit with a claim "ok"
---(its first husk as `husk_id`); each own, living unit with no claim that
---stands within Endgame.CLAIM_HINT_RANGE of an active husk "blocked", with the
---nearest such husk's refusal in the seat's words (Endgame.claim_reason_text)
---and `blocker_id` = the enemy it is engaged with, or the enemy near that husk.
---Units far from every husk are not rows (nothing to explain).
---@param player_key string
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?, husk_id?}
---@return table[] claims {unit_id, husk_id}
function Endgame.claim_verdict(player_key)
    local rows, claims = {}, {}
    for unit_id, unit in pairs(State.units) do
        if unit.owner == player_key then
            local first_husk = nil
            for husk_id, _ in pairs(State.husks) do
                local check = Endgame.can_claim_relic(unit_id, husk_id)
                if check.valid then
                    table.insert(claims, { unit_id = unit_id, husk_id = husk_id })
                    first_husk = first_husk or husk_id
                end
            end
            if first_husk then
                table.insert(
                    rows,
                    { unit_id = unit_id, card_name = unit.card_name, status = "ok", husk_id = first_husk }
                )
            elseif not (unit.health and unit.health <= 0) then
                local best, best_rim = nil, nil
                for husk_id, husk in pairs(State.husks) do
                    if husk.active then
                        local rim = Movement.rim_distance_position(unit_id, husk.position, Endgame.husk_radius(husk))
                        if rim and rim <= Endgame.CLAIM_HINT_RANGE + 0.001 and (not best_rim or rim < best_rim) then
                            best, best_rim = Endgame.can_claim_relic(unit_id, husk_id), rim
                        end
                    end
                end
                if best then
                    local blocker_id = best.blocker_id
                    if best.reason == "unit is engaged" and Phases and Phases.equip_engaged_blocker then
                        blocker_id = Phases.equip_engaged_blocker(unit_id)
                    end
                    table.insert(rows, {
                        unit_id = unit_id,
                        card_name = unit.card_name,
                        status = "blocked",
                        reason = Endgame.claim_reason_text(best, best_rim),
                        blocker_id = blocker_id,
                    })
                end
            end
        end
    end
    table.sort(rows, function(a, b)
        return tostring(a.unit_id) < tostring(b.unit_id)
    end)
    return rows, claims
end

---S193 (online fix 6.8): tell each seat, privately, why its own units that
---stand near a husk cannot claim. One line per unit, about the nearest husk
---it is near; a unit with any valid claim is not mentioned, nor is a bot
---seat. "Too far" carries the gap in inches (the same rim the verdict reads).
function Endgame.tell_failed_claims()
    local rows = {}
    -- S241: built on Endgame.claim_verdict, whose blocked rows are exactly the
    -- units this used to find (alive, near an active husk, no valid claim).
    for _, pk in ipairs({ "player1", "player2" }) do
        if not (State.is_bot and State.is_bot(pk)) then
            for _, row in ipairs((Endgame.claim_verdict(pk))) do
                if row.status == "blocked" then
                    table.insert(rows, { pk = pk, msg = Endgame.claim_line(row.unit_id, row.reason) })
                end
            end
        end
    end
    -- pairs() order is not stable; sort so a seat reads the same lines in the
    -- same order on every machine.
    table.sort(rows, function(a, b)
        if a.pk ~= b.pk then
            return a.pk < b.pk
        end
        return a.msg < b.msg
    end)
    for _, r in ipairs(rows) do
        Endgame._tell(r.pk, r.msg)
    end
end

---Check if a unit can claim a relic from a husk.
---@param unit_id string
---@param husk_id string
---@return table {valid=boolean, reason=string|nil}
function Endgame.can_claim_relic(unit_id, husk_id)
    -- 1. Unit exists and is alive
    local unit = State.units[unit_id]
    if not unit then
        return { valid = false, reason = "unit not found" }
    end
    if unit.health and unit.health <= 0 then
        return { valid = false, reason = "unit is dead" }
    end

    -- 2. Husk exists and is active
    local husk = State.husks[husk_id]
    if not husk then
        return { valid = false, reason = "husk not found" }
    end
    if not husk.active then
        return { valid = false, reason = "husk is not active" }
    end

    -- 3. Unit is nearby husk (rim-to-rim, matches placement halo). game_rules.md
    -- §12: "Unit is **nearby a husk** (within 1\" and in LoE)." Both halves are
    -- enforced by is_within_position (S121). S193: when the distance half
    -- holds and only LoE fails, say so with `no_loe` -- the reason string
    -- stays "unit too far from husk", which spec/s121_july_rules_spec.lua pins
    -- and the bot/agent readers match on.
    if not _unit_nearby_husk(unit_id, husk) then
        local rim = Movement.rim_distance_position(unit_id, husk.position, Endgame.husk_radius(husk))
        if rim and rim <= Config.HUSK_CLAIM_RANGE + 0.001 then
            return { valid = false, reason = "unit too far from husk", no_loe = true }
        end
        return { valid = false, reason = "unit too far from husk" }
    end

    -- 4. Unit is not engaged
    if Engagement.is_engaged(unit_id) then
        return { valid = false, reason = "unit is engaged" }
    end

    -- 5. No enemies nearby husk (also rim-to-rim — same rule)
    for other_id, other_unit in pairs(State.units) do
        if other_id ~= unit_id and other_unit.owner ~= unit.owner then
            if other_unit.health and other_unit.health > 0 then
                if _unit_nearby_husk(other_id, husk) then
                    -- S241: `blocker_id` names that enemy (the claim picker's
                    -- hover text outlines it); the reason string is unchanged.
                    return { valid = false, reason = "enemy unit near husk", blocker_id = other_id }
                end
            end
        end
    end

    -- 6. Unit doesn't already have a relic
    if unit.attachments then
        for _, att_name in ipairs(unit.attachments) do
            local att_data = CARD_DB and CARD_DB[att_name]
            if att_data and att_data.card_type == "relic" then
                return { valid = false, reason = "unit already has a relic" }
            end
        end
    end

    -- 7. Unit doesn't have Clumsy
    if EffectRegistry.has_skill(unit_id, "Clumsy") then
        return { valid = false, reason = "unit has Clumsy" }
    end

    return { valid = true }
end

-- =========================================================
-- Relic Claiming Execution
-- =========================================================

---Claim a relic for a unit from a husk.
---@param unit_id string
---@param husk_id string
---@param source table {type="display", relic_name=string} or {type="deck"}
---@return boolean success
---@return string|nil reason on failure
function Endgame.claim_relic(unit_id, husk_id, source)
    local check = Endgame.can_claim_relic(unit_id, husk_id)
    if not check.valid then
        return false, check.reason
    end

    -- S35 (B-2): refuse a non-table `source` the same way the unknown-`.type`
    -- else branch below already refuses a table we don't recognise. This used
    -- to index `source.type` bare, so an answer shaped
    -- `{ unit_id = ..., husk_id = ... }` -- one field short, and exactly what a
    -- Stage 3 bot composing its own envelope produces -- threw out of
    -- `_claiming_round`'s callback. The throw is caught by
    -- State.resolve_decision, so nothing crashes: the alternating claim round
    -- simply never resumes, leaving no prompt, an empty queue and
    -- current_phase stuck at end_phase.
    if type(source) ~= "table" then
        return false, "invalid source (not a table)"
    end

    local relic_name
    local display_slot_idx -- which display slot to physically refill (display path only)
    local relic_card_guid -- physical card GUID picked up from State.relic_display_guids

    if source.type == "display" then
        -- Remove relic from display
        relic_name = source.relic_name
        local found_idx = nil
        for i, r in ipairs(State.relic_display) do
            if r == relic_name then
                found_idx = i
                break
            end
        end
        if not found_idx then
            return false, "relic not in display"
        end
        table.remove(State.relic_display, found_idx)
        display_slot_idx = found_idx
        if State.relic_display_guids then
            relic_card_guid = State.relic_display_guids[relic_name]
            State.relic_display_guids[relic_name] = nil
        end
    elseif source.type == "deck" then
        -- Draw from deck
        relic_name = Endgame.draw_from_relic_deck()
        if not relic_name then
            return false, "relic deck is empty"
        end
    else
        return false, "invalid source type"
    end

    -- Equip relic to unit.
    --
    -- S43 / CA-50: `transfer`, not `play` — the relic came off a husk or out of
    -- the relic deck, never from the seat's hand, and no echo was paid for it.
    -- A relic is relic-gated inside both emitters, so this fires nothing either
    -- way; the reason is here so Stage D's source-scan fence can demand one on
    -- every call site without an exception list.
    EffectRegistry.equip_attachment(unit_id, relic_name, nil, { reason = "transfer" })

    -- Physical: move the relic Card under the unit card (display path uses
    -- the captured card GUID; deck path draws from the relic deck and
    -- attaches the resulting card via callback). Engine-only environments
    -- (no Bridge / no TTS API) skip this transparently.
    -- Where the claimed card lies, read BEFORE it is moved: the refill goes there.
    local vacated_spot = Bridge and Bridge.relic_card_spot and Bridge.relic_card_spot(relic_card_guid) or nil
    if Bridge then
        if source.type == "display" and relic_card_guid then
            -- A card that did not move still lies on its spot: nothing was vacated.
            if not Bridge.attach_relic_to_unit or Bridge.attach_relic_to_unit(relic_card_guid, unit_id) ~= true then
                vacated_spot = nil
            end
        elseif source.type == "display" then
            -- 🔴 S45: SAY IT. Every ENGINE effect of the claim has already run --
            -- the equip, the display removal, the refill, the husk removal, the
            -- mastery award -- and `claim_relic` still returns true, so for the
            -- whole life of CA-57 (when `relic_display_guids` was empty in every
            -- game) a display claim read as a complete success in state while the
            -- card sat untouched in the display, with NO output anywhere. This is
            -- not a dead safety net after CA-57 either: the binding is transiently
            -- absent for a card still in flight from a previous refill.
            --
            -- Narrow on purpose: the DECK arm has its own `draw_relic_to_unit`
            -- path and must not print.
            --
            -- S92 (RP-10): RETRIED FIRST. "Transiently absent for a card still
            -- in flight from a previous refill" is exactly a case a retry
            -- fixes: `Bridge.refill_relic_display_slot`'s takeObject callback
            -- writes `State.relic_display_guids[name]` when the card lands, so
            -- each try re-reads the binding and, once it appears, takes it (the
            -- same nil-out the bound arm above does) and docks the card. Only
            -- the spent retries print and raise the attention signal.
            local function try_bind()
                local u = State.units[unit_id]
                local still_worn = false
                for _, a in ipairs((u and u.attachments) or {}) do
                    if a == relic_name then
                        still_worn = true
                        break
                    end
                end
                if not still_worn then
                    return "skip"
                end
                local g = State.relic_display_guids and State.relic_display_guids[relic_name]
                if type(g) ~= "string" or g == "" then
                    return false
                end
                State.relic_display_guids[relic_name] = nil
                -- S92 fix round: only a REAL dock counts. The GUID can appear
                -- for a card the refill then auto-stacked into a Deck (a dead
                -- handle): attach_relic_to_unit answers false on every silent
                -- exit, and the retry carries on to the attention line.
                return Bridge.attach_relic_to_unit ~= nil and Bridge.attach_relic_to_unit(g, unit_id) == true
            end
            local function exhausted()
                -- S193 (online fix 5.2): the table hears that a card needs
                -- moving; the State detail is debug output.
                if printToAll then
                    printToAll(
                        tostring(relic_name)
                            .. " could not be moved under "
                            .. Endgame._unit_word(unit_id)
                            .. "'s card. Move it under the unit by hand.",
                        { 1, 0.7, 0.3 }
                    )
                end
                if Config.DEBUG_BEACONS and printToAll then
                    printToAll(
                        "[Endgame] "
                            .. tostring(relic_name)
                            .. " was equipped to "
                            .. tostring(unit_id)
                            .. " but no physical card is bound (State.relic_display_guids has no entry) — "
                            .. "the card stays in the display. Move it under the unit by hand.",
                        { 1, 0.7, 0.3 }
                    )
                end
                if State.note_attention then
                    State.note_attention({
                        source = "Relic claim",
                        card = relic_name,
                        seat = State.units[unit_id] and State.units[unit_id].owner or nil,
                        class = "retry_failed",
                        believed = "equipped to " .. tostring(unit_id) .. ", not in the display",
                    })
                end
            end
            if Bridge.retry_physical then
                Bridge.retry_physical(try_bind, exhausted)
            elseif try_bind() == false then
                exhausted()
            end
        elseif source.type == "deck" then
            if Bridge.draw_relic_to_unit then
                Bridge.draw_relic_to_unit(unit_id)
            end
        end
    end

    -- Refill display only if source was display
    if source.type == "display" then
        -- 🔴 AT THE VACATED INDEX, NOT APPENDED (S45 fix round, lens 4 F2).
        -- `State.relic_display[i]` and `State.relic_display_slots[i]` are the same
        -- ordering, and only because both are built from one x-then-z sorted scan
        -- (`Bridge.discover_relic_display`). `display_slot_idx` is an index into
        -- the DISPLAY list that is then handed to `refill_relic_display_slot` as an
        -- index into the SLOT list, so the two must stay aligned.
        -- `Endgame.refill_display` APPENDS, while the physical refill fills the
        -- VACATED slot: claim B of {A,B,C,D} and the display reads {A,C,D,E} while
        -- slot 2 physically holds E — logical index 2 is C. A later settled
        -- discovery re-aligns them, which is the only repair, and it is exactly
        -- what does NOT happen while the `#found == SIZE` gate is shut (a fifth
        -- card drifting into the footprint, a card in flight, a short display).
        -- Then the next claim's `refill_relic_display_slot` fires a fresh card at
        -- an OCCUPIED slot, TTS auto-stacks the two into a Deck, the type gate
        -- rejects it, `#found` drops and the gate closes for good.
        -- `Phases._prompt_relic_swap` (the Everkeep path) already does it this way.
        local drawn = display_slot_idx and Endgame.draw_from_relic_deck() or nil
        if drawn then
            table.insert(State.relic_display, display_slot_idx, drawn)
        end
        -- Still called: the indexed insert covers the slot this claim vacated, and
        -- this covers any OTHER shortfall (a display that was already short, e.g.
        -- because a previous refill found the deck empty and it has since been
        -- replenished by a carrier defeat).
        Endgame.refill_display()
        if Bridge and Bridge.refill_relic_display_slot and display_slot_idx then
            Bridge.refill_relic_display_slot(display_slot_idx, vacated_spot)
        end
    end

    -- Remove husk (state + physical return-to-tray via Endgame.remove_husk)
    Endgame.remove_husk(husk_id)

    -- Award mastery. Diagnostic print so a missing mastery bump
    -- (Phase 2H-31 follow-up: P2-claim mastery skipped silently) is
    -- visible at the table instead of having to inspect State manually.
    local unit = State.units[unit_id]
    if unit then
        local owner = unit.owner
        local before = State.players[owner] and State.players[owner].mastery
        if State.players[owner] then
            State.players[owner].mastery = (before or 0) + Config.RELIC_CLAIM_MASTERY_BONUS
        end
        -- S193 (online fix 5.2): the before/after trace is debug output; the
        -- table gets one plain line saying who claimed what.
        if Config.DEBUG_BEACONS and printToAll then
            printToAll(
                "[Endgame] "
                    .. tostring(owner)
                    .. " +"
                    .. tostring(Config.RELIC_CLAIM_MASTERY_BONUS)
                    .. " mastery (was "
                    .. tostring(before)
                    .. ", now "
                    .. tostring(State.players[owner] and State.players[owner].mastery)
                    .. ")",
                { 1, 0.85, 0.3 }
            )
        end
        if printToAll then
            printToAll(
                Endgame._seat_word(owner)
                    .. " claims "
                    .. tostring(relic_name)
                    .. " with "
                    .. Endgame._unit_word(unit_id)
                    .. ": +"
                    .. tostring(Config.RELIC_CLAIM_MASTERY_BONUS)
                    .. " Mastery (now "
                    .. tostring(State.players[owner] and State.players[owner].mastery)
                    .. ").",
                { 1, 0.85, 0.3 }
            )
        end
        -- Repaint engine HUD so the mastery label reflects the new value
        -- immediately (without waiting for the next phase tick).
        if UI_Engine and UI_Engine.update then
            pcall(function()
                UI_Engine.update()
            end)
        end
    elseif printToAll then
        printToAll(
            "[Endgame] WARN: claim_relic could not award mastery — unit "
                .. tostring(unit_id)
                .. " missing from State.units after claim",
            { 1, 0.4, 0.4 }
        )
    end

    -- Fire event
    Events.fire("on_relic_claimed", {
        unit_id = unit_id,
        husk_id = husk_id,
        relic_name = relic_name,
        owner = unit and unit.owner,
    })

    return true
end

-- =========================================================
-- Win Condition Detection
-- =========================================================

---S153 (owner ruling 2026-11-20, replaces R-S48-1): who wins when BOTH seats
---cannot complete the same Refresh draw. More mastery wins; equal mastery is
---a draw. The rulebook and the FAQ are silent. Initiative no longer decides.
---The ONE decision for all three both-short sites: check_win_conditions,
---check_immediate_loss and Phases' refresh pre-check.
---@return string "player1"|"player2"|"draw"
function Endgame.both_short_winner()
    local m1 = tonumber(State.players.player1.mastery) or 0
    local m2 = tonumber(State.players.player2.mastery) or 0
    if m1 > m2 then
        return "player1"
    elseif m2 > m1 then
        return "player2"
    end
    return "draw"
end

---S153: end a both-short game -- the mastery leader wins, a tie is a draw.
function Endgame.resolve_both_short()
    Endgame.declare_winner(Endgame.both_short_winner(), "empty_deck")
end

---S153: true once the game has ended as a draw (`State.game_result.winner == "draw"`).
---@return boolean
function Endgame.is_draw()
    return State.game_result ~= nil and State.game_result.winner == "draw"
end

---Check win conditions at end of round.
---@return table|nil {winner=string, reason=string} or nil if no winner;
---  winner is "draw" for a both-short tie on mastery (S153)
function Endgame.check_win_conditions()
    -- 1. Empty deck loss (double-check)
    local p1_empty = State.players.player1.deck_empty_loss
    local p2_empty = State.players.player2.deck_empty_loss
    if p1_empty and p2_empty then
        -- Both empty: more mastery wins, equal is a draw (S153, owner ruling
        -- 2026-11-20, replaces R-S48-1's initiative holder). One rule at all
        -- three sites, decided by Endgame.both_short_winner.
        return { winner = Endgame.both_short_winner(), reason = "empty_deck" }
    elseif p1_empty then
        return { winner = "player2", reason = "empty_deck" }
    elseif p2_empty then
        return { winner = "player1", reason = "empty_deck" }
    end

    -- 2. Relic dominance: all equipped relics belong to one player, no husks remain
    local active_husks = Endgame.get_active_husks()
    if #active_husks == 0 then
        local p1_relics = 0
        local p2_relics = 0
        local total_relics = 0
        for _, unit in pairs(State.units) do
            if unit.attachments then
                for _, att_name in ipairs(unit.attachments) do
                    local att_data = CARD_DB and CARD_DB[att_name]
                    if att_data and att_data.card_type == "relic" then
                        total_relics = total_relics + 1
                        if unit.owner == "player1" then
                            p1_relics = p1_relics + 1
                        else
                            p2_relics = p2_relics + 1
                        end
                    end
                end
            end
        end
        if total_relics > 0 then
            if p1_relics == total_relics then
                return { winner = "player1", reason = "relic_dominance" }
            elseif p2_relics == total_relics then
                return { winner = "player2", reason = "relic_dominance" }
            end
        end
    end

    -- 3. Mastery threshold
    local m1 = State.players.player1.mastery
    local m2 = State.players.player2.mastery
    if m1 >= Config.MASTERY_TO_WIN or m2 >= Config.MASTERY_TO_WIN then
        if m1 > m2 then
            return { winner = "player1", reason = "mastery" }
        elseif m2 > m1 then
            return { winner = "player2", reason = "mastery" }
        end
        -- Tied at 40+: no winner, new round begins
    end

    return nil
end

---Check for immediate deck-empty loss. Called after card draw.
---If both decks are empty simultaneously, more mastery wins and equal mastery
---is a draw (S153, Endgame.both_short_winner).
function Endgame.check_immediate_loss()
    local p1_empty = State.players.player1.deck_empty_loss
    local p2_empty = State.players.player2.deck_empty_loss

    if p1_empty and p2_empty then
        -- S153: same rule as check_win_conditions and Phases._do_refresh's
        -- pre-check.
        Endgame.resolve_both_short()
        return
    end

    if p1_empty then
        Endgame.declare_winner("player2", "empty_deck")
        return
    end
    if p2_empty then
        Endgame.declare_winner("player1", "empty_deck")
        return
    end
end

---The chat line that announces the result.
---@param winner string
---@param reason string
---@return string
local function result_line(winner, reason)
    if winner ~= "draw" then
        return winner .. " wins! (" .. tostring(reason) .. ")"
    end
    if reason == "empty_deck" then
        return "The game is a draw: both decks ran out on equal mastery ("
            .. tostring(State.players.player1.mastery or 0)
            .. "-"
            .. tostring(State.players.player2.mastery or 0)
            .. ")."
    end
    return "The game is a draw (" .. tostring(reason) .. ")."
end

---S153: end the game as a draw. Same path and same idempotence as declare_winner.
---@param reason string
function Endgame.declare_draw(reason)
    Endgame.declare_winner("draw", reason)
end

---Declare a winner and transition to game_over.
---@param winner string "player1", "player2", or "draw" (S153: a both-short tie on mastery)
---@param reason string Why they won
function Endgame.declare_winner(winner, reason)
    -- S48 (G11): IDEMPOTENT. Before this guard a deck empty at refresh fired
    -- on_game_over twice (the refresh loop kept drawing for the same player)
    -- and both decks empty fired it up to FOUR times, the LAST call picking
    -- the winner from the stale active_player.
    if State.game_result then
        return
    end
    State.game_result = { winner = winner, reason = reason }
    State.current_phase = "game_over"
    -- S48 (G11): close the flow BEFORE the event, so the overlay listener's
    -- UI_Engine.update() paints a clean HUD -- no prompt in the slot, no
    -- activation, nothing queued. Both halves: the decision channel and the
    -- activation bookkeeping (State), then the phases-module holders and the
    -- painted buttons/range (Phases).
    State.close_flow_for_game_over()
    if Phases and Phases.close_for_game_over then
        Phases.close_for_game_over()
    end
    Events.fire("on_game_over", { winner = winner, reason = reason })
    printToAll(result_line(winner, reason))
end

-- =========================================================
-- End Phase Orchestration
-- =========================================================

---Find all valid (unit_id, husk_id) pairs for a player.
---@param player_key string
---@return table[] Array of {unit_id, husk_id}
function Endgame._find_valid_claims(player_key)
    -- S241: built on Endgame.claim_verdict (its pairs, in the same order).
    local _, claims = Endgame.claim_verdict(player_key)
    return claims
end

---Process the end phase: initiative player chooses claim order, alternating claims, win check.
---@param callback function|nil Called when end phase processing is complete (no winner)
function Endgame.process_end_phase(callback)
    -- A relic display scan that gave up at setup is tried again here, before
    -- any claim (spec/s254_relic_rescan_spec.lua).
    if Setup and Setup.retry_relic_display_scan then
        pcall(Setup.retry_relic_display_scan)
    end
    -- Check if any husks exist at all
    local active_husks = Endgame.get_active_husks()
    if #active_husks == 0 then
        -- No husks, check win conditions and proceed
        local result = Endgame.check_win_conditions()
        if result then
            Endgame.declare_winner(result.winner, result.reason)
        elseif callback then
            callback()
        end
        return
    end

    -- Pre-check: do either player have ANY valid claim against any of
    -- the active husks? If not, the alternating-claim flow would just
    -- prompt "who claims first?", recurse twice, and exit — surfacing
    -- the prompt to the player adds friction with no game-state impact.
    -- Skip straight to win check.
    local p1_claims = Endgame._find_valid_claims("player1")
    local p2_claims = Endgame._find_valid_claims("player2")
    -- S193 (online fix 6.8): each seat hears, privately, why its own units
    -- near a husk cannot claim -- whether or not the other seat can.
    Endgame.tell_failed_claims()
    if #p1_claims == 0 and #p2_claims == 0 then
        -- Diagnostic: when end phase exits silently with no claims but
        -- the user expected one, the only way to debug is to see what
        -- can_claim_relic rejected and why. Dump rim distances so the
        -- visual halo / engine threshold mismatch is obvious from chat.
        -- S193 (online fix 5.2): debug output only; players get
        -- tell_failed_claims above.
        if Config.DEBUG_BEACONS and printToAll then
            printToAll("[Endgame] No valid claims; per-pair check follows:", { 0.6, 0.8, 1 })
            local threshold = (Config.HUSK_CLAIM_RANGE or 1)
            for unit_id, unit in pairs(State.units) do
                if unit.health and unit.health > 0 then
                    for husk_id, husk in pairs(State.husks) do
                        local husk_r = Endgame.husk_radius(husk)
                        -- Read the rim off the SAME primitive the verdict is
                        -- made on (_unit_nearby_husk -> is_within_position ->
                        -- rim_distance_position). This used to be hand-rolled
                        -- here and drifted: a stale 0.5" base fallback, and a
                        -- rim subtraction in the branch where the engine
                        -- compares raw centres. A dump whose numbers can
                        -- contradict the `valid=` beside them is worse than no
                        -- dump — this one exists to explain a halo/threshold
                        -- mismatch, so it must not invent a third reading.
                        local rim, unit_r = Movement.rim_distance_position(unit_id, husk.position, husk_r)
                        local check = Endgame.can_claim_relic(unit_id, husk_id)
                        local geometry = "position unreadable"
                        if rim then
                            local center = Movement.to_inches(Movement.distance(unit.position, husk.position))
                            geometry = string.format(
                                "center=%.2f unit_r=%.2f husk_r=%.2f rim=%.2f thresh=%.2f",
                                center,
                                unit_r,
                                husk_r,
                                rim,
                                threshold
                            )
                        end
                        printToAll(
                            string.format(
                                "  %s(%s) -> %s(active=%s): %s valid=%s%s",
                                tostring(unit_id),
                                tostring(unit.owner),
                                tostring(husk_id),
                                tostring(husk.active),
                                geometry,
                                tostring(check.valid),
                                check.valid and "" or (" reason=" .. tostring(check.reason))
                            ),
                            { 0.7, 0.85, 1 }
                        )
                    end
                end
            end
        end
        local result = Endgame.check_win_conditions()
        if result then
            Endgame.declare_winner(result.winner, result.reason)
        elseif callback then
            callback()
        end
        return
    end

    -- Initiative player chooses who claims first. `player_key` names the owner
    -- so a bot loop can route the prompt and main.lua's hot-seat hook hands the
    -- seat over (S50 CA-12).
    -- In HOT SEAT UI_Decision.show renders it owner-less, so its click gate is
    -- open to both seats (pre-existing, pinned by spec/ui_spec.lua): a bot must
    -- not assume the human cannot answer it first.
    -- ONLINE (S193, online fix 4.1) it is OWNED by `player_key`: UI_Decision.show
    -- keeps the owner (its roll_like branch), and only that seat's click answers
    -- it. The relic_claim prompt below carries its claimer the same way.
    -- spec/s193_relic_claims_spec.lua pins both.
    State.set_pending_decision({
        type = "end_phase_claim_order",
        player_key = State.initiative,
        context = { initiative_player = State.initiative },
        callback = function(choice)
            local first_claimer = choice or State.initiative
            local second_claimer = first_claimer == "player1" and "player2" or "player1"
            Endgame._claiming_round(first_claimer, second_claimer, false, false, callback)
        end,
    })
end

---S50 W15: how many times one claimer's refused relic_claim answers are
---re-prompted before the answer counts as a pass. Mirrors phases.lua's
---MAX_UNRECOGNISED_REPROMPTS (file-local there, so endgame keeps its own).
Endgame.MAX_CLAIM_REPROMPTS = 3

---Recursive alternating claim round.
---@param current_claimer string
---@param other_claimer string
---@param current_passed boolean Whether current_claimer passed last time
---@param other_passed boolean Whether other_claimer passed last time
---@param callback function|nil
---@param refusals number|nil S50 W15: consecutive refused answers from THIS
---  claimer on THIS prompt (nil/0 on every fresh raise). Internal: only the
---  refusal re-raise below passes it.
function Endgame._claiming_round(current_claimer, other_claimer, current_passed, other_passed, callback, refusals)
    -- Check if game is over (e.g., from a previous claim triggering win)
    if State.current_phase == "game_over" then
        return
    end

    -- S241 (equip aid): the list and the picker's reasons from one verdict.
    local aid_rows, claims = Endgame.claim_verdict(current_claimer)

    if #claims == 0 then
        -- Current player can't claim
        if other_passed or #Endgame._find_valid_claims(other_claimer) == 0 then
            -- Both can't claim or have passed — done
            local result = Endgame.check_win_conditions()
            if result then
                Endgame.declare_winner(result.winner, result.reason)
            elseif callback then
                callback()
            end
            return
        end
        -- Switch to other player
        Endgame._claiming_round(other_claimer, current_claimer, other_passed, true, callback)
        return
    end

    -- Prompt current player for claim decision.
    --
    -- 🔴 `available_relics` IS A COPY (S45 fix round, lens 4 F4). Storing
    -- `State.relic_display` itself stores a REFERENCE to the live list, and the
    -- engine mutates that list IN PLACE: `Endgame.claim_relic`'s display arm below
    -- does `table.remove(State.relic_display, found_idx)` plus an indexed insert,
    -- and `Phases._prompt_relic_swap` does the same pair. `ui.lua` paints the
    -- buttons from `ctx.available_relics or State.relic_display`, so through an
    -- alias the offer moves underneath the seat between the raise and the answer.
    -- A copy makes the offered list immutable for the life of the prompt, which is
    -- what a prompt is.
    --
    -- ⚠️ The review that asked for this said the hazard was that discovery
    -- REPLACES the table. A copy is no defence against replacement -- it is just as
    -- much a different table as the alias was; that half is fixed at the source,
    -- because `Bridge.discover_relic_display` no longer rewrites
    -- `State.relic_display` unless a setup caller passes `sync_logical`.
    -- (`table.unpack` is not usable in this dialect -- see the MoonSharp note in
    -- the project memory -- so this is a plain loop, as it is in phases.lua.)
    local offered_relics = {}
    for _, name in ipairs(State.relic_display or {}) do
        table.insert(offered_relics, name)
    end
    State.set_pending_decision({
        type = "relic_claim",
        player_key = current_claimer,
        context = {
            claimable = claims,
            available_relics = offered_relics,
            deck_has_cards = #State.relic_deck > 0,
            -- S241 (equip aid): every own unit that can claim ("ok") and each
            -- one near a husk that cannot ("blocked", with why) -- a human
            -- seat's rings and hover areas (ui.lua paints them).
            equip_aid = aid_rows,
        },
        -- S68 (D-21 / G36, ruling Q10): plain data a mid-game reload reads to
        -- re-enter THIS round (flow.lua -> Endgame._claiming_round) instead of
        -- re-asking the claim order. A sibling of `context`, never inside it;
        -- the flags are written as booleans (a nil reads as "not passed").
        resume = {
            current = current_claimer,
            other = other_claimer,
            current_passed = current_passed == true,
            other_passed = other_passed == true,
        },
        callback = function(choice)
            local function pass_turn()
                if other_passed then
                    -- Both passed — done
                    local result = Endgame.check_win_conditions()
                    if result then
                        Endgame.declare_winner(result.winner, result.reason)
                    elseif callback then
                        callback()
                    end
                    return
                end
                -- Switch to other player
                Endgame._claiming_round(other_claimer, current_claimer, other_passed, true, callback)
            end

            -- S50 W15: `choice.pass` on a NUMBER answer used to throw (the end
            -- phase froze), a malformed table was booked as a claim
            -- (claim_relic's refusal ignored, the turn passed anyway), and
            -- nothing checked the claim against THIS prompt's own claimable
            -- list. The seat produces only {pass=true} (the Pass button) and
            -- {unit_id, husk_id, source} where (unit_id, husk_id) is a
            -- claimable entry (main.lua onUnitClaimClick picks the husk FROM
            -- claimable; ui.lua's From Deck button is hidden on an empty deck).
            local t = type(choice) == "table" and choice or nil
            -- S121: A CLAIM IS MANDATORY. July 2026 rulebook p16: "A unit must
            -- claim a relic if all four of these conditions are true: • The
            -- unit is nearby a husk (within 1"). • The unit is not engaged. •
            -- There are no enemies nearby the husk (within 1"). • The unit is
            -- not already equipped with a relic." FAQ p14 RELICS: "Q: Can a
            -- unit intentionally not claim a relic even though it is able to?
            -- A: No." This prompt is raised only while `claims` is non-empty,
            -- so a pass is REFUSED (re-prompted below); WHICH unit claims and
            -- which relic it takes stay the seat's choice. Before S121 a pass
            -- ended the seat's turn.
            local is_pass = choice == nil or choice == false or choice == "pass" or (t and t.pass)
            -- A claim takes "one face-up relic from the display, OR ... the top
            -- card of the relic deck": with both empty no unit is ABLE to claim,
            -- so a pass stands (the pre-S121 behaviour).
            local relic_available = #offered_relics > 0 or #(State.relic_deck or {}) > 0
            if is_pass and not relic_available then
                pass_turn()
                return
            end
            local why
            if is_pass then
                why = "a unit that can claim a relic must claim one (July 2026 rulebook p16)"
            elseif not t then
                why = "not a claim"
            else
                local listed = false
                for _, c in ipairs(claims) do
                    if c.unit_id == t.unit_id and c.husk_id == t.husk_id then
                        listed = true
                        break
                    end
                end
                if not listed then
                    why = "not one of this player's claimable unit + husk pairs"
                else
                    local ok, reason = Endgame.claim_relic(t.unit_id, t.husk_id, t.source)
                    if ok then
                        -- Switch to other player, reset pass state
                        Endgame._claiming_round(other_claimer, current_claimer, false, false, callback)
                        return
                    end
                    why = (type(reason) == "string" and reason) or "claim refused"
                end
            end

            local n = (refusals or 0) + 1
            if n <= Endgame.MAX_CLAIM_REPROMPTS then
                -- S193 (online fix 5.2): the claimer hears why, privately; the
                -- [decision] trace is debug output online. Off the online table (hot seat, the
                -- headless console, the agent bridge) it stays: play_console/shapes.lua
                -- S.refused and agent_bridge read it, as they do every other type's re-prompt.
                local online = State.hot_seat == false
                if online then
                    Endgame._tell(current_claimer, "That claim was refused: " .. why .. ".")
                end
                if (Config.DEBUG_BEACONS or not online) and printToAll then
                    printToAll(
                        "[decision] relic_claim: " .. why .. " — re-prompting " .. tostring(current_claimer) .. ".",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                Endgame._claiming_round(current_claimer, other_claimer, current_passed, other_passed, callback, n)
                return
            end
            -- S121: the claim is mandatory (RB p16, above), so a seat that keeps
            -- refusing does not pass -- the engine claims for it: the first
            -- claimable unit + husk of THIS prompt, the first relic of the
            -- offered display, else the top of the relic deck.
            local forced = claims[1]
            local source = nil
            if offered_relics[1] then
                source = { type = "display", relic_name = offered_relics[1] }
            elseif #State.relic_deck > 0 then
                source = { type = "deck" }
            end
            local forced_ok = false
            if forced and source then
                forced_ok = Endgame.claim_relic(forced.unit_id, forced.husk_id, source) == true
            end
            -- S193 (online fix 5.2): the table hears the outcome in plain words
            -- (claim_relic adds its own claim line); the trace is debug output.
            if printToAll then
                local seat = Endgame._seat_word(current_claimer)
                local outcome = seat .. " passes the relic claim."
                if forced_ok then
                    outcome = seat
                        .. " did not choose a claim, and a claim is mandatory, so "
                        .. Endgame._unit_word(forced.unit_id)
                        .. " claims."
                end
                printToAll(outcome, { r = 1, g = 0.7, b = 0.4 })
            end
            if Config.DEBUG_BEACONS and printToAll then
                printToAll(
                    "[decision] relic_claim: still refused after "
                        .. tostring(Endgame.MAX_CLAIM_REPROMPTS)
                        .. " re-prompts ("
                        .. why
                        .. ") — "
                        .. (
                            forced_ok
                                and ("a claim is mandatory, so " .. tostring(forced.unit_id) .. " claims a relic.")
                            or (tostring(current_claimer) .. " passes.")
                        ),
                    { r = 1, g = 0.3, b = 0.3 }
                )
            end
            if forced_ok then
                Endgame._claiming_round(other_claimer, current_claimer, false, false, callback)
                return
            end
            pass_turn()
        end,
    })
end
