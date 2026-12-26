-- Bridge: connects logical state operations to physical TTS objects.
-- Wraps Phases._draw_card, _shuffle_deck etc. so that card movements
-- update both State tables AND the visible Deck/Card objects on the table.
--
-- Depends on: Config, State, Events, Phases

Bridge = {}

-- =========================================================
-- Deployed-card area constants (module-local)
-- =========================================================

-- Base (slot 0) of each player's deployed-card row, and the direction that
-- row marches in. Exposed on Bridge for the same reason as
-- Bridge.STANDEE_POOL_GRID: it is table geometry, and the only honest way to
-- test the standee-tray keep-out below is to move a base into the tray and
-- watch the allocator refuse it.
--
-- The row lies in front of its owner's seat, in the gap between the
-- battlefield edge (|z| = 15) and the hand zone (|z| = 25..31), and grows
-- from that player's LEFT -- which is +x for Red, who faces +z, and -x for
-- Blue. Two seats whose bases are x = -14 and x = +14 but whose directions
-- are +1 and -1 is a pairing no sign-of-the-base rule can express, so `dir`
-- rides on the base entry itself rather than in a parallel table keyed by
-- player: there is then exactly one table to add a seat to, and the direction
-- is written next to the coordinates it applies to. The array part is
-- untouched, so every base[1]/base[2]/base[3] read still works.
--
-- An OMITTED `dir` is NOT rejected -- _deployed_row_dir reads anything that is
-- not negative, `nil` included, as +1. For a base on the -x side that happens
-- to be the correct march; for one on the +x side it hands out slot 0 and then
-- refuses every later slot at the keep-out, i.e. a one-slot row and every card
-- after the first left at the drop position, silently. Write the `dir`.
Bridge.DEPLOYED_CARD_POSITIONS = {
    player1 = { -14, 1.05, -19.5, dir = 1 },
    player2 = { 14, 1.05, 19.5, dir = -1 },
}
local DEPLOYED_CARD_OFFSET = 2.5

-- How far (inches, horizontal) a resting card may sit from a slot's centre
-- and still count as occupying it. Under HALF the 2.5in slot pitch, so
-- adjacent slots' catchment areas stay disjoint and one card can never read
-- as occupying two.
--
-- 1.2 used to be justified by the SEEKER ZONE as well: player1's seeker card
-- parks at (20, 0.96, -9) and slot 0 of their row WAS (20, 1.05, -10) -- 1.0
-- apart in z, closer than a card is long, so a card dropped on slot 0 while
-- the seeker was home landed ON it and TTS merged the two into a Deck.
-- Reading the parked seeker as "slot 0 is taken" was the only defence this
-- side had. The row has since moved to (-14, 1.05, -19.5): 34 inches away in
-- x and 10.5 in z, so that collision cannot happen, and the general "any
-- resting object holds its slot" rule in _deployed_area_occupied covers it if
-- the two ever move back together.
--
-- What IS inside the tolerance now is the reserve standee tray. Its rows sit
-- at z = -/+17, -/+19.5, -/+22, -/+24.5, so one of them shares the deployed
-- row's z EXACTLY and real reserve standees will be seen by the scan (Red's
-- run x = 16.5 .. 29, Blue's x = -16.5 .. -29 -- see the keep-out below).
-- They map to slot 12 and beyond, which DEPLOYED_CARD_MAX_SLOTS never hands
-- out -- harmless, and not a thing to "fix" later by narrowing the scan back
-- down.
local DEPLOYED_CARD_SLOT_TOL = 1.2

-- Half a card body, horizontally. The row's 2.5in pitch is chosen so cards sit
-- shoulder to shoulder, so half a card is half the pitch: the two numbers are
-- equal by construction, not by coincidence, and DEPLOYED_CARD_SLOT_TOL is the
-- same 1.2 for the same reason.
local DEPLOYED_CARD_HALF_WIDTH = 1.2

-- Inner edge of the reserve standee trays. Bridge.STANDEE_POOL_GRID below is
-- the in-file source of truth for where those trays actually are, and it says
-- Red's starts at { 16.5, 1.1, -17 } with dx = +2.5 while Blue's starts at
-- { -16.5, 1.1, 17 } with dx = -2.5. Blue's tray is a mirror THROUGH THE
-- ORIGIN, not in z alone: it runs from x = -16.5 out to -29, on the NEGATIVE
-- x side. (setup.lua's MODEL_CONFIG, which STANDEE_POOL_GRID mirrors, agrees,
-- and so does every Blue reserve model in the shipped save.)
--
-- That is why the test below is on math.abs(target.x) and why the |x| symmetry
-- is DELIBERATE: one line at 16.5 fences both trays. Do NOT "simplify" it into
-- a sign-aware test -- `target.x >= 16.5` hands player2 a target at x = -18,
-- inside Blue's own rack, and every spec still passes unless one of them pins
-- a mis-set player2 base (see spec/bridge_spec.lua's mis-set-base keep-out
-- test, which is what pins it).
--
-- The comparison adds DEPLOYED_CARD_HALF_WIDTH rather than testing the slot
-- CENTRE, because the sentence this constant is trying to enforce is "no card
-- BODY in the rack" and a centre-line test does not say that: a centre at
-- 15.31..16.49 is under the line while the card's rim is over it. At the
-- shipped geometry that costs nothing (the last slot's rim is at 14.7, 1.8
-- clear of the line), so the strictness is free and only bites a mis-set base
-- -- exactly the case the constant exists for.
--
-- REPLACES the battlefield-clearance clamp that used to live in
-- _deployed_slot_position. That guard was gated on the slot's z lying INSIDE
-- Config.BATTLEFIELD_BOUNDS, which stopped being true the moment the row
-- moved to |z| = 19.5 -- it switched itself off silently, and the spec
-- policing it went vacuous with it. Refusing also beats clamping on its own
-- merits: the clamp collapsed every over-run slot onto the same spot, and two
-- cards on one spot is the merged Deck that strands both card_guids.
local DEPLOYED_CARD_KEEP_OUT_X = 16.5

-- Hard stop on the slot search -- now a REAL geometric cap rather than the
-- old 40-slot spin-guard. Twelve slots at the 2.5in pitch span 27.5 inches,
-- which each seat walks from ITS OWN base in ITS OWN direction: player1 from
-- x = -14 up to +13.5, player2 from x = +14 down to -13.5. (Do not read that
-- as "-/+14 across to -/+13.5" -- the pairing is crossed, and writing it the
-- lazy way inverts player2.)
--
-- Slot 12 would be the first over the line: its CENTRE, at |x| = 16.0, is
-- still 0.5 SHORT of the tray edge at 16.5 -- so it is this cap, not the
-- keep-out's old centre-line test, that used to stop the row -- but its card
-- body OVERHANGS the rack by 0.7. Now that DEPLOYED_CARD_KEEP_OUT_X compares
-- rims the two agree on 12 at the shipped geometry, which is the point: the
-- cap states the policy (a seat gets twelve cards in front of it, the same
-- twelve wherever its base is), the keep-out is the geometric backstop for a
-- base someone moved. Past either, Bridge._deployed_card_target returns nil
-- and its callers leave the card where it lies.
local DEPLOYED_CARD_MAX_SLOTS = 12

-- Per-player discard slot for physical cards. Cards stack here when the
-- bound unit dies (Bridge.move_card_to_discard). Placed at the legacy
-- card slot (see setup.lua PLAYER_ZONES.*.legacy) — same column as the
-- deck, aligned with the deck in z. Gap between battlefield and deck is
-- too thin to host a pile; this slot is outside the battlefield on the
-- deck side and visually clear.
local DISCARD_POSITIONS = {
    player1 = { 20, 1.05, -13 },
    player2 = { -20, 1.05, 13 },
}

-- player1's discard (x=20) and banish (x=23) piles sit on the SAME z sign as
-- the deck (z=-13, same "z<-5" test _try_zone_scan used to rely on alone) --
-- without an x check, a deck that has been fully emptied and uncached
-- (Bridge.take_deck_card_to_hand's degenerate-branch cache clear) makes the
-- zone-scan fallback return the discard/banish pile instead, and that gets
-- cached as "the deck" permanently (round-2 review finding 1).
--
-- Finding 8 (2026-08-05 whole-branch review): the first fix required the
-- scanned object to sit WITHIN 1.5 of the deck's own known x (17/-17) --
-- but players drag decks. A deck nudged to x=15 (2 units off home, nowhere
-- near either decoy) fell outside that window and every physical deck op
-- for that player silently no-opped with no beacon. That round replaced the
-- home-position test with a decoy-EXCLUSION band around 20/23 (or -20/-23)
-- instead -- which is what let the CRITICAL regression through: the relic
-- deck sits at x=-17 (player2's home x, not a decoy x for either player) on
-- player1's z-half (z=-7 < -5), so it matched player1's zone scan outright.
-- Excluding decoys is not the same claim as identifying the real deck.
--
-- The primary test is now POSITIVE identification: the closest Deck-typed
-- object to the player's own known home position (DECK_HOME_POSITIONS),
-- within a generous radius (see DECK_HOME_RADIUS below). The decoy-exclusion
-- band is kept as a belt-and-braces second filter -- a decoy pile can sit
-- well within the home radius (discard is only 3 units from home in x) so
-- home-distance alone is not sufficient either.
local DECOY_X = {
    player1 = { 20, 23 }, -- discard, banish
    player2 = { -20, -23 },
}
local DECOY_X_EXCLUSION = 1.0

-- Known home position (x/z only -- y varies with stack height) for each
-- player's draw deck. Mirrors setup.lua's ASSET_POSITIONS.{Red,Blue}.deck;
-- duplicated here module-locally the same way DISCARD_POSITIONS/
-- BANISH_POSITIONS already are, since setup.lua's table is `local`.
local DECK_HOME_POSITIONS = {
    player1 = { x = 17, z = -13 },
    player2 = { x = -17, z = 13 },
}
-- Generous enough that a deck nudged a few units off home still resolves
-- (finding 8's concern: x=15 is 2 units off home and must still match), tight
-- enough to reject the relic deck (~34.5 units off in Euclidean distance --
-- (-17,-7) vs player1's home (17,-13)) and the spare relic deck at x=-150
-- (well over 100 units off for either player).
local DECK_HOME_RADIUS = 8
-- S40: the radius for a LONE CARD at the deck home -- the bare Card a one-card
-- Deck collapses into. Measured at 0.00 from the home; the seat's own legacy
-- card is parked 4.00 away (ASSET_POSITIONS.*.legacy) and must never be the
-- candidate, so this is deliberately much tighter than DECK_HOME_RADIUS.
local LONE_CARD_HOME_RADIUS = 1.5
-- S41: and the HEIGHT band for that same Card, which the radius alone cannot
-- supply. A take stages its card at the deck's own x/z, deck_y + 3, so between
-- `takeObject` and whatever moves it the staged card is 0.00 from the home too
-- -- CLOSER than a lone card nudged a hair off centre, so "nearest wins" picks
-- the wrong one. Live-measured 2026-09-14: staged spawns at 3.98 and a resting
-- card sits at 0.95-1.00, so 2.0 is the line between them. It only separates the
-- two while the staged card is still in the air (it falls to ~1.00 by frame 30);
-- Bridge._in_flight_take_guids is the durable half of the same guard.
local LONE_CARD_MAX_Y = 2.0

-- No object at or past this |z| is a draw deck, whatever else the scan below
-- thinks of it. Both deck homes sit at |z| = 13 (DECK_HOME_POSITIONS) and both
-- deployed-card rows at |z| = 19.5 (Bridge.DEPLOYED_CARD_POSITIONS), so 18
-- separates them with 5 inches of margin on the deck side and 1.5 on the row
-- side.
--
-- It is needed because the row moved. Two cards dropped on one slot merge into
-- a Deck-typed object, and player1's slot 11 -- (13.5, -19.5) -- is
-- sqrt(3.5^2 + 6.5^2) = 7.38 from that seat's home (17, -13), inside
-- DECK_HOME_RADIUS, and 6.5 from the nearest DECOY_X band (20) so the
-- exclusion does not catch it either. player2 mirrors exactly. Under the old
-- geometry the only in-radius slots were at x = 20 and 22.5, both sitting in a
-- decoy band, so this exposure is NEW -- a merged pile in the row would have
-- been cached as "the deck" for the rest of the session.
local DECK_SCAN_Z_LIMIT = 18

-- =========================================================
-- Bid zone constants (module-local)
-- =========================================================

-- Bid acceptance is a single zone covering the whole battlefield, not a
-- per-player rectangle. Only one player bids at a time, so ownership is
-- resolved via State.pending_decision.player_key; both _bid_zone_guids entries
-- point at the same spawned GUID so the existing per-player API keeps working.
local BID_ZONE_POSITION = { 0, 1.5, 0 }
local BID_ZONE_SCALE = { 15, 4, 15 } -- matches the 15x15 battlefield tile
-- Per-player banish slot. One column further out than the discard, visually
-- separated from the discard pile. Bid-cycle banish (Bridge.banish_bid_card)
-- and unit-on-death banish (Bridge.move_card_to_banish, e.g. Reaper's Edge)
-- both stack here — banish is one zone in the rules.
local BANISH_POSITIONS = { player1 = { 23, 1.05, -13 }, player2 = { -23, 1.05, 13 } }

-- Per-player seeker zone slot. Coordinates mirror setup.lua
-- ASSET_POSITIONS.{Red,Blue}.seeker, where the seeker card is parked at
-- setup. When a seeker is deployed the card moves to the drop position
-- (drag-to-stage); on non-banish defeat it returns here so the player can
-- redeploy it. Single home slot — no length-based stacking (a player has
-- exactly one seeker, alive or away).
local SEEKER_ZONE_POSITIONS = {
    player1 = { 20, 0.96, -9 },
    player2 = { -20, 0.96, 9 },
}
-- Setup orientation: Red rotates 180° (faces north), Blue 0° (faces south).
local SEEKER_ZONE_ROTATIONS = {
    player1 = { 0, 180, 0 },
    player2 = { 0, 0, 0 },
}
-- Hand-zone landing rotation. The card lands face-up (z=0) but the y-axis
-- yaw must match the owner's seat so text reads right-side-up in the hand
-- bar (Red at south → y=180; Blue at north → y=0 — same convention as
-- SEEKER_ZONE_ROTATIONS). With y=0 for both, Red's hand cards appear with
-- text upside-down.
local HAND_ZONE_ROTATIONS = {
    player1 = { 0, 180, 0 },
    player2 = { 0, 0, 0 },
}
local BID_ZONE_OUTLINE_Y = 1.15
local BID_ZONE_OUTLINE_COLOR = { 1, 0.84, 0 } -- gold
local BID_ZONE_OUTLINE_THICKNESS = 0.2

-- Deployment zone outline: quarter-circle arc from the player's corner,
-- clipped to the battlefield tile. One per player, colored to match their seat.
-- Alpha 0.5 keeps the outlines visible all game without dominating the view.
-- Public so specs can tell an owned arc apart from a keep-out arc without
-- re-declaring the literals they are supposed to be checking.
local DEPLOY_ZONE_OUTLINE_Y = 1.10
local DEPLOY_ZONE_OUTLINE_THICKNESS = 0.15
Bridge.DEPLOY_ZONE_COLORS = {
    player1 = { 1, 0.4, 0.4, 0.5 }, -- Red
    player2 = { 0.4, 0.6, 1, 0.5 }, -- Blue
}
local DEPLOY_ZONE_ARC_STEPS = 24

-- Concealing-terrain deploy affordance (S28-D). VIOLET on purpose: it must not
-- read as either seat's arc (red / blue) nor as a reinforcement ring (green),
-- because it is neither -- it is ground a specific staged unit may use, drawn
-- only while that unit is staged. Public for the same reason
-- DEPLOY_ZONE_COLORS is: specs have to tell the layers apart without
-- re-declaring the literals they are supposed to be checking. Fields on Bridge
-- rather than file-locals because the concatenated build shares ONE chunk with
-- every other module (366 top-level locals across lua/ today).
Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR = { 0.65, 0.3, 1, 0.7 }
-- The forbidden islands INSIDE that ring: the piece's own tall/short regions.
-- Same red placement.lua's KEEP-OUT layer uses (placement.lua:413), because it
-- means the same thing to the player and this is the second place they meet it.
Bridge.AMBUSH_DEPLOY_BLOCKED_COLOR = { 1, 0.35, 0.35, 0.7 }
Bridge.AMBUSH_DEPLOY_OUTLINE_THICKNESS = 0.12
-- 🔴 ABOVE THE TERRAIN, not on the mat. The ambush rings describe ground that
-- is ON TOP OF a terrain prefab, so they cannot share DEPLOY_ZONE_OUTLINE_Y
-- (1.10) with the deployment-zone arcs, which are drawn on the bare mat.
--
-- MEASURED IN THE LIVE VM, 2026-08-15, on a real Deathshroud Mire placed
-- through the real drop path: the piece's top surface sits at y = 1.150
-- (centre 1.100 + size.y/2 = 0.050). At 1.10 the violet ring was drawn 0.05"
-- INSIDE the prefab and was completely invisible -- the affordance the whole
-- feature exists to provide could not be seen on the one piece it describes.
-- Only the red rings showed, and only because their bounding-box fallback
-- spills past the piece onto the mat.
--
-- 1.6 is the height placement.lua already uses for its terrain keep-out lines
-- (KEEPOUT_Y), i.e. the value this codebase has already settled on for "a line
-- that must clear a terrain prefab". Sharing the number keeps the two overlays
-- reading as one system.
Bridge.AMBUSH_DEPLOY_OUTLINE_Y = 1.6

-- Placement keep-out corners (S25 Stage B / D1). Once terrain + husk placement
-- runs BEFORE the setup bid, no deployment zone is assigned while the player
-- is dropping pieces -- yet Placement.validate_terrain_placement and the husk
-- check both reject overlap with all FOUR Config.DEPLOYMENT_CORNERS.
--
-- This file no longer has a colour for that: the corners are drawn by
-- placement.lua as a hatched wedge (grey boundary arc + red stripes), and
-- Bridge only owns the on/off flag below plus the composition in
-- _render_overlays. The amber arc that used to live here is retired -- an
-- outline in ANY colour reads as somebody's territory, which is the opposite
-- of what a keep-out has to say.

-- =========================================================
-- Physical object references
-- =========================================================

--- Player key → physical TTS Deck object.
--- Set by Setup.populate_decks_from_table() after scanning.
---@type table<string, userdata>
Bridge._deck_objects = {}

--- Player key → cached deck GUID (string). Used by _resolve_deck to recover
--- when the cached userdata becomes a stale reference (TTS may destroy and
--- recreate Deck GameObjects behind the scenes — physics settle, deck
--- consolidation after putObject, deck collapsing into a single Card after
--- takeObject, etc). Storing the GUID lets us re-resolve a fresh wrapper.
---@type table<string, string|nil>
Bridge._deck_guids = { player1 = nil, player2 = nil }

---Row GUIDs of deck takes that have been issued and have not yet finished.
---
---🔴 WHAT THIS STOPS. `takeObject` stages its card at the deck's OWN x/z, so
---from the moment the call returns until something moves it, the card sits 0.00
---from the deck home -- exactly where the lone-Card scan looks. A second take
---chained off the first take's callback (Choice of Brutality's second take, a
---legacy passive re-checking `deck[1]`) would therefore "find" the card the
---first take just dealt and deal it a second time, and the engine would record
---two cards where the box gave one.
---
---The y-band (LONE_CARD_MAX_Y) catches that only inside the chain's own frame:
---live-measured 2026-09-14, a staged card spawns at 3.98 and falls under
---physics to ~1.00 by frame 30, which is the lone card's own resting height.
---This table is the durable half. The row GUID is the right key because the
---lone Card a collapsing Deck leaves behind KEEPS its ContainedObjects row GUID
---(measured the same day) -- the "new GUID" of S40 is new relative to the
---DECK's GUID only.
---@type table<string, boolean>
Bridge._in_flight_take_guids = {}

--- Player key → hand zone GUID (static, from Config).
---@type table<string, string>
Bridge._hand_zone_guids = {
    player1 = Config.GUIDS.red_hand_zone,
    player2 = Config.GUIDS.blue_hand_zone,
}

--- Player key → bid zone GUID (set at runtime by spawn_bid_zones).
---@type table<string, string|nil>
Bridge._bid_zone_guids = { player1 = nil, player2 = nil }

--- Player key → physical card object placed in bid zone (temporary, cleared after resolution).
---@type table<string, userdata|nil>
Bridge._bid_card_objects = { player1 = nil, player2 = nil }

--- Player key → whether that zone's outline is currently rendered.
---@type table<string, boolean>
Bridge._bid_zone_highlighted = { player1 = false, player2 = false }

--- Whether the deployment-zone outlines are currently drawn. Managed by
--- Bridge.show_deployment_zones() and cleared when leaving deploy phase.
Bridge._deployment_zones_visible = false

--- Whether the four all-corner placement keep-out arcs are currently drawn.
--- Managed by Bridge.show_placement_keepout_zones(); on for the duration of
--- terrain + husk placement, off once the setup bid assigns real zones.
Bridge._placement_keepout_zones_visible = false

--- Currently displayed movement-range overlay: { unit_id = string } or nil.
--- Set by Bridge.show_movement_range and cleared by hide_movement_range.
Bridge._movement_range = nil

--- Physical card GUID → player_key. Populated when a card is drawn from a
--- player's deck so we can resolve ownership on drop even when both players
--- chose the same seeker (duplicate card names across hands).
---@type table<string, string>
Bridge._card_owners = {}

-- =========================================================
-- Deck object management
-- =========================================================

---Store a physical deck reference for a player. Also caches the GUID so the
---deck can be re-resolved if the userdata wrapper goes stale.
---@param player_key string "player1" or "player2"
---@param obj userdata TTS Deck object
function Bridge.set_deck_object(player_key, obj)
    Bridge._deck_objects[player_key] = obj
    if obj then
        local ok, guid = pcall(function()
            return obj.getGUID()
        end)
        if ok and type(guid) == "string" and guid ~= "" then
            Bridge._deck_guids[player_key] = guid
        end
    else
        Bridge._deck_guids[player_key] = nil
    end
end

---Get the stored physical deck object for a player (or nil).
---@param player_key string
---@return userdata|nil
function Bridge.get_deck_object(player_key)
    return Bridge._deck_objects[player_key]
end

---Last-resort scan of getAllObjects for a Deck in the player's zone.
---Positively identifies the DRAW deck: of every `type=="Deck"` object in the
---scan, picks the one CLOSEST to the player's known home position
---(DECK_HOME_POSITIONS), within DECK_HOME_RADIUS. This is deliberately not
---z-sign / decoy-exclusion alone (round-2 review finding 1's original fix,
---then finding 8's revision) -- the relic deck sits at x=-17 on player1's
---z-half (z=-7 < -5), nowhere near either decoy x, so a decoy-exclusion-only
---test lets it through and its GUID gets cached as "the deck" permanently
---(CRITICAL regression, 2026-08-05 whole-branch review finding 1). Positive
---distance-to-home rejects it (~34.5 units off) while still resolving a deck
---the player has nudged a few units off home (finding 8).
---The decoy-exclusion band (DECOY_X) is kept as a second filter: the discard
---pile is only 3 units off home in x, well inside DECK_HOME_RADIUS, so
---home-distance alone would still mistake it for the deck.
---Re-ruling wave (2026-08-04), R2: `obj.type` is read on every object
---getAllObjects() enumerates -- including ones TTS has already
---destroyed/recreated elsewhere in the same frame (deck consolidation, a
---respawn triggered by another Bridge call earlier in this same chain).
---Touching ANY field on a stale wrapper, even a plain (non-method) read
---like `.type`, can raise a CLR NullReferenceException
---(feedback_tts_stale_userdata); this was the one unguarded access in the
---whole resolve path (every other property read here already goes through
---pcall). Wrapping it means a single stale entry in the scan can no longer
---abort the whole resolve -- it's just skipped, and the loop keeps looking
---for the real deck.
---S40: `want_type` lets ONE caller ask for the lone `Card` a one-card Deck
---collapses into (live-measured 2026-09-14: new GUID, sits at distance 0.00
---from the home, and the old deck GUID is dead). The Card scan uses its own,
---much tighter radius (LONE_CARD_HOME_RADIUS) -- the seat's legacy card is
---parked 4.00 from the deck home and must never be the candidate. Every other
---caller keeps the Deck-only default, because every other caller wants
---ContainedObjects.
---Is this Card candidate, already known to be at the deck home, usable AS the
---deck? All three rejections are the same question asked three ways -- "is TTS
---or another take still doing something with this card?" -- and all three live
---here so `_try_zone_scan`'s nearest-wins choice never sees a bad candidate at
---all. Filtering after the scan would let a staged card beat the real lone card
---and then leave nothing to fall back to.
---
--- * **height** -- a take stages at the deck's own x/z, deck_y + 3, so between
---   `takeObject` and whatever moves it a staged card is 0.00 from the home too,
---   CLOSER than a lone card nudged a hair off centre;
--- * **in flight** -- the durable half of the same guard, for the frames after
---   the staged card has fallen back to resting height;
--- * 🔴 **still gliding** -- the LIVE DEFECT of 2026-09-14 (E.4). `Bridge.draw_card`
---   takes with `position = <hand zone>` and TTS's default smooth, so TTS spawns
---   the card AT THE DECK at resting height and flies it to the hand: for ~30
---   frames every drawn card is a candidate at distance 0.00, inside the y-band,
---   and unmarked (draw_card writes no in-flight guid). Measured: a drawn card
---   won the scan and a tutor reported "not found in deck" on a deck that was
---   lying right there. `isSmoothMoving()` is TRUE from the frame of the take
---   until the card lands and FALSE for the resting lone card.
---
---🔴 The smooth test is pcall'd and ABSENCE IS NOT REJECTION: an object without
---the method (every older mock, anything TTS hands back without it) must stay
---eligible, or the collapse arms go back out of reach.
---@param obj userdata
---@param pos table the position already read from `obj`
---@return boolean usable
local function _lone_card_is_usable(obj, pos)
    local y = pos.y or pos[2] or 0
    if y > LONE_CARD_MAX_Y then
        return false
    end
    local in_flight = Bridge._in_flight_take_guids
    if type(in_flight) == "table" and next(in_flight) ~= nil then
        local ok_g, g = pcall(function()
            return obj.getGUID()
        end)
        if ok_g and g and in_flight[g] then
            return false
        end
    end
    local ok_moving, moving = pcall(function()
        return obj.isSmoothMoving()
    end)
    if ok_moving and moving == true then
        return false
    end
    return true
end

---@param player_key string
---@param want_type? string "Deck" (default) or "Card"
---@return userdata|nil found
---@return integer card_candidates how many `Card` candidates were INSIDE the
---  radius before `_lone_card_is_usable` filtered them. Always 0 for a Deck
---  scan. `take_deck_card_to_*` needs it to tell "there is no card at the home
---  at all" (headless) from "there were cards and none of them was usable"
---  (a real divergence) -- see Bridge.LONE_CARD_UNUSABLE_REASON.
local function _try_zone_scan(player_key, want_type)
    local accept_type = want_type or "Deck"
    local ok, all = pcall(function()
        return getAllObjects()
    end)
    if not ok or type(all) ~= "table" then
        return nil, 0
    end
    local home = DECK_HOME_POSITIONS[player_key]
    if not home then
        return nil, 0
    end
    local decoy_xs = DECOY_X[player_key]
    local best_obj, best_dist = nil, nil
    local card_candidates = 0
    for _, obj in ipairs(all) do
        if obj then
            local ok_type, obj_type = pcall(function()
                return obj.type
            end)
            if ok_type and obj_type == accept_type then
                local ok_pos, pos = pcall(function()
                    return obj.getPosition()
                end)
                if ok_pos and pos then
                    local x = pos.x or pos[1] or 0
                    local z = pos.z or pos[3] or 0
                    local x_ok = true
                    if decoy_xs then
                        for _, decoy_x in ipairs(decoy_xs) do
                            if math.abs(x - decoy_x) <= DECOY_X_EXCLUSION then
                                x_ok = false
                                break
                            end
                        end
                    end
                    -- Third filter, alongside home-distance and the decoy
                    -- band: a merged pile sitting in a deployed-card row is
                    -- not a draw deck. Deck homes are at |z| = 13, the rows at
                    -- |z| = 19.5; DECK_SCAN_Z_LIMIT = 18 is the line between.
                    if math.abs(z) >= DECK_SCAN_Z_LIMIT then
                        x_ok = false
                    end
                    -- Fourth filter, Deck candidates only (S51 / CA-58 fix
                    -- round): the Deck Importer's "Side Deck" rests at
                    -- (+-17, 0.77, +-17) -- 4.0 from the deck home, |z| = 17,
                    -- clear of both decoy bands -- so every positional filter
                    -- above passes it. Once the main deck's cached GUID stops
                    -- resolving it was adopted AND CACHED as the seat's draw
                    -- deck. Skipped by exact name, the same test
                    -- Setup.populate_decks_from_table uses; a getName fault
                    -- leaves the candidate eligible.
                    if x_ok and accept_type == "Deck" then
                        local ok_name, obj_name = pcall(function()
                            return obj.getName()
                        end)
                        if ok_name and obj_name == "Side Deck" then
                            x_ok = false
                        end
                    end
                    if x_ok then
                        local dist = math.sqrt((x - home.x) ^ 2 + (z - home.z) ^ 2)
                        local radius = (accept_type == "Card") and LONE_CARD_HOME_RADIUS or DECK_HOME_RADIUS
                        if dist <= radius then
                            -- S41, Card candidates only. Deck candidates are
                            -- untouched: a Deck is never staged in the air, never
                            -- marked in flight and never smooth-moving out of a
                            -- take. The COUNT is taken before the filters, so a
                            -- caller can tell an empty home from a home full of
                            -- unusable candidates.
                            local usable = true
                            if accept_type == "Card" then
                                card_candidates = card_candidates + 1
                                usable = _lone_card_is_usable(obj, pos)
                            end
                            if usable and (not best_dist or dist < best_dist) then
                                best_obj = obj
                                best_dist = dist
                            end
                        end
                    end
                end
            end
        end
    end
    return best_obj, card_candidates
end

---Resolve the physical deck object for a player. Never touches stored userdata
---directly (TTS can destroy & recreate Deck GameObjects, leaving wrappers stale;
---accessing any property on a stale wrapper throws a CLR NullReferenceException
---that bypasses Lua pcall). Always get a fresh wrapper via GUID or zone scan.
---@param player_key string "player1" or "player2"
---@return userdata|nil
function Bridge._resolve_deck(player_key)
    -- 1. GUID-based lookup — returns fresh userdata (or nil) from TTS.
    local guid = Bridge._deck_guids[player_key]
    if guid then
        local ok_g, obj = pcall(function()
            return getObjectFromGUID(guid)
        end)
        if ok_g and obj then
            Bridge._deck_objects[player_key] = obj
            return obj
        end
    end

    -- 2. Zone scan fallback — iterate all objects, find a Deck in player's zone.
    local by_scan = _try_zone_scan(player_key)
    if by_scan then
        local ok_s, s_guid = pcall(function()
            return by_scan.getGUID()
        end)
        if ok_s and type(s_guid) == "string" and s_guid ~= "" then
            Bridge._deck_guids[player_key] = s_guid
        end
        Bridge._deck_objects[player_key] = by_scan
        return by_scan
    end

    return nil
end

-- =========================================================
-- Card-name helpers. Hoisted above the draw in S40: `Bridge.draw_card` now
-- takes BY NAME and needs both, and a `local function` is only visible to
-- code below it.
-- =========================================================

---Resolve a physical card object to a CARD_DB name. Tries getData().CardID
---first (via CARD_ID_MAP), falls back to getName / getNickname, and
---finally returns nil when the card isn't recognized. Used by hand
---resync and could be reused by detect_zone_card in principle.
---@param card_obj userdata
---@return string|nil card_name
local function _resolve_card_obj_name(card_obj)
    if not card_obj then
        return nil
    end
    local ok_data, data = pcall(function()
        return card_obj.getData()
    end)
    if ok_data and type(data) == "table" and data.CardID then
        local mapped = Config.map_card_id(data.CardID, data.CustomDeck)
        if type(mapped) == "string" and mapped ~= "" then
            return mapped
        end
    end
    local function safe_call(method_name)
        local ok, result = pcall(function()
            return card_obj[method_name]()
        end)
        if ok and type(result) == "string" and result ~= "" then
            return result
        end
        return nil
    end
    return safe_call("getName") or safe_call("getNickname")
end

---The engine's name for one row of a deck's ContainedObjects.
---
---Factored out of the resync in S38 so that the resync and the GUARD that
---decides whether a resync is safe (Phases.shuffle_deck_if_synced) derive names
---the same way BY CONSTRUCTION. Two independent copies of this mapping would
---let the guard compare a name the resync would never mint -- the guard would
---then read "the decks disagree" forever, or worse, "they agree" when they do
---not. There is no test that can see that drift; sharing the function removes
---the possibility instead.
---@param card_info table one ContainedObjects row
---@return string
local function _deck_row_name(card_info)
    local name = ""
    if card_info.CardID then
        name = Config.map_card_id(card_info.CardID, card_info.CustomDeck) or ""
    end
    if name == "" and type(card_info.Nickname) == "string" then
        name = card_info.Nickname
    end
    return name
end

---Lock `obj` `frames` frames from now -- unless it has been destroyed by then.
---
---🔴 S46 fix round 1, F8. Every "re-lock after the move settles" tail in this
---file used to close over the HANDLE and call `setLock(true)` on it 60 frames
---later. Before S46 that was harmless: nothing destroyed a game's cards. Now
---`Setup.teardown_previous_game` does, and a PLAY AGAIN -> Yes inside those 60
---frames leaves the tail holding a dead handle. MEASURED 2026-09-26: on a
---destroyed object `isDestroyed()` and `getGUID()` are safe, but a method call
---from a LATER frame throws a CLR NullReferenceException that BYPASSES pcall
---(m1), while `isDestroyed()` answers `true` safely on that same dead handle
---(m1), and does so at once for a destroyed object (m3) AND for one put into a
---bag (m4). So the deferred body asks the handle `isDestroyed()` -- the one
---read m1 proves safe -- and touches nothing else when it says yes.
---
---WHY `isDestroyed()` AND NOT "re-resolve by GUID" (the fix brief's recipe):
---the two agree in TTS (m3: a destroyed object stops resolving the same frame),
---but a freshly TAKEN card is not guaranteed resolvable by GUID for a while
---(see `Bridge._place_card_obj_in_hand`), and the specs' fake worlds do not
---register every taken card -- a GUID gate skipped the re-lock on a live card
---(bridge_spec "re-locks the docked card" went red). `isDestroyed()` asks the
---object itself. A handle without it (an old spec fake) keeps the old path.
---@param obj userdata|nil
---@param frames integer
function Bridge._lock_after_frames(obj, frames)
    if not obj or not (Wait and Wait.frames) then
        return
    end
    Wait.frames(function()
        if Bridge._handle_is_destroyed(obj) then
            return
        end
        pcall(function()
            obj.setLock(true)
        end)
    end, frames)
end

---True only when the handle itself says its object is gone. `isDestroyed()` is
---the one method measured safe on a dead handle (m1); anything that cannot
---answer it (a spec fake without the method) reads as NOT destroyed.
---@param obj userdata|nil
---@return boolean
function Bridge._handle_is_destroyed(obj)
    if not obj then
        return true
    end
    local ok, dead = pcall(function()
        return obj.isDestroyed()
    end)
    return ok and dead == true
end

-- =========================================================
-- Bridge operations
-- =========================================================

---Is this Deck-typed object the DYING wrapper a collapse leaves behind?
---
---Live-measured 2026-09-14 (E.0c): for the rest of the frame in which a take
---empties the box, `Bridge._resolve_deck` still answers an object that types as
---"Deck", reports `getQuantity() == 0` and hands back an EMPTY but readable
---`ContainedObjects`. The card it used to hold is already a loose Card at the
---home. Nothing may take from it, and nothing may put into it.
---
---🔴 THE `getQuantity` FALLBACK IS NOT BELT-AND-BRACES. `getData` on a stale TTS
---wrapper is exactly the property read that raises the CLR NullReferenceException
---this file is written against, so "unreadable" is a state the dying wrapper
---really reaches -- and a row-count test alone would then answer "not collapsed"
---for the one object that must never be taken from.
---@param deck_obj userdata
---@return boolean collapsed
local function _deck_object_is_collapsed(deck_obj)
    local ok_data, data = pcall(function()
        return deck_obj.getData()
    end)
    if ok_data and type(data) == "table" and type(data.ContainedObjects) == "table" then
        return #data.ContainedObjects == 0
    end
    local ok_qty, qty = pcall(function()
        return deck_obj.getQuantity()
    end)
    return ok_qty and type(qty) == "number" and qty <= 0
end

---Draw one card for a player: logical state + physical TTS object move.
---
---This is THE mirrored draw, and since S40 every "draw a card" effect -- eight
---call sites across two modules, seven printed effect arms -- reaches it
---through `Phases.draw_card` (CA-46). The S40 review round then measured
---that the ORIGINAL coupling -- pop the engine's `deck[1]`, take the box's
---`top = true` -- is wrong in exactly the window that change made reachable:
---`EffectRegistry.equip_attachment` fires `on_item_equipped` from INSIDE
---Barter (after `_remove_from_deck`, before `mirror_deck_equip`) and Call to
---Arms (after its reveal loop popped N cards, before they are put back), so a
---Hammerhaft's Heritage draw there runs while the engine's list is
---deliberately AHEAD of the box, and a top-take deals a different card than
---the engine records.
---
---⚠️ S43 / CA-50 narrowed WHEN that window is entered, and did not close it.
---The Hammerhaft draw is now a PROMPT (`hammerhafts_heritage_draw`), so in real
---play the seat answers it after the resolver has returned and the box is back
---in step -- the mid-resolver draw survives only under
---`State._decision_auto_resolver`, i.e. in specs and in the in-TTS harness,
---which answer inline from inside `equip_attachment`. The by-name take below
---stays load-bearing for exactly that path, and for any future effect that
---draws without asking. So:
---
--- * **The take is BY NAME.** The engine pops its `deck[1]`, then the box is
---   asked for the first row whose name matches, by GUID. Order can disagree
---   inside a resolver's window and the multiset still stays right, which is
---   the property the guarded terminal (`Phases.shuffle_deck_if_synced`)
---   actually checks; the shuffle-and-resync it runs restores the order.
---   Same-name copies are interchangeable, so the first match is fine. Only
---   when no row matches does it fall back to the old top-take, with a
---   beacon that says WHICH of the two reasons: the list was readable and
---   holds no such card (a divergence someone else already made), or the
---   list could not be read at all. Either way the player sees a card
---   arrive and the count guard stays honest. A take that DECLINES (nil
---   return, no throw) is beaconed too -- the engine's hand already has the
---   card by then.
---   Live-measured 2026-09-14: `getData().ContainedObjects` is NOT stale in
---   the same frame as a `takeObject` -- the taken row is already gone -- so a
---   name scan after another take in the same frame sees the truth.
--- * **An empty engine deck takes nothing.** The logical half reports whether
---   it drew; when it did not, no physical card is dealt either -- a card in
---   the hand zone that the engine never recorded is CA-46 with the sign
---   flipped.
--- * **A deck drawn to its LAST card is still mirrored.** TTS collapses a
---   one-card Deck into a bare Card with a NEW GUID (live-measured 2026-09-14:
---   the old deck GUID is dead, `_resolve_deck` returns nil, and a `Card` sits
---   at distance 0.00 from the deck home). `_resolve_deck`'s zone scan is
---   Deck-only on purpose -- every other caller wants ContainedObjects -- so
---   this function alone asks the scan for a `Card` at the home when the deck
---   resolves to nil, checks its name against what the engine drew, and moves
---   it with `Bridge.move_card_to_hand` (same shape as
---   `Bridge.take_deck_card_to_hand`'s degenerate arm, which is unreachable
---   today for the same reason -- registered, not fixed here).
--- * **Never throws.** `Phases.draw_card` is on the G1 path (Trial of Stone
---   draws inside a Persist decision callback, Death's Call inside a
---   continuations drain), so the resolve, the hand-zone lookup, the scan and
---   the take are all pcall-wrapped; a failure is a chat beacon.
---@param player_key string "player1" or "player2"
---@return string|nil drawn the card name the engine moved to the hand, nil
---  when the engine deck was empty (nothing moved on either side)
function Bridge.draw_card(player_key)
    -- 1. Logical draw (updates State.players.*.hand / .deck)
    local drawn = Phases._draw_card(player_key)
    if not drawn then
        return nil
    end

    local function beacon(msg)
        if printToAll then
            printToAll("[Bridge] " .. msg, { 1, 0.5, 0.5 })
        end
    end

    ---The deck box is gone (nil) or dying (zero rows): move the bare Card the
    ---collapse left at the home instead.
    ---@return string drawn
    local function draw_the_lone_card()
        local ok_scan, lone = pcall(_try_zone_scan, player_key, "Card")
        if ok_scan and lone then
            local lone_name = _resolve_card_obj_name(lone)
            if lone_name ~= drawn then
                beacon(
                    "the last card at "
                        .. player_key
                        .. "'s deck home is '"
                        .. tostring(lone_name)
                        .. "', not the '"
                        .. drawn
                        .. "' the engine drew -- left where it is"
                )
                return drawn
            end
            local ok_guid, lone_guid = pcall(function()
                return lone.getGUID()
            end)
            local moved = false
            if ok_guid and type(lone_guid) == "string" and lone_guid ~= "" then
                local ok_move, res = pcall(Bridge.move_card_to_hand, player_key, lone_guid)
                moved = ok_move and res == true
            end
            if not moved then
                beacon("could not move the last deck card to hand for " .. player_key)
            end
        end
        return drawn
    end

    -- 2. Physical: the deck box, or the lone Card it collapsed into.
    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve then
        deck_obj = nil
    end
    if not deck_obj then
        return draw_the_lone_card()
    end

    -- 3. A real Deck: find the row the engine drew.
    local match_guid
    local ok_data, deck_data = pcall(function()
        return deck_obj.getData()
    end)
    local readable = ok_data and type(deck_data) == "table" and type(deck_data.ContainedObjects) == "table"
    -- 🔴 COLLAPSE SHAPE (ii), AND NOTHING MAY takeObject FROM IT. In the frame of
    -- the take that emptied the box, `_resolve_deck` still hands back the DYING
    -- wrapper: type "Deck", getQuantity() 0, ContainedObjects EMPTY but readable
    -- (E.0c, live-measured 2026-09-14). A takeObject on that object throws a CLR
    -- NullReferenceException that BYPASSES pcall and silently aborts the rest of
    -- this function -- and with `params.top = true` below there is not even a row
    -- match to stop it. `_take_deck_card` has carried this rule since S41; this
    -- function is the engine's highest-frequency taker and still had to learn it.
    --
    -- Asked through the SHARED predicate, not with a row count of its own: a
    -- dying wrapper whose `getData` itself faults is unreadable rather than
    -- empty, and a row-count test answers "not collapsed" for precisely the
    -- object that must never be taken from.
    if _deck_object_is_collapsed(deck_obj) then
        return draw_the_lone_card()
    end
    if readable then
        for _, info in ipairs(deck_data.ContainedObjects) do
            if type(info.GUID) == "string" and info.GUID ~= "" and _deck_row_name(info) == drawn then
                match_guid = info.GUID
                break
            end
        end
    end

    local hz_guid = Bridge._hand_zone_guids[player_key]
    local ok_hz, hand_zone = pcall(function()
        return hz_guid and getObjectFromGUID(hz_guid) or nil
    end)
    if not ok_hz then
        hand_zone = nil
    end
    local ok_take, err_take = pcall(function()
        local target_pos = hand_zone and hand_zone.getPosition() or deck_obj.getPosition()
        -- flip=true so cards leave the face-down deck face-up. With
        -- Hands=true on the hand zone, face-up cards render their face
        -- to the owner in the hand bar; face-down cards (HideWhenFaceDown
        -- is true on these faction cards) render as a generic back.
        local params = {
            position = target_pos,
            flip = true,
            callback_function = function(card)
                if not card then
                    return
                end
                local ok_guid, guid = pcall(function()
                    return card.getGUID()
                end)
                if ok_guid and type(guid) == "string" and guid ~= "" then
                    Bridge._card_owners[guid] = player_key
                end
            end,
        }
        if match_guid then
            params.guid = match_guid
        else
            params.top = true
        end
        return deck_obj.takeObject(params)
    end)
    if not ok_take then
        beacon("takeObject failed for " .. player_key .. ": " .. tostring(err_take))
    elseif not err_take then
        -- takeObject DECLINED without throwing (a nil return is that mode --
        -- the sibling take_deck_card_to_attachment_slot names it). The logical
        -- pop has already happened, so the engine's hand now holds a card the
        -- box kept: CA-46 one card at a time, and it has to be said.
        beacon(
            player_key
                .. "'s deck box refused the take of '"
                .. drawn
                .. "' -- the engine's hand has it, the box still does"
        )
    elseif not match_guid and not readable then
        beacon(player_key .. "'s deck box could not be read, so the draw fell back to its top card")
    elseif not match_guid then
        -- The list WAS readable and holds no such row: the two decks already
        -- disagreed by content before this draw.
        beacon(
            player_key
                .. "'s deck box holds no '"
                .. drawn
                .. "' for the engine's draw -- dealt its top card instead; the two decks already disagreed"
        )
    end
    return drawn
end

---Draw multiple cards for a player.
---@param player_key string
---@param count number
function Bridge.draw_cards(player_key, count)
    for _ = 1, count do
        -- S48 (CA-34): nil means ONLY an empty engine deck (Phases._draw_card's
        -- first branch, which has already declared the loss) -- a physical miss
        -- still returns the drawn name. Stop rather than declare it again.
        if not Bridge.draw_card(player_key) then
            break
        end
    end
end

---The Card objects in `player_key`'s hand zone, or nil when there is no zone
---to read (no GUID, no object, a faulting read). Never throws.
---@param player_key string
---@return table|nil cards
local function _hand_zone_card_objects(player_key)
    local hz_guid = Bridge._hand_zone_guids[player_key]
    if not hz_guid then
        return nil
    end
    local ok_hz, hand_zone = pcall(function()
        return getObjectFromGUID(hz_guid)
    end)
    if not ok_hz or not hand_zone then
        return nil
    end
    local ok_objs, objects_in_zone = pcall(function()
        return hand_zone.getObjects()
    end)
    if not ok_objs or type(objects_in_zone) ~= "table" then
        return nil
    end
    local cards = {}
    for _, obj in ipairs(objects_in_zone) do
        local ok_type, obj_type = pcall(function()
            return obj.type
        end)
        if ok_type and obj_type == "Card" then
            table.insert(cards, obj)
        end
    end
    return cards
end

---The Card objects in `player_key`'s hand zone that ARE cards of the engine's
---hand, matched by name as a multiset (two copies in the hand need two in the
---zone), or nil when there is no zone to read. Never throws.
---
---Counting Card objects was not enough: a stray card in the zone (one a short
---put-back left behind in an earlier mulligan round, or one moved there by
---hand) made up the count for a hand card still in flight, and the put-back
---then returned the stray and resynced the flying card out of the game. Names
---resolve as everywhere else a card object is read (`_resolve_card_obj_name`:
---CardID via CARD_ID_MAP, then getName / getNickname). A card whose name
---cannot be resolved is NOT matched: it can neither make a hand look landed
---nor be put into the deck box -- at worst the mulligan is refused and the
---hand kept, which loses nothing.
---@param player_key string
---@return table|nil matched
local function _hand_zone_hand_cards(player_key)
    local cards = _hand_zone_card_objects(player_key)
    if not cards then
        return nil
    end
    local player = State.players[player_key]
    local wanted = {}
    if player and type(player.hand) == "table" then
        for _, name in ipairs(player.hand) do
            wanted[name] = (wanted[name] or 0) + 1
        end
    end
    local matched = {}
    for _, obj in ipairs(cards) do
        local name = _resolve_card_obj_name(obj)
        if name and (wanted[name] or 0) > 0 then
            wanted[name] = wanted[name] - 1
            table.insert(matched, obj)
        end
    end
    return matched
end

---Has `player_key`'s dealt hand physically arrived in the hand zone?
---
---2026-12-08 (live, Clash vs Bot): `Bridge.draw_card` deals with `takeObject`
---to the hand zone's POSITION, so each card flies there over several frames and
---is not in `hand_zone.getObjects()` until it lands. A bot answers the mulligan
---prompt on its next tick, before the seven have landed; returning the hand
---then found no cards to put back, and the resync in `Bridge.shuffle_deck`
---deleted the seven from the engine's deck. `Bidding._mulligan_round` waits on
---this before it acts on either answer.
---
---True when there is nothing physical to wait for -- an empty engine hand, no
---deck box (headless, or the specs' bare worlds: `return_hand_to_deck` puts
---nothing back then either), or no readable hand zone -- or when every card
---of the engine's hand is in the zone, matched by name
---(`_hand_zone_hand_cards`; a stray card does not count). Never throws.
---@param player_key string
---@return boolean landed
function Bridge.hand_has_landed(player_key)
    local player = State.players[player_key]
    local want = player and type(player.hand) == "table" and #player.hand or 0
    if want == 0 then
        return true
    end
    local ok_deck, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_deck or not deck_obj then
        return true
    end
    local cards = _hand_zone_hand_cards(player_key)
    if not cards then
        return true
    end
    return #cards >= want
end

---Return all hand cards to the deck (logical + physical).
---
---🔴 2026-12-08: REFUSES, mutating nothing, when the hand zone does not hold
---every card of the engine's hand, matched by name (cards still in flight from
---the deal -- see `Bridge.hand_has_landed`; a stray card in the zone does not
---stand in for one, and is never put back). Moving the logical hand into the logical deck
---while some of its cards cannot be put back physically is the same silent
---divergence as the locked deck below, and it ends the same way: the caller's
---`Bridge.shuffle_deck` rebuilds the engine's deck from the box and the
---missing cards are deleted from the game. The caller waits for the hand to
---land first; this refusal is the defence behind that wait.
---
---Lock guard (live-discovered 2026-08-05, the same silent-failure class as
---Bridge.move_deck_top_to_bottom and Bridge._reinsert_taken_card_into_deck):
---a LOCKED TTS deck makes `putObject` a SILENT no-op -- it neither throws nor
---returns false, it just inserts nothing -- so the per-card `pcall` below
---cannot see it, and no busted mock reproduces it unless the mock models the
---quirk explicitly.
---
---That matters more here than anywhere else, because the sole caller
---(Bidding._mulligan_round) follows this with Bridge.shuffle_deck, whose
---_resync_logical_deck_from_physical REPLACES State.players[pk].deck with the
---physical deck's ContainedObjects. Silently unreturned cards would therefore
---be erased from logical state as well: the deck shrinks by up to
---Config.STARTING_HAND_SIZE, the physical cards stay orphaned in the hand bar
---while the logical hand is empty, later draws deal cards the engine does not
---expect, and Phases._draw_card's empty-deck loss check fires early.
---
---This site is a HYBRID of the two corrected siblings and takes the safe half
---of each:
--- * Like Bridge._reinsert_taken_card_into_deck, the cards are already outside
---   the deck, so the fix is unlock -> putObject -> restore the PRIOR lock
---   state (never unconditionally `true`). That is safe because putObject is
---   scripted and synchronous -- unlike move_deck_top_to_bottom's physics
---   merge, which is why that one may never unlock-and-retry.
--- * Unlike that sibling, refusing here strands nothing: the cards' resting
---   place is the player's own hand, which is exactly where logical state
---   still says they are -- as long as the logical half has not run yet. So
---   the whole lock dance is hoisted ABOVE the logical hand -> deck move
---   (move_deck_top_to_bottom's "refuse before anything becomes inconsistent"
---   half) and the function refuses outright, having mutated nothing, when the
---   lock cannot be cleared. The caller then keeps the existing hand rather
---   than baking in a divergence.
---
---`getLock`/`setLock` are read through pcall: an object without them (older
---mock decks, a stale reference) reads as unlocked and behaves exactly as it
---did before this guard existed.
---@param player_key string
---@return boolean ok False when a locked physical deck could not be unlocked,
---  or when the hand zone lacks some of the hand's cards. Nothing was mutated
---  in either case -- logical or physical.
---@return string|nil reason Human-readable cause of a `false` result; nil on success.
---@return integer|nil put_back How many cards went back into the deck box; nil
---  when there was no box or no readable hand zone (nothing physical to do).
function Bridge.return_hand_to_deck(player_key)
    local player = State.players[player_key]

    -- 1. Resolve the deck and clear any lock FIRST, so a refusal happens
    -- before engine and table state can disagree. Resolved once and reused:
    -- putObject is synchronous and spawns nothing, so the deck object cannot
    -- change under the loop below.
    local deck_obj = Bridge._resolve_deck(player_key)
    local zone_cards = nil
    if deck_obj then
        -- 1a. Every card of the hand must be in the zone to go back (cards
        -- still in flight from the deal are not), matched by name so a stray
        -- cannot stand in for one. Checked before the lock dance, so a
        -- refusal leaves the lock alone too.
        zone_cards = _hand_zone_hand_cards(player_key)
        if zone_cards and #zone_cards < #player.hand then
            return false,
                "only "
                    .. #zone_cards
                    .. " of the "
                    .. #player.hand
                    .. " cards of the hand are in the hand zone (the rest have not landed)"
        end
    end
    local was_locked = false
    if deck_obj then
        local ok_lock, locked = pcall(function()
            return deck_obj.getLock()
        end)
        was_locked = ok_lock and locked == true
        if was_locked then
            local ok_unlock = pcall(function()
                deck_obj.setLock(false)
            end)
            local ok_recheck, still_locked = pcall(function()
                return deck_obj.getLock()
            end)
            if not ok_unlock or (ok_recheck and still_locked == true) then
                -- Still locked: every putObject would be swallowed silently.
                -- Refuse with the hand untouched on both sides.
                return false, "deck is locked and could not be unlocked"
            end
        end
    end

    ---Restore the lock we cleared. Must run on every exit past this point.
    local function restore_lock()
        if was_locked and deck_obj then
            pcall(function()
                deck_obj.setLock(true)
            end)
        end
    end

    -- 2. Logical: move hand → deck (reverse iterate for safe removal).
    for i = #player.hand, 1, -1 do
        table.insert(player.deck, player.hand[i])
        table.remove(player.hand, i)
    end

    if not deck_obj then
        return true
    end

    -- 3. Physical: put the hand's cards (matched in 1a) back into the deck.
    -- All TTS API access is pcall-guarded to tolerate stale refs and CLR faults.
    if not zone_cards then
        restore_lock()
        return true
    end

    -- Each putObject stays individually pcall'd and a fault does NOT abort the
    -- loop: one stale card must not strand the rest of the hand. The count of
    -- the ones that went in is returned, so the caller can refuse to rebuild
    -- the engine's deck from a box that is missing some of them.
    local put_back = 0
    for _, card in ipairs(zone_cards) do
        if pcall(function()
            deck_obj.putObject(card)
        end) then
            put_back = put_back + 1
        end
    end

    restore_lock()
    return true, nil, put_back
end

---Return a defeated unit's standee to its original unpack position (the
---grid slot recorded in GMNotes by Setup.place_models). Units can come
---back from the discard pile, so we keep the model on the table and
---re-deployable rather than bagging/destroying it.
---Falls back to the miniature pool bag, then destroy, when the origin
---can't be parsed.
---@param standee_guid string
---@return boolean success
function Bridge.return_standee_to_origin(standee_guid)
    if type(standee_guid) ~= "string" or standee_guid == "" then
        return false
    end
    local standee = getObjectFromGUID(standee_guid)
    if not standee then
        return false
    end
    -- S98: a claim flight still in the air must not fight the park.
    if Bridge.cancel_standee_flight then
        Bridge.cancel_standee_flight(standee_guid)
    end
    -- S193 review R-D8: the tooltip follows the model off the table. Both the
    -- tray park and the pool-bag fallback below get "RSS_Model" back (the
    -- author's sweeps key on it) before the model moves.
    Bridge._retag_returning_standee(standee)

    local notes = ""
    pcall(function()
        notes = standee.getGMNotes() or ""
    end)
    local sx, sy, sz = notes:match("origin:(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+)")
    if sx and sy and sz then
        local x, y, z = tonumber(sx), tonumber(sy), tonumber(sz)
        if x and y and z then
            pcall(function()
                standee.setLock(false)
                standee.setPositionSmooth({ x, y, z })
                standee.setRotation({ 0, 0, 0 })
            end)
            -- S180 fix round (Q-A): the glide takes frames; until it lands
            -- the model is "returning" (Bridge.is_returning).
            Bridge._mark_returning(standee_guid, { x = x, z = z })
            return true
        end
    end

    -- Fallback: miniature pool bag when origin is missing (e.g., unit
    -- spawned after setup without grid placement).
    local pool_guid = Config.GUIDS and Config.GUIDS.miniature_pool
    local pool = pool_guid and getObjectFromGUID(pool_guid)
    if pool and type(pool.putObject) == "function" then
        local ok = pcall(function()
            -- S97 review MAJOR-2: never bag a standee a glide had locked
            if standee.setLock then
                standee.setLock(false)
            end
            pool.putObject(standee)
        end)
        if ok then
            return true
        end
    end
    pcall(function()
        destroyObject(standee)
    end)
    return false
end

---S193 review R-D8: a standee leaving the table (to its tray slot, back to
---where a claim took it from, or into the miniature pool) still carries the
---stat line Bridge.label_standee wrote at bind. Put "RSS_Model" back -- what
---the author's Play Again sweep and precon setup key on -- on EVERY return, so
---a model off the table always reads the same. Every caller sends the model
---away from its unit (a defeated unit is still in State.units when
---Combat._finalize_defeat parks it, so "is it still bound" is not a usable
---test); a model claimed again is relabelled at its next bind
---(Bridge.place_unit, the claim callbacks). Never throws.
---@param standee userdata|table|nil
function Bridge._retag_returning_standee(standee)
    if standee and Bridge.unlabel_standee then
        Bridge.unlabel_standee(standee)
    end
end

-- Backwards-compat alias. Older call sites (and specs) used the old name;
-- new behavior still applies.
Bridge.return_standee_to_pool = Bridge.return_standee_to_origin

-- =========================================================
-- S180 fix round (Q-A): a model gliding home
-- =========================================================
--
-- Bridge.return_standee_to_origin is a NATIVE setPositionSmooth: the model
-- keeps reporting where it was (on the battlefield, at a refused drop point)
-- for the several frames the glide takes, and nothing the engine does can stop
-- it. Every reader of a model's position that can run inside those frames must
-- not take that stale spot at face value. The readers, audited:
--   * the claim (Bridge.claim_standee_for_card): a returning model ranks as
--     PARKED AT ITS ORIGIN (where it is going), after a model truly parked
--     there; when one is chosen, its placement WAITS for the arrival (an engine
--     move would fight the glide) -- Bridge.when_returned;
--   * Bridge.idle_standee_for / the unit-drag door's match: position-free
--     (a returning model is idle and RE-GRABBABLE: a player's hand supersedes
--     the glide, so its drop is taken at face value and the mark cleared --
--     main.lua's door);
--   * the adopt path: origin-less models only, and an origin-less model is
--     bagged, never glided -- it can never be returning;
--   * the reload sweep: tagged models only; a model is untagged before it is
--     sent home, and a second send-home of a gliding model is harmless.
-- The mark is plain data keyed by GUID (never userdata), cleared by a
-- Wait.condition on arrival (near the origin and no longer smooth-moving, or
-- the object gone), with a timeout that clears it anyway.

---Seconds after which a returning mark is dropped even if the arrival was
---never seen (a model grabbed mid-glide and put down elsewhere).
Bridge.RETURN_GLIDE_TIMEOUT_S = 5

-- 🔴 IN A do-BLOCK, deliberately: the store is NOT a Bridge field. Bridge is a
-- shipped agent-snapshot root and every data field on it needs a rule in
-- lua/agent_snapshot.lua (s178_r4 EB1), which this change may not edit; and
-- the build concatenates every module into ONE chunk, so a new top-level
-- local would count toward that chunk's 200-local limit. Block locals do not.
do
    ---guid -> { x =, z = } (the origin it is gliding to)
    local returning = {}

    ---@param guid string
    ---@return boolean
    function Bridge.is_returning(guid)
        return type(guid) == "string" and returning[guid] ~= nil
    end

    ---Has the model `guid` arrived at `origin` (or gone)? Never throws.
    ---@param guid string
    ---@param origin table { x =, z = }
    ---@return boolean
    local function _returned(guid, origin)
        local obj = getObjectFromGUID and getObjectFromGUID(guid)
        if not obj then
            return true
        end
        local ok, done = pcall(function()
            if obj.isSmoothMoving and obj.isSmoothMoving() then
                return false
            end
            local p = obj.getPosition()
            local dx, dz = (p.x or p[1]) - origin.x, (p.z or p[3]) - origin.z
            local tol = Bridge.STANDEE_PARKED_TOLERANCE
            return (dx * dx + dz * dz) <= tol * tol
        end)
        return (not ok) or done == true
    end

    ---Mark `guid` as gliding home to `origin` until it arrives. Never throws.
    ---@param guid string
    ---@param origin table { x =, z = }
    function Bridge._mark_returning(guid, origin)
        local mark = { x = origin.x, z = origin.z }
        returning[guid] = mark
        local function clear()
            if returning[guid] == mark then
                returning[guid] = nil
            end
        end
        if not (Wait and Wait.condition) then
            clear()
            return
        end
        pcall(Wait.condition, clear, function()
            return returning[guid] ~= mark or _returned(guid, mark)
        end, Bridge.RETURN_GLIDE_TIMEOUT_S, clear)
    end

    ---A player took the model in hand (its drop): the glide is superseded.
    ---@param guid string|nil
    function Bridge.clear_returning(guid)
        if type(guid) == "string" then
            returning[guid] = nil
        end
    end

    ---Run `fn` once `guid` is no longer returning (now, when it is not). The
    ---wait has the mark's own timeout plus one second, then runs `fn` anyway.
    ---@param guid string
    ---@param fn function
    function Bridge.when_returned(guid, fn)
        if not Bridge.is_returning(guid) or not (Wait and Wait.condition) then
            fn()
            return
        end
        local ran = false
        local function once()
            if not ran then
                ran = true
                fn()
            end
        end
        local ok = pcall(Wait.condition, once, function()
            return not Bridge.is_returning(guid)
        end, Bridge.RETURN_GLIDE_TIMEOUT_S + 1, once)
        if not ok then
            once()
        end
    end

    ---Forget every mark (a new game: Bridge.reset_session_caches).
    function Bridge.reset_returning()
        for k in pairs(returning) do
            returning[k] = nil
        end
    end
end

-- =========================================================
-- Standee claiming (the summon path's physical half)
--
-- Summons (Necromancy, Call Spellbound, Spells._deploy_unit) raise a unit
-- that is NOT coming out of the deploy flow, so nobody drags a model onto
-- the table for it. Every such path today invents a synthetic
-- `guid = "guid_" .. uid`, which means the unit has no model: it cannot be
-- clicked, dragged, click-targeted, or even seen.
--
-- Usually there is nothing to SPAWN. Bridge.return_standee_to_origin
-- deliberately sends a defeated unit's model back to its unpack grid slot
-- rather than bagging or destroying it ("units can come back from the
-- discard pile, so we keep the model on the table and re-deployable") --
-- so a unit sitting in the discard already has an idle standee parked at
-- its origin. The job is to FIND that idle model and claim it, mirroring
-- what Bridge.place_unit already does with the standee the player dropped
-- (read getGUID/getName, hand the GUID back so the caller can bind
-- unit.guid, rename the physical card to the standee's full name).
--
-- The exception is a player who skipped seeker selection and imported a
-- deck: nothing ever unpacked a Models bag for them, so there is no idle
-- standee anywhere to find. Bridge.take_standee_from_pool (below) sources
-- one from the Miniature Pool for that case, and the claim falls back to it
-- before reporting failure.
-- =========================================================

-- Mod-side standee Nicknames that don't match the canonical CARD_DB name.
-- Key = stripped TTS Nickname (after the " <digits>" duplicate suffix is
-- removed); value = canonical CARD_DB key.
--
-- SINGLE SOURCE OF TRUTH for standee-name matching. main.lua used to carry a
-- byte-identical file-local `_STANDEE_NAME_ALIASES` + `_standee_name_matches`
-- for the deploy-phase standee-drop handler, which meant an alias added for
-- one path (deploy drop vs Bridge.claim_standee_for_card) silently missed the
-- other. That copy is gone: `_handle_place_model_drop` now calls
-- `Bridge.standee_name_matches` directly, and bridge.lua loads BEFORE main.lua
-- (lua/_build_order.txt: 11 vs 36), so this function is already defined by the
-- time any main.lua handler can run.
--
-- Two out-of-tree copies of the same typo list remain -- adding an alias here
-- means adding it in both of these too:
--   * `CORRECTIONS` in scripts/fix_card_name_typos.py, which rewrites the same
--     Nicknames in the save/mod JSON (cosmetic only).
--   * `NICKNAME_CORRECTIONS` in scripts/build_card_id_map.py, which covers the
--     CardID->name path.
Bridge.STANDEE_NAME_ALIASES = {
    ["Anush-Vah Disciple"] = "Disciple of Anush-Vah",
    ["Muq'Tovar, Bodybreaker"] = "Muq'Tovor, Bodybreaker",
    ["Twinblade Skirmisher"] = "Twinblades Skirmisher",
    ["Efigy of Chaos"] = "Effigy of Chaos",
    ["Fasrsight Ambusher"] = "Farsight Ambusher",
}

---Match a standee's TTS name against a CARD_DB card name. TTS auto-suffixes
---duplicate models with " 1", " 2", ... (e.g. "Citadel Crossbowman 1"), so a
---trailing " <digits>" is stripped before comparing; mod-side Nickname typos
---fall back to Bridge.STANDEE_NAME_ALIASES.
---@param standee_name string
---@param card_name string
---@return boolean
function Bridge.standee_name_matches(standee_name, card_name)
    if type(standee_name) ~= "string" or type(card_name) ~= "string" then
        return false
    end
    if standee_name == card_name then
        return true
    end
    local stripped = standee_name:gsub("%s+%d+$", "")
    if stripped == card_name then
        return true
    end
    return Bridge.STANDEE_NAME_ALIASES[stripped] == card_name
end

-- Object types a standee can present as, in two tiers.
--
-- The type filter is LOAD-BEARING, not belt-and-braces: Bridge.place_unit
-- renames the physical unit CARD to the standee's full name so duplicates
-- stay distinguishable on the table, so a name-only scan would happily
-- "claim" the unit's own card (or the copy sitting in the discard) and bind
-- unit.guid to a Card object.
--
-- LIVE MEASUREMENT, 2026-08-08, on a real game driven Setup.start_standard
-- -> two seekers -> confirm_seeker_selection -> unpack:
--   * the "Models" sub-bag DOES exist in every Seeker Deck bag, so
--     Setup.unpack_deck_box's is_models_bag branch fires and
--     Setup.place_models DOES place standees -- 27 models on the table;
--   * every one of them reports `obj.type == "Generic"`. Whole-table type
--     census: Bag=29 Block=4 Board=10 Card=22 Deck=4 Dice=6 Generic=83
--     Infinite=2 Scripting=5 Tile=19 -- and Custom_Model=0.
-- The save JSON's `"Name": "Custom_Model"` is the SAVE-FORMAT name; the
-- runtime type is a different thing. Reading the save is what previously
-- made this filter look correct. With { Custom_Model, Figurine } only,
-- Bridge.claim_standee_for_card rejected every standee in the game -- the
-- reason the whole standee layer has never worked.
--
-- WHY TWO TIERS, i.e. why `Generic` is not simply added to one set.
-- `Generic` is not a model type, it is TTS's catch-all: husks (8, all
-- nicknamed "Husk"), the four "<Colour> Deploy Zone" markers and assorted
-- unnamed props are Generic too. Claiming one would bind unit.guid to a
-- board prop -- a worse bug than the one being fixed, and a silent one.
-- So:
--   * TRUSTED types identify a model on their own. Kept because other
--     tables, other mods and test_harness.lua may genuinely present a
--     standee that way, and nothing else on this table reports them.
--   * SHARED types are model-CAPABLE but shared with props, so the object
--     must additionally not be a known prop (Bridge.NON_STANDEE_NAMES /
--     _PATTERNS below) and -- in the claim scan -- must still name-match
--     the requested card and not be registered as a husk or terrain piece.
--
-- The deny-list is deliberately by name, not by type or GUID, because the
-- props have no stable GUIDs in Config and their type is exactly what we
-- can no longer discriminate on. It is the guard that survives a content
-- collision: today no card is called "Husk", but that is an accident of
-- content, not a property of the object.
local STANDEE_TRUSTED_TYPES = {
    Custom_Model = true,
    Figurine = true,
}

local STANDEE_SHARED_TYPES = {
    Generic = true,
}

---Nicknames that are never a unit's model, however they are typed. Stripped
---of the " <digits>" duplicate suffix before lookup, so "Husk 2" is covered.
---@type table<string, boolean>
Bridge.NON_STANDEE_NAMES = {
    ["Husk"] = true,
}

---Lua patterns matched against the same stripped nickname. Covers the four
---shipped deploy-zone markers (Red / Blue / Pink / White) without listing
---colours a future update might add.
---@type string[]
Bridge.NON_STANDEE_NAME_PATTERNS = {
    "Deploy Zone$",
}

---Is this object a unit model at all? Object identity only -- whether it is
---the RIGHT model for a given card, and whether some other unit already
---holds it, are the claim scan's business.
---
---Every TTS access is individually pcall-guarded: getAllObjects() can hand
---back a wrapper for an object TTS already destroyed, and touching ANY field
---on it -- even a plain `.type` read -- can fault
---(feedback_tts_stale_userdata). A faulting object is not a standee.
---@param obj userdata
---@return boolean
function Bridge.is_standee_object(obj)
    if not obj then
        return false
    end
    local ok_type, otype = pcall(function()
        return obj.type
    end)
    if not ok_type or type(otype) ~= "string" then
        return false
    end
    local trusted = STANDEE_TRUSTED_TYPES[otype] == true
    if not trusted and not STANDEE_SHARED_TYPES[otype] then
        return false
    end

    local name = nil
    local ok_name = pcall(function()
        name = obj.getName()
    end)
    if not ok_name or type(name) ~= "string" or name == "" then
        return false
    end

    local stripped = name:gsub("%s+%d+$", "")
    if Bridge.NON_STANDEE_NAMES[stripped] then
        return false
    end
    for _, pattern in ipairs(Bridge.NON_STANDEE_NAME_PATTERNS) do
        if stripped:find(pattern) then
            return false
        end
    end
    return true
end

-- Heading (y rotation) a claimed standee is set to, per owner. Matches
-- Config.CAMERA.yaw_player1 / yaw_player2 (0 / 180): a model faces the way
-- its owner's camera looks, i.e. across the table at the enemy. Kept as a
-- named constant because it is the one value here that only a live table
-- can adjudicate -- flip it in one place if standees read backwards in TTS.
--
-- LIVE-CONFIRMED 2026-08-07: models set to these headings read correctly on a
-- real table -- user verdict "the standees are not read backwards". Owed since
-- S24 Stage 7; do not re-litigate the values.
--
-- Caveat on HOW it was confirmed, so nobody over-reads it: the claim path this
-- constant serves could not be exercised at the time, so the models were taken
-- from the Miniature Pool and rotated to these exact headings by hand. What is
-- confirmed is the VALUES, not the code path that applies them.
--
-- CORRECTION 2026-08-08: the reason given for that in the S24 note -- "setup
-- places no standees at all, Setup.place_models wants a Models sub-bag the mod
-- lacks" -- is WRONG, and so is the same claim in docs/dev/driving_the_game.md.
-- Measured on a live game: the Models sub-bag DOES exist, place_models DOES run
-- and 27 models were on the table. What actually blocked every claim was the
-- type filter above rejecting `Generic`. The heading values still stand.
Bridge.STANDEE_FACING_Y = {
    player1 = 0,
    player2 = 180,
}

-- Table height a claimed standee is dropped at when the caller's position
-- carries no y. Matches setup.lua MODEL_CONFIG's `start[2]`.
Bridge.STANDEE_CLAIM_DEFAULT_Y = 1.1

-- Sign of the x coordinate of each player's model-tray grid, from
-- setup.lua MODEL_CONFIG (Red/player1 start x=16.5 with dx=+2.5; Blue/
-- player2 start x=-16.5 with dx=-2.5). Setup.place_models writes that grid
-- slot into each standee's GMNotes as "origin:x,y,z", so the sign of the
-- recorded origin x identifies which player's model pool a standee came
-- from. Used as a PREFERENCE, never a filter -- see the claim function.
local STANDEE_POOL_X_SIGN = {
    player1 = 1,
    player2 = -1,
}

-- How far (inches, horizontal) a standee may sit from its recorded grid slot
-- and still count as "parked in the tray". Exported for the same reason as
-- STANDEE_FACING_Y: only a live table can really adjudicate it.
--
-- Why 1.0:
--   * Models are DROPPED into their slots and return via setPositionSmooth,
--     then settle under physics -- sub-inch drift is normal, so exact
--     equality would report every parked model as "in play".
--   * setup.lua MODEL_CONFIG grids the trays at 2.5in (dx/dz). Staying under
--     HALF that pitch keeps adjacent slots' parked zones disjoint, so a model
--     that has drifted a whole slot over can never read as parked.
--   * The nearest tray slot is |x| = 16.5 and Config.BATTLEFIELD_BOUNDS stops
--     at |x| = 15, so a "parked" model is always at least 0.5in clear of the
--     battlefield: nothing actually in play can be mistaken for idle.
Bridge.STANDEE_PARKED_TOLERANCE = 1.0

---Read the grid slot Setup.place_models recorded in a standee's GMNotes as
---"origin:x,y,z". nil when the standee has no origin (e.g. spawned after
---setup) or GMNotes can't be read.
---
---All three axes must parse, matching Bridge.return_standee_to_origin, which
---also treats a partial origin as no origin. Nothing writes a partial one --
---Setup.place_models is the only writer -- so agreeing on "an origin means
---all three axes" removes a divergence rather than adding a case.
---@param obj userdata
---@return table|nil origin {x=,y=,z=}
local function _standee_origin(obj)
    local notes = nil
    local ok = pcall(function()
        notes = obj.getGMNotes()
    end)
    if not ok or type(notes) ~= "string" then
        return nil
    end
    local sx, sy, sz = notes:match("origin:(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+)")
    if not sx then
        return nil
    end
    local x, y, z = tonumber(sx), tonumber(sy), tonumber(sz)
    if not (x and y and z) then
        return nil
    end
    return { x = x, y = y, z = z }
end

---Rank a claim candidate by WHERE the model currently stands relative to the
---tray slot recorded for it:
---  1 = parked at its slot        -- idle in the tray, free to take
---  2 = position unknown          -- no origin recorded, or the read faulted
---  3 = standing somewhere else   -- on the battlefield, so a player is
---                                   probably using it as a hand-placed proxy
---
---Rank 3 exists because an unbound model STANDING ON THE BOARD is almost
---certainly a player's own hand-placed proxy. It used to be justified by
---Spells._deploy_unit minting a synthetic `guid = "guid_" .. uid` for every
---summon, which left those units invisible to the physical layer and a
---hand-placed model their only body -- that is no longer true: _deploy_unit
---calls Spells._claim_summoned_standee and binds a real model. The reason
---survives the change of facts, because a proxy is only ever hand-placed and
---the engine still cannot tell one from an idle model except by where it
---stands: any model on the battlefield that no State entry claims is
---something a human deliberately put there, and teleporting it away silently
---strips whatever it stood for. A failed claim also leaves a summon
---logical-only, so proxies remain reachable. Ranking, never filtering: see
---the claim function's doc block.
---
---Horizontal distance only. The trays and the battlefield are separated in
---the x/z plane, not vertically; y is the axis physics perturbs most (settle,
---resting on the tray lip, sitting on a neighbouring base) and it carries no
---information about whether a model is in play.
---@param obj userdata
---@param origin table|nil {x=,y=,z=} from _standee_origin
---@return integer rank 1 (parked), 2 (unknown), 3 (on the battlefield)
local function _standee_placement_rank(obj, origin)
    if type(origin) ~= "table" then
        return 2
    end
    -- S180 fix round (Q-A): a model gliding home is where it is going.
    local ok_g, g = pcall(function()
        return obj.getGUID()
    end)
    if ok_g and Bridge.is_returning(g) then
        return 1
    end
    local pos = nil
    local ok = pcall(function()
        pos = obj.getPosition()
    end)
    if not ok or type(pos) ~= "table" then
        return 2
    end
    local x = pos.x or pos[1]
    local z = pos.z or pos[3]
    if type(x) ~= "number" or type(z) ~= "number" then
        return 2
    end
    local dx, dz = x - origin.x, z - origin.z
    local tol = Bridge.STANDEE_PARKED_TOLERANCE
    if (dx * dx + dz * dz) <= (tol * tol) then
        return 1
    end
    return 3
end

---Normalize a caller position ({x,y,z} array or {x=,y=,z=} table) into a
---keyed table. Returns nil when x/z aren't readable numbers; a missing y
---defaults to Bridge.STANDEE_CLAIM_DEFAULT_Y.
---@param position table|nil
---@return table|nil
local function _standee_target_position(position)
    if type(position) ~= "table" then
        return nil
    end
    local x = position.x or position[1]
    local y = position.y or position[2]
    local z = position.z or position[3]
    if type(x) ~= "number" or type(z) ~= "number" then
        return nil
    end
    if type(y) ~= "number" then
        y = Bridge.STANDEE_CLAIM_DEFAULT_Y
    end
    return { x = x, y = y, z = z }
end

---Set of object GUIDs a claim must never take. A unit is removed from
---State.units the moment it is defeated (combat.lua:1145), so anything still
---holding a `.guid` is a LIVE unit -- which is exactly the duplicate rule:
---with two copies of the same card, one alive and one in the discard, the
---living copy's model must never be yanked out from under it.
---
---The other three registries are the engine's own record of "this object is
---not a unit model", and they matter more now that the scan accepts
---`Generic` (the type husks, deploy-zone markers and props also report):
---  * State.husks       -- husks already placed on the battlefield
---  * State.husk_tray   -- GUID-keyed, husks still in the tray. NOT covered
---                         by State.husks, so the live-unit fold misses them.
---  * State.terrain_pieces -- terrain cards ARE cards, so a terrain piece can
---                         genuinely name-match a requested card name.
---Name-matching would usually reject all three anyway; these are the guard
---for when it does not (a mod-side rename, a content collision).
---@return table<string, boolean>
local function _claimed_standee_guids()
    local claimed = {}
    if State and type(State.units) == "table" then
        for _, unit in pairs(State.units) do
            if type(unit) == "table" and type(unit.guid) == "string" and unit.guid ~= "" then
                claimed[unit.guid] = true
            end
        end
    end
    if State and type(State.husks) == "table" then
        for _, husk in pairs(State.husks) do
            if type(husk) == "table" and type(husk.guid) == "string" and husk.guid ~= "" then
                claimed[husk.guid] = true
            end
        end
    end
    if State and type(State.husk_tray) == "table" then
        for guid, _ in pairs(State.husk_tray) do
            if type(guid) == "string" and guid ~= "" then
                claimed[guid] = true
            end
        end
    end
    if State and type(State.terrain_pieces) == "table" then
        for _, piece in pairs(State.terrain_pieces) do
            if type(piece) == "table" and type(piece.guid) == "string" and piece.guid ~= "" then
                claimed[piece.guid] = true
            end
        end
    end
    return claimed
end

---Test one enumerated object for claimability. Every TTS access is
---individually pcall-guarded: getAllObjects() can hand back a wrapper for an
---object TTS already destroyed, and touching ANY field on it -- even a plain
---`.type` read -- can fault (feedback_tts_stale_userdata; the same hardening
---Bridge._try_zone_scan carries). A faulting object is skipped, never fatal.
---@param obj userdata
---@param card_name string
---@param claimed table<string, boolean>
---@param held_ok_guid string|nil S179: the model the seat itself just dropped
---  (Answer the Call's preferred model) -- never refused as "held": if TTS
---  still reports a holder inside onObjectDrop, skipping it would claim a
---  parked duplicate and strand the dropped one.
---@return table|nil candidate { obj, guid, name }
local function _standee_claim_candidate(obj, card_name, claimed, held_ok_guid)
    if not obj then
        return nil
    end
    if not Bridge.is_standee_object(obj) then
        return nil
    end
    -- Don't teleport a model out of a player's hand mid-drag.
    local ok_held, held = pcall(function()
        return obj.held_by_color
    end)
    if ok_held and type(held) == "string" and held ~= "" then
        local ok_g, g = pcall(function()
            return obj.getGUID()
        end)
        if not (held_ok_guid and ok_g and g == held_ok_guid) then
            return nil
        end
    end
    local name = nil
    local ok_name = pcall(function()
        name = obj.getName()
    end)
    if not ok_name or type(name) ~= "string" or name == "" then
        return nil
    end
    if not Bridge.standee_name_matches(name, card_name) then
        return nil
    end
    local guid = nil
    local ok_guid = pcall(function()
        guid = obj.getGUID()
    end)
    if not ok_guid or type(guid) ~= "string" or guid == "" then
        return nil
    end
    if claimed[guid] then
        return nil
    end
    return { obj = obj, guid = guid, name = name }
end

---Where each claimed model stood immediately before the claim moved it, keyed
---by model GUID. Written by _place_claimed_standee, consumed and cleared by
---Bridge.release_claimed_standee. One entry per claim and overwritten on
---re-claim, so it is bounded by the number of distinct models in the mod.
---@type table<string, table>
Bridge._claimed_standee_return = Bridge._claimed_standee_return or {}

--- S98 (owner): a claimed standee FLIES to its deploy point instead of
--- appearing there -- lift, carry, set down -- over this many seconds (0 = the
--- old instant setPosition). Timed by the game clock like the move glide
--- (Bridge._motion_elapsed; TTS's own setPositionSmooth is too quick to read
--- and ploughs along the table).
Bridge.STANDEE_CLAIM_FLIGHT_S = 1.0
--- S98: how high (inches) above the higher of its two ends the flight carries
--- the standee -- clear of the standees already on the board.
Bridge.STANDEE_CLAIM_FLIGHT_LIFT = 4
--- S98 fix round (review_drift 7): the share of a flight spent lifting
--- STRAIGHT UP, and again setting STRAIGHT DOWN; the rest carries at height.
--- A flight never moves sideways near the table, so it cannot clip the
--- unlocked standees beside its ends.
Bridge.STANDEE_CLAIM_FLIGHT_LIFT_SHARE = 0.2
--- S98: a flight (and, fix round, a move glide) is abandoned when the standee
--- is found this far (inches, any axis) from where it last put it -- someone
--- else moved it.
Bridge.STANDEE_CLAIM_FLIGHT_TOLERANCE = 0.05

---S98: guid -> the claim flight in the air for that standee:
---{ from, to, peak, rise, last = {x,y,z}, t0, k0, k }. Dropped by
---Bridge.cancel_standee_flight (a move, a release, a park, a re-claim), by
---Bridge.stop_standee_motion (a player's pickup) and by
---Bridge.reset_session_caches; a flight that finds its entry gone stops
---without writing.
Bridge._standee_flights = Bridge._standee_flights or {}

---S98: stop a claim flight in the air for this standee, if any, without
---touching the standee -- the caller is about to move it (and owns its lock).
---@param guid string|nil
function Bridge.cancel_standee_flight(guid)
    if guid and Bridge._standee_flights then
        Bridge._standee_flights[guid] = nil
    end
end

---Begin a (new) leg of `flight` from where it now is to `to`, at clock now.
---@param flight table
---@param from table {x,y,z}
---@param to table {x,y,z}
local function _flight_leg(flight, from, to)
    local lift = Bridge._glide_positive(Bridge.STANDEE_CLAIM_FLIGHT_LIFT, 4)
    local share = Bridge._glide_positive(Bridge.STANDEE_CLAIM_FLIGHT_LIFT_SHARE, 0.2)
    if share > 0.45 then
        share = 0.45
    end
    flight.from = { x = from.x, y = from.y, z = from.z }
    flight.to = { x = to.x, y = to.y, z = to.z }
    -- A retarget keeps the height it already has (never lifted twice): only a
    -- higher new end raises the carry height.
    if flight.peak then
        flight.peak = math.max(flight.peak, to.y + lift)
    else
        flight.peak = math.max(from.y, to.y) + lift
    end
    flight.rise = (math.abs(flight.peak - from.y) > 1e-6) and share or 0
    flight.fall = share
    flight.t0 = Bridge._clock_now()
    flight.k0 = flight.k or 0
end

---Where `flight` puts its standee at leg fraction `u` (0..1): straight up,
---across at the peak, straight down; each stage eased (smoothstep).
---@param flight table
---@param u number
---@return table {x,y,z}
local function _flight_at(flight, u)
    local f, t, peak = flight.from, flight.to, flight.peak
    local function ease(v)
        v = math.max(0, math.min(1, v))
        return v * v * (3 - 2 * v)
    end
    local carry = 1 - flight.rise - flight.fall
    if u < flight.rise then
        local v = ease(u / flight.rise)
        return { x = f.x, y = f.y + (peak - f.y) * v, z = f.z }
    end
    if u < flight.rise + carry then
        local v = ease((u - flight.rise) / carry)
        return { x = f.x + (t.x - f.x) * v, y = peak, z = f.z + (t.z - f.z) * v }
    end
    local v = ease((u - flight.rise - carry) / flight.fall)
    return { x = t.x, y = peak + (t.y - peak) * v, z = t.z }
end

---S98: fly a claimed standee from `from` to `to`: locked, a setPosition every
---PATH_GLIDE_TICK_S -- lift straight up, carry at STANDEE_CLAIM_FLIGHT_LIFT
---over the higher end, set straight down (fix round, review_drift 7) -- then
---UNLOCK and write `to` exactly (S97 rule: unit standees rest unlocked). Its
---progress is the game clock's (Bridge._motion_elapsed), so it takes
---`duration` of real time at any frame rate. The engine never waits for it:
---the claim binds and reports at once, the flight is only what the table
---shows meanwhile (it counts as Bridge.standee_in_motion, so a death position
---reads State). Bridge.retarget_claimed_standee redirects it in the air.
---
---Every tick re-fetches by GUID and checks the standee is where the flight
---left it. Destroyed -> stop silently. Moved by anyone else (a park, a
---player's grab) or smooth-moving -> stop, unlock unless a walk or another
---flight now owns it. Cancelled (entry gone) -> the same. A throw inside a
---tick lands it on `to`, unlocked. A walk still busy on this standee (its unit
---was defeated mid-glide) is dropped first: the flight owns it now.
---@param obj userdata
---@param guid string
---@param from table {x=,y=,z=}
---@param to table {x=,y=,z=}
---@param duration number seconds, > 0
---@return boolean started false when the first write faulted
function Bridge._fly_claimed_standee(obj, guid, from, to, duration)
    local flight = { last = { x = from.x, y = from.y, z = from.z }, k = 0 }
    if Bridge._standee_walks then
        Bridge._standee_walks[guid] = nil
    end
    if not pcall(function()
        obj.setPosition({ x = from.x, y = from.y, z = from.z })
    end) then
        return false
    end
    pcall(function()
        obj.setLock(true)
    end)
    _flight_leg(flight, from, to)
    Bridge._standee_flights[guid] = flight
    local tick_s = Bridge._glide_positive(Bridge.PATH_GLIDE_TICK_S, 0.03)
    local tol = Bridge._glide_positive(Bridge.STANDEE_CLAIM_FLIGHT_TOLERANCE, 0.05)
    local max_ticks = Bridge._glide_max_ticks(duration, tick_s)
    local function fetch()
        local ok, o = pcall(Bridge._walk_fetch, guid)
        return ok and o or nil
    end
    -- Leave the standee to whoever took it over; unlocked when nobody did.
    local function let_go(o)
        if Bridge._standee_flights[guid] == flight then
            Bridge._standee_flights[guid] = nil
        end
        if o and not Bridge.standee_in_motion(guid) then
            Bridge._walk_unlock(o)
        end
    end
    local step
    local function tick(k)
        local o = fetch()
        if not o then
            if Bridge._standee_flights[guid] == flight then
                Bridge._standee_flights[guid] = nil
            end
            return
        end
        if Bridge._standee_flights[guid] ~= flight then
            let_go(o)
            return
        end
        local x, y, z = Bridge._walk_live_xyz(o)
        local l = flight.last
        local moved = x ~= nil
            and (
                math.abs(x - l.x) > tol
                or math.abs(z - l.z) > tol
                or (type(y) == "number" and math.abs(y - l.y) > tol)
            )
        local smoothing = false
        pcall(function()
            smoothing = o.isSmoothMoving and o.isSmoothMoving() and true or false
        end)
        if moved or smoothing then
            let_go(o)
            return
        end
        local u = Bridge._motion_elapsed(flight.t0, (k - flight.k0) * tick_s) / duration
        if u >= 1 - 1e-9 or (k - flight.k0) >= max_ticks then
            Bridge._standee_flights[guid] = nil
            Bridge._walk_unlock(o)
            o.setPosition({ x = flight.to.x, y = flight.to.y, z = flight.to.z })
            return
        end
        local p = _flight_at(flight, u)
        o.setPosition(p)
        flight.last = p
        flight.k = k
        Bridge._motion_next(function()
            step(k + 1)
        end, tick_s, flight.t0)
    end
    step = function(k)
        if pcall(tick, k) then
            return
        end
        if Bridge._standee_flights[guid] == flight then
            Bridge._standee_flights[guid] = nil
            local o = fetch()
            if o then
                Bridge._walk_unlock(o)
                pcall(o.setPosition, { x = flight.to.x, y = flight.to.y, z = flight.to.z })
            end
        end
    end
    Wait.time(function()
        step(1)
    end, tick_s)
    return true
end

---S98 fix round (for the bot's re-picked deploy point): if this standee's
---claim flight is in the air, redirect it to `pos` from where it now is --
---no snap, no second lift (a flight already at height carries straight on),
---a fresh STANDEE_CLAIM_FLIGHT_S to get there -- and return true. Otherwise
---false and nothing is touched (the caller then falls back to setPosition).
---@param guid string|nil
---@param pos table {x=,y=,z=} or {x, y, z}
---@return boolean
function Bridge.retarget_claimed_standee(guid, pos)
    local flight = guid and Bridge._standee_flights and Bridge._standee_flights[guid]
    if not flight or type(pos) ~= "table" then
        return false
    end
    local x, y, z = pos.x or pos[1], pos.y or pos[2], pos.z or pos[3]
    if type(x) ~= "number" or type(z) ~= "number" or x ~= x or z ~= z then
        return false
    end
    if type(y) ~= "number" or y ~= y then
        y = flight.to.y
    end
    _flight_leg(flight, flight.last, { x = x, y = y, z = z })
    return true
end

---Move a claimed standee onto the battlefield. Never `setPositionSmooth`: the
---model is coming from its tray slot at the table edge, and a smooth traversal
---would physically plough across the whole battlefield knocking over deployed
---standees -- the exact collision Bridge._check_no_stacking exists to prevent.
---S98: it FLIES there (Bridge._fly_claimed_standee, lifted clear of the
---board) when STANDEE_CLAIM_FLIGHT_S > 0 and its start can be read; otherwise
---the old `setPosition` teleport. Either way it ends UNLOCKED so the player
---can drag it like any other deployed model, and the claim reports success
---AT ONCE -- the caller binds and validates against `target` (engine reads
---are State's, not the model's), the flight is only the table catching up.
---@param obj userdata
---@param target table {x=,y=,z=}
---@param owner string|nil
---@param card_name string|nil Card the model is being claimed FOR, if known
---@param in_place boolean|nil S179: the model already stands at `target` (the
---  seat dragged it there: Answer the Call's own-standee drop). No flight and no
---  return record -- a release sends it to its tray slot, never to the drop
---  point it already occupies.
---@return boolean moved True only when the position actually took
local function _place_claimed_standee(obj, target, owner, card_name, in_place)
    -- Where the model stood BEFORE the claim moved it, so a claim whose
    -- caller cannot use the body can put it back exactly where it was. Read
    -- first: after the setPosition below the original is gone for good.
    -- See Bridge.release_claimed_standee.
    local was_at, was_facing, claim_guid = nil, nil, nil
    pcall(function()
        claim_guid = obj.getGUID()
    end)
    pcall(function()
        local p = obj.getPosition()
        if type(p) == "table" and type(p.x) == "number" and type(p.z) == "number" then
            was_at = { x = p.x, y = p.y or Bridge.STANDEE_CLAIM_DEFAULT_Y, z = p.z }
        end
    end)
    pcall(function()
        local r = obj.getRotation()
        if type(r) == "table" and type(r.y) == "number" then
            was_facing = { x = r.x or 0, y = r.y, z = r.z or 0 }
        end
    end)

    pcall(function()
        obj.setLock(false)
    end)
    local has_guid = type(claim_guid) == "string" and claim_guid ~= ""
    local flight_s = Bridge.STANDEE_CLAIM_FLIGHT_S
    local ok_pos
    if in_place then
        if has_guid then
            Bridge.cancel_standee_flight(claim_guid)
            Bridge._claimed_standee_return[claim_guid] = nil
        end
        was_at = nil
        ok_pos = pcall(function()
            obj.setPosition({ x = target.x, y = target.y, z = target.z })
        end)
    elseif has_guid and was_at and type(flight_s) == "number" and flight_s > 0 and flight_s < math.huge then
        ok_pos = Bridge._fly_claimed_standee(obj, claim_guid, was_at, target, flight_s)
    else
        if has_guid then
            Bridge.cancel_standee_flight(claim_guid)
        end
        ok_pos = pcall(function()
            obj.setPosition({ x = target.x, y = target.y, z = target.z })
        end)
    end
    if not ok_pos then
        return false
    end
    if type(claim_guid) == "string" and claim_guid ~= "" and was_at then
        Bridge._claimed_standee_return[claim_guid] = { position = was_at, rotation = was_facing }
    end
    local yaw = Bridge.STANDEE_FACING_Y[owner] or 0
    pcall(function()
        obj.setRotation({ 0, yaw, 0 })
    end)

    -- Re-badge the HP bar for the card this model now represents.
    --
    -- The claim deliberately accepts an imperfect model -- a wrong-pool copy
    -- is cosmetic where a missing model is a lost unit -- and it may equally
    -- pick up a hand-placed proxy or a model whose bar a player clicked. All
    -- of those arrive holding somebody else's numbers, and since every other
    -- engine write to the bar is a DELTA, that wrong base is permanent: the
    -- unit takes 4 and the bar goes 12/12 -> 8/12 for a 9 HP summon.
    --
    -- Full health, from CARD_DB, is the right absolute here because every
    -- production caller of the claim is a SUMMON (Necromancy, Call
    -- Spellbound, Spells._deploy_unit) and a summon enters at full. A driver
    -- claiming a body for an already-damaged unit should follow up with
    -- HudCompat.set_health once it has bound unit.guid -- set_health is
    -- idempotent, so that costs nothing when the numbers already agree.
    --
    -- Nothing is invented: a card with no health statline is left alone.
    if card_name and HudCompat and HudCompat.set_health then
        local card = CARD_DB and CARD_DB[card_name]
        local hp = card and card.stats and card.stats.health
        if type(hp) == "number" then
            HudCompat.set_health(obj, hp, hp)
        end
    end
    return true
end

---Hand a claimed model back when the caller cannot use it.
---
---**Why this is a Bridge primitive and not the caller's problem.** A claim can
---SOURCE a model out of the miniature pool, and that path is asynchronous: the
---mini is out of the bag and standing on the battlefield before the callback
---runs. Both callers (Spells._claim_summoned_standee, and the file-local twin
---in skills.lua) re-check `State.units[uid]` inside that callback, because the
---unit can be defeated while the take is in flight -- and when it is gone they
---simply `return`. The model is then bound to nothing: Combat.process_defeat
---and Spells._release_unit_model never see it, _standee_placement_rank scores
---it 3 (standing on the battlefield) so later claims deprioritise it, and
---nothing in the engine can ever move it again. Pre-Stage-D the claim was
---wholly synchronous and this was unreachable.
---
---Restores the exact spot the model stood on before the claim -- recorded by
---_place_claimed_standee, which is the only code that still knows it. Falls
---back to Bridge.return_standee_to_origin when there is no record (a GUID from
---an earlier session, or a claim whose position read faulted).
---
---**Never destroys and never throws.** A release is not a defeat: the model
---was fine where it was, and destroying one of the mod's finite shipped
---standees to tidy up a summon that fizzled is not a trade worth making.
---@param standee_guid string|nil
---@return boolean returned true when the model was actually moved back
function Bridge.release_claimed_standee(standee_guid)
    if type(standee_guid) ~= "string" or standee_guid == "" then
        return false
    end
    local record = Bridge._claimed_standee_return[standee_guid]
    Bridge._claimed_standee_return[standee_guid] = nil
    if not record then
        return Bridge.return_standee_to_origin(standee_guid)
    end
    local obj = nil
    pcall(function()
        obj = getObjectFromGUID(standee_guid)
    end)
    if not obj then
        return false
    end
    local moved = false
    Bridge.cancel_standee_flight(standee_guid) -- S98: the release owns it now
    Bridge._retag_returning_standee(obj) -- S193 review R-D8
    pcall(function()
        obj.setLock(false)
    end)
    pcall(function()
        obj.setPositionSmooth({ record.position.x, record.position.y, record.position.z })
        moved = true
    end)
    if record.rotation then
        pcall(function()
            obj.setRotation({ record.rotation.x, record.rotation.y, record.rotation.z })
        end)
    end
    return moved
end

-- =========================================================
-- Miniature-pool sourcing (the Deck Importer path's model source)
--
-- The claim scan above can only find a model that setup already put on the
-- table. A player who skips seeker selection never runs
-- Setup.unpack_deck_box at all -- confirm_seeker_selection's third branch
-- just prints "No seekers selected. Use the Deck Importer!" -- so no model
-- of theirs is EVER placed and the scan has nothing to find. That is a
-- second gap, independent of the type filter.
--
-- The fix has to source a model rather than find one. Config.GUIDS
-- .miniature_pool ("9cd3b2") is a Bag nicknamed "Miniature Pool" holding
-- 132 minis (verified live 2026-08-08) whose Nicknames are the card name
-- plus, for 107 of them, a " 1"/" 2"/" 3" suffix -- so
-- Bridge.standee_name_matches already reads them correctly.
-- =========================================================

-- Model-tray grid, keyed by player key. MIRRORS setup.lua's MODEL_CONFIG
-- (Red = player1, Blue = player2), which is file-local to setup.lua and so
-- cannot be read from here. The two must agree: STANDEE_POOL_X_SIGN reads
-- the sign of the recorded origin x to decide whose pool a standee came
-- from, and Bridge.return_standee_to_origin sends defeated models back to
-- the slot recorded from this grid. Change one, change the other.
Bridge.STANDEE_POOL_GRID = {
    player1 = { start = { 16.5, 1.1, -17 }, dx = 2.5, dz = -2.5, columns = 6 },
    player2 = { start = { -16.5, 1.1, 17 }, dx = -2.5, dz = 2.5, columns = 6 },
}

-- How many tray slots deep the allocator will look before giving up. 20 rows
-- of 6; well past any plausible model count, and bounded so a saturated tray
-- cannot spin.
local STANDEE_TRAY_MAX_ROWS = 20

-- S179: how near (inches, centre to centre) an OFF-GRID recorded origin keeps a
-- tray slot occupied. Below a base diameter (~2.3" measured) so a model parked
-- in the slot cannot overlap the one standing there; above half the 2.5" pitch
-- would not matter, since an on-grid origin already marks its own slot.
Bridge.STANDEE_TRAY_CLEARANCE = 2.0

-- Slots handed out but not yet standing on the table. takeObject is
-- ASYNCHRONOUS: the model does not exist -- and so carries no origin GMNote
-- for the occupancy scan to see -- until its callback fires. Two takes in
-- the same frame would otherwise both pick the lowest free slot and stack
-- one model on top of the other. Entries are released in the take callback
-- and in both synchronous failure tails, after which the live scan sees the
-- model itself.
--
-- Bounded leak, accepted: a take that TTS confirms NEITHER way (no callback,
-- no error) keeps its reservation until the next GAME BOUNDARY. The cost is
-- one skipped tray slot -- cosmetic -- so it does not justify a Wait.time
-- expiry whose inline-by-default mock behaviour would make the in-flight
-- collision above untestable.
--
-- S35 review: "for the rest of the session" is what this used to say, and it
-- stopped being true the day `Setup.reset_for_new_game` made a second game
-- reachable without a reload. `Bridge.reset_session_caches` now clears this
-- (and `_deployed_card_slots`, the same shape against a row capped at twelve)
-- at every game start, so the leak is bounded by one game rather than by one
-- VM. Do not re-widen the claim without re-checking that clear.
-- Exposed under an underscore, like Bridge._deck_guids, so a spec can reset
-- it between tests.
---@type table<string, table<integer, boolean>>
Bridge._pool_pending_slots = Bridge._pool_pending_slots or {}

---@param grid table entry from Bridge.STANDEE_POOL_GRID
---@param index integer 0-based slot index, filled row by row
---@return table {x=,y=,z=}
local function _tray_slot_position(grid, index)
    local row = math.floor(index / grid.columns)
    local col = index % grid.columns
    return {
        x = grid.start[1] + col * grid.dx,
        y = grid.start[2],
        z = grid.start[3] + row * grid.dz,
    }
end

---Slot indices on `grid` that a model already reports as its origin. Read
---from the live table rather than tracked in State so it survives a reload
---and stays correct after Setup.place_models, which writes the same notes.
---@param grid table
---@return table<integer, boolean>
local function _occupied_tray_slots(grid)
    local occupied = {}
    if not getAllObjects then
        return occupied
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        return occupied
    end
    for _, obj in ipairs(all_objs) do
        local origin = _standee_origin(obj)
        if origin then
            local col = (origin.x - grid.start[1]) / grid.dx
            local row = (origin.z - grid.start[3]) / grid.dz
            local ci = math.floor(col + 0.5)
            local ri = math.floor(row + 0.5)
            -- Only count origins that land ON this grid: the other player's
            -- tray inverts both signs, so its slots read as negative here.
            if
                ci >= 0
                and ci < grid.columns
                and ri >= 0
                and math.abs(col - ci) < 0.25
                and math.abs(row - ri) < 0.25
            then
                occupied[ri * grid.columns + ci] = true
            elseif Bridge.STANDEE_TRAY_CLEARANCE > 0 then
                -- S179: an OFF-GRID origin (a Deck-Importer mini adopted where
                -- the importer tile dropped it, Setup.lay_out_imported_standees)
                -- blocks every slot whose centre is nearer than a base
                -- diameter, so a model parked later never lands on it.
                local clear = Bridge.STANDEE_TRAY_CLEARANCE
                for r = math.max(0, math.floor(row) - 1), math.floor(row) + 2 do
                    for c = math.max(0, math.floor(col) - 1), math.min(grid.columns - 1, math.floor(col) + 2) do
                        local sx = grid.start[1] + c * grid.dx
                        local sz = grid.start[3] + r * grid.dz
                        local dx, dz = sx - origin.x, sz - origin.z
                        if dx * dx + dz * dz < clear * clear then
                            occupied[r * grid.columns + c] = true
                        end
                    end
                end
            end
        end
    end
    return occupied
end

---Reserve the lowest free slot in `owner`'s model tray.
---@param owner string|nil "player1"/"player2"
---@return table|nil position {x=,y=,z=}
---@return integer|nil index  pass to _release_tray_slot when the take settles
local function _reserve_tray_slot(owner)
    local grid = Bridge.STANDEE_POOL_GRID[owner]
    if not grid then
        return nil, nil
    end
    local occupied = _occupied_tray_slots(grid)
    local pending = Bridge._pool_pending_slots[owner]
    if not pending then
        pending = {}
        Bridge._pool_pending_slots[owner] = pending
    end
    local limit = grid.columns * STANDEE_TRAY_MAX_ROWS
    local index = 0
    while index < limit and (occupied[index] or pending[index]) do
        index = index + 1
    end
    if index >= limit then
        return nil, nil
    end
    pending[index] = true
    return _tray_slot_position(grid, index), index
end

---@param owner string|nil
---@param index integer|nil
local function _release_tray_slot(owner, index)
    local pending = Bridge._pool_pending_slots[owner]
    if pending and index then
        pending[index] = nil
    end
end

---GUIDs of models `Bridge.take_standee_from_pool` took out of the REAL Miniature
---Pool (9cd3b2) and that are still OUT of it. Read by
---`Setup.teardown_previous_game` (sweep 3), which bags exactly these back into
---the pool and destroys every other stray standee it reaches -- a restored
---save's unpacked models, a Deck-Importer model taken from the importer's own
---pool CLONE -- rather than growing the real pool (S46 fix round 1, F4).
---
---NOT cleared by `Bridge.reset_session_caches` (S46 fix round 2, N2): the PLAY
---AGAIN chain resets TWICE, and a model the first teardown could not bag (pool
---missing, putObject failed) must still be recognised as the pool's by the
---second, or its origin marker gets it DESTROYED. The teardown removes an entry
---itself once it has bagged that model, or once the GUID no longer resolves.
---Not serialized: see `_sweep_pool_standees` for what a VM reload costs.
---@type table<string, boolean>
Bridge._pool_taken = Bridge._pool_taken or {}

---Take a mini for `card_name` out of the Miniature Pool and park it at
---`owner`'s next free model-tray slot, tagged with that slot as its origin.
---
---The GMNote is not decoration. Bridge.return_standee_to_origin parses it to
---send a defeated model home, and _standee_placement_rank parses it to tell
---a parked model from one a player stood on the battlefield. A model taken
---without one is claimable but unrankable and, on defeat, ends up in the
---pool bag via the fallback branch instead of back in the tray.
---
---**Never throws, callback fires exactly once.** Same contract as
---Bridge.take_deck_card_to_hand and Bridge.claim_standee_for_card: this is
---reachable from a decision callback running under a continuations drain
---(G1), so every exit -- including a fully faulted TTS -- resolves through
---`callback`, never as a raised error. `callback` defaults to a no-op.
---
---**Asynchronous.** TTS spawns the model on a later frame, so nothing is
---read off takeObject's synchronous return value; the callback resolves from
---inside takeObject's own callback_function. A caller must not assume the
---model exists when this function returns.
---
---Failure reasons (exact strings):
---  "no card_name given"
---  "no miniature pool configured"
---  "miniature pool '<guid>' not found"
---  "could not read the miniature pool"
---  "no '<card_name>' left in the miniature pool"
---  "no model tray for owner '<owner>'"
---  "takeObject failed: <err>"
---  "takeObject returned nil for '<card_name>'"
---  "takeObject callback received no model for '<card_name>'"
---@param card_name string CARD_DB name of the unit needing a model
---@param owner string|nil "player1"/"player2" -- picks the model tray
---@param callback fun(success: boolean, guid: string|nil, detail: string|nil, obj: userdata|nil)|nil
---  On success: (true, model_guid, model_name, model_object). The object is
---  handed back so the caller need not re-resolve it by GUID.
function Bridge.take_standee_from_pool(card_name, owner, callback)
    callback = callback or function() end
    local resolved = false
    ---One-shot latch: takeObject's callback_function and the synchronous
    ---post-call checks can both decide the outcome.
    local function finish(success, guid, detail, obj)
        if resolved then
            return
        end
        resolved = true
        callback(success, guid, detail, obj)
    end

    if type(card_name) ~= "string" or card_name == "" then
        finish(false, nil, "no card_name given")
        return
    end

    local pool_guid = Config.GUIDS and Config.GUIDS.miniature_pool
    if type(pool_guid) ~= "string" or pool_guid == "" or not getObjectFromGUID then
        finish(false, nil, "no miniature pool configured")
        return
    end
    local ok_pool, pool = pcall(getObjectFromGUID, pool_guid)
    if not ok_pool or not pool then
        finish(false, nil, "miniature pool '" .. pool_guid .. "' not found")
        return
    end

    local ok_contents, contents = pcall(function()
        return pool.getObjects()
    end)
    if not ok_contents or type(contents) ~= "table" then
        finish(false, nil, "could not read the miniature pool")
        return
    end

    -- Lowest nickname then lowest GUID, so repeated takes are deterministic
    -- (the lowest-numbered duplicate first) and match the claim scan's
    -- ordering rather than depending on bag order.
    local best = nil
    for _, info in ipairs(contents) do
        local name = info.nickname
        if type(name) ~= "string" or name == "" then
            name = info.name
        end
        local guid = info.guid
        if
            type(name) == "string"
            and type(guid) == "string"
            and guid ~= ""
            and Bridge.standee_name_matches(name, card_name)
        then
            if not best or name < best.name or (name == best.name and guid < best.guid) then
                best = { guid = guid, name = name }
            end
        end
    end
    if not best then
        finish(false, nil, "no '" .. card_name .. "' left in the miniature pool")
        return
    end

    local slot, slot_index = _reserve_tray_slot(owner)
    if not slot then
        finish(false, nil, "no model tray for owner '" .. tostring(owner) .. "'")
        return
    end

    local ok_take, taken = pcall(function()
        return pool.takeObject({
            guid = best.guid,
            position = { x = slot.x, y = slot.y, z = slot.z },
            rotation = { 0, 0, 0 },
            smooth = false,
            callback_function = function(model)
                _release_tray_slot(owner, slot_index)
                if not model then
                    finish(false, nil, "takeObject callback received no model for '" .. card_name .. "'")
                    return
                end
                -- Read identity off the spawned object, not off the bag
                -- listing: this is the first moment the model really exists.
                local guid = best.guid
                pcall(function()
                    local g = model.getGUID()
                    if type(g) == "string" and g ~= "" then
                        guid = g
                    end
                end)
                local name = best.name
                pcall(function()
                    local n = model.getName()
                    if type(n) == "string" and n ~= "" then
                        name = n
                    end
                end)
                -- Same format Setup.place_models writes, so both sources
                -- produce models the rest of the standee layer can read.
                pcall(function()
                    model.setGMNotes(string.format("origin:%.3f,%.3f,%.3f", slot.x, slot.y, slot.z))
                end)
                -- S46 F4: the ONE record of which models came out of the REAL
                -- pool, so the new-game teardown bags exactly these back and
                -- destroys every other stray standee instead of growing the pool.
                Bridge._pool_taken[guid] = true
                finish(true, guid, name, model)
            end,
        })
    end)
    if not ok_take then
        _release_tray_slot(owner, slot_index)
        finish(false, nil, "takeObject failed: " .. tostring(taken))
        return
    end
    if not taken then
        _release_tray_slot(owner, slot_index)
        finish(false, nil, "takeObject returned nil for '" .. card_name .. "'")
        return
    end
    -- Otherwise the callback_function above resolves `finish` once TTS
    -- confirms the spawn.
end

---Last resort for a claim that found no model on the table: source one from
---the Miniature Pool and place it exactly as a claimed standee would be.
---
---On failure it reports the caller's ORIGINAL scan reason verbatim rather
---than the pool's. The scan reasons are the documented contract of
---Bridge.claim_standee_for_card and are asserted by name; the pool is a
---silent extra attempt behind them, not a new outcome.
---@param card_name string
---@param owner string|nil
---@param target table {x=,y=,z=}
---@param scan_reason string the failure the table scan would have reported
---@param finish fun(success: boolean, guid: string|nil, detail: string|nil)
local function _claim_from_pool(card_name, owner, target, scan_reason, finish)
    local ok = pcall(function()
        Bridge.take_standee_from_pool(card_name, owner, function(success, guid, detail, obj)
            if not success or not obj then
                finish(false, nil, scan_reason)
                return
            end
            if not _place_claimed_standee(obj, target, owner, card_name) then
                finish(false, nil, scan_reason)
                return
            end
            finish(true, guid, detail)
        end)
    end)
    if not ok then
        finish(false, nil, scan_reason)
    end
end

---Claim an idle standee for a summoned unit and move it to `position`.
---
---This is the physical half of every non-deploy summon (Necromancy, Call
---Spellbound, Spells._deploy_unit). It does NOT spawn anything: it finds a
---model already on the table -- one whose name matches `card_name` and whose
---GUID is not bound to any live unit -- and relocates it. See the section
---header above for why nothing needs spawning.
---
---**Duplicate rule.** A standee is claimable only when NO entry in
---State.units (nor State.husks) holds its GUID. Defeat clears the
---State.units entry (combat.lua:1145), so a surviving entry means the model
---belongs to a unit that is alive on the table. Two copies of "Citadel
---Crossbowman", one alive and one in the discard: the alive copy's standee
---is skipped and the idle sibling is claimed. Both alive: no idle standee,
---clean failure, caller keeps its logical-only unit. A living unit's model
---is never stolen.
---
---**Preferences, never filters.** Candidates are RANKED, not excluded, on
---two further axes below. Excluding would turn a claim that would have
---succeeded into a failure, and failure costs the unit its model entirely --
---so the worst case of a bad rank is an odd-looking model, while the worst
---case of a bad filter is an invisible unit. Sort keys, in order:
---
---1. **Placement** (_standee_placement_rank): parked at its recorded tray
---   slot > position unknown > standing somewhere on the battlefield. A model
---   standing on the board that no unit claims is almost certainly a
---   hand-placed proxy for one of the summons Spells._deploy_unit still
---   raises logical-only; taking it silently strips that unit of its model
---   and leaves two units physically indistinguishable. Ranked FIRST because
---   it is the only tier whose violation loses information -- a wrong-pool
---   model is cosmetic, a stolen proxy is a lost unit.
---2. **Owner pool.** Both players can field the same card, and their standees
---   come from separate model trays on opposite sides of the table.
---   Setup.place_models records each model's tray slot in GMNotes
---   ("origin:x,y,z"), so the sign of the origin x says whose pool it came
---   from (STANDEE_POOL_X_SIGN). A mismatched or origin-less standee is still
---   eligible as a fallback.
---3. **Name, then GUID**, so repeated claims are deterministic (the lowest
---   numbered idle duplicate first) rather than dependent on getAllObjects'
---   enumeration order.
---
---**Miniature-pool fallback.** When the scan finds nothing usable, the model
---is SOURCED instead of found: Bridge.take_standee_from_pool takes a mini out
---of Config.GUIDS.miniature_pool, parks it at the owner's tray slot (writing
---the origin GMNote), and this function then places it like any other claim.
---That covers the Deck Importer / skip-seekers path, for which setup never
---places a single model. The fallback is silent on failure -- the reported
---reason is still the scan's, unchanged.
---
---**Never throws.** Same contract as Bridge.take_deck_card_to_hand: this is
---reachable from inside a decision callback running under a continuations
---drain, so every exit -- including a fully faulted TTS -- resolves through
---`callback`, exactly once (one-shot `finish` latch), and never as a raised
---error. `callback` defaults to a no-op.
---
---**`callback` may fire on a LATER frame.** The scan path is synchronous, but
---the pool fallback waits on TTS's takeObject callback. Callers must treat
---the result as asynchronous -- bind the GUID from inside the callback, never
---after the call returns. `Skills._claim_summoned_standee` already does.
---
---**Failure is a supported outcome, not an error.** A summoned token may
---genuinely have no model in the mod. On failure the caller keeps today's
---behaviour: a logical-only unit with a synthetic `guid = "guid_" .. uid`.
---That is the pre-existing state of every summon path, so a failed claim is
---a no-regression fallback rather than a broken summon.
---
---Failure reasons (exact strings):
---  "no card_name given"
---  "no position given for '<card_name>'"
---  "getAllObjects unavailable"           (headless / non-TTS host)
---  "could not enumerate table objects"
---  "no idle standee found for '<card_name>'"
---  "could not move any idle standee for '<card_name>'"
---@param card_name string CARD_DB name of the unit being summoned
---@param owner string|nil "player1"/"player2" -- drives facing + pool preference
---@param position table {x,y,z} or {x=,y=,z=} battlefield position
---@param callback fun(success: boolean, guid: string|nil, detail: string|nil)|nil
---  On success: (true, standee_guid, standee_name) -- bind unit.guid to the
---  GUID and rename the physical card to standee_name, exactly as
---  Bridge.place_unit does. On failure: (false, nil, reason).
---@param opts table|nil S179: `{ preferred_guid = <guid> }` -- the model the
---  seat itself dragged to `position` (Answer the Call). When it is still a
---  claimable candidate it sorts FIRST, ahead of the placement rank (it stands
---  on the battlefield, rank 3, which would otherwise put it last), and it is
---  set down IN PLACE: no flight, no return record. Not claimable (bound,
---  destroyed, renamed): ignored, the normal order applies.
function Bridge.claim_standee_for_card(card_name, owner, position, callback, opts)
    callback = callback or function() end
    local preferred = type(opts) == "table" and type(opts.preferred_guid) == "string" and opts.preferred_guid or nil
    local resolved = false
    ---One-shot latch: the scan, the placement loop and the exhausted-
    ---candidates tail can each decide the outcome -- `callback` still only
    ---ever fires once.
    local function finish(success, guid, detail)
        if resolved then
            return
        end
        resolved = true
        callback(success, guid, detail)
    end

    if type(card_name) ~= "string" or card_name == "" then
        finish(false, nil, "no card_name given")
        return
    end

    local target = _standee_target_position(position)
    if not target then
        finish(false, nil, "no position given for '" .. card_name .. "'")
        return
    end

    if not getAllObjects then
        finish(false, nil, "getAllObjects unavailable")
        return
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        finish(false, nil, "could not enumerate table objects")
        return
    end

    local claimed = _claimed_standee_guids()
    local want_sign = STANDEE_POOL_X_SIGN[owner]
    local candidates = {}
    for _, obj in ipairs(all_objs) do
        local candidate = _standee_claim_candidate(obj, card_name, claimed, preferred)
        if candidate then
            local origin = _standee_origin(obj)
            local same_pool = want_sign ~= nil
                and origin ~= nil
                and origin.x ~= 0
                and ((origin.x > 0) == (want_sign > 0))
            candidate.placement = _standee_placement_rank(obj, origin)
            -- S180 fix round (Q-A): ranked as parked, after a truly parked one
            candidate.returning = Bridge.is_returning(candidate.guid) and 1 or 0
            if preferred and candidate.guid == preferred then
                candidate.placement = 0
                candidate.in_place = true
            end
            candidate.pool = same_pool and 1 or 2
            table.insert(candidates, candidate)
        end
    end

    ---Sort keys in priority order -- see the doc block. GUID is unique, so
    ---this is a total order and the result never depends on table.sort's
    ---handling of ties.
    local function by_claim_priority(a, b)
        if a.placement ~= b.placement then
            return a.placement < b.placement
        end
        if a.pool ~= b.pool then
            return a.pool < b.pool
        end
        if a.returning ~= b.returning then
            return a.returning < b.returning
        end
        if a.name ~= b.name then
            return a.name < b.name
        end
        return a.guid < b.guid
    end
    table.sort(candidates, by_claim_priority)

    if #candidates == 0 then
        _claim_from_pool(card_name, owner, target, "no idle standee found for '" .. card_name .. "'", finish)
        return
    end

    ---Place the candidates from `k` on. S180 fix round (Q-A): a returning
    ---candidate is placed only once its glide home has landed
    ---(Bridge.when_returned) -- an engine move started during a native
    ---setPositionSmooth would fight it -- and is re-checked then (another
    ---claim may have bound it meanwhile).
    ---@param k integer
    local function place_from(k)
        for idx = k, #candidates do
            local candidate = candidates[idx]
            if not candidate.in_place and Bridge.is_returning(candidate.guid) then
                Bridge.when_returned(candidate.guid, function()
                    if _claimed_standee_guids()[candidate.guid] then
                        place_from(idx + 1)
                    else
                        place_from(idx)
                    end
                end)
                return
            end
            if _place_claimed_standee(candidate.obj, target, owner, card_name, candidate.in_place) then
                finish(true, candidate.guid, candidate.name)
                return
            end
            -- S179 fix round (P-D): the seat's own dropped model could not be kept
            -- (gone, or it refused the write): send it home BEFORE another model is
            -- claimed in its place, so it is never left on the board unclaimed.
            if candidate.in_place then
                pcall(Bridge.return_standee_to_origin, candidate.guid)
            end
        end
        _claim_from_pool(card_name, owner, target, "could not move any idle standee for '" .. card_name .. "'", finish)
    end
    place_from(1)
end

-- =========================================================
-- S179 / S180: the model a seat drags for a unit it deploys
-- (Answer the Call, Dimension Breach, Mind Harvest)
-- =========================================================

---Whose model tray a standee came from, by the sign of its recorded origin x
---(STANDEE_POOL_X_SIGN). nil without an origin, or on the x = 0 line.
---@param obj userdata
---@return string|nil player_key
function Bridge.standee_tray_owner(obj)
    local origin = _standee_origin(obj)
    if not origin or origin.x == 0 then
        return nil
    end
    for pk, sign in pairs(STANDEE_POOL_X_SIGN) do
        if (origin.x > 0) == (sign > 0) then
            return pk
        end
    end
    return nil
end

---@param obj userdata
---@param card_name string
---@param owner string
---@param claimed table<string, boolean>
---@return boolean ok
---@return string|nil why "not_standee" | "no_guid" | "unit" | "claimed" | "name" | "owner"
local function _deploy_standee_ok(obj, card_name, owner, claimed)
    if not Bridge.is_standee_object(obj) then
        return false, "not_standee"
    end
    local ok_guid, guid = pcall(function()
        return obj.getGUID()
    end)
    if not ok_guid or type(guid) ~= "string" or guid == "" then
        return false, "no_guid"
    end
    if Bridge.find_unit_by_guid and Bridge.find_unit_by_guid(guid) then
        return false, "unit"
    end
    if claimed[guid] then
        return false, "claimed"
    end
    local ok_name, name = pcall(function()
        return obj.getName()
    end)
    if not ok_name or not Bridge.standee_name_matches(name, card_name) then
        return false, "name"
    end
    if Bridge.standee_tray_owner(obj) ~= owner then
        return false, "owner"
    end
    return true, nil
end

---Is `obj` a model the unit-drag drop door accepts for `card_name`: a
---standee (Bridge.is_standee_object), no unit's, husk's or terrain piece's
---(the claim scan's registries), named for the card (Bridge.standee_name_matches,
---duplicates' " 2" suffix and aliases included) and from `owner`'s tray (its
---recorded origin, Bridge.standee_tray_owner). Where it stands now does not
---matter: the seat just dragged it. Never throws.
---@param obj userdata
---@param card_name string
---@param owner string "player1" | "player2"
---@return boolean ok
---@return string|nil why
function Bridge.deploy_standee_ok(obj, card_name, owner)
    local ok, res, why = pcall(_deploy_standee_ok, obj, card_name, owner, _claimed_standee_guids())
    if not ok then
        return false, "fault"
    end
    return res, why
end

---The GUID of an idle model of `card_name` in `owner`'s tray (the door's rule,
---Bridge.deploy_standee_ok), the first one getAllObjects lists; nil when
---there is none. Only its existence is read (the HUD sentence, the marker
---fallback): the door accepts ANY such model, and the resolver claims the one
---dropped. Never throws.
---@param card_name string
---@param owner string
---@return string|nil guid
function Bridge.idle_standee_for(card_name, owner)
    if type(card_name) ~= "string" or not getAllObjects then
        return nil
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        return nil
    end
    local claimed = _claimed_standee_guids()
    for _, obj in ipairs(all_objs) do
        local ok, res = pcall(_deploy_standee_ok, obj, card_name, owner, claimed)
        if ok and res then
            local ok_g, guid = pcall(function()
                return obj.getGUID()
            end)
            if ok_g and type(guid) == "string" then
                return guid
            end
        end
    end
    return nil
end

---S179: may an ORIGIN-LESS model standing at `pos` be adopted into
---`player_key`'s tray where it stands? Off the battlefield (Config.
---BATTLEFIELD_BOUNDS) in that seat's own quadrant -- Red x > 0, z < 0; Blue
---x < 0, z > 0 -- which is where the seat's Deck Importer tile lays its minis
---out (mod_extracts/new_importer_script.lua:145, deck_spawner_script.lua:148).
---Shared by Setup.lay_out_imported_standees and Answer the Call's drop door.
---@param player_key string
---@param pos table {x,y,z} or {x=,y=,z=}
---@return boolean
function Bridge.adoptable_tray_spot(player_key, pos)
    if type(pos) ~= "table" then
        return false
    end
    local x, z = pos.x or pos[1], pos.z or pos[3]
    if type(x) ~= "number" or type(z) ~= "number" then
        return false
    end
    local b = Config.BATTLEFIELD_BOUNDS or { min_x = -15, max_x = 15, min_z = -15, max_z = 15 }
    local off_field = x < b.min_x or x > b.max_x or z < b.min_z or z > b.max_z
    local side = (player_key == "player1") and 1 or -1
    return off_field and x * side > 0 and z * side < 0
end

---Write `pos` as an origin-less model's tray origin (the GMNote
---Setup.place_models writes). Never throws.
---@param obj userdata
---@param pos table
---@return boolean done
function Bridge.adopt_standee_origin(obj, pos)
    local x, y, z = pos.x or pos[1], pos.y or pos[2], pos.z or pos[3]
    return pcall(function()
        obj.setGMNotes(string.format("origin:%.3f,%.3f,%.3f", x, type(y) == "number" and y or 1.1, z))
    end)
end

---S179 / S180: the GMNotes tag a dragged unit model (Answer the Call,
---Dimension Breach, Mind Harvest) carries from its accepted drop until the
---resolver claims it (or the cast ends without it). The one record of the
---hand-off that survives a reload: Spells.sweep_stranded_unit_standees sends a
---tagged model nobody claimed back to its tray slot. Appended after the
---origin, which _standee_origin's pattern stops short of.
Bridge.DEPLOY_TAG = ";deploy:pending"
---S180: the S179 build's tag, when that drag was Answer the Call's alone. Still
---read and stripped, so a save made with that build is swept too.
Bridge.LEGACY_DEPLOY_TAG = ";reinforce:pending"

---Does a GMNotes string carry the hand-off tag (either spelling)?
---@param notes string|nil
---@return boolean
function Bridge.has_deploy_tag(notes)
    if type(notes) ~= "string" then
        return false
    end
    return notes:find(Bridge.DEPLOY_TAG, 1, true) ~= nil or notes:find(Bridge.LEGACY_DEPLOY_TAG, 1, true) ~= nil
end

---Add (`on`) or remove the hand-off tag on the model `guid`. Never throws.
---@param guid string|nil
---@param on boolean
---@return boolean done
function Bridge.tag_deploy_standee(guid, on)
    if type(guid) ~= "string" or guid == "" or not getObjectFromGUID then
        return false
    end
    local done = false
    pcall(function()
        local obj = getObjectFromGUID(guid)
        if not obj then
            return
        end
        local notes = obj.getGMNotes() or ""
        local plain = notes:gsub(";deploy:pending", ""):gsub(";reinforce:pending", "")
        obj.setGMNotes(on and (plain .. Bridge.DEPLOY_TAG) or plain)
        done = true
    end)
    return done
end

---Find a card in the player's hand zone by CARD_DB name and physically
---move it to the discard pile. Returns true on match. Caller is responsible
---for keeping the logical State.players[pk].hand list in sync (via
---Phases._discard_from_hand or similar).
---
---⚠️ NINE PRODUCTION CALL SITES, NOT ONE (S42 review round F4). This block used
---to read "Used by Spelleater Mask (Actions.use_spelleater)", a single-caller
---framing that predates every mirror S40-S42 added:
--- * `Actions.use_spelleater` (actions.lua ~2509) -- the original, and still the
---   reason this exists: a HUD-initiated discard has no drag, so the spell-drop
---   GUID capture path (`Bridge.capture_spell_drop`) never runs;
--- * Relentless Surge, Liastrum Transmuter, Andravon's Protection and Soul
---   Tethering (legacies.lua ~256 / ~915 / ~1848 / ~4768);
--- * Chaotic Bargain's compelled discard (spells.lua ~4463);
--- * Jinx (templates.lua ~518);
--- * the local `park()` closure inside `Phases._mirror_deck_card_to_battlefield`
---   (its discard leg; phases.lua, search the function name);
--- * `Bridge._on_card_discarded_reactive_swift` (below, search the name), the one
---   event-driven caller.
---SEVERAL RUN UNDER A CONTINUATIONS DRAIN OR AHEAD OF A TERMINAL, which is the
---fact a reader here most needs: the four legacies sites sit inside
---`Combat.apply_damage`'s drain and reach their chain-back only below this call,
---and Spelleater / Chaotic Bargain both stand ahead of state writes and a
---resolver callback.
---
---⚠️ BEST-EFFORT, BUT NOT THROW-FREE. Everything this body does to the hand
---objects is pcall'd -- the `Player[color]` index, `getHandObjects()`, the name
---read (`_resolve_card_obj_name` pcalls every accessor), `setLock`,
---`setPosition`, `setRotation` -- so the ordinary failures return `false`
---quietly. The TAIL IS NOT: `Bridge.move_card_to_discard` runs unwrapped and
---calls `getObjectFromGUID` plus `_place_card_obj_in_discard` on live userdata.
---So callers on a path to a terminal wrap it themselves: `guarded_bridge_call`
---in legacies.lua (:47), an inline pcall + amber beacon in actions.lua and
---spells.lua. The bare sites above are the ones nothing downstream depends on.
---@param player_key string "player1" or "player2"
---@param card_name string Card name as it appears in CARD_DB
---@return boolean moved True when a matching card was found and dispatched
---@return string|nil why S92: on false, "not_found" (the seat's hand zone was
---  READ and holds no such card -- the one miss a retry can fix, since the zone
---  updates on a physics tick), "no_table" (no readable hand zone: a headless
---  fixture) or "no_seat" (no such seat / colour)
---@param opts table|nil S92 fix round: `{ arrived_before = n }` -- skip a card
---  the engine placed into a hand AFTER arrival stamp `n`
---  (`Bridge._hand_arrival_counter`, read by the caller at its FIRST try), so a
---  retry can never take a copy that was drawn after the discard was asked for.
---  Independently of opts, a card this function already lifted out of a hand in
---  the last few seconds (`Bridge._hand_discards_in_flight`) is never taken
---  again: the hand zone still lists it until its next physics tick, and two
---  same-name discards in one tick must hit two cards.
function Bridge.discard_hand_card_by_name(player_key, card_name, opts)
    -- Phase 2H-37 diagnostic instrumentation: prints at each early-return so
    -- the failing branch is visible in the TTS chat log. The Spelleater
    -- discard is verified, so this is gated off behind Config.DEBUG_BEACONS
    -- (config.lua) rather than deleted — flip the flag and rebuild to get the
    -- branch trace back.
    local function dbg(msg)
        if Config.DEBUG_BEACONS and printToAll then
            printToAll("[Bridge.discard_hand_card_by_name] " .. msg, { r = 1, g = 0.7, b = 0.2 })
        end
    end

    local player = State.players and State.players[player_key]
    if not player then
        dbg("no State.players[" .. tostring(player_key) .. "]")
        return false, "no_seat"
    end
    local color = player.color
    if not color then
        dbg("player " .. tostring(player_key) .. " has no .color set in State")
        return false, "no_seat"
    end
    if not _G.Player then
        dbg("global Player is nil (not in TTS?)")
        return false, "no_table"
    end
    -- TTS exposes Player as userdata, not a Lua table — don't gate on type().
    local ok_pc, pc = pcall(function()
        return Player[color]
    end)
    if not ok_pc or not pc then
        dbg("Player[" .. tostring(color) .. "] is nil")
        return false, "no_table"
    end
    local ok_hand, hand_objs = pcall(function()
        return Player[color].getHandObjects()
    end)
    if not ok_hand then
        dbg("Player[" .. tostring(color) .. "].getHandObjects() raised an error")
        return false, "no_table"
    end
    if type(hand_objs) ~= "table" then
        dbg("Player[" .. tostring(color) .. "].getHandObjects() returned " .. type(hand_objs))
        return false, "no_table"
    end
    -- S147: a cast whose card is still in the hand zone (a bot's cast, or any
    -- cast that arms Bridge.capture_spell_drop without a drag) has a same-name
    -- copy the cast's own terminal will move by GUID. Scan the OTHER copies
    -- first, the armed one last, so this discard and that terminal never hit
    -- the same card while a second copy stays in the hand. With no other copy
    -- the armed card is still taken (a stale capture cannot block a discard).
    local armed = Bridge._pending_spell_drop
    local armed_guid = type(armed) == "table" and armed.player_key == player_key and armed.guid or nil
    local scan = hand_objs
    if armed_guid then
        scan = {}
        local held = {}
        for _, card in ipairs(hand_objs) do
            local ok_g, g = pcall(function()
                return card.getGUID()
            end)
            if ok_g and g == armed_guid then
                held[#held + 1] = card
            else
                scan[#scan + 1] = card
            end
        end
        for _, card in ipairs(held) do
            scan[#scan + 1] = card
        end
    end
    local seen_names = {}
    for _, card in ipairs(scan) do
        local name = _resolve_card_obj_name(card)
        table.insert(seen_names, tostring(name))
        if name == card_name then
            local ok_guid, guid = pcall(function()
                return card.getGUID()
            end)
            local skip = false
            if ok_guid and type(guid) == "string" and guid ~= "" then
                local in_flight = type(Bridge._hand_discards_in_flight) == "table" and Bridge._hand_discards_in_flight
                local seqs = type(Bridge._hand_arrival_seq) == "table" and Bridge._hand_arrival_seq
                local before = type(opts) == "table" and opts.arrived_before or nil
                skip = (in_flight and in_flight[guid])
                    or (before and seqs and seqs[guid] and seqs[guid] > before)
                    or false
            end
            if skip then
                dbg("skipping '" .. card_name .. "' " .. tostring(guid) .. ": already discarded or arrived later")
            elseif ok_guid and type(guid) == "string" and guid ~= "" then
                -- Hand-zone-owned cards are auto-arranged by TTS: a plain
                -- setPositionSmooth(target) animation gets intercepted and
                -- the card snaps back to its slot before it leaves the
                -- zone bounds. Live report 2026-05-16: Spelleater discard
                -- appeared to move and then reappeared in the same hand
                -- slot. Workaround: instant setPosition to lift the card
                -- out of the zone first, THEN delegate to move_card_to_discard
                -- (which uses setPositionSmooth) so the final placement
                -- still animates onto the pile. The unlock + face-down
                -- setRotation here mirror move_card_to_discard's tail; the
                -- redundant setPositionSmooth there is harmless because
                -- the card is already outside the zone by then.
                -- S216 (Graft): `opts.to_banish` sends the card to the BANISH pile instead (a hand banish; the
                -- caller has already put it on the logical banish pile).
                local to_banish = type(opts) == "table" and opts.to_banish == true
                local base = (to_banish and BANISH_POSITIONS[player_key])
                    or DISCARD_POSITIONS[player_key]
                    or { 0, 1.05, 0 }
                local pdata = State.players[player_key]
                local stack = 0
                if pdata and to_banish then
                    stack = #(pdata.banish or {})
                elseif pdata then
                    stack = #(pdata.discard or {})
                end
                local target = { x = base[1], y = base[2] + stack * 0.15, z = base[3] }
                pcall(function()
                    card.setLock(false)
                end)
                pcall(function()
                    card.setPosition(target)
                end)
                pcall(function()
                    card.setRotation({ x = 0, y = 180, z = 0 })
                end)
                Bridge._mark_hand_discard(guid)
                if to_banish then
                    Bridge.move_card_to_banish(player_key, guid)
                else
                    Bridge.move_card_to_discard(player_key, guid)
                end
                return true
            else
                -- Match without readable GUID: keep looping in case a duplicate
                -- card in hand has a readable GUID.
                dbg("matched card '" .. card_name .. "' but could not read its GUID; continuing")
            end
        end
    end
    dbg(
        "no card matching '"
            .. tostring(card_name)
            .. "' in "
            .. tostring(color)
            .. " hand of "
            .. tostring(#hand_objs)
            .. " card(s) — saw: ["
            .. table.concat(seen_names, ", ")
            .. "]"
    )
    return false, "not_found"
end

---S92 fix round: GUIDs `discard_hand_card_by_name` lifted out of a hand in the
---last `Bridge.HAND_DISCARD_HOLD_SECONDS`, and the arrival stamps
---`Bridge._place_card_obj_in_hand` writes (a monotonic counter per GUID).
Bridge._hand_discards_in_flight = {}
Bridge._hand_arrival_seq = {}
Bridge._hand_arrival_counter = 0
Bridge.HAND_DISCARD_HOLD_SECONDS = 3

---Remember a hand card just lifted to the discard, for HAND_DISCARD_HOLD_SECONDS.
---@param guid string
function Bridge._mark_hand_discard(guid)
    if type(Bridge._hand_discards_in_flight) ~= "table" then
        Bridge._hand_discards_in_flight = {}
    end
    Bridge._hand_discards_in_flight[guid] = true
    if Wait and Wait.time then
        Wait.time(function()
            if type(Bridge._hand_discards_in_flight) == "table" then
                Bridge._hand_discards_in_flight[guid] = nil
            end
        end, Bridge.HAND_DISCARD_HOLD_SECONDS)
    end
end

---S92 (RP-10): the seconds between the retries of a physical table move. The
---shape is `Phases._mirror_deck_card_to_battlefield`'s `park()`: one immediate
---attempt, then a `Wait.time` backstop per entry here -- three tries spanning
---the ~2 s a card needs to finish a smooth move, merge into a pile or be
---re-laid-out by a hand zone on its next physics tick.
Bridge.RETRY_DELAYS = { 1, 1 }

---Retry a physical table move before giving up on it.
---
---`attempt()` answers `true` (done), `"skip"` (stop, and say nothing: there is
---no table to mirror, e.g. a headless fixture) or anything else (missed: try
---again). A throw counts as a miss. Once every delay in `Bridge.RETRY_DELAYS`
---is spent, `on_exhausted()` runs once -- that is where the caller prints its
---chat line and raises `State.note_attention`. Without `Wait.time` there is
---nothing to wait with, so a first miss is final.
---
---The deferred tries are epoch-gated (State.epoch_gate): a retry scheduled in
---one game never touches the next game's table.
---
---Never throws (`on_exhausted` is pcall'd too).
---@param attempt fun(): any
---@param on_exhausted fun()|nil
---@param delays number[]|nil defaults to Bridge.RETRY_DELAYS
function Bridge.retry_physical(attempt, on_exhausted, delays)
    delays = delays or Bridge.RETRY_DELAYS or {}
    local same_game = (State and State.epoch_gate) and State.epoch_gate() or function()
        return true
    end
    local function give_up()
        if on_exhausted then
            pcall(on_exhausted)
        end
    end
    local function try(i)
        local ok, res = pcall(attempt)
        if ok and (res == true or res == "skip") then
            return
        end
        local wait = delays[i]
        if not wait or not (Wait and Wait.time) then
            give_up()
            return
        end
        Wait.time(function()
            if same_game() then
                try(i + 1)
            end
        end, wait)
    end
    try(1)
end

---A seat's colour word for a chat line ("Red"), the key when it has none.
---@param player_key string|nil
---@return string
function Bridge.seat_word(player_key)
    local p = State and State.players and State.players[player_key]
    return tostring((p and p.color) or player_key)
end

---S92 (RP-10, rows 1-3): `Bridge.discard_hand_card_by_name` with the retry and
---the attention it was missing.
---
---🔴 THE THREE CALLERS (Spelleater, Chaotic Bargain, Demand Confession) USED TO
---IGNORE THE RETURN VALUE. A `false` -- the card not yet in `getHandObjects()`,
---because a hand zone only re-reads its contents on a physics tick -- was
---SILENT, while their "the card is still in your hand bar" line fired only on a
---THROW, which comes from `move_card_to_discard`'s unwrapped tail AFTER
---`setPosition` had already lifted the card out of the hand: the line was
---false in exactly the case it fired. Now:
---  * true -> done;
---  * false + "not_found" -> retried (Bridge.retry_physical); spent -> the
---    "still in your hand bar" line, which is now TRUE, plus an attention
---    ("retry_failed");
---  * false + any other reason -> silent, as before: there is no readable hand
---    zone (a headless fixture), so there is nothing to mirror or to retry;
---  * a throw -> no retry (the card has probably already left the hand), an
---    honest line ("it may be between the hand and the pile") and an attention
---    ("desync").
---State's half (the logical discard) is the caller's and has already run.
---Never throws; asynchronous when it retries.
---
---S92 fix round: the arrival stamp is read ONCE, at the first try, and every
---try passes it as `arrived_before`: a same-name copy the engine drew into the
---hand after this discard was asked for (Chaotic Bargain discards, then draws)
---is never the card a retry takes -- that would hide a real desync behind a
---second one.
---@param player_key string
---@param card_name string
---@param source string chat prefix / attention source, e.g. "Spelleater"
---@param opts table|nil `{ believed = string, line = fun(seat): string, to_banish = boolean }` --
---  what State believes and the exhausted chat line, for a caller whose card is
---  not simply "in the discard pile" (the summon residue); S219 (R5): `to_banish`
---  sends the card to the seat's BANISH pile (a hand banish, Graft), and the
---  lines name that pile
function Bridge.discard_hand_card_with_retry(player_key, card_name, source, opts)
    source = tostring(source or "Engine")
    opts = type(opts) == "table" and opts or {}
    local seat = Bridge.seat_word(player_key)
    local pile = (opts.to_banish == true) and "banish pile" or "discard pile"
    local believed = opts.believed or ("in " .. seat .. "'s " .. pile .. ", not in the hand")
    local stamp = { arrived_before = Bridge._hand_arrival_counter or 0, to_banish = (opts.to_banish == true) or nil }
    local function raise_attention(class)
        if State and State.note_attention then
            State.note_attention({
                source = source,
                card = card_name,
                seat = player_key,
                class = class,
                believed = believed,
            })
        end
    end
    local function attempt()
        local ok, moved, why = pcall(Bridge.discard_hand_card_by_name, player_key, card_name, stamp)
        if not ok then
            if printToAll then
                printToAll(
                    "["
                        .. source
                        .. "] the physical discard of "
                        .. tostring(card_name)
                        .. " faulted ("
                        .. tostring(moved)
                        .. ") -- it may be between "
                        .. seat
                        .. "'s hand and the "
                        .. pile
                        .. ". Check the pile and move it there by hand if it is not.",
                    { 1, 0.5, 0.5 }
                )
            end
            raise_attention("desync")
            return "skip"
        end
        if moved == true then
            return true
        end
        if why ~= "not_found" then
            return "skip"
        end
        return false
    end
    Bridge.retry_physical(attempt, function()
        if printToAll then
            local line = type(opts.line) == "function" and opts.line(seat)
                or (
                    "["
                    .. source
                    .. "] "
                    .. tostring(card_name)
                    .. " is still in "
                    .. seat
                    .. "'s hand bar after "
                    .. tostring(#(Bridge.RETRY_DELAYS or {}) + 1)
                    .. " tries -- the engine has it in the "
                    .. pile
                    .. "; move it to the "
                    .. pile
                    .. " by hand."
                )
            printToAll(line, { 1, 0.5, 0.5 })
        end
        raise_attention("retry_failed")
    end)
end

---Rebuild State.players[pk].hand from the physical hand-zone contents.
---Reads each card via CardID → CARD_ID_MAP → CARD_DB; anything unresolvable
---is skipped (with a warning) rather than producing phantom entries.
---
---S28 #4 -- THIS HAD NEVER RUN ONCE. The seat gate used to read
---`type(_G.Player) ~= "table"`, and in TTS `Player` is USERDATA, so the gate
---was unconditionally true and the function returned 0 for its entire life.
---Two siblings in this same file had already been repaired for exactly that
---(`Bridge.discard_hand_card_by_name`, `_deployed_take_from_hand`); this now
---copies their shape rather than inventing a third — a bare `if not _G.Player`
---plus a pcall-wrapped index, because indexing userdata is what actually has
---to be attempted and can actually throw.
---
---🔴 IT HAS NO PRODUCTION CALLER, AND THAT IS THE INTENDED OUTCOME — not an
---oversight, and not an invitation to find it one. Both call sites it once had
---are gone: main.lua's pre-prompt hook (deleted in Stage C — it fired on every
---hand-sensitive decision, i.e. exactly when a card is most likely to be
---mid-flight out of the hand zone, so it adopted a hand SHORT by one card as
---truth; a short hand is not an empty hand, so no zero-guard catches it), and
---`Bridge.detect_zone_card`'s speculative drag-time recovery (deleted in the
---S28 Wave 2 fix round — the full reasoning is at that call site's headstone in
---`Bridge.detect_zone_card`, and it is worth reading before adding a caller).
---
---What it IS: a sound MANUAL repair tool — for live driving through the bridge,
---for a debug console, for a future explicit "my hand is wrong" player action.
---Rebuilding the hand from the physical zone is only ever correct when a human
---has decided the logical list is the wrong one AND no card is in flight.
---Neither condition can be inferred from inside an event handler, which is what
---both deleted callers tried to do.
---
---Live evidence for the modesty — driving the mod's own startup chain in S28,
---the logical and physical hands matched 7/7 with this function returning 0
---throughout. There is no known desync for it to repair.
---@param player_key string "player1" or "player2"
---@return integer cards_resynced
function Bridge.resync_hand_from_physical(player_key)
    local player = State.players[player_key]
    if not player then
        return 0
    end
    local color = player.color
    if not color or not _G.Player then
        return 0
    end
    -- TTS exposes Player as userdata, not a Lua table — don't gate on type().
    local ok_seat, seat = pcall(function()
        return Player[color]
    end)
    if not ok_seat or not seat then
        return 0
    end
    local ok_hand, hand_objs = pcall(function()
        return Player[color].getHandObjects()
    end)
    if not ok_hand or type(hand_objs) ~= "table" then
        return 0
    end

    local new_hand = {}
    for _, card in ipairs(hand_objs) do
        local name = _resolve_card_obj_name(card)
        if name and (not CARD_DB or CARD_DB[name]) then
            table.insert(new_hand, name)
            local ok_guid, guid = pcall(function()
                return card.getGUID()
            end)
            if ok_guid and type(guid) == "string" and guid ~= "" then
                Bridge._card_owners[guid] = player_key
            end
        else
            printToAll(
                "[Bridge.resync_hand] skipped unresolvable "
                    .. color
                    .. " hand card"
                    .. (name and (" '" .. name .. "'") or ""),
                { r = 1, g = 0.6, b = 0.3 }
            )
        end
    end
    -- 🔴 REWRITE IN PLACE. `player.hand = new_hand` would REPLACE the table,
    -- and the hand table's IDENTITY is load-bearing. FOUR places capture it
    -- into a pending decision's context as a LIVE ALIAS, and each says so in
    -- its own comment:
    --   * `bidding.lua`'s mulligan context (`hand = player.hand`),
    --   * `effects/templates.lua` ("Live ALIAS of the hand ... the UI reads it
    --     at render time"),
    --   * `effects/legacies.lua` ("Live alias of the hand, so the card-pick
    --     panel renders what the player actually holds at click time"),
    --   * and the discard/jinx picker context alongside it.
    -- `ui.lua` is not a capture site -- it is the READER, in two places, and it
    -- PREFERS `ctx.hand` over a fresh lookup ("ctx.hand is a live ALIAS ... so
    -- the fallback resolves to the same table").
    -- Replacing the table orphans every one of them, so a hand picker already
    -- raised would re-render against a hand that is no longer the player's.
    --
    -- (An earlier draft of this comment said "three places" and miscounted
    -- `ui.lua` as one of them. Corrected by the S28 Wave 2 independent
    -- verifier; the extra site only strengthens the argument.)
    --
    -- This was harmless for the whole life of the function because its
    -- `type(_G.Player) ~= "table"` gate could never pass in TTS, so it never
    -- ran. S28 Stage C repaired that gate, which is what makes the identity
    -- question real. Found by the S28 Wave 2 cross-stage drift pass, which
    -- also falsified the claim that "every reader indexes through
    -- State.players[pk].hand".
    --
    -- 🔴 The nil guard is NOT decoration. The replaced `player.hand = new_hand`
    -- was nil-safe by accident -- it assigned over whatever was there. The
    -- in-place rewrite INDEXES, so `#player.hand` on a seat whose hand has not
    -- been initialised throws outright:
    --   attempt to get length of a nil value (field 'hand')
    -- State.init() does create the field, but a seat rebuilt from a partial
    -- save, a spec fixture, or debug_spawn's own path (which carries the same
    -- `player.hand = player.hand or {}` line for the same reason) need not
    -- have it. Throwing here would take down whatever manual repair called us.
    player.hand = player.hand or {}
    for i = #player.hand, 1, -1 do
        player.hand[i] = nil
    end
    for i = 1, #new_hand do
        player.hand[i] = new_hand[i]
    end
    return #new_hand
end

---Rebuild State.players[pk].deck from the physical deck object's contained
---objects, top-down. Keeps the logical deck in sync with whatever order
---the physical Deck is actually in — necessary after operations that
---change physical order (shuffle, putObject) because an independent
---logical shuffle would give a different random order, and subsequent
---draws would then pop a different card from each side.
---
---⚠️ THE REBUILD IS WHOLESALE, and that is the fact the whole of S38 rests on:
---the assignment at the bottom REPLACES the engine's list, so a card the engine
---lists and the box does not is DELETED, and a card the box holds and the engine
---does not is MINTED. Safe only while the two agree; see
---Phases.shuffle_deck_if_synced for the guard that establishes that first.
---@param player_key string
---@param deck_obj userdata The physical Deck TTS object
---@return boolean true if the logical deck was rebuilt from readable physical state
local function _resync_logical_deck_from_physical(player_key, deck_obj)
    if not deck_obj then
        return false
    end
    local ok, data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok or type(data) ~= "table" then
        return false
    end
    local contained = data.ContainedObjects
    if type(contained) ~= "table" or #contained == 0 then
        -- Physical deck had no readable contents — don't wipe logical state
        -- (happens in unit tests with bare mock decks, and as a safety net
        -- against any transient TTS read failure).
        return false
    end
    local new_deck = {}
    for _, card_info in ipairs(contained) do
        table.insert(new_deck, _deck_row_name(card_info))
    end
    State.players[player_key].deck = new_deck
    return true
end

---Rebuild a player's LOGICAL deck from the physical one, without shuffling.
---
---The public door onto _resync_logical_deck_from_physical, added in S37 for the
---one operation whose physical outcome is not fully determined by the engine:
---Rewrite Destiny's `both_bottom` drops two cards below the deck at once and
---TTS physics decides which lands lower. The card permits either, so rather
---than fight the race the caller reconciles to whatever happened -- physical is
---authoritative, the same doctrine Bridge.shuffle_deck states in its own doc.
---
---⚠️ REFUSES rather than guesses when the two sides do not even agree on a card
---COUNT, because during a drop-below merge the taken cards are genuinely absent
---from ContainedObjects: resyncing then would delete them from the engine's list
---outright, which is far worse than the order disagreement it is trying to fix.
---Callers schedule this behind a settle delay and accept a `false` as "not yet".
---Never throws.
---@param player_key string
---@param expected_count? integer if given, refuse unless the physical deck holds
---  exactly this many cards
---@return boolean resynced
function Bridge.resync_logical_deck(player_key, expected_count)
    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve or not deck_obj then
        return false
    end
    if expected_count then
        local ok_data, data = pcall(function()
            return deck_obj.getData()
        end)
        if not ok_data or type(data) ~= "table" or type(data.ContainedObjects) ~= "table" then
            return false
        end
        if #data.ContainedObjects ~= expected_count then
            return false
        end
    end
    local ok_sync, synced = pcall(_resync_logical_deck_from_physical, player_key, deck_obj)
    return ok_sync and synced == true
end

---Shuffle a player's deck (logical + physical).
---Physical shuffle is authoritative when readable — after it completes,
---the logical deck is rebuilt from the physical's new ContainedObjects
---order. An independent Fisher-Yates on the logical side would produce
---a different random order; before S40 a subsequent Bridge.draw_card then
---popped a different card name than the physical top card reaching the hand
---zone (it takes by NAME now, but Phases._peek_top and the top-reorder
---primitives still read POSITION, and the resync below rebuilds the engine
---list wholesale from the box)
---(observed: after mulligan, detect_zone_card could not match the card
---dropped into the bid zone to any State.players[pk].hand entry, and
---raised "Unrecognized card"). When no physical deck is available (unit
---tests), falls back to a logical-only shuffle so state still changes.
---@param player_key string
function Bridge.shuffle_deck(player_key)
    local deck_obj = Bridge._resolve_deck(player_key)
    if deck_obj then
        local ok_sh, err_sh = pcall(function()
            deck_obj.shuffle()
        end)
        if not ok_sh then
            printToAll("[Bridge] shuffle failed for " .. player_key .. ": " .. tostring(err_sh), { 1, 0.5, 0.5 })
        end
        if _resync_logical_deck_from_physical(player_key, deck_obj) then
            return
        end
    end
    Phases._shuffle_deck(player_key)
end

---Physically move the top card of a player's deck to the bottom, mirroring
---the engine's `table.remove(deck,1); table.insert(deck, removed)` reorder
---(e.g. Death's Whisper's "place on bottom" choice). Without this, the
---engine deck and the physical TTS deck permanently desync the moment a
---"look at top, may bottom it" effect fires: the engine's new top card and
---the physical deck's top card are no longer the same card, so the next
---peek reads the wrong card and the next resync re-minits the order (before
---S40 the next Bridge.draw_card dealt the wrong physical card too; it takes
---by NAME now).
---
---Live-verified mechanism (2026-08-04 bridge probe against a real 19-card
---face-down player deck, GUID 686312, run twice):
---`deck.takeObject({ top = true, position = <BELOW the deck>, smooth =
---false })`. TTS's own physics merges the taken top card back into the
---BOTTOM of the deck, because it lands below the deck instead of above it
----- `deck.putObject(card)` (used for the reverse direction, see
---Bridge._reinsert_taken_card_into_deck) inserts at the TOP when the card
---is staged above the deck; dropping BELOW instead is what sends it to the
---bottom. Both runs preserved the card count, and the deck's own GUID never
---changed -- no destroyObject, no spawnObjectData, no respawn callback, no
---duplicate-deck risk, no face-up leak. This replaces the old
---getData()/manual-reorder/destroyObject/spawnObjectData rebuild (which
---existed only because putObject/group() were believed -- incorrectly -- not
---to work for this) entirely.
---
---No-op when there's nothing to reorder: no physical deck, a degenerate
---single-card "deck" (TTS collapses a 1-card Deck into a Card object with
---no ContainedObjects), or fewer than 3 contained cards. Never throws --
---Death's Whisper calls this from inside a decision callback running under
---a continuations drain (G1).
---
---2026-08-04 review round 3, Finding 3: a deck of exactly 2 cards is
---deliberately included in that no-op floor, not just "fewer than 2". The
---live probe this function's mechanism is based on only ever exercised a
---deck that STAYS a `Deck` throughout the whole takeObject call (>=3 cards
----> still >=2 remaining after the take). A 2-card deck does not: taking
---the top card leaves exactly 1 behind, which TTS collapses into a bare
---Card object with a NEW GUID (the same collapse already asserted at
---bridge.lua:712, 796-798, 890) before the taken card can merge back in to
---reform a 2-card deck -- an intermediate state this function's mechanism
---was never verified against. The old destroy+respawn rebuild used to
---re-register a changed GUID via Bridge.set_deck_object; this drop-below
---merge does not, and if the reformed object ends up with a different GUID
---than what's cached, _resolve_deck's zone-scan fallback (which only
---matches obj.type=="Deck") would not even find a stray Card sitting where
---the deck used to be -- silently breaking every later Bridge.draw_card /
---shuffle_deck for this player, not just this one call. A 2-card rotation
---is just a swap of the only two cards; skipping it is far cheaper than
---risking that stranded reference.
---
---Finding 6 (2026-08-05 whole-branch review): returns whether the reorder
---was actually PERFORMED, so a caller pairing this physical mirror with its
---own LOGICAL reorder (Death's Whisper) can gate the logical side on it.
---Doing the logical reorder unconditionally while this silently no-ops (the
---<3-cards guard above, or any other early return) desyncs engine and
---physical state permanently: the next peek and the next resync read the
---physical order, not the logical one (before S40 the next Bridge.draw_card
---also took the OTHER card; it takes by NAME now).
---
---Task 6 review finding 6 ("Final fixes 2", 2026-08-05): also returns a
---`reason` string on failure, one per distinct no-op/guard/fault path (deck
---unresolvable, unreadable deck type, degenerate single-card deck, unreadable
---deck data, fewer than 3 cards, unreadable deck position, or a faulting
---takeObject call). Death's Whisper's own beacon used to hardcode "deck is
---too small" for EVERY one of these -- misleading on the other paths. nil
---when `performed` is true.
---
---Task 6 review item 3 (2026-08-05): "unreadable deck type" (`.type` access
---itself throwing) and "degenerate single-card deck" (`.type` reads fine but
---isn't "Deck") used to share the single-card-collapse reason string, so a
---genuine read fault was misreported as a legitimate collapse.
---
---Lock guard (live-discovered, 2026-08-05): a LOCKED deck is another
---`false`/reason path, checked via `deck_obj.getLock()` before takeObject
---ever runs -- see this function's own body comment for why refusing up
---front (never unlock-and-retry) is what keeps this safe.
---@param player_key string
---@return boolean performed True if the takeObject reorder call was issued
---  without throwing; false on every no-op/guard/fault path above.
---@return string|nil reason Human-readable cause of a `false` result; nil on success.
function Bridge.move_deck_top_to_bottom(player_key)
    local deck_obj = Bridge._resolve_deck(player_key)
    if not deck_obj then
        return false, "deck not found"
    end
    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    -- Task 6 review item 3 (2026-08-05): `ok_type == false` means reading
    -- `.type` itself THREW (e.g. a stale live-TTS reference) -- a genuine
    -- fault, distinct from `ok_type == true and deck_type ~= "Deck"` (the
    -- legitimate single-card-collapse case below). These used to share one
    -- reason string, so a caller printing it verbatim blamed a real-TTS
    -- fault on "collapsed to a single card" even though the deck's type was
    -- never actually read.
    if not ok_type then
        return false, "deck type unreadable"
    end
    if deck_type ~= "Deck" then
        -- Single-card decks degenerate to a Card object -- top and bottom
        -- are already the same card, nothing to reorder.
        return false, "deck has collapsed to a single card -- top and bottom are already the same card"
    end

    -- Lock guard (live-discovered, 2026-08-05): driving this against a REAL
    -- locked Deck in TTS showed the drop-below merge fails SILENTLY on a
    -- locked deck -- no throw, no error -- leaving the taken card loose on
    -- the table while this function still reported success. Refusing here,
    -- before takeObject ever runs, is what makes this safe: nothing leaves
    -- the deck, so nothing can be stranded. Do NOT unlock-and-retry -- the
    -- merge is physics-driven and asynchronous, so there is no correct
    -- moment to restore the lock afterward (contrast
    -- Bridge._reinsert_taken_card_into_deck, whose putObject is scripted
    -- and synchronous, where an immediate unlock/put/relock is safe).
    local ok_lock, locked = pcall(function()
        return deck_obj.getLock()
    end)
    if ok_lock and locked then
        return false, "deck is locked"
    end

    local ok_data, deck_data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok_data or not deck_data or not deck_data.ContainedObjects then
        return false, "deck data unreadable"
    end
    if #deck_data.ContainedObjects < 3 then
        return false, "deck has fewer than 3 cards -- too small to physically move a card to the bottom"
    end

    local ok_pos, deck_pos = pcall(function()
        return deck_obj.getPosition()
    end)
    if not ok_pos or not deck_pos then
        return false, "deck position unreadable"
    end
    local x = deck_pos.x or deck_pos[1] or 0
    local y = deck_pos.y or deck_pos[2] or 1.05
    local z = deck_pos.z or deck_pos[3] or 0

    local ok_take, taken = pcall(function()
        return deck_obj.takeObject({
            top = true,
            -- 1.5 below the deck's own y is what the live probe used --
            -- anywhere below the deck merges the same way; this is not a
            -- precise physics threshold, just the measured value.
            position = { x = x, y = y - 1.5, z = z },
            smooth = false,
        })
    end)
    if ok_take ~= true then
        return false, "takeObject faulted while dropping the top card below the deck"
    end
    -- 🔴 `pcall` REPORTS A THROW, NOT A DECLINE. TTS's takeObject returns nil
    -- when it refuses, and a primitive that reports `performed` on a silent
    -- no-op makes its caller commit the LOGICAL half against a deck that never
    -- moved -- the exact permanent desync Finding 6's gate exists to prevent,
    -- arriving through the gate. Every other takeObject caller in this file
    -- already checks the return; these did not until S37.
    if not taken then
        return false, "takeObject declined to move the top card"
    end
    return true
end

---Shared guard prologue for the two S37 top-of-deck reorder primitives below
---(Bridge.swap_deck_top_two, Bridge.move_deck_second_to_bottom).
---
---🔴 A DELIBERATE DUPLICATE of Bridge.move_deck_top_to_bottom's own prologue
---(bridge.lua:2213-2271), NOT a refactor of it. That function's drop-below
---mechanism is live-verified with `top = true` and its doc block is
---load-bearing; rewriting its body to route through this helper would put a
---verified path at risk to save a dozen lines. The reason strings are kept
---identical to THAT function's wherever the guard is identical, so a caller
---printing one cannot tell which of those three primitives refused -- only why,
---which is the part a player needs.
---
---⚠️ NOT identical to Bridge.take_deck_card_to_hand's vocabulary, which is the
---third re-implementation of resolve/type/getData in this file and says
---"no deck object for player1" and "could not read deck contents for player1"
---for the same two conditions. Those strings reach a player through the same
---`repair()` beacon in Phases.mirror_deck_takes_to_hand, so the same fault reads
---differently depending on which primitive hit it. Recorded, not unified: that
---function is live-verified too.
---
---Every guard here is inherited with its original justification, with ONE
---deliberate divergence stated up front rather than left to be discovered --
---the resolve is `pcall`ed here and bare there, so a throwing `_resolve_deck`
---becomes "deck not found" for these two primitives and propagates for that
---one. These are reachable from a spell resolver inside a continuations drain,
---where a throw is swallowed and the raiser re-advances (G7); that is the whole
---reason for the difference.
--- * unresolvable deck / unreadable `.type` / collapsed-to-Card, kept distinct
---   (Task 6 review item 3) so a genuine read fault is not misreported as a
---   legitimate single-card collapse;
--- * LOCKED, checked before anything leaves the deck -- a locked deck refuses
---   both the drop-below merge and putObject SILENTLY, so refusing up front is
---   what makes these safe (never unlock-and-retry);
--- * fewer than 3 contained cards, because taking one card out of a 2-card
---   deck leaves a lone Card with a NEW GUID before the taken card can merge
---   back, stranding Bridge._deck_guids' cached reference.
---@param player_key string
---@param min_cards integer floor for this operation (3 for the single-card
---  primitives; 4 for the two-card one, whose second take runs while the first
---  card is still out of the deck)
---@param too_small_reason string reason to report below that floor
---@return table|nil ctx {obj, contained, x, y, z} -- nil on every guard path
---@return string|nil reason set only when ctx is nil
local function _deck_reorder_guards(player_key, min_cards, too_small_reason)
    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve or not deck_obj then
        return nil, "deck not found"
    end
    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    if not ok_type then
        return nil, "deck type unreadable"
    end
    if deck_type ~= "Deck" then
        return nil, "deck has collapsed to a single card -- top and bottom are already the same card"
    end
    local ok_lock, locked = pcall(function()
        return deck_obj.getLock()
    end)
    if ok_lock and locked then
        return nil, "deck is locked"
    end
    local ok_data, deck_data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok_data or not deck_data or not deck_data.ContainedObjects then
        return nil, "deck data unreadable"
    end
    if #deck_data.ContainedObjects < min_cards then
        return nil, too_small_reason
    end
    local ok_pos, deck_pos = pcall(function()
        return deck_obj.getPosition()
    end)
    if not ok_pos or not deck_pos then
        return nil, "deck position unreadable"
    end
    return {
        obj = deck_obj,
        contained = deck_data.ContainedObjects,
        x = deck_pos.x or deck_pos[1] or 0,
        y = deck_pos.y or deck_pos[2] or 1.05,
        z = deck_pos.z or deck_pos[3] or 0,
    }
end

---Read the GUID of the deck's SECOND card, which is what both primitives below
---address. `top = true` has no second-card equivalent, so the GUID form of
---takeObject is the only way to reach it.
---@param ctx table from _deck_reorder_guards
---@return string|nil guid
---@return string|nil reason
local function _second_card_guid(ctx)
    local second = ctx.contained[2]
    local guid = second and second.GUID
    if type(guid) ~= "string" or guid == "" then
        return nil, "the second card's GUID is unreadable"
    end
    return guid
end

---How many cards the physical deck currently holds, or nil if that cannot be
---read (no deck object, unreadable data, or a deck that has degenerated to a
---bare Card, which has no ContainedObjects at all).
---
---@param player_key string
---@return table|nil ContainedObjects, or nil if it cannot be read
local function _deck_contained(player_key)
    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve or not deck_obj then
        return nil
    end
    local ok_data, data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok_data or type(data) ~= "table" or type(data.ContainedObjects) ~= "table" then
        return nil
    end
    return data.ContainedObjects
end

---@param player_key string
---@return integer|nil
local function _deck_contained_count(player_key)
    local contained = _deck_contained(player_key)
    return contained and #contained
end

---Is this exact card back inside the deck?
---
---🔴 BY GUID, NEVER BY COUNT, AND THAT DISTINCTION WAS MEASURED THE HARD WAY.
---The first version of the reinsert check compared a card count captured at CALL
---time against one read inside takeObject's `callback_function` -- which TTS
---fires on a LATER FRAME. Any other operation that lifted a card meanwhile (the
---next arm of the same batch will) made those counts differ for reasons that had
---nothing to do with this call, so the check fired falsely and its remedy
---resynced the engine's list from a deck with cards still mid-flight, deleting
---them. Measured live on a real 30-card deck: the engine's list went 30 -> 28
---while the physical deck was intact at 30. A GUID lookup is immune: it asks
---only about the one card this operation is responsible for.
---@param player_key string
---@param guid string
---@return boolean|nil present, or nil if the deck could not be read at all
local function _deck_contains_guid(player_key, guid)
    local contained = _deck_contained(player_key)
    if not contained then
        return nil
    end
    for _, c in ipairs(contained) do
        if c.GUID == guid then
            return true
        end
    end
    return false
end

---Public door onto the physical card count.
---
---Phases.mirror_deck_top_reorder needs it to answer a PHYSICAL question -- "is
---this arrangement a no-op at this deck size?" -- and that module's whole premise
---is that the engine's list and the table can disagree, so answering it from
---`State.players[pk].deck` would assume away exactly what it exists to handle.
---nil when the count cannot be read; the caller decides what to do with that.
---@param player_key string
---@return integer|nil
function Bridge.deck_card_count(player_key)
    return _deck_contained_count(player_key)
end

---The card names the physical deck box holds, top-down -- i.e. exactly what a
---resync WOULD write into State.players[pk].deck.
---
---S38. `Bridge.deck_card_count` above answers a physical question with a NUMBER,
---and a number is not enough for the caller that needs this.
---`Phases.shuffle_deck_if_synced` has to decide whether a resync is SAFE, and the
---divergence it was built for had EQUAL COUNTS while naming different cards: one
---item left the engine's deck (its physical card staying a face in the box) and
---one entered it (its physical card staying docked on a unit). A count-only guard
---passes that straight through to a resync that then DELETES one card and
---DUPLICATES the other.
---
---⚠️ THAT PARTICULAR PRODUCER IS GONE -- it was Barter's post-swap residual, and
---S39 closed CA-41 so both cards now move for real. The SHAPE is what this exists
---for and it is not Barter-specific: any pairing of a logical-only entry with a
---physical-only one is invisible to a count and lethal to a resync.
---
---Shares `_deck_row_name` with the resync deliberately -- see that function.
---
---nil, never a partial list, when the deck cannot be read at all: no deck
---object, unreadable data, or a deck degenerated to a bare Card (no
---ContainedObjects). Returning an empty list there would read as "the deck box
---is empty", which is a different and far more dangerous fact.
---Never throws.
---@param player_key string
---@return string[]|nil
function Bridge.deck_card_names(player_key)
    local contained = _deck_contained(player_key)
    if not contained then
        return nil
    end
    local names = {}
    for _, card_info in ipairs(contained) do
        table.insert(names, _deck_row_name(card_info))
    end
    return names
end

---Report a card the top-two swap could not put back, and reconcile the engine's
---list to what the table actually holds.
---
---Reconciling rather than only complaining is the point: the card is physically
---gone from the deck, so leaving the engine's list claiming it is still there
---guarantees a wrong card on some later draw. Physical is authoritative -- the
---same doctrine Bridge.shuffle_deck states.
---@param player_key string
---@param why string
local function _swap_lost_card(player_key, why)
    if printToAll then
        printToAll(
            "[Bridge] the top-two swap could not return a card to "
                .. tostring(player_key)
                .. "'s deck ("
                .. why
                .. ") -- the next shuffle will reconcile the engine's list.",
            { 1, 0.5, 0.5 }
        )
    end
end

---Physically swap the top two cards of a player's deck, mirroring Rewrite
---Destiny's `both_top_swap` arrangement.
---
---Mechanism, composed entirely from two separately live-verified halves and
---introducing no new one: take the SECOND card by GUID, staged ABOVE the deck
---(the same stage position Bridge.take_deck_card_to_hand uses), then hand it
---straight to Bridge._reinsert_taken_card_into_deck, whose `deck.putObject`
---inserts a card staged above the deck at the TOP (bridge.lua:2494-2500, the
---2026-08-04 probe). Second card lifted, second card reinserted on top =
---[c2, c1, rest].
---
---That reinsert helper is also what makes this safe rather than merely short:
---it already carries the unlock/put/relock, the degenerate-`Card` `group()`
---fallback, and the never-strand parking for a deck that has vanished
---underneath us.
---
---🔴 NO `rotation` OVERRIDE, deliberately. Bridge.take_deck_card_to_hand passes
---{ 0, 90, 0 } because its card is going to a hand zone and must arrive
---face-up. This card never leaves the deck's world; forcing it face-up would
---leave a face-up card sitting inside a face-down deck.
---
---Same `(performed, reason)` contract as Bridge.move_deck_top_to_bottom, and
---the same meaning of `performed`: the takeObject call was ISSUED without
---throwing. The reinsert happens inside takeObject's own callback_function --
---never a getObjectFromGUID re-resolve in the same frame, which is not
---guaranteed to succeed (round-1 review finding 1) -- so a callback that fires
---with no card at all is reported by beacon rather than by return value, the
---synchronous answer having already been given.
---Never throws.
---@param player_key string
---@return boolean performed
---@return string|nil reason nil on success
function Bridge.swap_deck_top_two(player_key)
    local ctx, reason = _deck_reorder_guards(
        player_key,
        3,
        "deck has fewer than 3 cards -- too small to physically swap the top two cards"
    )
    if not ctx then
        return false, reason
    end
    local second_guid, guid_reason = _second_card_guid(ctx)
    if not second_guid then
        return false, guid_reason
    end
    local ok_take, taken = pcall(function()
        return ctx.obj.takeObject({
            guid = second_guid,
            -- ABOVE the deck: that is where putObject inserts at the TOP from.
            -- Dropping BELOW instead is the opposite operation and is what
            -- Bridge.move_deck_top_to_bottom does.
            position = { x = ctx.x, y = ctx.y + 3, z = ctx.z },
            smooth = false,
            callback_function = function(card)
                if not card then
                    _swap_lost_card(player_key, "TTS handed back no object for the lifted card")
                    return
                end
                Bridge._reinsert_taken_card_into_deck(player_key, card)
                -- 🔴 VERIFY, BECAUSE EVERY WAY THE REINSERT CAN FAIL IS SILENT.
                -- This primitive is the only one of the three that needs a
                -- second SCRIPTED step: putObject can be refused by TTS with no
                -- error at all (this file documents exactly that for a locked
                -- deck), and _resolve_deck can come back nil on this later frame,
                -- in which case the helper parks the card above the origin and
                -- returns quietly. Either way the deck is a card short while the
                -- synchronous return above already told the caller it worked --
                -- a COUNT desync, which is worse than the order desync this
                -- whole change exists to prevent.
                if _deck_contains_guid(player_key, second_guid) == false then
                    _swap_lost_card(player_key, "'" .. tostring(second_guid) .. "' is not in the deck")
                end
            end,
        })
    end)
    if ok_take ~= true then
        return false, "takeObject faulted while lifting the second card off the deck"
    end
    if not taken then
        return false, "takeObject declined to lift the second card off the deck"
    end
    return true
end

---Physically move the SECOND card of a player's deck to the bottom, mirroring
---Rewrite Destiny's `bottom_second` arrangement.
---
---Identical to Bridge.move_deck_top_to_bottom in every respect except which
---card it addresses: it passes `guid = ContainedObjects[2].GUID` where that one
---passes `top = true`, and the drop-below position, the merge mechanism, the
---guard set and the `(performed, reason)` contract are the same. See that
---function's doc block for why dropping BELOW the deck is what sends a card to
---the bottom, and why a 2-card deck is inside the no-op floor rather than below
---it.
---Never throws.
---@param player_key string
---@return boolean performed
---@return string|nil reason nil on success
function Bridge.move_deck_second_to_bottom(player_key)
    local ctx, reason = _deck_reorder_guards(
        player_key,
        3,
        "deck has fewer than 3 cards -- too small to physically move the second card to the bottom"
    )
    if not ctx then
        return false, reason
    end
    local second_guid, guid_reason = _second_card_guid(ctx)
    if not second_guid then
        return false, guid_reason
    end

    local ok_take, taken = pcall(function()
        return ctx.obj.takeObject({
            guid = second_guid,
            -- 1.5 below the deck's own y, the value the live probe used.
            position = { x = ctx.x, y = ctx.y - 1.5, z = ctx.z },
            smooth = false,
        })
    end)
    if ok_take ~= true then
        return false, "takeObject faulted while dropping the second card below the deck"
    end
    if not taken then
        return false, "takeObject declined to move the second card"
    end
    return true
end

---Physically send BOTH of the top two cards to the bottom in ONE call,
---mirroring Rewrite Destiny's `both_bottom` arrangement.
---
---🔴 WHY THIS IS ONE PRIMITIVE AND NOT TWO CHAINED CALLS. The first shape of
---this was `move_deck_top_to_bottom` twice, the second deferred 60 frames behind
---the first so their physics merges could not race. Two independent reviewers
---reproduced a PERMANENT deck desync from it, three different ways: the second
---call saw a deck one card short (its first card was still in flight, so its own
---3-card floor refused it, leaving one card moved and one not); a
---`Bridge.shuffle_deck` from anything else inside the ~1 s window made the
---divergence stick; and nothing re-gated the logical half, which the caller had
---already committed on the first call alone. The chain was the defect.
---
---🔴 THE TWO TAKES HERE ARE INDEPENDENT, and that is the entire design. The
---first addresses the SECOND card BY GUID; the second addresses whatever is on
---top, which is the FIRST card whether or not the first take's merge has landed
---(taking row 2 never changes row 1). So neither call needs the other to have
---completed, both are issued in the same frame, and there is nothing to wait on.
---
---⚠️ THE LANDING ORDER OF THE TWO IS LEFT TO PHYSICS, DELIBERATELY. Two cards in
---flight below the deck have no guaranteed merge order, and the printed card
---does not need one: *"You may place any number of them on the bottom of your
---deck"* fixes no order between them, so both outcomes are legal. (The earlier
---comment here claimed the text DID fix the order, first card above second. It
---does not, and that false premise is what made the fragile chained version look
---necessary.) What the engine must not do is disagree with whichever order
---happened -- so the caller reconciles afterwards; see
---Phases.settle_deck_reorder.
---
---Needs FOUR cards, not three: the second take runs while the first card is out,
---so a 3-card deck would present it with 2 -- under the collapse floor that
---exists because TTS renames a 1-card remainder. Refusing up front is what keeps
---a refusal from half-applying.
---Never throws.
---@param player_key string
---@return boolean performed
---@return string|nil reason nil on success
function Bridge.move_deck_top_two_to_bottom(player_key)
    local ctx, reason = _deck_reorder_guards(
        player_key,
        4,
        "deck has fewer than 4 cards -- too small to physically move both top cards to the bottom"
    )
    if not ctx then
        return false, reason
    end
    local second_guid, guid_reason = _second_card_guid(ctx)
    if not second_guid then
        return false, guid_reason
    end
    local below = { x = ctx.x, y = ctx.y - 1.5, z = ctx.z }

    -- Second card first, BY GUID -- while row 1 is still row 1.
    local ok_second, took_second = pcall(function()
        return ctx.obj.takeObject({ guid = second_guid, position = below, smooth = false })
    end)
    if ok_second ~= true then
        return false, "takeObject faulted while dropping the second card below the deck"
    end
    if not took_second then
        return false, "takeObject declined to move the second card"
    end
    -- Then the top card, which is unaffected by the take above.
    local ok_top, took_top = pcall(function()
        return ctx.obj.takeObject({ top = true, position = below, smooth = false })
    end)
    if ok_top ~= true or not took_top then
        -- The second card is already committed to the bottom and cannot be
        -- un-dropped. The caller's reconcile is what makes this consistent
        -- again, so report the partial rather than pretending it worked.
        return false, "takeObject faulted while dropping the top card below the deck (the second card already moved)"
    end
    return true
end

-- =========================================================
-- S41: hoisted here from below _take_container_card. The discard/banish
-- PLACERS need it (a hand-owned card ignores a bare setPositionSmooth), and
-- they in turn have to sit above the shared take core -- `local function` is
-- only visible to code after it. Body unchanged.
-- =========================================================

---Is this card object currently inside the seat's TTS hand zone?
---
---S40. A card the player dragged out of the hand bar has already left the
---zone; a card a script hands over (a deploy driven through
---State.resolve_decision, or Stage 3's bot) has not. TTS re-lays a hand-owned
---card out inside the zone when it is only `setPositionSmooth`'d -- the
---workaround `_park_deployed_card`'s `lift_first` exists for -- so a park
---that does not lift first silently never happens for any programmatic
---deploy. Measured live 2026-09-14: after a scripted deploy both unit cards sat
---at (x, 3.70, -28), INSIDE player1's hand zone, locked, and an attachment
---docked 2.5" behind them landed inside the zone too, where the hand laid it
---out as a hand card. That was the whole of "CA-45 (dock)" (retracted).
---
---Reads the hand ZONE's own object list rather than `Player[colour]
---.getHandObjects()`. Measured live the same day, with the human seated Blue
---and a card in Red's zone: BOTH answer 1 -- so the seat-based read is not
---blind for an unseated colour (a bot seat, by design of
---`switch_seat_for_player`). The zone read is used because it needs neither a
---seated player nor the `Player` userdata, and the zone GUIDs are static
---config; zone entries are Object references with a callable `getGUID()`
---(measured). Everything is read through pcall: a missing zone or a stale
---wrapper reads as "not in hand", which is the pre-S40 behaviour.
---@param player_key string
---@param card_obj userdata
---@return boolean
local function _card_is_in_seat_hand(player_key, card_obj)
    if not card_obj then
        return false
    end
    local ok_guid, guid = pcall(function()
        return card_obj.getGUID()
    end)
    if not ok_guid or type(guid) ~= "string" or guid == "" then
        return false
    end
    local hz_guid = Bridge._hand_zone_guids and Bridge._hand_zone_guids[player_key]
    if not hz_guid or hz_guid == "" then
        return false
    end
    local ok_zone, objs = pcall(function()
        local zone = getObjectFromGUID(hz_guid)
        return zone and zone.getObjects() or nil
    end)
    if not ok_zone or type(objs) ~= "table" then
        return false
    end
    for _, obj in ipairs(objs) do
        -- Zone entries are Object references with a callable getGUID (measured);
        -- a wrapper without one reads as "not this card".
        local ok_g, g = pcall(function()
            return obj.getGUID()
        end)
        if ok_g and g == guid then
            return true
        end
    end
    return false
end

-- =========================================================
-- Pile PLACERS. The tail of Bridge.move_card_to_discard / move_card_to_banish,
-- lifted out of them in S41 so the shared deck-take core can reach the same
-- destination step with an object it already holds -- a freshly taken card is
-- not guaranteed resolvable by GUID in the frame it was taken, which is the
-- whole reason Bridge._place_card_obj_in_hand exists. The public movers
-- delegate, so the three destinations cannot drift apart.
-- =========================================================

---Unlock a card and stack it on one of a seat's piles.
---
---**The lift is the S40 finding, and it is not optional here.** A card the TTS
---hand zone owns is re-laid-out by the zone the instant a `setPositionSmooth`
---tries to carry it away -- it snaps back into the hand bar and the move
---silently never happens. `_park_deployed_card`'s `lift_first` branch is the
---same workaround from the other direction; this is the pile half of it, and
---it is reachable now because a deck take can be asked to send its card
---straight to the discard or the banish while an earlier card of the same
---chain is still sitting in the hand.
---
---No ownership is recorded (contrast Bridge._place_card_obj_in_hand): a card on
---a pile is nobody's to play, and none of today's callers record one.
---@param player_key string
---@param card_obj userdata
---@param base table {x, y, z} array form -- the seat's pile origin
---@param stack integer how many cards are already on the pile
---@param rot table {x, y, z} array form -- the pile's landing rotation
---@return boolean moved true when the smooth move call itself succeeded
local function _place_card_obj_on_pile(player_key, card_obj, base, stack, rot)
    if not card_obj then
        return false
    end
    -- S193 (online fix 2.1): a card on a pile is public. Covers every discard
    -- and banish mover (a cast, a hand discard, a mill, a banish). No-op in
    -- hot seat for a card the engine never hid; pcall'd.
    if Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end
    local target = { x = base[1], y = base[2] + stack * 0.15, z = base[3] }
    -- Unlock first, in its own pcall, and BEFORE the move -- see
    -- Bridge.move_card_to_discard: a card with no setLock (a spec mock, an odd
    -- object) still has to get moved.
    pcall(function()
        card_obj.setLock(false)
    end)
    if _card_is_in_seat_hand(player_key, card_obj) then
        pcall(function()
            card_obj.setPosition(target)
        end)
    end
    -- 🔴 THE MOVE AND THE ROTATION GET SEPARATE pcalls, AND ONLY THE MOVE
    -- DECIDES THE RETURN. One combined pcall is what the old movers had -- but
    -- they threw the result away, and making it meaningful made the combination
    -- dangerous: a card that reached the pile and then faulted on a cosmetic
    -- setRotation would read as "the placement failed", and the take core would
    -- call Bridge._reinsert_taken_card_into_deck on a card already in flight to
    -- the pile, putObject'ing something that is no longer where the rollback
    -- believes it is. A card facing the wrong way is a nuisance; a card in two
    -- places is a desync.
    local ok_move = pcall(function()
        card_obj.setPositionSmooth(target)
    end)
    pcall(function()
        card_obj.setRotation({ x = rot[1], y = rot[2], z = rot[3] })
    end)
    return ok_move
end

---Stack an already-resolved card object on the seat's discard pile.
---@param player_key string
---@param card_obj userdata
---@return boolean moved
local function _place_card_obj_in_discard(player_key, card_obj)
    local base = DISCARD_POSITIONS[player_key] or { 0, 1.05, 0 }
    local stack = (State.players[player_key] and #State.players[player_key].discard) or 0
    return _place_card_obj_on_pile(player_key, card_obj, base, stack, { 0, 180, 0 })
end

---Stack an already-resolved card object on the seat's banish pile.
---@param player_key string
---@param card_obj userdata
---@return boolean moved
local function _place_card_obj_in_banish(player_key, card_obj)
    local base = BANISH_POSITIONS[player_key] or { 0, 1.05, 0 }
    local stack = (State.players[player_key] and #State.players[player_key].banish) or 0
    return _place_card_obj_on_pile(player_key, card_obj, base, stack, { 0, 0, 0 })
end

---The deck box is gone or dying: merge the card being rolled back into the lone
---Card the collapse left at the home, and if that cannot be done, park it where
---the player can see it AND SAY SO.
---
---group() reforms a real Deck from the pair -- the same fallback the
---`type ~= "Deck"` arm below makes for a CACHED Card resolve, and the one
---`Bridge.return_relic_to_deck` uses. The scan cannot pick up the card being
---returned: its take is still marked in `Bridge._in_flight_take_guids` (the
---rollback deliberately runs while the mark is set) and it is staged in the air
---besides.
---@param player_key string
---@param card_obj userdata
local function _regroup_or_park_taken_card(player_key, card_obj)
    local ok_scan, lone = pcall(_try_zone_scan, player_key, "Card")
    if ok_scan and lone and lone ~= card_obj and group then
        -- 🔴 THE RESULT IS THE EVIDENCE, NOT THE ABSENCE OF A THROW. `group`
        -- answers the object(s) it created; a call that formed no deck -- the
        -- objects gone, the group refused -- has not handled anything, and
        -- returning on `ok_group` alone skipped BOTH the park and the beacon
        -- below. That is the one exit that loses a card, so it may not be
        -- reached by assuming success.
        local ok_group, formed = pcall(function()
            return group({ card_obj, lone })
        end)
        if ok_group and type(formed) == "table" and #formed > 0 then
            return
        end
    end
    pcall(function()
        card_obj.setPositionSmooth({ x = 0, y = 5, z = 0 })
    end)
    -- 🔴 AND SAY SO. This is the one exit that loses track of a card, and it
    -- used to be silent: the card appears floating over the middle of the
    -- table with nothing connecting it to the effect that put it there.
    if printToAll then
        printToAll(
            "[Bridge] could not put a card back into "
                .. tostring(player_key)
                .. "'s deck -- there is no deck box left to put it in. It is parked at the table origin.",
            { 1, 0.5, 0.5 }
        )
    end
end

---Best-effort rollback for Bridge.take_deck_card_to_hand: reinsert a card
---TTS has already pulled out of the deck (a real object handed back by
---takeObject's own `callback_function`) after a LATER step fails -- GUID
---unreadable, hand zone unresolvable.
---
---Live-verified (2026-08-04 bridge probe, the same probe that replaced
---Bridge.move_deck_top_to_bottom): `deck.putObject(card)` DOES work for
---merging a Card back into a Deck -- with the card staged ABOVE the deck
---(which is exactly where takeObject's stage_pos in
---Bridge.take_deck_card_to_hand leaves it), putObject inserts it at the
---TOP; deck order came back byte-identical otherwise, deck GUID unchanged.
---The card therefore lands on TOP rather than at its original index.
---
---⚠️ S37: THAT IS NO LONGER A DON'T-CARE, AND THIS BLOCK USED TO SAY IT WAS.
---It read "the only caller is Call the Fallen's rollback path ..., whose flow
---always ends in a Bridge.shuffle_deck ..., so where in the deck the card
---briefly sits before that shuffle is not observable." Both halves are now
---false. Bridge.swap_deck_top_two is a second caller, its flow ends in NO
---shuffle at all, and the top insert is not incidental to it -- it IS the
---operation (lift row 2, put it back on top = the top-two swap). Anything that
---changes where this puts the card silently changes what Rewrite Destiny does.
---
---For the original rollback caller the old reasoning still holds: this replaces the previous
---destroy+spawnObjectData rebuild -- which existed only because putObject
---was (incorrectly) believed not to work -- entirely, along with the
---`on_settled` async plumbing and `Wait.time` backstop that rebuild needed
---to report when it was actually done: `putObject` is confirmed complete
---the moment the call returns, so there is nothing left to wait on.
---
---A degenerate remaining deck (down to a lone Card with no putObject
---method, e.g. a 2-card deck minus the one just taken) falls back to
---group() to reform a real Deck -- the same fallback
---Bridge.return_relic_to_deck uses for that case.
---
---Never throws. If the deck can't be resolved at all (nothing left to merge
---into, e.g. this rollback fires on the very last card), parks the card
---visibly above the origin rather than leaving it wherever takeObject
---staged it with no further trace.
---@param player_key string
---@param card_obj userdata the object takeObject's callback_function handed back
function Bridge._reinsert_taken_card_into_deck(player_key, card_obj)
    if not card_obj then
        return
    end
    local ok_fresh, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_fresh or not deck_obj then
        -- S41: a nil resolve is the COLLAPSED deck as often as it is a missing
        -- one -- on a 2-card deck a failed second take reaches exactly this
        -- line.
        _regroup_or_park_taken_card(player_key, card_obj)
        return
    end
    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    if not (ok_type and deck_type == "Deck") then
        -- The remaining deck degenerated to a lone Card -- group() reforms
        -- a real Deck (Bridge.return_relic_to_deck's same fallback).
        if group then
            pcall(function()
                group({ card_obj, deck_obj })
            end)
        end
        return
    end
    -- 🔴 COLLAPSE SHAPE (ii), AND putObject IS NOT SAFER THAN takeObject HERE.
    -- The nil-resolve arm above does not cover the DYING wrapper: for the rest of
    -- the take's own frame the dead box still types as "Deck", so a same-frame
    -- rollback -- which is exactly when a rollback happens -- walked past both
    -- collapse arms into `putObject` on a zero-row object. E.0c measured
    -- takeObject on it as a CLR NRE that bypasses pcall; putObject on it was
    -- never measured at all, and the card that IS the deck now is lying at the
    -- home where the scan can find it.
    if _deck_object_is_collapsed(deck_obj) then
        _regroup_or_park_taken_card(player_key, card_obj)
        return
    end
    -- Lock guard (live-discovered, 2026-08-05): a locked deck silently
    -- refuses putObject too (same silent failure as
    -- Bridge.move_deck_top_to_bottom's merge). Here the card is ALREADY
    -- out of the deck -- refusing would strand it, the opposite of what
    -- this rollback exists for -- so unlock -> putObject -> restore the
    -- previous lock state instead. putObject is scripted and synchronous,
    -- so restoring the lock immediately afterward is safe (contrast
    -- move_deck_top_to_bottom's asynchronous physics merge, which is not).
    -- Restored on every exit, including putObject faulting.
    local ok_lock, was_locked = pcall(function()
        return deck_obj.getLock()
    end)
    was_locked = ok_lock and was_locked == true
    if was_locked then
        pcall(function()
            deck_obj.setLock(false)
        end)
    end
    pcall(function()
        deck_obj.putObject(card_obj)
    end)
    if was_locked then
        pcall(function()
            deck_obj.setLock(true)
        end)
    end
end

---Reason fragment the shared take core reports when there is no physical deck
---for the seat AT ALL -- no Deck object, and no lone Card left at its home.
---
---A constant rather than a bare string because `Phases.mirror_deck_takes_no_shuffle`
---has to tell this refusal apart from every other one, and the two call for
---opposite repairs. "No deck anywhere" is the HEADLESS case -- every busted spec
---with no physical fixture, and a table where the player has put the box
---somewhere the scan cannot see -- and there the logical move stands; reporting
---it as a failure would turn every tutor into a no-op that still charges its
---echo, the same collapse `Bridge.shuffle_deck` refuses to make. "The deck
---exists and would not yield the card" is a real divergence and must be undone.
Bridge.NO_DECK_REASON = "no deck object"

---Reason the core reports when Card candidates WERE lying at the deck home and
---every one of them was rejected -- in mid-air over the box, marked in flight by
---another take, or still gliding somewhere (`_lone_card_is_usable`).
---
---🔴 IT MUST NOT CONTAIN `Bridge.NO_DECK_REASON`, and that is the whole point of
---it being separate. "There is no card at the home at all" is the HEADLESS case
---and the logical move stands; "there are cards and none of them can be the
---deck" is a real divergence -- the engine says the card left the deck and the
---table says otherwise -- which the mirror has to repair and beacon. Reported
---with the same string, the second was recorded as `ok = true` with nothing
---moved and nothing said.
Bridge.LONE_CARD_UNUSABLE_REASON = "the last deck card at the home was not usable"

---Per-destination wording for the take core's two "it did not get there"
---refusals. The core is shared, the refusals are not: a reason that says
---"to hand" about a banish sends whoever reads the log looking in the wrong
---place. `hand`'s strings are the pre-S41 text VERBATIM -- four callers and 27
---pinned tests predate the refactor, and a shared core is not a licence to
---reword what they see.
local PLACE_LABELS = {
    hand = { moved = "to hand", placed = "in hand zone" },
    banish = { moved = "to the banish pile", placed = "on the banish pile" },
    discard = { moved = "to the discard pile", placed = "on the discard pile" },
}

---How long the core waits before it stops believing a take is still in flight.
---
---Deliberately LONGER than phases.lua's TAKE_CALLBACK_BACKSTOP_SECONDS (5): the
---chain's own backstop owns the repair and must go first, so by the time this
---fires the outcome has already been decided by somebody. This is pure
---janitorial work -- it exists only so a callback that never arrives cannot
---leave a GUID marked for the rest of the session, silently blinding the
---lone-Card scan at that deck home. A take that finishes normally clears its
---own mark long before this, and the unmark is a no-op then.
local IN_FLIGHT_UNMARK_SECONDS = 10

---Is there a bare Card lying at this seat's deck home that may be treated AS
---that seat's deck, whatever card it happens to be?
---
---S41 wrote these rules inside `_take_deck_card`'s `take_lone_card` closure;
---S42 lifted them to `_locate_lone_deck_card` (below) so the sibling primitive
---`Bridge.take_deck_card_to_attachment_slot` could share them, and then split
---this NAME-AGNOSTIC half back out -- because `Bridge.deck_is_present` asks a
---genuinely different question. "Is there a deck at that home" and "is the card
---there the one I asked for" have to be separable: the phases gate needs the
---first, and folding the name test into it would refuse every deck-sourced
---equip whose item is not the deck's last card. Nothing about the rules changed
---in either move.
---
---The rules, in the order they are applied:
--- * `_try_zone_scan(player_key, "Card")` -- with its own tight radius
---   (LONE_CARD_HOME_RADIUS) and its own Card filters (`LONE_CARD_MAX_Y`,
---   `Bridge._in_flight_take_guids`, `isSmoothMoving`), none of which are
---   re-implemented here;
--- * candidates were at the home and every one was REJECTED -> a real
---   divergence, reported with `Bridge.LONE_CARD_UNUSABLE_REASON` and NOT with
---   the caller's headless not-found reason. The two call for opposite repairs;
---   see that constant's own block;
--- * 🔴 CORROBORATION AGAINST THE ENGINE'S OWN LIST. A nil resolve is not proof
---   that the box collapsed: a box the player has dragged further than
---   DECK_HOME_RADIUS (8) off home resolves to nil too, and this would then
---   consume ANY same-named Card within 1.5 of the home. Every caller pops the
---   engine's deck list BEFORE the mirror, so at the moment of a genuine
---   last-card take the list holds at most one entry.
---
---🔴 THAT PREMISE IS A CONTRACT ON CALLERS, IN BOTH DIRECTIONS (S42 review
---round F1). It was written for the TAKE direction, but `Bridge.deck_is_present`
---shares this function, and through it the corroboration also decides the RETURN
---direction -- `Phases.mirror_deck_unequip`'s gate. The RETURN direction honours
---the premise by INSERTING AFTER THE MIRROR: Barter, its only production caller,
---used to `table.insert(deck, returned)` on the line above the mirror call while
---the tutored item was still listed, so the list held two entries at the gate,
---the lone Card was refused, `deck_is_present` answered false and the mirror
---took its HEADLESS arm over a collapsed box that was lying right there. The
---insert now happens after a truthy mirror (spells.lua, the Barter swap branch).
---A FUTURE CALLER THAT PUSHES FIRST WILL BE REFUSED HERE, silently and by
---design; move its push below the mirror rather than relaxing this rule, which
---is the only thing standing between a dragged-off-home box and a stray card
---being consumed as the deck.
---
---🔴 THE TWO nil ANSWERS ARE DIFFERENT AND THE SECOND RETURN IS HOW YOU TELL.
---`nil, nil` means there was no candidate at the home at all -- the HEADLESS
---situation, where the caller supplies its own wording. `nil, <reason>` means
---something WAS there and was ruled out, which is a divergence the caller must
---report rather than absorb.
---
---Never throws.
---@param player_key string
---@return userdata|nil card the lone Card, or nil
---@return string|nil reason nil when there was no candidate at the home at all
local function _lone_deck_card_at_home(player_key)
    local ok_scan, lone, candidates = pcall(_try_zone_scan, player_key, "Card")
    if not ok_scan or not lone then
        -- Candidates were there and every one was rejected: a real
        -- divergence, NOT the headless "there is no physical layer" answer.
        -- See Bridge.LONE_CARD_UNUSABLE_REASON.
        if ok_scan and type(candidates) == "number" and candidates > 0 then
            return nil, Bridge.LONE_CARD_UNUSABLE_REASON .. " for " .. tostring(player_key)
        end
        return nil, nil
    end
    local player = State.players and State.players[player_key]
    local logical_deck = player and player.deck
    if type(logical_deck) == "table" and #logical_deck > 1 then
        return nil,
            "a loose card at "
                .. tostring(player_key)
                .. "'s deck home is not the deck -- the engine still lists "
                .. #logical_deck
                .. " cards"
    end
    return lone, nil
end

---LOCATE the bare Card a collapsed deck box left at the seat's deck home, and
---decide whether it may be treated AS the card the caller asked for.
---
---S42: shared by `_take_deck_card`'s `take_lone_card` closure (whose local copy
---this was lifted out of) and by
---`Bridge.take_deck_card_to_attachment_slot`'s three collapse arms. Each caller
---supplies only its own MOVE; a second copy of the rules is exactly the drift
---this codebase keeps paying for. The take core's closure is now
---locate -> place -> clear cache -> finish.
---
---The scan, the unusable/absent split and the corroboration all live in
---`_lone_deck_card_at_home` above. What is left here is caller-specific: the
---not-found wording, the NAME test, and the GUID read the caller binds.
---
---Never throws.
---@param player_key string
---@param card_name string
---@param not_found_reason string reported when no Card is at the home at all
---@return userdata|nil card the lone Card, or nil with a reason
---@return string|nil guid its GUID
---@return string|nil reason nil on success
local function _locate_lone_deck_card(player_key, card_name, not_found_reason)
    local lone, reason = _lone_deck_card_at_home(player_key)
    if not lone then
        -- nil reason = no candidate was at the home at all, which is the
        -- caller's own headless not-found situation and gets its wording.
        return nil, nil, reason or not_found_reason
    end
    if _resolve_card_obj_name(lone) ~= card_name then
        return nil, nil, "'" .. card_name .. "' not found in deck"
    end
    local ok_guid, guid = pcall(function()
        return lone.getGUID()
    end)
    if not ok_guid or type(guid) ~= "string" or guid == "" then
        return nil, nil, "could not read GUID of the lone deck card"
    end
    return lone, guid, nil
end

---Does this seat have a physical deck AT ALL -- box or collapse?
---
---🔴 S42, AND IT EXISTS BECAUSE `Bridge._resolve_deck` CANNOT ANSWER THIS.
---`_resolve_deck`'s zone-scan fallback is DECK-ONLY, so once TTS has collapsed a
---one-card remainder into a bare `Card` it answers nil -- and every caller that
---read "nil resolve" as "this seat has no physical layer" then took its HEADLESS
---arm over a deck that was lying right there. `Phases.mirror_deck_equip` is the
---one that mattered: it reported SUCCESS, docked nothing and bound no GUID,
---which is CA-41's own failure mode and made S42's shape-(i) arm in
---`Bridge.take_deck_card_to_attachment_slot` unreachable in the live game.
---
---⚠️ NAME-AGNOSTIC ON PURPOSE. This is a PRESENCE test, not a tutor lookup:
---`_locate_lone_deck_card` answers "is the lone card the one I want", and a gate
---built on that would refuse every deck-sourced equip whose item is not the
---deck's last card. The corroboration against the engine's own list is shared
---with it (`_lone_deck_card_at_home`) rather than restated, so the two can never
---disagree about what counts as a collapsed box.
---
---⚠️ NOT a proxy for "the deck can RECEIVE a card" -- it answers PRESENCE only,
---and that is the POINT of using it on the dock -> deck direction rather than a
---reason not to. `Phases.mirror_deck_unequip` opens on THIS predicate rather
---than on a plain `_resolve_deck` (session ruling 2026-09-15, phases.lua
---~11068), so a collapsed box reaches
---`Bridge.move_attachment_card_to_deck` instead of being absorbed as a headless
---success that leaves the returned card docked on a unit no longer carrying it
---for the next resync to delete.
---
---🔴 S44 / D-18 CHANGED WHAT IS ON THE OTHER SIDE OF THAT GATE, and this block
---is where a reader lands first, so read it here: the primitive no longer
---refuses a collapsed box. It REGROUPS -- `_lone_deck_card_at_home` locates the
---lone Card, `group({card, lone})` reforms a real Deck synchronously, and the
---seat's deck GUID is re-registered from `group()`'s own return. The old reason
---for refusing ("group() consumes both objects, leaving `_deck_contains_guid`
---nothing to verify against") was MEASURED FALSE in the S43 drive
---(`docs/dev/driving_the_game.md` §4.0.aa). So a collapsed-box Barter swap is
---now the ordinary SUCCESS path, not a visible "the swap is off" rollback.
---⚠️ Do NOT re-narrow this gate on the old grounds that "the primitive can only
---refuse anyway" -- that is verbatim the S42 Task D reasoning, and it is what
---CA-41's silent card loss came out of.
---
---⚠️ S42 review round F4, and it recurred once already in S44: this block used
---to end "the dock -> deck direction is still gated on a plain `_resolve_deck`",
---which the ruling had already made false, and it was the block a reader lands
---on first. Whoever changes the primitive changes THIS PARAGRAPH in the same
---edit.
---
---⚠️ AND THE RETURN DIRECTION OWES THE SHARED CORROBORATION ITS PREMISE: its
---caller must not push onto the engine's deck list before the mirror. See
---`_lone_deck_card_at_home` above (F1).
---Never throws.
---@param player_key string
---@return boolean present
function Bridge.deck_is_present(player_key)
    local ok_deck, resolved = pcall(Bridge._resolve_deck, player_key)
    if ok_deck and resolved then
        return true
    end
    local ok_lone, lone = pcall(_lone_deck_card_at_home, player_key)
    return (ok_lone and lone) and true or false
end

---Pull a single named card out of a player's deck and hand it to a DESTINATION.
---
---The shared core behind `Bridge.take_deck_card_to_hand` (Call the Fallen,
---Convoke, Echo of Sarstan, Call to Arms' hand branch),
---`Bridge.take_deck_card_to_banish` and `Bridge.take_deck_card_to_discard`. Only
---the last step differs between the three, so only the last step is a parameter:
---`place(card_obj, guid) -> boolean` gets the object `callback_function` was
---handed, never a same-frame `getObjectFromGUID` re-resolve of it (a freshly
---spawned object is not guaranteed resolvable in the frame it was taken --
---Phase C Task 2 round-1 review finding 1, and the reason
---`Bridge._place_card_obj_in_hand` exists at all).
---
---Matching is by NAME, through `_deck_row_name`, the same function the resync
---and `Phases.shuffle_deck_if_synced`'s guard use -- so the guard and the take
---derive names by construction rather than from two copies of one mapping that
---can drift (S38; this body used to carry an inline third copy).
---
---A face-down deck (z=180) needs takeObject's rotation.y = 90, not 180, to spawn
---the card face-up -- the quirk `Bridge.draw_relic_to_unit`'s doc block records;
---y=180 lands a card showing only its back.
---
---🔴 **A DECK OF ONE CARD IS NOT A DECK, AND THAT IS WHY THIS HAS THREE
---COLLAPSE ARMS.** Live-measured 2026-09-14 on a real 2-card deck
---(.superpowers/sdd/s41-ca47-ca49/e0-measurements.md): the take that empties the
---box leaves a bare `Card` at the home carrying the ROW's own GUID, already in
---getAllObjects() at resting height, while the Deck's GUID dies. So:
---
--- * **(i) `_resolve_deck` answers nil** -- a later frame. Fall to the lone-Card
---   scan rather than reporting "no deck": that card IS the deck.
--- * **(ii) `_resolve_deck` answers a Deck with ZERO rows** -- the DYING wrapper,
---   in the same frame as the take that emptied it. `getQuantity()` is 0 and
---   `getData().ContainedObjects` is empty but readable. 🔴 A `takeObject` on
---   that wrapper throws a CLR NullReferenceException that BYPASSES pcall and
---   silently aborts the rest of the callback -- so the name scan finding
---   nothing on an empty row list must fall to the lone-Card scan, and nothing
---   may ever call takeObject on it.
--- * **(iii) `_resolve_deck` answers something that is not a Deck** -- the
---   pre-existing arm, kept. In practice a dead deck GUID resolves to nothing
---   rather than to the Card, which is why arms (i) and (ii) had to be added:
---   this one alone was unreachable, and with it every degenerate-deck path in
---   the engine.
---
---On every arm the deck-object cache (`Bridge._deck_guids`/`_deck_objects`) is
---cleared ONLY after `place` reports the card actually moved. A cleared cache
---says "this deck no longer exists"; if the card never left, it still does, and
---clearing would make `_resolve_deck` rescan and cache whatever else sits near
---the home (round-1 review finding 2 is the other direction of the same rule).
---
---If a card has already left the deck (`callback_function` fired with a real
---object) but something afterward fails, `Bridge._reinsert_taken_card_into_deck`
---makes a best-effort rollback so the card does not strand as an orphan above
---the deck owned by nobody (round-1 review finding 3). It is synchronous
---(`deck.putObject`), so failure is reported the moment it returns.
---
---**Never throws**, and `callback` fires EXACTLY ONCE on every path: this runs
---inside decision callbacks under a continuations drain (Phase C G1, S23), where
---a raised error re-advances the drain and a second report lets a caller act
---twice. A one-shot `finish` guards the case where takeObject both fires its
---callback and returns falsy.
---@param player_key string
---@param card_name string
---@param place fun(card_obj: userdata, guid: string): boolean the destination step
---@param callback fun(success: boolean, reason: string|nil, guid: string|nil, card_obj: userdata|nil)|nil
local function _take_deck_card(player_key, card_name, place, callback, labels)
    callback = callback or function() end
    labels = labels or PLACE_LABELS.hand
    local resolved = false
    ---One-shot wrapper: takeObject's callback_function and the synchronous
    ---post-call checks below can both, in principle, decide the outcome --
    ---this guarantees `callback` still only ever fires once.
    ---
    ---🔴 THE FOURTH ARGUMENT IS THE CARD ITSELF, and it is not decoration. A card
    ---a take has just spawned is not guaranteed resolvable by `getObjectFromGUID`
    ---in the frame it was taken -- the whole reason `place` is handed the object
    ---rather than a same-frame re-resolve of it. A caller that has to act on that
    ---card afterwards (Chaotic Impulse putting it back into the box) needs the
    ---same thing, and with only the guid it re-introduced exactly the lookup this
    ---core exists to avoid. Existing callers take three arguments and ignore it.
    local function finish(success, reason, guid, card_obj)
        if resolved then
            return
        end
        resolved = true
        callback(success, reason, guid, card_obj)
    end

    if type(card_name) ~= "string" or card_name == "" then
        finish(false, "no card_name given")
        return
    end

    ---The deck box is gone: move the bare Card it collapsed into. Shapes (i)
    ---and (ii) both land here.
    ---
    ---S42: the LOCATION half -- the scan, the unusable-vs-absent distinction,
    ---the corroboration against the engine's deck list, the name test and the
    ---GUID read -- moved out to `_locate_lone_deck_card`, unchanged, because
    ---`Bridge.take_deck_card_to_attachment_slot` needs the same rules and a
    ---second copy of them would drift. What is left here is what is genuinely
    ---this core's own: place -> clear the cache -> finish.
    ---@param not_found_reason string reported when no Card is at the home at all
    local function take_lone_card(not_found_reason)
        local lone, guid, reason = _locate_lone_deck_card(player_key, card_name, not_found_reason)
        if not lone then
            finish(false, reason)
            return
        end
        local ok_place, placed = pcall(place, lone, guid)
        if not (ok_place and placed == true) then
            finish(false, "could not move the lone deck card '" .. card_name .. "' " .. labels.moved)
            return
        end
        Bridge._deck_guids[player_key] = nil
        Bridge._deck_objects[player_key] = nil
        finish(true, nil, guid, lone)
    end

    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve then
        deck_obj = nil
    end
    if not deck_obj then
        take_lone_card(Bridge.NO_DECK_REASON .. " for " .. tostring(player_key))
        return
    end

    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    if not (ok_type and deck_type == "Deck") then
        -- Shape (iii): the card itself IS the deck, with no getObjects/
        -- takeObject to walk. _resolve_card_obj_name is already pcall-guarded
        -- internally, so this stays safe even on a genuinely faulted wrapper.
        local resolved_name = _resolve_card_obj_name(deck_obj)
        if resolved_name ~= card_name then
            finish(false, "'" .. card_name .. "' not found in deck")
            return
        end
        local ok_guid, guid = pcall(function()
            return deck_obj.getGUID()
        end)
        if not ok_guid or type(guid) ~= "string" or guid == "" then
            finish(false, "could not read GUID of degenerate deck card")
            return
        end
        local ok_place, placed = pcall(place, deck_obj, guid)
        if not (ok_place and placed == true) then
            finish(false, "could not move degenerate deck card " .. labels.moved)
            return
        end
        Bridge._deck_guids[player_key] = nil
        Bridge._deck_objects[player_key] = nil
        finish(true, nil, guid, deck_obj)
        return
    end

    local ok_data, deck_data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok_data or type(deck_data) ~= "table" or type(deck_data.ContainedObjects) ~= "table" then
        finish(false, "could not read deck contents for " .. tostring(player_key))
        return
    end

    local rows = deck_data.ContainedObjects
    local match_guid
    for _, info in ipairs(rows) do
        if type(info.GUID) == "string" and info.GUID ~= "" and _deck_row_name(info) == card_name then
            match_guid = info.GUID
            break
        end
    end
    if not match_guid then
        if #rows == 0 then
            -- Shape (ii). The wrapper is dying; the card it held is already a
            -- loose Card at the home. NOTHING may takeObject from here.
            take_lone_card("'" .. card_name .. "' not found in deck")
            return
        end
        finish(false, "'" .. card_name .. "' not found in deck")
        return
    end

    -- Stage just above the deck; `place` runs inside the callback_function
    -- below, once TTS confirms the spawn.
    local ok_stage, deck_pos = pcall(function()
        return deck_obj.getPosition()
    end)
    local stage_pos
    if ok_stage and deck_pos then
        stage_pos = {
            x = deck_pos.x or deck_pos[1] or 0,
            y = (deck_pos.y or deck_pos[2] or 1) + 3,
            z = deck_pos.z or deck_pos[3] or 0,
        }
    else
        stage_pos = { x = 0, y = 5, z = 0 }
    end

    -- Marked BEFORE the take is issued, because the card is at the deck home
    -- from the instant takeObject returns -- see Bridge._in_flight_take_guids.
    -- Cleared on every exit that follows, the callback's arms included: a guid
    -- left set would blind the lone-Card scan at that home for the session, and
    -- the rollback below runs while it is still set on purpose, so the reinsert
    -- cannot pick up the very card it is putting back.
    --
    -- 🔴 AND THE CLEAR COMES *AFTER* THE TERMINAL ON EVERY ARM. `finish` is what
    -- hands control back to the caller, and the caller's very next act is often
    -- the NEXT TAKE of the same chain -- which is the one case this table exists
    -- for. Clearing first left the table empty exactly then, with only the y-band
    -- guarding, and the y-band separates a staged card from a resting one only
    -- inside the chain's own frame (a staged card falls to the lone card's own
    -- resting height by frame 30, and TTS may deliver `callback_function` that
    -- late). Each terminal is pcall'd so a throwing consumer callback cannot
    -- leak the mark either; the 10 s sweep below stays as the last backstop.
    -- The WRITE is guarded the way the read in _try_zone_scan is: G1 says this
    -- path may never throw, and specs reassign this table freely.
    if type(Bridge._in_flight_take_guids) ~= "table" then
        Bridge._in_flight_take_guids = {}
    end
    Bridge._in_flight_take_guids[match_guid] = true
    local function clear_in_flight()
        if type(Bridge._in_flight_take_guids) == "table" then
            Bridge._in_flight_take_guids[match_guid] = nil
        end
    end

    local ok_take, taken = pcall(function()
        return deck_obj.takeObject({
            guid = match_guid,
            position = stage_pos,
            rotation = { 0, 90, 0 },
            smooth = false,
            callback_function = function(card)
                if not card then
                    pcall(finish, false, "takeObject callback received no card for '" .. card_name .. "'")
                    clear_in_flight()
                    return
                end
                local ok_guid, guid = pcall(function()
                    return card.getGUID()
                end)
                if not ok_guid or type(guid) ~= "string" or guid == "" then
                    Bridge._reinsert_taken_card_into_deck(player_key, card)
                    pcall(finish, false, "could not read GUID of taken card")
                    clear_in_flight()
                    return
                end
                local ok_place, placed = pcall(place, card, guid)
                if not (ok_place and placed == true) then
                    Bridge._reinsert_taken_card_into_deck(player_key, card)
                    pcall(finish, false, "could not place taken card " .. labels.placed)
                    clear_in_flight()
                    return
                end
                pcall(finish, true, nil, guid, card)
                clear_in_flight()
            end,
        })
    end)
    if not ok_take then
        pcall(finish, false, "takeObject failed: " .. tostring(taken))
        clear_in_flight()
        return
    end
    if not taken then
        pcall(finish, false, "takeObject returned nil for '" .. card_name .. "'")
        clear_in_flight()
        return
    end
    -- Otherwise: callback_function above resolves `finish` once TTS
    -- confirms the spawn. Nothing to do here on the success path.
    --
    -- 🔴 EXCEPT TO SWEEP, because one exit reaches neither the callback arms nor
    -- the synchronous ones above: takeObject handing back a real object while TTS
    -- never invokes callback_function (the card destroyed, the deck replaced, a
    -- reload inside the window). Nothing else would ever unmark that GUID, and a
    -- stale mark makes the lone-Card scan skip the very card it exists to find --
    -- silently, on the deck the player is about to run out of.
    --
    -- AFTER the take and gated on `resolved`, for the same reason phases.lua's
    -- backstop is scheduled after its call: when the callback lands in-frame
    -- (every busted fixture, and TTS whenever it is prompt) the mark is already
    -- gone and there is nothing to schedule. Idempotent either way.
    if not resolved and Wait and Wait.time then
        pcall(Wait.time, clear_in_flight, IN_FLIGHT_UNMARK_SECONDS)
    end
end

---Pull a single named card out of a player's deck and deal it to their hand:
---the physical mirror of "search your deck for X, reveal it, add it to your
---hand" (Call the Fallen, Convoke, Echo of Sarstan, Call to Arms' hand branch).
---
---Behaviour and reason strings are unchanged from before S41 except that the
---callback grew a third argument and that a collapsed deck's last card is now
---reachable -- see `_take_deck_card` for both.
---@param player_key string
---@param card_name string
---@param callback fun(success: boolean, reason: string|nil, guid: string|nil, card_obj: userdata|nil)|nil
function Bridge.take_deck_card_to_hand(player_key, card_name, callback)
    _take_deck_card(player_key, card_name, function(card_obj, guid)
        return Bridge._place_card_obj_in_hand(player_key, card_obj, guid)
    end, callback, PLACE_LABELS.hand)
end

---Pull a single named card out of a player's deck straight onto their BANISH
---pile -- no hand-zone stop on the way.
---
---New in S41, for Choice of Brutality ("banish the other") and the legacy
---passives that banish off the top. The hand is deliberately not a transit stop:
---`Phases._mirror_deck_card_to_battlefield`'s doc block records what a card
---parked in a hand zone costs, and a two-hop mirror also has to survive the hop.
---@param player_key string
---@param card_name string
---@param callback fun(success: boolean, reason: string|nil, guid: string|nil, card_obj: userdata|nil)|nil
function Bridge.take_deck_card_to_banish(player_key, card_name, callback)
    _take_deck_card(player_key, card_name, function(card_obj)
        return _place_card_obj_in_banish(player_key, card_obj)
    end, callback, PLACE_LABELS.banish) -- banish-census: not a pile (a label)
end

---Pull a single named card out of a player's deck straight onto their DISCARD
---pile. The sibling of Bridge.take_deck_card_to_banish; see it for why there is
---no hand-zone stop.
---@param player_key string
---@param card_name string
---@param callback fun(success: boolean, reason: string|nil, guid: string|nil, card_obj: userdata|nil)|nil
function Bridge.take_deck_card_to_discard(player_key, card_name, callback)
    _take_deck_card(player_key, card_name, function(card_obj)
        return _place_card_obj_in_discard(player_key, card_obj)
    end, callback, PLACE_LABELS.discard)
end

---How far from a pile's origin an object may rest and still count as ON it.
---
---⚠️ **NOT the 2.0 `_deployed_take_from_discard` uses, and the difference is
---deliberate.** This block used to claim 2.0 was safe because "the piles are 3.0
---apart in x". They ARE 3.0 apart (discard x = 20, banish x = 23) -- and that is
---exactly why 2.0 is wrong: a per-axis window of 2.0 spans [18, 22] and [21, 25],
---which OVERLAP on [21, 22]. A card resting at x = 21.5 was reported on BOTH
---piles.
---
---1.4 gives [18.6, 21.4] and [21.6, 24.4]: no overlap, and a 0.2 dead band
---between them where a card belongs to neither. That trade is the right way
---round for THIS function. It is a CENSUS, read to reconcile the physical piles
---against the logical lists (and by Stage 3's bot): one card counted twice makes
---the two disagree by a card that does not exist, which no repair can undo,
---while one card counted zero times is the same answer the scan already gives
---for anything else that is not on a pile. 1.4 is also a full card-width from the
---centre, so nothing the engine places is anywhere near the edge -- the movers
---write x exactly 20 or 23.
---
---`_deployed_take_from_discard`'s 2.0 is left alone: it hunts ONE card BY NAME to
---pull, so a generous window costs it nothing and a miss costs it the take.
local PILE_SCAN_TOL_XZ = 1.4

---How high above a pile's base an object may be and still count as ON it.
---
---⚠️ **`LONE_CARD_MAX_Y` (2.0) IS THE WRONG CONSTANT HERE and would have been a
---silent data loss.** Piles stack at 0.15 from a base of 1.05, so a 2.0 cap drops
---every card past the SIXTH -- and a discard pile routinely holds more than six.
---8.0 clears a pile of ~46 cards, more than a seat owns.
---
---Being honest about what it buys: at that height it cannot separate "in flight
---towards the pile" from "high on a tall pile", and it is not trying to. What it
---rejects is an object held or parked well above the slot, which would otherwise
---be counted as part of the pile purely because its x/z line up.
local PILE_SCAN_MAX_Y = 8.0

---What is physically sitting on one of a seat's piles, by card name.
---
---The READ half of the pile primitives, and the only one there is: nothing in
---the engine has ever asked the TABLE what a pile holds -- every discard/banish
---lookup goes through the LOGICAL list in `State.players[pk]`. That is the right
---default (the logical list is the rules' list), but it makes the two
---unfalsifiable against each other, and Stage 3's bot has to be able to see what
---a player can see. The live probes use it for the same reason.
---
---Both physical shapes count: a loose `Card`, and a `Deck` for the pile TTS has
---merged (two cards dropped on one slot become a Deck object -- the mechanism
---`Bridge._deployed_card_target`'s doc block records as having stranded two
---card_guids once).
---
---⚠️ **Order is not meaningful.** getAllObjects enumerates in no defined order,
---and a merged Deck's rows are bottom-to-top while loose cards on top of it are
---not ordered against it at all. Use this for membership and counts, never to
---decide what is on top.
---
---The two piles' acceptance windows are disjoint by construction, so no card can
---be reported on both -- see PILE_SCAN_TOL_XZ for why that mattered more than
---covering the 0.2 band between them.
---
---Read-only and never throws: every TTS touch is pcall'd and any failure --
---an unknown pile name, an unknown seat, a faulting scan -- yields `{}`.
---@param player_key string "player1" or "player2"
---@param which string "discard" or "banish"
---@return string[] names flat, unordered
function Bridge.pile_card_names(player_key, which)
    local out = {}
    local base = Bridge.pile_anchor(player_key, which)
    if not base then
        return out
    end
    for _, hit in ipairs(Bridge.card_objects_at_anchor(base)) do
        local obj = hit.obj
        if hit.type == "Card" then
            local name = _resolve_card_obj_name(obj)
            if type(name) == "string" and name ~= "" then
                table.insert(out, name)
            end
        elseif hit.type == "Deck" then
            local ok_data, data = pcall(function()
                return obj.getData()
            end)
            if ok_data and type(data) == "table" and type(data.ContainedObjects) == "table" then
                for _, info in ipairs(data.ContainedObjects) do
                    local name = _deck_row_name(info)
                    if type(name) == "string" and name ~= "" then
                        table.insert(out, name)
                    end
                end
            end
        end
    end
    return out
end

---A seat's pile origin, as a COPY of the {x, y, z} array the pile placers and
---`Bridge.pile_card_names` use, or nil for an unknown seat / pile name.
---
---A copy so a caller cannot move a pile by writing into the result.
---@param player_key string "player1" or "player2"
---@param which string "discard" or "banish"
---@return table|nil base {x, y, z}
function Bridge.pile_anchor(player_key, which)
    local base
    if which == "discard" then
        base = DISCARD_POSITIONS[player_key]
    elseif which == "banish" then
        base = BANISH_POSITIONS[player_key]
    end
    if not base then
        return nil
    end
    return { base[1], base[2], base[3] }
end

---Every Card / Deck object physically sitting on an anchor -- THE pile finder.
---
---Factored out of `Bridge.pile_card_names` in S46 so the new-game teardown
---(`Setup.teardown_previous_game`, sweep 5) destroys exactly what the pile read
---would report, by construction: the same PILE_SCAN_TOL_XZ window, the same
---PILE_SCAN_MAX_Y cap, the same `.type` read. Two copies of the window would let
---the teardown leave behind a card the next game's pile read then counts.
---
---Read-only and never throws; every TTS touch is pcall'd, a faulting scan
---yields `{}`.
---
---WHAT IS MEASURED (2026-09-26) about the objects this can meet, from the
---teardown that calls it right after destroying and bagging things:
---  * m1: on a DESTROYED object, `isDestroyed()` and `getGUID()` are safe, but
---    `getPosition()` from a LATER frame throws a CLR NullReferenceException
---    that bypasses pcall.
---  * m3: straight after `destroyObject(x)`, in the SAME call, x is already
---    ABSENT from `getAllObjects()` and `getObjectFromGUID` answers nil
---    (`getPosition()` still answers). The NRE is a later-frame hazard only.
---  * m4: after `putObject` into a bag, the object is STILL listed and readable
---    for the rest of that frame (mid-flight), and gone the next.
---So no NRE is reachable from here today. `skip` (optional, GUID -> true) keeps
---it that way defensively: the GUID -- safe on any handle -- is read FIRST, and
---a skipped object's position and type are never read at all. The teardown
---passes what it has already destroyed or bagged this pass.
---
---Not a contradiction of the older warnings in this file ("getAllObjects() can
---hand back a wrapper for an object TTS already destroyed" -- is_standee_object,
---_standee_claim_candidate, `_deployed_area_occupied` (~4407),
---`Bridge._ambush_deploy_radius` (~6811) and `Bridge.show_relic_display_buttons`
---(~9568) -- named by function, the line numbers drift): those describe the
---LATER-frame hazard of m1 (a wrapper captured in one frame and touched in
---another), which m3 does not rule out; m3 only says a same-call destroy is
---already unlisted.
---@param base table {x, y, z} array form
---@param skip table<string, boolean>|nil GUIDs to pass over without reading
---@return table[] hits `{ obj = <object>, type = "Card"|"Deck" }`, unordered
function Bridge.card_objects_at_anchor(base, skip)
    local out = {}
    if type(base) ~= "table" or type(base[1]) ~= "number" or type(base[3]) ~= "number" then
        return out
    end
    if not getAllObjects then
        return out
    end
    local ok_all, all = pcall(function()
        return getAllObjects()
    end)
    if not ok_all or type(all) ~= "table" then
        return out
    end
    for _, obj in ipairs(all) do
        local skipped = false
        if obj and skip then
            local ok_g, g = pcall(function()
                return obj.getGUID()
            end)
            skipped = ok_g and g ~= nil and skip[g] == true
        end
        if obj and not skipped then
            local ok_pos, pos = pcall(function()
                return obj.getPosition()
            end)
            local near = ok_pos
                and type(pos) == "table"
                and type(pos.x) == "number"
                and type(pos.z) == "number"
                and math.abs(pos.x - base[1]) < PILE_SCAN_TOL_XZ
                and math.abs(pos.z - base[3]) < PILE_SCAN_TOL_XZ
                and (type(pos.y) ~= "number" or pos.y <= PILE_SCAN_MAX_Y)
            if near then
                -- `.type`, not `.tag`: the same read `_try_zone_scan` makes, and
                -- the one the deck/card scans in this file are live-proven on.
                -- At RUNTIME `.type` reports "Card" / "Deck" for custom cards
                -- and decks too -- the save JSON's CardCustom / DeckCustom
                -- `Name` is not what the Lua API returns.
                local ok_type, obj_type = pcall(function()
                    return obj.type
                end)
                if ok_type and (obj_type == "Card" or obj_type == "Deck") then
                    table.insert(out, { obj = obj, type = obj_type })
                end
            end
        end
    end
    return out
end

---Is this object a relic Card, or a Deck holding at least one relic row?
---
---Named by CardID through the S45 resolvers (`_resolve_card_obj_name` for a
---Card, `_deck_row_name` for each Deck row) -- every relic card in the mod has
---an EMPTY Nickname (CA-57), so a getName() test finds none -- and judged by
---`CARD_DB[name].card_type == "relic"`. Used by the new-game teardown
---(`Setup.teardown_previous_game`, sweep 1) to find game 1's relic deck clone,
---display cards, refilled cards and docked relics by what they ARE, which still
---works when the handle that created them is dead (a `group()`-rebuilt deck).
---
---ANY relic row, not all: a relic deck that has swallowed a stray non-relic is
---still game 1's relic deck. Never throws.
---@param obj userdata
---@return boolean
function Bridge.is_relic_object(obj)
    if not obj or not CARD_DB then
        return false
    end
    local ok_type, otype = pcall(function()
        return obj.type
    end)
    if not ok_type then
        return false
    end
    local function is_relic_name(name)
        local db = type(name) == "string" and name ~= "" and CARD_DB[name] or nil
        return db ~= nil and db.card_type == "relic"
    end
    if otype == "Card" or otype == "CardCustom" then
        return is_relic_name(_resolve_card_obj_name(obj))
    end
    if otype == "Deck" or otype == "DeckCustom" then
        local ok_data, data = pcall(function()
            return obj.getData()
        end)
        if ok_data and type(data) == "table" and type(data.ContainedObjects) == "table" then
            for _, info in ipairs(data.ContainedObjects) do
                if type(info) == "table" and is_relic_name(_deck_row_name(info)) then
                    return true
                end
            end
        end
    end
    return false
end

-- =========================================================
-- Deployed-card area: give a summoned unit a real physical card
-- =========================================================

---Face-up landing rotation for the deployed-card area, per seat, so the card
---reads right-side-up for its owner. Same convention as SEEKER_ZONE_ROTATIONS
---and HAND_ZONE_ROTATIONS (Red seated south → y = 180, Blue north → y = 0);
---z = 0 is face-up. Every writer to the row reads this table: the summon path
---(Bridge.take_card_to_deployed_area), the production deploy path
---(Bridge.place_unit) and the callerless Bridge.deploy_unit, which used to
---hardcode { 0, 0, 0 } and would have landed Red's card upside-down among a
---row of cards at y = 180 the day anything called it.
local DEPLOYED_CARD_ROTATIONS = {
    player1 = { 0, 180, 0 },
    player2 = { 0, 0, 0 },
}

---Direction the deployed-card row marches in, read off the base entry.
---
---It used to be DERIVED, from the sign of base[1], and that derivation cannot
---survive the row moving in front of the seats: both rows now start at their
---owner's LEFT and grow rightward, which is +x from x = -14 for Red (who
---faces +z) and -x from x = +14 for Blue. Sign-of-base returns -1 for Red
---there and marches the row straight off the table edge.
---
---Any NEGATIVE `dir` reads as -1, not just a literal -1. The test used to be
---`base.dir == -1`, so a seat written with dir = -2 (or -0.5, or any other
---plausible way of saying "the other way") marched the row the WRONG way and
---the mistake was invisible -- the row simply ran off in the wrong direction
---and started refusing at the keep-out. Normalising the sign costs nothing and
---removes a silent failure mode. A MISSING dir still reads as +1; see the note
---on Bridge.DEPLOYED_CARD_POSITIONS for what that costs a +x seat.
---@param base table {x, y, z, dir} array form plus the seat's direction
---@return number 1 or -1
local function _deployed_row_dir(base)
    if type(base) == "table" and type(base.dir) == "number" and base.dir < 0 then
        return -1
    end
    return 1
end

---Resting place of one slot in a player's deployed-card row.
---
---Pure geometry: no clamping, no guard. Whether a slot is USABLE is
---Bridge._deployed_card_target's question, and its answer for an unusable one
---is nil rather than a corrected position — see DEPLOYED_CARD_KEEP_OUT_X.
---This function is also what _deployed_area_occupied maps a resting object's x
---back through, and that scan legitimately asks about slots past the cap.
---@param base table {x, y, z, dir} array form plus the seat's direction
---@param slot integer 0-based
---@return table {x=,y=,z=}
local function _deployed_slot_position(base, slot)
    return {
        x = base[1] + slot * DEPLOYED_CARD_OFFSET * _deployed_row_dir(base),
        y = base[2],
        z = base[3],
    }
end

---Slot indices in a player's deployed-card row that some object is already
---resting on.
---
---Read off the LIVE TABLE, not off State, for the same reason
---_occupied_tray_slots is: it survives a reload, it sees cards no unit owns,
---and it sees a merged Deck — which is the object a second card dropped on an
---occupied slot creates, and which strands both cards permanently once their
---GUIDs stop resolving.
---
---ANY resting object holds its slot, not just a Card or a Deck. The filter was
---tag-based when the row lived beside the deck column, where nothing else ever
---sits; the row now crosses the open table between the battlefield and the
---player's hand, which is exactly where a knocked-over standee, a token or a
---die ends up — and each of those was invisible to the scan, so the allocator
---dealt a card straight onto it.
---@param base table {x, y, z, dir} array form plus the seat's direction
---@return table<integer, boolean>
local function _deployed_area_occupied(base, skip_guid)
    local occupied = {}
    if not getAllObjects then
        return occupied
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        return occupied
    end
    local step = DEPLOYED_CARD_OFFSET * _deployed_row_dir(base)
    for _, obj in ipairs(all_objs) do
        -- S98 round 9: the card being parked does not hold a slot against
        -- itself (a unit card dropped ON the row used to be sent on to the
        -- next free slot, and the row ended up shuffled, with a gap).
        local own = false
        if skip_guid then
            pcall(function()
                own = obj.getGUID() == skip_guid
            end)
        end
        -- Every read is individually pcall'd: getAllObjects can hand back a
        -- wrapper for an object TTS already destroyed and touching any field
        -- on it faults (feedback_tts_stale_userdata). That is also why the
        -- position read stays its own pcall now that the tag no longer gates
        -- it — a stale wrapper reaches this line instead of being filtered out
        -- one step earlier.
        local ok_pos, pos = pcall(function()
            return obj.getPosition()
        end)
        if
            ok_pos
            and type(pos) == "table"
            and type(pos.x) == "number"
            and type(pos.z) == "number"
            and math.abs(pos.z - base[3]) <= DEPLOYED_CARD_SLOT_TOL
            and not own
        then
            local slot = math.floor((pos.x - base[1]) / step + 0.5)
            if slot >= 0 and math.abs(pos.x - _deployed_slot_position(base, slot).x) <= DEPLOYED_CARD_SLOT_TOL then
                occupied[slot] = true
            end
        end
    end
    return occupied
end

---Slots handed out for each player's deployed-card row, keyed slot -> value:
---`true` while a take is still in flight, then the parked card's GUID once it
---lands. NOT persisted and NOT authoritative — the live scan above is. This
---only covers the window the scan cannot see: a card whose setPositionSmooth
---has been issued but has not moved the object yet, which is exactly what two
---summons resolving in the same frame hit.
---
---Exposed under an underscore, like Bridge._pool_pending_slots, so a spec can
---reset it between tests.
---@type table<string, table<integer, boolean|string>>
Bridge._deployed_card_slots = Bridge._deployed_card_slots or {}

---Where the next card in a player's deployed-card area belongs.
---
---**Never derived from the unit count.** It used to be: `count - 1` owned
---units, on the theory that Spells._deploy_unit writes State.units[uid] before
---binding its card. That count FALLS when a unit dies and RISES again on the
---next summon, while the cards already parked in the area do not move — so a
---death-then-summon cycle handed out a slot that was still occupied, TTS
---merged the two cards into a Deck, both units' card_guid stopped resolving,
---and Combat.process_defeat's move_card_to_discard silently no-opped for both.
---The merged Deck then sat 3.0 from the discard slot, outside that scanner's
---2.0 tolerance, so nothing could ever find it again. It also counted units
---whose card is not in the area at all (every normally-deployed unit's card
---rests where the player dropped it), so the row skipped slots as well.
---
---Allocation is therefore against what is actually PARKED: the lowest slot
---that neither holds a resting Card/Deck nor is spoken for by a card this
---session has already sent there and whose unit is still alive.
---The slot INDEX comes back as a second return value rather than a field on
---the target: the target is handed straight to setPositionSmooth, and a
---position table with strays in it is not something to make TTS's Vector
---marshalling adjudicate.
---
---**nil has THREE meanings and the third return value tells them apart.**
---Until the row was capped at twelve slots, nil effectively only ever meant
---"there is no such seat", and every caller collapsed it into that one string
----- so the day the cap became reachable (the row went from summons-only to
---EVERY deployed unit) a saturated row started reporting itself as a seat that
---does not exist, and the caller that only beacons on a THROW reported nothing
---at all. The first two return values are unchanged, so a caller that does not
---care keeps working verbatim.
---@param player_key string
---@return table|nil target {x=,y=,z=}; nil for any of the three reasons below
---@return integer|nil slot 0-based index of the slot that target is; nil with target
---@return string|nil reason nil on success, else "no row for <player_key>" /
---  "row full" / "slot inside standee tray"
---@param skip_guid string|nil S98 round 9: the card this slot is FOR. Where it
---  rests now is not counted as taken, so a card already on the row keeps its
---  slot when that is the first free one.
function Bridge._deployed_card_target(player_key, skip_guid)
    local base = (Bridge.DEPLOYED_CARD_POSITIONS or {})[player_key]
    if not base then
        return nil, nil, "no row for " .. tostring(player_key)
    end

    local occupied = _deployed_area_occupied(base, skip_guid)

    local held = Bridge._deployed_card_slots[player_key]
    if not held then
        held = {}
        Bridge._deployed_card_slots[player_key] = held
    end
    -- A remembered slot is only still spoken for while a LIVE unit of this
    -- player owns the card that went there. Defeat removes the State.units
    -- entry (combat.lua:1145) and Combat.process_defeat moves the card off to
    -- the discard, so a death frees the slot on both axes at once.
    local bound = {}
    if State and type(State.units) == "table" then
        for _, u in pairs(State.units) do
            if type(u) == "table" and u.owner == player_key then
                local card_guid = u.card_guid
                if type(card_guid) == "string" and card_guid ~= "" then
                    bound[card_guid] = true
                end
            end
        end
    end
    for slot, holder in pairs(held) do
        if holder == true or (type(holder) == "string" and bound[holder]) then
            occupied[slot] = true
        else
            held[slot] = nil
        end
    end

    local slot = 0
    while slot < DEPLOYED_CARD_MAX_SLOTS and occupied[slot] do
        slot = slot + 1
    end
    if slot >= DEPLOYED_CARD_MAX_SLOTS then
        return nil, nil, "row full"
    end
    -- Rim test, not centre test: math.abs(x) + half a card body against the
    -- tray's inner edge, so what is refused is a card BODY in the rack rather
    -- than a card CENTRE past the line (see DEPLOYED_CARD_KEEP_OUT_X). The
    -- math.abs is what fences BOTH trays with one number -- Blue's is at
    -- NEGATIVE x, mirrored through the origin, not in z -- and must not be
    -- made sign-aware.
    --
    -- At the shipped geometry the cap above and this test agree on twelve, so
    -- neither is covering for the other; both are kept because they answer
    -- different questions. The cap: how many cards a seat gets, wherever its
    -- base is. This: whether the slot the base actually produced is a place a
    -- card may go, since Bridge.DEPLOYED_CARD_POSITIONS is writable.
    local target = _deployed_slot_position(base, slot)
    if math.abs(target.x) + DEPLOYED_CARD_HALF_WIDTH >= DEPLOYED_CARD_KEEP_OUT_X then
        return nil, nil, "slot inside standee tray"
    end
    return target, slot
end

---Drop a card object onto its deployed-area slot, then LOCK it there.
---
---**Why the lock.** The row is the only strip of unlocked engine-owned objects
---on the table, and it now sits where loose objects actually come to rest: the
---open lane between the battlefield and the hand zones. Measured from the
---shipped save, Die_20 lies at (-3.97, 1.37, 18.19) — 1.31 in z from player2's
---row line at 19.5, outside DEPLOYED_CARD_SLOT_TOL by 0.11 inches, and its x
---maps to slot 7. Combat.roll_die / Combat.await_player_roll do not randomise
---in script: they wait on a physical onObjectRandomize, on every attack and
---every retaliation, so dice land in that lane all game. One coming to rest
---0.12 further in z silently holds a slot for as long as it lies there.
---
---The other half is the card itself: knocked more than DEPLOYED_CARD_SLOT_TOL
---out of its slot it becomes invisible to the occupancy scan, and
---Bridge._deployed_card_slots is deliberately not persisted — so after a
---reload the allocator re-deals that slot and TTS merges the two cards into a
---Deck, which is the state that strands both card_guids.
---
---Same shape as Bridge.move_card_to_attachment_slot and
---Bridge.move_relic_to_display_slot: lock 60 frames later so the
---setPositionSmooth has landed first, pcall-wrapped, and NO else-branch —
---without Wait the honest fallback is the pre-lock behaviour, because locking
---synchronously would freeze the card mid-flight.
---
---**Every exit from the row must unlock first.** Bridge.move_card_to_discard,
---move_card_to_banish, move_card_to_seeker_zone and _place_card_obj_in_hand
---(reached from move_card_to_hand, which is how Everlasting Heart takes a
---deployed unit's card back) all now open with setLock(false). They did NOT
---before this change — a card that is locked and never unlocked is worse than
---one that is never locked, so those four unlocks are part of this fix, not
---housekeeping next to it.
---@param card_obj userdata The card
---@param target table {x=,y=,z=}
---@param rot table {x,y,z} array form
---@param lift_first boolean|nil true for a card coming out of a hand zone, and
---  (S51) for a loose discard card, whose caller binds `card_guid` and may
---  anchor on this card's position in the SAME frame -- a smooth move alone
---  would still read the discard spot then
local function _park_deployed_card(card_obj, target, rot, lift_first)
    -- S193 (online fix 2.1): a deployed unit's card, or an attachment docked
    -- behind its bearer, is public on the table -- whichever path deployed or
    -- equipped it (a confirm, a scripted deploy, an in-activation equip).
    if Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end
    if lift_first then
        -- Hand-zone-owned cards are auto-arranged by TTS: a plain
        -- setPositionSmooth is intercepted and the card snaps back into its
        -- slot before it clears the zone bounds (live report 2026-05-16 —
        -- Bridge.discard_hand_card_by_name carries the same workaround).
        -- Lift it out INSTANTLY first, then let the final placement animate.
        -- S40: unlock here as well -- a locked card ignores setPosition too,
        -- and doing it inside the branch keeps the three lift sites from
        -- drifting apart.
        pcall(function()
            card_obj.setLock(false)
        end)
        pcall(function()
            card_obj.setPosition(target)
        end)
    end
    pcall(function()
        card_obj.setPositionSmooth(target)
    end)
    pcall(function()
        card_obj.setRotation({ x = rot[1], y = rot[2], z = rot[3] })
    end)
    if Wait and Wait.frames then
        Bridge._lock_after_frames(card_obj, 60)
    end
end

---Find a card by name inside a container's ContainedObjects.
---Matches CardID via CARD_ID_MAP first, then Nickname — same order as
---Bridge.take_deck_card_to_hand and move_card_from_discard_to_banish.
---@param container userdata Deck-typed object
---@param card_name string
---@return string|nil guid
local function _container_match_guid(container, card_name)
    local ok_data, data = pcall(function()
        return container.getData()
    end)
    if not ok_data or type(data) ~= "table" or type(data.ContainedObjects) ~= "table" then
        return nil
    end
    for _, info in ipairs(data.ContainedObjects) do
        local name = ""
        if info.CardID then
            name = Config.map_card_id(info.CardID, info.CustomDeck) or ""
        end
        if name == "" and type(info.Nickname) == "string" then
            name = info.Nickname
        end
        if name == card_name and info.GUID then
            return info.GUID
        end
    end
    return nil
end

---Take a card out of a container (a draw deck, or a discard pile that has
---merged into a Deck object) onto the deployed-card slot.
---
---The GUID is read off the object handed to `callback_function`, NEVER off
---takeObject's synchronous return. Two independent measurements from this
---session say why: 160 of the 552 model objects in Saves/TS_Save_1.json share
---a GUID with another object, and TTS reassigns colliding GUIDs when an
---object spawns — so a GUID captured synchronously can resolve to nothing, or
---to the wrong twin.
---
---Nothing is ever put back into a deck here, so the locked-deck silent-loss
---quirk (putObject on a LOCKED deck swallows the card and still looks like it
---worked) is out of reach of this path by construction.
---@param container userdata
---@param match_guid string
---@param card_name string
---@param target table {x=,y=,z=}
---@param rot table final rotation, {x,y,z} array form
---@param take_rot table rotation to spawn at
---@param origin string reported back as the callback's third value
---@param finish fun(success: boolean, guid: string|nil, detail: string|nil)
local function _take_container_card(container, match_guid, card_name, target, rot, take_rot, origin, finish)
    local ok_take, taken = pcall(function()
        return container.takeObject({
            guid = match_guid,
            position = target,
            rotation = take_rot,
            smooth = false,
            callback_function = function(card)
                if not card then
                    finish(false, nil, "takeObject callback received no card for '" .. card_name .. "'")
                    return
                end
                local ok_guid, guid = pcall(function()
                    return card.getGUID()
                end)
                if not ok_guid or type(guid) ~= "string" or guid == "" then
                    finish(false, nil, "could not read GUID of taken '" .. card_name .. "'")
                    return
                end
                _park_deployed_card(card, target, rot, false)
                finish(true, guid, origin)
            end,
        })
    end)
    if not ok_take then
        finish(false, nil, "takeObject failed: " .. tostring(taken))
    elseif not taken then
        finish(false, nil, "takeObject returned nil for '" .. card_name .. "'")
    end
    -- Otherwise the callback above resolves `finish` once TTS confirms the
    -- spawn; the one-shot latch makes the two harmless to each other.
end

---Source scanner: the owner's TTS hand zone.
---@return boolean handled true when this source decided the outcome
local function _deployed_take_from_hand(player_key, card_name, target, rot, finish)
    local player = State.players and State.players[player_key]
    local color = player and player.color
    if not color or not _G.Player then
        return false
    end
    -- TTS exposes Player as userdata, not a Lua table — don't gate on type().
    local ok_seat, seat = pcall(function()
        return Player[color]
    end)
    if not ok_seat or not seat then
        return false
    end
    local ok_hand, hand_objs = pcall(function()
        return Player[color].getHandObjects()
    end)
    if not ok_hand or type(hand_objs) ~= "table" then
        return false
    end
    for _, card in ipairs(hand_objs) do
        if _resolve_card_obj_name(card) == card_name then
            local ok_guid, guid = pcall(function()
                return card.getGUID()
            end)
            if ok_guid and type(guid) == "string" and guid ~= "" then
                pcall(function()
                    card.setLock(false)
                end)
                _park_deployed_card(card, target, rot, true)
                finish(true, guid, "hand")
                return true
            end
            -- Matched but the GUID is unreadable: keep looking, a duplicate
            -- copy further down the hand may be readable.
        end
    end
    return false
end

---Source scanner: the owner's discard pile. Loose Cards and a merged Deck are
---both possible — two cards dropped on the same slot become a Deck object.
---@return boolean handled
local function _deployed_take_from_discard(player_key, card_name, target, rot, finish)
    local discard_pos = DISCARD_POSITIONS[player_key]
    if not discard_pos or not getAllObjects then
        return false
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        return false
    end
    local TOL_XZ = 2.0
    for _, obj in ipairs(all_objs) do
        local ok_pos, pos = pcall(function()
            return obj.getPosition()
        end)
        local near = ok_pos
            and type(pos) == "table"
            and type(pos.x) == "number"
            and type(pos.z) == "number"
            and math.abs(pos.x - discard_pos[1]) < TOL_XZ
            and math.abs(pos.z - discard_pos[3]) < TOL_XZ
        if near then
            local ok_tag, tag = pcall(function()
                return obj.tag
            end)
            if ok_tag and tag == "Card" and _resolve_card_obj_name(obj) == card_name then
                local ok_guid, guid = pcall(function()
                    return obj.getGUID()
                end)
                if ok_guid and type(guid) == "string" and guid ~= "" then
                    -- Attachments are locked at equip time and can come to
                    -- rest on this pile; unlock before moving.
                    pcall(function()
                        obj.setLock(false)
                    end)
                    -- 🔴 S51 fix round (F2): lift_first = true -- an INSTANT
                    -- setPosition to the slot before the smooth one. `finish`
                    -- below binds `unit.card_guid` in this same frame, and a
                    -- bind follow-up (Back for More's relic dock,
                    -- Bridge.attach_relic_to_unit) reads this card's
                    -- getPosition() as its anchor at once. With a smooth move
                    -- alone that read returns the DISCARD spot -- TTS objects
                    -- report where they are mid-flight, not where they are
                    -- going -- and the relic was docked under the discard
                    -- pile. The hand path already lifts first; the takeObject
                    -- path spawns at the target with smooth = false.
                    _park_deployed_card(obj, target, rot, true)
                    finish(true, guid, "discard")
                    return true
                end
            elseif ok_tag and tag == "Deck" then
                local match = _container_match_guid(obj, card_name)
                if match then
                    -- The discard lies face-UP (move_card_to_discard writes
                    -- z = 0), so the card spawns at its final rotation — the
                    -- face-down-deck y = 90 quirk does not apply here.
                    _take_container_card(obj, match, card_name, target, rot, rot, "discard", finish)
                    return true
                end
            end
        end
    end
    return false
end

---Source scanner: the owner's draw deck.
---@return boolean handled
local function _deployed_take_from_deck(player_key, card_name, target, rot, finish)
    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve or not deck_obj then
        return false
    end
    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    if not (ok_type and deck_type == "Deck") then
        -- Degenerate single-card deck (or an unreadable/stale wrapper): the
        -- card itself IS the deck, with no getObjects/takeObject to walk.
        -- Bridge.take_deck_card_to_hand carries the same branch.
        if _resolve_card_obj_name(deck_obj) ~= card_name then
            return false
        end
        local ok_guid, guid = pcall(function()
            return deck_obj.getGUID()
        end)
        if not ok_guid or type(guid) ~= "string" or guid == "" then
            return false
        end
        _park_deployed_card(deck_obj, target, rot, false)
        -- The deck is empty now — drop the cache so _resolve_deck rescans
        -- instead of handing back a card that is no longer a deck.
        Bridge._deck_guids[player_key] = nil
        Bridge._deck_objects[player_key] = nil
        finish(true, guid, "deck")
        return true
    end
    local match = _container_match_guid(deck_obj, card_name)
    if not match then
        return false
    end
    -- Face-down deck (z = 180) needs y = 90, not y = 180, to spawn the card
    -- face-up — see Bridge.draw_relic_to_unit's doc block. The seat-correct
    -- final rotation is written in the take callback.
    _take_container_card(deck_obj, match, card_name, target, rot, { 0, 90, 0 }, "deck", finish)
    return true
end

---Source scanner (S103): the owner's Seeker zone slot -- a Seeker played by a
---"Play a unit" channel (Answer the Call, Dimension Breach) from the zone, the
---way Bridge.place_unit parks a Seeker dragged out of it. A loose Card named
---`card_name` within 2" of SEEKER_ZONE_POSITIONS[player_key]; the legacy card
---3" along and the opponent's zone never match. Explicit-only: it is NOT in
---DEPLOYED_CARD_SOURCE_ORDER, so a source-less take never reaches the zone.
---@return boolean handled
local function _deployed_take_from_seeker_zone(player_key, card_name, target, rot, finish)
    local zone_pos = SEEKER_ZONE_POSITIONS[player_key]
    if not zone_pos or not getAllObjects then
        return false
    end
    local ok_all, all_objs = pcall(getAllObjects)
    if not ok_all or type(all_objs) ~= "table" then
        return false
    end
    local TOL_XZ = 2.0
    for _, obj in ipairs(all_objs) do
        local ok_pos, pos = pcall(function()
            return obj.getPosition()
        end)
        local near = ok_pos
            and type(pos) == "table"
            and type(pos.x) == "number"
            and type(pos.z) == "number"
            and math.abs(pos.x - zone_pos[1]) < TOL_XZ
            and math.abs(pos.z - zone_pos[3]) < TOL_XZ
        if near then
            local ok_tag, tag = pcall(function()
                return obj.tag
            end)
            if ok_tag and tag == "Card" and _resolve_card_obj_name(obj) == card_name then
                local ok_guid, guid = pcall(function()
                    return obj.getGUID()
                end)
                if ok_guid and type(guid) == "string" and guid ~= "" then
                    pcall(function()
                        obj.setLock(false)
                    end)
                    -- lift_first: the bind reads this card at once (the
                    -- discard scanner's S51 F2 reasoning).
                    _park_deployed_card(obj, target, rot, true)
                    finish(true, guid, "seeker_zone")
                    return true
                end
            end
        end
    end
    return false
end

local DEPLOYED_CARD_SOURCES = {
    hand = _deployed_take_from_hand,
    discard = _deployed_take_from_discard,
    deck = _deployed_take_from_deck,
    seeker_zone = _deployed_take_from_seeker_zone,
}
local DEPLOYED_CARD_SOURCE_ORDER = { "hand", "discard", "deck" }

---Move a unit's physical card into its owner's deployed-card area and report
---the card's GUID, so a summoned unit can be bound to a real card object.
---
---**Why this exists.** Spells._deploy_unit never set `unit.card_guid`, and
---Combat.process_defeat dispatches the physical card through
---move_card_to_discard / move_card_to_banish / move_card_to_seeker_zone —
---each of which returns immediately on a nil guid. So for every summoned unit
---the card silently never left play. Binding a real GUID is what closes that.
---
---**`source` is a HARD restriction, not a preference.** The three sources are
---the three the seven Spells._deploy_unit call sites measurably use: `hand`
---(Dimension Breach, Answer the Call, Decree of Valcaris, Deadly Bargain, and
---Mind Harvest — whose owner is the OPPONENT, whose hand it came from), `deck`
---(Duplicate, after Phases._remove_from_deck took the logical copy) and
---`discard` (Back for More). Falling back across them would let a
---deck-sourced summon steal a second copy the player is holding in hand,
---which silently costs them a card and leaves a phantom in the deck. Pass nil
---only when the source genuinely is not known; it then tries hand → discard →
---deck in that order.
---
---**Never throws.** Same contract as Bridge.take_deck_card_to_hand and
---Bridge.claim_standee_for_card: reachable from inside a decision callback
---running under a continuations drain (G1), so every exit resolves through
---`callback`, exactly once (one-shot latch), and never as a raised error.
---
---**`callback` may fire on a LATER frame.** The hand and loose-Card discard
---paths are synchronous; any path that goes through takeObject (a merged
---discard pile, the draw deck) waits on TTS. Bind the GUID from inside the
---callback, never after the call returns.
---
---**Failure is a supported outcome.** A Deck-Importer game, a card a player
---has dragged somewhere unexpected, or a summon of a card with no physical
---copy at all all end here. The unit is still fully playable; its card just
---stays where it is, which is exactly today's behaviour for every summon.
---@param player_key string owner of the deployed-card area
---@param card_name string CARD_DB name
---@param source string|nil "hand" | "discard" | "deck" | "seeker_zone" (S103,
---  explicit only); nil tries hand, discard, deck
---@param callback fun(success: boolean, card_guid: string|nil, detail: string|nil)|nil
---  On success: (true, card_guid, source_that_produced_it).
---  On failure: (false, nil, reason).
function Bridge.take_card_to_deployed_area(player_key, card_name, source, callback)
    callback = callback or function() end
    local resolved = false
    ---Set once a slot has been picked, so the resolution can record which card
    ---landed there (or hand the slot straight back when nothing did). Held
    ---across the async sources: takeObject can resolve frames later, and until
    ---it does the slot is invisible to the live scan.
    local reserved_slot = nil
    local function finish(success, guid, detail)
        if resolved then
            return
        end
        resolved = true
        local held = Bridge._deployed_card_slots[player_key]
        if held and reserved_slot then
            if success and type(guid) == "string" and guid ~= "" then
                held[reserved_slot] = guid
            else
                held[reserved_slot] = nil
            end
        end
        callback(success, guid, detail)
    end

    if type(card_name) ~= "string" or card_name == "" then
        finish(false, nil, "no card_name given")
        return
    end
    local target, slot, reason = Bridge._deployed_card_target(player_key)
    if not target then
        -- Report the allocator's OWN reason. This used to collapse all three
        -- into "no deployed-card area for X", which claims the row does not
        -- exist when the usual truth is that it is full -- and the one caller
        -- that reads this (Spells._bind_summoned_card) only beacons when the
        -- pcall THROWS, so a false return was completely silent, card_guid was
        -- never set, and Combat.process_defeat then returned on the nil guid
        -- and left the unit's card on the table for the rest of the game.
        finish(false, nil, reason or ("no deployed-card area for " .. tostring(player_key)))
        return
    end
    reserved_slot = slot
    if reserved_slot then
        Bridge._deployed_card_slots[player_key][reserved_slot] = true
    end
    local rot = DEPLOYED_CARD_ROTATIONS[player_key] or { 0, 0, 0 }

    local order = DEPLOYED_CARD_SOURCE_ORDER
    if DEPLOYED_CARD_SOURCES[source] then
        order = { source }
    end

    for _, src in ipairs(order) do
        local ok_scan, handled = pcall(DEPLOYED_CARD_SOURCES[src], player_key, card_name, target, rot, finish)
        -- `resolved` is tested as well as `handled`: a scanner that resolves
        -- and THEN throws must not let the next one move a second card.
        if resolved or (ok_scan and handled) then
            return
        end
    end
    finish(
        false,
        nil,
        "no physical '" .. card_name .. "' in " .. table.concat(order, "/") .. " for " .. tostring(player_key)
    )
end

-- =========================================================
-- Bid zone management
-- =========================================================

---Spawn thin block markers at each player's discard and banish pile so
---the labels are visible on hover. Idempotent: tracks spawned GUIDs and
---won't re-spawn if already present.
---@type table<string, string>
Bridge._pile_label_guids = Bridge._pile_label_guids or {}

function Bridge.spawn_pile_labels()
    -- Clean up any stale pile-label blocks left behind by earlier spawn-configs
    -- (old positions / oversized geometry). Name match is the marker — nothing
    -- else in the scene is called "Discard (Red)" etc.
    local STALE_NAMES = {
        ["Discard (Red)"] = true,
        ["Discard (Blue)"] = true,
        ["Banish (Red)"] = true,
        ["Banish (Blue)"] = true,
    }
    for _, o in ipairs(getAllObjects()) do
        if o and o.getName and STALE_NAMES[o.getName()] then
            pcall(function()
                o.destruct()
            end)
        end
    end
    Bridge._pile_label_guids = {}

    -- Each label is a card-width (2.5") strip placed "below" (further from the
    -- battlefield) the pile landing spot so the text doesn't overlap cards
    -- that stack at the pile position. Rotation is set per-player so the
    -- text reads correctly from that player's seat.
    local LABEL_Z_OFFSET = 2.3 -- strip sits 2.3" past the pile center on the player's side
    local labels = {
        {
            name = "Discard (Red)",
            pos = {
                DISCARD_POSITIONS.player1[1],
                0.92,
                DISCARD_POSITIONS.player1[3] - LABEL_Z_OFFSET,
            },
            rotation = { 0, 0, 0 },
            key = "discard_p1",
        },
        {
            name = "Banish (Red)",
            pos = {
                BANISH_POSITIONS.player1[1],
                0.92,
                BANISH_POSITIONS.player1[3] - LABEL_Z_OFFSET,
            },
            rotation = { 0, 0, 0 },
            key = "banish_p1",
        },
        {
            name = "Discard (Blue)",
            pos = {
                DISCARD_POSITIONS.player2[1],
                0.92,
                DISCARD_POSITIONS.player2[3] + LABEL_Z_OFFSET,
            },
            rotation = { 0, 180, 0 },
            key = "discard_p2",
        },
        {
            name = "Banish (Blue)",
            pos = {
                BANISH_POSITIONS.player2[1],
                0.92,
                BANISH_POSITIONS.player2[3] + LABEL_Z_OFFSET,
            },
            rotation = { 0, 180, 0 },
            key = "banish_p2",
        },
    }
    for _, lbl in ipairs(labels) do
        local existing = Bridge._pile_label_guids[lbl.key]
        if not existing or not getObjectFromGUID(existing) then
            local obj = spawnObject({
                type = "BlockSquare",
                position = lbl.pos,
                rotation = lbl.rotation,
                scale = { 2.5, 0.02, 0.6 },
                sound = false,
                callback_function = function(spawned)
                    pcall(function()
                        spawned.setName(lbl.name)
                        spawned.setColorTint({ r = 0.1, g = 0.1, b = 0.1, a = 0.6 })
                        spawned.setLock(true)
                        Bridge._pile_label_guids[lbl.key] = spawned.getGUID()
                    end)
                end,
            })
            if obj then
                pcall(function()
                    obj.createButton({
                        label = lbl.name,
                        click_function = "_pile_label_noop",
                        function_owner = Global,
                        position = { 0, 0.2, 0 },
                        rotation = { 0, 0, 0 },
                        width = 500,
                        height = 120,
                        font_size = 90,
                        font_color = { 1, 1, 1, 1 },
                        color = { 0, 0, 0, 0 },
                    })
                end)
            end
        end
    end
end

-- No-op click handler for the label button (the "button" is really just a
-- text overlay; the click function is required by the API but does nothing).
function _pile_label_noop() end

-- =========================================================
-- S193 (6.7): the husk tray cue
-- =========================================================
--
-- During the husk stage the four husks wait in their tray (State.husk_tray,
-- captured by Placement.capture_husk_tray), off to the side of the board where
-- nothing says "drag these". The cue is a label strip beside the tray, the
-- same block-plus-text-button shape as Bridge.spawn_pile_labels. It follows
-- on_placement_stage_change (on for "husks", off for anything else) and
-- on_placement_complete (off). A label, not a vector ring: placement owns the
-- Global.setVectorLines channel during the husk stage (its keep-out rings).
--
-- Sized live on 2026-12-16 (the owner's screenshot: the cue was a thin yellow
-- line). Two faults: the text sat INSIDE the block (button y 0.2 on a block
-- 0.02 thick), and it took the block's 6 x 0.8 stretch, so it ran far past the
-- strip as a line. Now the strip lies below the tray's near end, reads from
-- Red's side (the default view), its text is lifted clear of the block and
-- scaled back by the block's own scale (HUSK_CUE_TEXT / the block's x and z),
-- so the letters keep their shape.

---The cue's object name; also how a reload's leftover strip is found.
Bridge.HUSK_CUE_NAME = "Husks: drag one onto the battlefield"
---The strip's block: inches along the text and across it.
Bridge.HUSK_CUE_BLOCK = { x = 5, z = 0.9 }
---Inches the strip sits past the tray's last husk (toward Red's side), and
---inches its centre is moved away from the board (clear of the relic cards).
Bridge.HUSK_CUE_Z_OFFSET = 2.1
Bridge.HUSK_CUE_X_OFFSET = 2.0
---World size of the text against a button on an unscaled object.
Bridge.HUSK_CUE_TEXT = 1.2
---GUID of the live strip, or nil.
---@type string|nil
Bridge._husk_cue_guid = nil

---Centre and outer x edge of the captured husk tray, or nil when none.
---@return table|nil centre {x, y, z}
---@return number|nil outer_x the tray's x edge furthest from the table centre
function Bridge._husk_tray_anchor()
    local n, sx, sz = 0, 0, 0
    local min_x, max_x = nil, nil
    for _, entry in pairs(State.husk_tray or {}) do
        local p = type(entry) == "table" and entry.position or nil
        local x = p and (p.x or p[1]) or nil
        local z = p and (p.z or p[3]) or nil
        if type(x) == "number" and type(z) == "number" then
            n = n + 1
            sx, sz = sx + x, sz + z
            if min_x == nil or x < min_x then
                min_x = x
            end
            if max_x == nil or x > max_x then
                max_x = x
            end
        end
    end
    if n == 0 then
        return nil, nil
    end
    local c = { x = sx / n, y = 0.92, z = sz / n }
    return c, (c.x < 0) and min_x or max_x
end

---S193 (6.7): show the husk tray cue. Idempotent (a live strip is reused);
---false when no tray is captured. Never throws.
---@return boolean shown
function Bridge.show_husk_tray_cue()
    local c, outer_x = Bridge._husk_tray_anchor()
    if not c then
        return false
    end
    if Bridge._husk_cue_guid and getObjectFromGUID(Bridge._husk_cue_guid) then
        return true
    end
    -- A strip left by a reload has no tracked GUID: clear it by name first.
    Bridge.hide_husk_tray_cue()
    local sign = (c.x < 0) and -1 or 1
    local min_z = nil
    for _, entry in pairs(State.husk_tray or {}) do
        local p = type(entry) == "table" and entry.position or nil
        local z = p and (p.z or p[3]) or nil
        if type(z) == "number" and (min_z == nil or z < min_z) then
            min_z = z
        end
    end
    local block = Bridge.HUSK_CUE_BLOCK
    local ok = pcall(function()
        local obj = spawnObject({
            type = "BlockSquare",
            position = {
                x = outer_x + sign * Bridge.HUSK_CUE_X_OFFSET,
                y = c.y,
                z = (min_z or c.z) - Bridge.HUSK_CUE_Z_OFFSET,
            },
            -- Long side along x, below the tray's last husk; read from Red's side.
            rotation = { 0, 180, 0 },
            scale = { block.x, 0.02, block.z },
            sound = false,
            callback_function = function(spawned)
                -- The GUID first: a later call that throws must not leave
                -- the strip untracked (hide could then only find it by name).
                pcall(function()
                    Bridge._husk_cue_guid = spawned.getGUID()
                    spawned.setName(Bridge.HUSK_CUE_NAME)
                    spawned.setColorTint({ r = 0.1, g = 0.1, b = 0.1, a = 0.6 })
                    spawned.setLock(true)
                end)
            end,
        })
        if obj then
            pcall(function()
                obj.createButton({
                    label = "HUSKS: drag one onto the battlefield",
                    click_function = "_pile_label_noop",
                    function_owner = Global,
                    -- Above the block's top face (0.5 in its own units).
                    position = { 0, 1.5, 0 },
                    rotation = { 0, 0, 0 },
                    -- Undo the block's stretch, or the letters become a line.
                    scale = { Bridge.HUSK_CUE_TEXT / block.x, 1, Bridge.HUSK_CUE_TEXT / block.z },
                    width = 2400,
                    height = 260,
                    font_size = 150,
                    font_color = { 1, 0.85, 0.3, 1 },
                    color = { 0, 0, 0, 0 },
                })
            end)
        end
    end)
    return ok and true or false
end

---S193 (6.7): remove the husk tray cue -- the tracked strip, and any strip
---of that name a reload left behind. Never throws.
function Bridge.hide_husk_tray_cue()
    local g = Bridge._husk_cue_guid
    Bridge._husk_cue_guid = nil
    if g then
        pcall(function()
            local obj = getObjectFromGUID(g)
            if obj then
                obj.destruct()
            end
        end)
    end
    pcall(function()
        for _, o in ipairs(getAllObjects and getAllObjects() or {}) do
            if o and o.getName and o.getName() == Bridge.HUSK_CUE_NAME then
                o.destruct()
            end
        end
    end)
end

---Listener: the cue is on exactly while the placement stage is "husks".
---@param payload table|nil { stage = string }
function Bridge._on_placement_stage_husk_cue(payload)
    if type(payload) == "table" and payload.stage == "husks" then
        Bridge.show_husk_tray_cue()
    else
        Bridge.hide_husk_tray_cue()
    end
end

---Spawn a single battlefield-sized ScriptingTrigger used as the bid accept
---zone. ScriptingTriggers are invisible to players; Bridge draws the
---visible battlefield outline separately. Idempotent. Both player keys in
---_bid_zone_guids map to the same GUID so per-player APIs still work.
function Bridge.spawn_bid_zones()
    local existing_guid = Bridge._bid_zone_guids.player1
    if existing_guid and getObjectFromGUID(existing_guid) then
        return
    end
    spawnObject({
        type = "ScriptingTrigger",
        position = { x = BID_ZONE_POSITION[1], y = BID_ZONE_POSITION[2], z = BID_ZONE_POSITION[3] },
        scale = { x = BID_ZONE_SCALE[1], y = BID_ZONE_SCALE[2], z = BID_ZONE_SCALE[3] },
        sound = false,
        callback_function = function(obj)
            local g = obj:getGUID()
            Bridge._bid_zone_guids.player1 = g
            Bridge._bid_zone_guids.player2 = g
        end,
    })
end

---Build the battlefield-edge rectangle outline drawn while a bid is awaited.
---@return table vector line table for Global.setVectorLines
local function _battlefield_outline()
    local half_x = BID_ZONE_SCALE[1] / 2
    local half_z = BID_ZONE_SCALE[3] / 2
    local y = BID_ZONE_OUTLINE_Y
    local cx, cz = BID_ZONE_POSITION[1], BID_ZONE_POSITION[3]
    return {
        points = {
            { cx - half_x, y, cz - half_z },
            { cx + half_x, y, cz - half_z },
            { cx + half_x, y, cz + half_z },
            { cx - half_x, y, cz + half_z },
            { cx - half_x, y, cz - half_z },
        },
        color = BID_ZONE_OUTLINE_COLOR,
        thickness = BID_ZONE_OUTLINE_THICKNESS,
        rotation = { 0, 0, 0 },
    }
end

---Signs of the two axes that point from a deployment corner INTO the
---battlefield. The keep-out/deployment quadrant at a corner is the one facing
---the middle of the board, so these two signs are the whole quadrant rule --
---everything else about the corner geometry is derived from them.
---
---Public because placement.lua's hatch needs the SAME quadrant to clip its
---stripes against (`Placement.build_keepout_hatch`). See `corner_arc_points`
---for why there is only one copy of this.
---@param cx number corner x (TTS world)
---@param cz number corner z (TTS world)
---@return integer ix, integer iz each -1 or 1
function Bridge.corner_inward_signs(cx, cz)
    return (cx > 0) and -1 or 1, (cz > 0) and -1 or 1
end

---Points of the quarter-circle arc at one deployment corner, clamped to the
---battlefield tile. The arc spans 90 degrees through the inward quadrant, so
---its two endpoints land on the board edges adjacent to the corner; a corner
---anchored outside the tile has its overhang clamped onto the edge, which
---produces the expected "arc bulging into the battlefield" shape.
---
---ONE COPY, BOTH LAYERS THAT DRAW A CORNER: the per-player assigned-zone arcs
---(below), and placement.lua's keep-out hatch -- its grey boundary arc here,
---and its stripe quadrant via `corner_inward_signs`. placement.lua
---used to carry a line-for-line reimplementation (same four-branch angle
---table, same 24 steps, same clamp) whose comment promised the two would stay
---"superimposable if the corners are ever moved". The corners then moved
---(DEPLOYMENT_CORNERS +/-15.7 -> +/-15) and only the promise kept them in
---step. Retunes must not need two edits.
---@param cx number corner x (TTS world)
---@param cz number corner z (TTS world)
---@param radius number arc radius in inches
---@param y number world y to draw at
---@param bounds table|nil tile to clamp to; defaults to Config.BATTLEFIELD_BOUNDS
---@param steps integer|nil segments in the sweep; defaults to DEPLOY_ZONE_ARC_STEPS
---@return table[] points steps + 1 {x, y, z} triples
function Bridge.corner_arc_points(cx, cz, radius, y, bounds, steps)
    bounds = bounds or Config.BATTLEFIELD_BOUNDS
    steps = steps or DEPLOY_ZONE_ARC_STEPS
    local ix, iz = Bridge.corner_inward_signs(cx, cz)
    -- Start at the clockwise end of the inward quadrant, i.e. the quadrant
    -- whose cosine carries sign ix and whose sine carries sign iz, and sweep
    -- 90 degrees through it.
    local base_angle
    if ix > 0 and iz > 0 then
        base_angle = 0 -- 0°: start pointing +x, sweep to +z
    elseif ix < 0 and iz > 0 then
        base_angle = math.pi / 2 -- 90°: start pointing +z, sweep to -x
    elseif ix < 0 and iz < 0 then
        base_angle = math.pi -- 180°: start pointing -x, sweep to -z
    else
        base_angle = -math.pi / 2 -- 270°: start pointing -z, sweep to +x
    end

    local points = {}
    for i = 0, steps do
        local angle = base_angle + (i / steps) * (math.pi / 2)
        local px = cx + radius * math.cos(angle)
        local pz = cz + radius * math.sin(angle)
        px = math.max(bounds.min_x, math.min(bounds.max_x, px))
        pz = math.max(bounds.min_z, math.min(bounds.max_z, pz))
        table.insert(points, { px, y, pz })
    end
    return points
end

---Build a quarter-circle arc outline for one deployment corner.
---@param zone_id integer 1-4, index into Config.DEPLOYMENT_CORNERS
---@param color table {r,g,b,a}
---@param thickness number
---@return table|nil vector line table, or nil if the zone id is unknown
local function _zone_arc_outline(zone_id, color, thickness)
    local corner = Config.DEPLOYMENT_CORNERS[zone_id]
    if not corner then
        return nil
    end
    return {
        points = Bridge.corner_arc_points(corner[1], corner[3], Config.DEPLOYMENT_ZONE_RADIUS, DEPLOY_ZONE_OUTLINE_Y),
        color = color or { 1, 1, 1 },
        thickness = thickness or DEPLOY_ZONE_OUTLINE_THICKNESS,
        rotation = { 0, 0, 0 },
    }
end

---Build a player's assigned deployment-zone arc.
---
---Goes through Bridge._zone_id_for, which normalises BOTH shapes
---State.deployment_zone is written in: the per-player table bidding.lua
---produces, and the legacy bare integer Setup.choose_deployment_zone used to
---write. Reading `State.deployment_zone[player_key]` directly is a HARD Lua
---error on the integer shape ("attempt to index a number value"), and after
---the D1 reorder the overlay is live during zone choice, so that error is
---reachable rather than theoretical.
---@param player_key string "player1" or "player2"
---@return table|nil vector line table, or nil if no zone assigned
local function _deployment_zone_outline(player_key)
    local zone_id = Bridge._zone_id_for(player_key)
    if not zone_id then
        return nil
    end
    return _zone_arc_outline(zone_id, Bridge.DEPLOY_ZONE_COLORS[player_key], DEPLOY_ZONE_OUTLINE_THICKNESS)
end

---Build a circle outline at a given world position. Used for the activated
---unit's movement-range indicator. radius is in TTS units.
---@param cx number
---@param cz number
---@param radius number
---@param y number
---@param color table {r,g,b,a}
---@param thickness number
---@return table vector line table for Global.setVectorLines
local function _circle_outline(cx, cz, radius, y, color, thickness)
    local steps = 48
    local points = {}
    for i = 0, steps do
        local t = i / steps
        local angle = t * 2 * math.pi
        table.insert(points, { cx + radius * math.cos(angle), y, cz + radius * math.sin(angle) })
    end
    return {
        points = points,
        color = color,
        thickness = thickness,
        rotation = { 0, 0, 0 },
    }
end

---Does this player have a card carrying Ambush still on their staged list?
---
---Card-level, not unit-level: staged entries are cards that have been paid for
---but not yet placed, so `State.units` knows nothing about them and
---`EffectRegistry.has_skill` cannot answer. Drives the violet Concealing
---affordance below and nothing else.
---
---⚠ Attachment-granted Ambush (`Shadow Shroud`) is invisible here BY DESIGN --
---see `Bridge.ambush_deploy_ok` for why it can never apply at deploy time.
---@param player_key string
---@return boolean
function Bridge._staged_has_ambush(player_key)
    local ds = State.deploy_state
    if not player_key or not ds or not ds.staged then
        return false
    end
    if not (EffectRegistry and EffectRegistry.card_has_skill) then
        return false
    end
    for _, entry in ipairs(ds.staged[player_key] or {}) do
        if EffectRegistry.card_has_skill(entry.card_name, "Ambush") then
            return true
        end
    end
    return false
end

---Could a base of radius `r` centred inside any of `host_fps` touch this
---obstacle region? A bbox test, deliberately loose: a false positive costs one
---extra red ring on the table, a false negative costs the overlay its contract.
---@param region table {polygon = {{x,z},...}}
---@param host_fps Footprint[]
---@param r number TTS units
---@return boolean
local function _region_reaches_any(region, host_fps, r)
    local poly = region and region.polygon
    if type(poly) ~= "table" or #poly < 3 then
        return false
    end
    local min_x, min_z, max_x, max_z = math.huge, math.huge, -math.huge, -math.huge
    for _, v in ipairs(poly) do
        min_x, max_x = math.min(min_x, v[1]), math.max(max_x, v[1])
        min_z, max_z = math.min(min_z, v[2]), math.max(max_z, v[2])
    end
    for _, fp in ipairs(host_fps) do
        local b = fp.bounds
        if b and min_x - r <= b.max_x and max_x + r >= b.min_x and min_z - r <= b.max_z and max_z + r >= b.min_z then
            return true
        end
    end
    return false
end

---The keep-out ring for an obstacle region: the region dilated by the
---deployer's base radius, since a base overlaps the rock from `r` away.
---
---When `Geometry.offset_polygon` refuses the polygon (a sharp notch, a
---self-intersecting result) the fallback is the region's bounding box grown by
---`r` -- ALWAYS a superset of the true dilation, so the ring can only ever
---forbid more than the validator does. Drawing nothing here would be the unsafe
---direction: it would leave refused ground inside an unbroken violet ring.
---@param poly table[] {{x,z},...}
---@param r number TTS units
---@return table[]|nil
local function _dilated_keepout_ring(poly, r)
    if type(poly) ~= "table" or #poly < 3 then
        return nil
    end
    local grown = Geometry and Geometry.offset_polygon and Geometry.offset_polygon(poly, r)
    if grown then
        return grown
    end
    local min_x, min_z, max_x, max_z = math.huge, math.huge, -math.huge, -math.huge
    for _, v in ipairs(poly) do
        min_x, max_x = math.min(min_x, v[1]), math.max(max_x, v[1])
        min_z, max_z = math.min(min_z, v[2]), math.max(max_z, v[2])
    end
    return {
        { min_x - r, min_z - r },
        { max_x + r, min_z - r },
        { max_x + r, max_z + r },
        { min_x - r, max_z + r },
    }
end

---Re-render all battlefield overlays (bid zone + deployment zones + Concealing
---ambush affordance + active movement-range circle + reinforcement anchors). A
---single setVectorLines call owns the channel, so all feature sets share this
---function to avoid clobbering each other.
function Bridge._render_overlays()
    local lines = {}
    if Bridge._bid_zone_highlighted.player1 or Bridge._bid_zone_highlighted.player2 then
        table.insert(lines, _battlefield_outline())
    end
    if Bridge._deployment_zones_visible then
        for _, pk in ipairs({ "player1", "player2" }) do
            local outline = _deployment_zone_outline(pk)
            if outline then
                table.insert(lines, outline)
            end
        end
    end
    -- S28-D: Concealing terrain is a legal deploy zone for Ambush units
    -- (SKILL_DB["Concealing"]), and until now nothing on the table said so.
    -- Drawn ONLY while the current deployer is in the placing sub-phase with an
    -- Ambush card still staged, so it appears exactly when it is actionable and
    -- vanishes as soon as that unit is placed. It rides this function's
    -- existing refresh points: Phases._prompt_deploy_place calls
    -- Bridge.show_reinforcement_anchors on every re-prompt, and the placing
    -- sub-phase ends through hide_reinforcement_anchors.
    --
    -- The piece's tall/short regions are outlined too, in the keep-out red
    -- placement.lua already uses. Without them the violet ring would say "drop
    -- anywhere in here" while Terrain.concealing_deploy_ok refuses the rocks --
    -- the same overlay-lies-to-the-player failure placement.lua's
    -- `_is_obstacle_region` comment was written about.
    --
    -- 🔴 BOTH RINGS ARE OFFSET BY THE DEPLOYER'S BASE RADIUS, and that is the
    -- whole point of this block. `concealing_deploy_ok` tests a BASE of radius
    -- r, not a point: the legal ground is the footprint ERODED by r and the
    -- forbidden ground is each obstacle region DILATED by r. Drawing the raw
    -- polygons -- which is what shipped first -- promised the player the entire
    -- rim of the piece and the entire rim of every rock. Measured on the
    -- shipped variant-4 Deathshroud Mire at the standard 0.75" base: 179.21 in²
    -- drawn against 105.43 in² accepted, so 41.2% of the violet area was ground
    -- the validator refuses, and 0.00 in² was accepted-but-undrawn. It
    -- reproduced the exact bug the red rings exist to prevent.
    --
    -- Every obstacle region of EVERY registered piece is ringed, not just the
    -- Concealing piece's own: `concealing_deploy_ok` scans them all, and a
    -- neighbouring piece's boulder overlapping the mire is refused ground that
    -- would otherwise sit inside an unbroken violet ring. Regions too far from
    -- any Concealing footprint to matter are skipped so the table stays clean.
    if State.deploy_state and State.deploy_state.sub_phase == "placing" and Terrain and Geometry then
        local deployer = State.deploy_state.active_deployer
        -- S30 B5. This used to be `Bridge._placed_standee_radius(nil)` -- the
        -- 0.75" no-standee fallback -- with a comment conceding that "a unit
        -- whose model has a larger base than the fallback is still
        -- over-promised by the difference". On this table every standee IS
        -- larger (~1.15" measured), so that difference was not a corner case:
        -- it was a 0.4" band of promised-then-refused ground all the way round
        -- every Concealing piece. `_ambush_deploy_radius` erodes by the LARGEST
        -- base among the staged Ambush cards' own models instead, i.e. by what
        -- the validator will actually measure.
        --
        -- 🔴 AND IT CAN RETURN nil -- S30 FIX ROUND F2. `_staged_has_ambush`
        -- reads the staged CARD name, so it can be true while the radius scan
        -- finds no standee to MEASURE: a Nickname outside STANDEE_NAME_ALIASES,
        -- a model still inside a container, `getAllObjects` faulting, a stale
        -- userdata throw eaten by the pcall arms. Falling back to 0.75" there
        -- restored the exact over-promise this block exists to remove, and
        -- silently -- the ring is drawn as `offset_polygon(poly, -r)` and a
        -- SMALLER r leaves a LARGER polygon, i.e. MORE promised ground. So a
        -- radius that could not be measured draws NOTHING, which is the same
        -- safety direction the `ring()` helper already takes when
        -- `offset_polygon` returns nil: promise no ground at all rather than
        -- ground the validator will refuse. Both ring families go together --
        -- the red keep-out rings are DILATED by r, so an under-measured r
        -- under-draws the forbidden ground and over-promises just as badly.
        local r_inches = deployer and Bridge._staged_has_ambush(deployer) and Bridge._ambush_deploy_radius(deployer)
        if r_inches then
            local r = (Movement and Movement.to_tts) and Movement.to_tts(r_inches) or r_inches
            local function ring(poly, color, thickness)
                if not poly or #poly < 3 then
                    return
                end
                local y = Bridge.AMBUSH_DEPLOY_OUTLINE_Y
                local points = {}
                for _, v in ipairs(poly) do
                    table.insert(points, { v[1], y, v[2] })
                end
                -- Close the ring: TTS vector lines are polylines, not polygons,
                -- so the last segment is ours to draw.
                table.insert(points, { poly[1][1], y, poly[1][2] })
                table.insert(lines, { points = points, color = color, thickness = thickness, rotation = { 0, 0, 0 } })
            end
            local hosts = {}
            for _, entry in ipairs(State.terrain_pieces or {}) do
                if Terrain._has_skill(entry, "Concealing") then
                    local fp = Terrain._ensure_footprint(entry)
                    if fp then
                        table.insert(hosts, fp)
                        for _, poly in ipairs(fp.polygons or {}) do
                            -- nil = the ring could not be eroded safely (a
                            -- spike, or the base is wider than the piece).
                            -- Drawing nothing is the safe direction: it
                            -- promises no ground at all.
                            ring(
                                Geometry.offset_polygon(poly, -r),
                                Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR,
                                Bridge.AMBUSH_DEPLOY_OUTLINE_THICKNESS
                            )
                        end
                    end
                end
            end
            if #hosts > 0 then
                for _, entry in ipairs(State.terrain_pieces or {}) do
                    for _, region in ipairs(entry.regions or {}) do
                        if
                            Placement
                            and Placement._is_obstacle_region
                            and Placement._is_obstacle_region(region)
                            and _region_reaches_any(region, hosts, r)
                        then
                            ring(
                                _dilated_keepout_ring(region.polygon, r),
                                Bridge.AMBUSH_DEPLOY_BLOCKED_COLOR,
                                Bridge.AMBUSH_DEPLOY_OUTLINE_THICKNESS
                            )
                        end
                    end
                end
            end
        end
    end
    -- NOTE: the four placement keep-out corners are NOT drawn here. They are
    -- Placement.build_keepout_hatch's (grey arc + red stripes), composed in
    -- below with the rest of Placement's lines. This function used to ALSO
    -- emit an amber _zone_arc_outline per corner, gated on
    -- `_placement_keepout_zones_visible` AND no zone assigned -- which is
    -- exactly the gate `Placement._zone_keepout_visible` now applies. Same
    -- gate, same curve, 0.45 lower in y: the table showed a doubled edge.
    -- Do not put it back. One gate, one layer.
    if Bridge._movement_range and Bridge._movement_range.unit_id then
        local uid = Bridge._movement_range.unit_id
        local unit = State.units[uid]
        if unit and unit.position and unit.stats and type(unit.stats.spd) == "number" then
            local cx = unit.position[1] or unit.position.x or 0
            local cz = unit.position[3] or unit.position.z or 0
            -- Charge mode extends the reachable set to 2xSPD. Only the
            -- currently-activated unit is ever circled, so the mode check is
            -- unambiguous. Use effective SPD so Winged Sandals / Forced
            -- March / etc. expand the overlay circle.
            local inches = Combat and Combat.effective_stat(uid, "spd") or unit.stats.spd
            -- S151: the granted charge's mode circles the granted ally the
            -- same way (it is the unit show_movement_range was pointed at).
            if Phases and (Phases._action_mode == "charge" or Phases._action_mode == "granted_ap_charge") then
                inches = inches * (Config.CHARGE_SPEED_MULTIPLIER or 2)
            end
            -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3): a
            -- granted move can carry a HARD cap ("moves up to N inches",
            -- e.g. Relentless Surge's 3", regardless of the unit's SPD).
            -- Before this fix the circle always showed the full SPD, so a
            -- fast unit painted a misleadingly large, legal-looking circle
            -- for a grant that actually clamps well below it. min(), not a
            -- straight override: the cap only ever narrows reach. That holds
            -- because the door bounds the move by min(cap, effective SPD)
            -- (Movement.grant_move_opts, read by Phases._granted_destination
            -- and both granted executors -- S80 CP-h / CP-j); it is NOT
            -- validate_move's doing, whose `max_inches` REPLACES the SPD
            -- bound, so a bare cap larger than SPD would widen the reach.
            local max_inches = Bridge._movement_range.max_inches
            if max_inches and max_inches < inches then
                inches = max_inches
            end
            local radius = Movement and Movement.to_tts and Movement.to_tts(inches) or inches
            -- White, half-transparent.
            table.insert(lines, _circle_outline(cx, cz, radius, DEPLOY_ZONE_OUTLINE_Y, { 1, 1, 1, 0.5 }, 0.08))
        end
    end
    -- S237: the charge aid's rings -- green round each enemy the human's
    -- active unit can charge, red round each one in charge range it cannot
    -- (Bridge.charge_aid_unit says when; Movement.charge_targets says who, once
    -- per board -- Bridge._charge_aid_entries).
    local aid_uid = nil
    local ok_aid, aid_res = pcall(function()
        return Bridge.charge_aid_unit()
    end)
    if ok_aid then
        aid_uid = aid_res
    end
    if aid_uid then
        local ok_rings, rings = pcall(Bridge._charge_aid_lines, aid_uid)
        if ok_rings and type(rings) == "table" then
            for _, ln in ipairs(rings) do
                table.insert(lines, ln)
            end
        end
        -- Round 3: the Charge buttons follow the rings' classification.
        pcall(Bridge._charge_buttons_sync, aid_uid)
    else
        Bridge._charge_aid = nil
        -- Round 4: an armed charge ends with the charge aid (a mode toggle,
        -- the activation's end, another prompt).
        pcall(Bridge.charge_disarm, { no_render = true })
        -- Round 2: the Charge buttons go wherever the rings go.
        pcall(Bridge.clear_charge_buttons)
    end
    -- S240: the equip aid's rings (a human seat's bearer picker) and a reason
    -- click's outline of an enemy; both end with the picker.
    local ok_eq, equip_d = pcall(Bridge.equip_aid_decision)
    if ok_eq and equip_d then
        local ok_el, eq_lines = pcall(Bridge._equip_aid_lines, equip_d)
        if ok_el and type(eq_lines) == "table" then
            for _, ln in ipairs(eq_lines) do
                table.insert(lines, ln)
            end
        end
    else
        Bridge._equip_flash = nil
    end
    -- S237 round 2: a click-to-charge's lane (the glide's, or a refused
    -- click's red one) -- Bridge.charge_flash.
    local ok_flash, flash_lines = pcall(Bridge._charge_flash_lines, aid_uid)
    if ok_flash and type(flash_lines) == "table" then
        for _, ln in ipairs(flash_lines) do
            table.insert(lines, ln)
        end
    end
    -- S97: the live move preview -- the route the drop would execute, and a
    -- base-sized ring at its end (Bridge.move_preview_*). Empty unless a
    -- player is holding the unit they are about to move.
    if Bridge._move_preview and Bridge._move_preview_lines then
        local ok_preview, preview_lines = pcall(Bridge._move_preview_lines)
        if ok_preview and type(preview_lines) == "table" then
            for _, ln in ipairs(preview_lines) do
                table.insert(lines, ln)
            end
        end
    end
    if Bridge._reinforcement_anchors and Bridge._reinforcement_anchors.list then
        for _, anchor in ipairs(Bridge._reinforcement_anchors.list) do
            local cx = anchor.position[1] or anchor.position.x or 0
            local cz = anchor.position[3] or anchor.position.z or 0
            -- Ring at (base_radius + REINFORCEMENT_RANGE) from anchor center:
            -- the outer edge of the "within 1 inch rim-to-rim" zone assuming
            -- placed_radius == 0. Players learn the rule visually; a placed
            -- unit with non-zero radius can actually park its center a bit
            -- past this ring, but keeping it inside is always valid.
            -- 0.75 matches FALLBACK_BASE_RADIUS_INCHES (defined later in
            -- this file); kept literal here to avoid the forward reference.
            local base_radius = anchor.base_radius or 0.75
            local radius_inches = base_radius + (Config.REINFORCEMENT_RANGE or 1)
            local radius = Movement and Movement.to_tts and Movement.to_tts(radius_inches) or radius_inches
            table.insert(
                lines,
                _circle_outline(
                    cx,
                    cz,
                    radius,
                    DEPLOY_ZONE_OUTLINE_Y,
                    Bridge.REINFORCEMENT_RING_COLOR,
                    Bridge.REINFORCEMENT_RING_THICKNESS
                )
            )
        end
    end
    -- S179: the ONE named anchor's ring (Answer the Call's position prompt:
    -- Bridge.show_reinforcement_ring). The deployment ring above, unit for unit:
    -- same colour, width and radius rule (the anchor's measured base +
    -- Config.REINFORCEMENT_RANGE), centred on the unit's live position.
    local ring = Bridge._reinforcement_ring
    local ring_unit = ring and ring.unit_id and State.units and State.units[ring.unit_id]
    if ring_unit and ring_unit.position then
        local cx = ring_unit.position[1] or ring_unit.position.x or 0
        local cz = ring_unit.position[3] or ring_unit.position.z or 0
        -- S179 fix round (P-B): the ally's radius from the RULE's source
        -- (Movement.base_radius_of: unit.base_radius first, then the measured
        -- standee), so the ring and Spells._answer_the_call_point_ok agree.
        local ally_r = (Movement and Movement.base_radius_of) and Movement.base_radius_of(ring_unit)
            or Bridge.get_base_radius(ring_unit.guid)
        local radius_inches = ally_r + (Config.REINFORCEMENT_RANGE or 1)
        local radius = Movement and Movement.to_tts and Movement.to_tts(radius_inches) or radius_inches
        table.insert(
            lines,
            _circle_outline(
                cx,
                cz,
                radius,
                DEPLOY_ZONE_OUTLINE_Y,
                Bridge.REINFORCEMENT_RING_COLOR,
                Bridge.REINFORCEMENT_RING_THICKNESS
            )
        )
    end
    -- Placement layer: keep-out rings during a tray pickup + persistent
    -- contested-area halos around placed husks. Pulled into the same line
    -- set so they compose with the deploy-zone arcs above.
    if Placement and Placement._render_active_lines then
        for _, ln in ipairs(Placement._render_active_lines()) do
            table.insert(lines, ln)
        end
    end
    -- Debug overlay layer: terrain region polygons toggled via
    -- /show terrain regions chat command. Composed last so authored regions
    -- render on top of keep-out rings while authoring is active.
    if DebugOverlay and DebugOverlay._render_active_lines then
        for _, ln in ipairs(DebugOverlay._render_active_lines()) do
            table.insert(lines, ln)
        end
    end
    if Global and Global.setVectorLines then
        Global.setVectorLines(lines)
    end
end

---Reinforcement-anchor highlight state. Populated by
---show_reinforcement_anchors during the deploy-placing sub-phase so the
---current deployer can see every unit they can legally reinforce off of;
---cleared by hide_reinforcement_anchors when the placing sub-phase ends.
Bridge._reinforcement_anchors = { player_key = nil, list = {} }

---Show green rings around every unit eligible as a reinforcement anchor
---for the given player. An eligible anchor is: owned by the player, not
---deployed this round, and either not engaged or carries the Rally skill
---(matches `Movement.validate_reinforcement`, which `_validate_reinforcement_rim`
---delegates to since S58). Only runs from round 2 onward
---— round 1 has no reinforcement rule, so the rings would be misleading.
---@param player_key string
function Bridge.show_reinforcement_anchors(player_key)
    Bridge._reinforcement_anchors = { player_key = player_key, list = {} }
    if (State.round or 1) < 2 then
        Bridge._render_overlays()
        return
    end
    for uid, unit in pairs(State.units) do
        if unit.owner == player_key and not unit.deployed_this_round and unit.position then
            local engaged = false
            if Engagement and Engagement.is_engaged then
                engaged = Engagement.is_engaged(uid)
            end
            local rally = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(uid, "Rally")
            if not engaged or rally then
                table.insert(Bridge._reinforcement_anchors.list, {
                    unit_id = uid,
                    position = unit.position,
                    base_radius = Bridge.get_base_radius(unit.guid),
                })
            end
        end
    end
    Bridge._render_overlays()
end

---Hide any reinforcement-anchor rings. Called when the placing sub-phase
---ends (either via done-placing or emergency done).
function Bridge.hide_reinforcement_anchors()
    Bridge._reinforcement_anchors = { player_key = nil, list = {} }
    Bridge._render_overlays()
end

---The reinforcement ring's colour and line width: one pair for the deployment
---anchors and for Bridge.show_reinforcement_ring (S179), so they cannot drift.
Bridge.REINFORCEMENT_RING_COLOR = { 0.4, 1, 0.4, 0.5 }
Bridge.REINFORCEMENT_RING_THICKNESS = 0.06

---S179: the single named anchor ring, { unit_id } or nil. Separate from
---_reinforcement_anchors on purpose: that list is the deploy rule's (owned,
---not engaged unless Rally, round 2 on) and is rebuilt on every deploy
---re-prompt; this ring is a spell's (Answer the Call reinforces an ENGAGED
---ally, in any round) and lives exactly as long as the prompt that drew it.
Bridge._reinforcement_ring = nil

---Show the green reinforcement ring around ONE unit (any round, engaged or
---not), drawn like the deployment rings. Replaces any earlier one.
---@param unit_id string
function Bridge.show_reinforcement_ring(unit_id)
    Bridge._reinforcement_ring = { unit_id = unit_id }
    Bridge._render_overlays()
end

---Hide the named anchor ring. A no-op redraw when none is shown is skipped.
function Bridge.hide_reinforcement_ring()
    if Bridge._reinforcement_ring == nil then
        return
    end
    Bridge._reinforcement_ring = nil
    Bridge._render_overlays()
end

---Show a movement-range circle around the given unit (used when an
---activation begins so the player can see how far they may move).
---@param unit_id string
---@param max_inches number|nil Fix round 1 (2026-08-04 Phase C Task 5
---  review, finding 3): optional hard cap for a granted move ("moves up to
---  N inches" -- see Phases._prompt_granted_move / entry.max_inches). When
---  set and smaller than the unit's own (effective, mode-adjusted) SPD, the
---  circle shrinks to this radius instead of the full SPD; nil (every
---  pre-existing caller) preserves the exact previous SPD-circle behavior.
function Bridge.show_movement_range(unit_id, max_inches)
    Bridge._movement_range = { unit_id = unit_id, max_inches = max_inches }
    Bridge._render_overlays()
end

---Hide the movement-range circle.
---S97: also stops the live move preview -- every activation teardown, the
---granted-move drain's terminal, game over and the session reset already
---call this, so the preview cannot outlive the move it was showing.
function Bridge.hide_movement_range()
    Bridge._movement_range = nil
    -- S237 round 2: the activation's teardown takes the Charge buttons too.
    if Bridge.clear_charge_buttons then
        pcall(Bridge.clear_charge_buttons)
    end
    local had_text = Bridge._move_preview_clear()
    Bridge._render_overlays()
    if had_text then
        Bridge._move_preview_paint_hint()
    end
end

-- =========================================================
-- S97: the live MOVE PATH PREVIEW
-- =========================================================
--
-- While a player holds the unit they are about to move, draw the route the
-- engine WILL execute on the drop (Movement.validate_move's path: the chord,
-- or the curve round a rock or a base) and say on the hint line whether the
-- drop will be accepted. The answer is the drop's own: the pure clamp core
-- (Phases.move_clamp_core) and then validate_move with the opts the door
-- uses -- the grant's cap included -- plus a smaller search cap
-- (Movement.PREVIEW_NODE_CAP), because this runs every 0.2 s. For the active
-- unit the menu door's own pre-checks come too (Phases.action_gate_refusal,
-- Phases.move_ap_refusal -- the door refuses through the same two
-- predicates). While the hand moves only the cheap check runs (no curve
-- search; a blocked chord reads "Checking route..."); when it rests the full
-- check runs once. Stated limitation: the last <= 0.3" / 0.2 s before a quick
-- flick-and-release, and physics after the release, are not previewed. The
-- hint line is shared by every seat (no per-seat line exists).
--
-- Started by main.lua's onObjectPickUp (which owns the seat gate,
-- `_drop_owner_ok`), stopped by onObjectDrop of the same standee before the
-- drop is handled, by Bridge.hide_movement_range (activation end, game over,
-- the session reset), by a tick that finds the gate no longer holds, and by a
-- hard timeout. NOT by `held_by_color == nil`: the trailer driver and the
-- bridge tests carry a standee by script and it is never "held".
--
-- Every TTS touch is pcall'd and the standee is re-fetched by GUID every tick
-- (a stale userdata throws a CLR error pcall cannot always catch). The preview
-- never writes engine state and never moves an object.

--- Seconds between polls.
Bridge.MOVE_PREVIEW_INTERVAL = 0.2
--- While the hand MOVES, recompute (the cheap check) only when the held point
--- is at least this far (inches) from the last compute.
Bridge.MOVE_PREVIEW_THRESHOLD_INCHES = 0.3
--- The hand counts as RESTING when the point moved no more than this (inches)
--- since the previous tick. At rest the verdict is made final once (S97 review
--- MAJOR 2): the full check, curve search included, at the resting point.
Bridge.MOVE_PREVIEW_SETTLE_INCHES = 0.02
--- The hard safety stop, in seconds.
Bridge.MOVE_PREVIEW_TIMEOUT_SECONDS = 300
--- The line's height: just above the deploy-zone arcs (1.10) and the table.
Bridge.MOVE_PREVIEW_Y = 1.2
Bridge.MOVE_PREVIEW_THICKNESS = 0.1
Bridge.MOVE_PREVIEW_COLORS = {
    ok = { 0.3, 1, 0.35, 0.9 }, -- green: the drop is accepted along this path
    refused = { 1, 0.3, 0.3, 0.9 }, -- red: the drop is refused
    unknown = { 1, 0.7, 0.2, 0.9 }, -- amber: the search gave up; S191 also beyond the limit, shortened
    checking = { 0.8, 0.8, 0.8, 0.6 }, -- grey: chord blocked, route not searched yet
    hazard = { 1, 0.5, 0.1, 0.9 }, -- S185 orange: accepted, but the route takes Hazardous damage
}
--- S191: a held point more than this (inches) past the allowed distance reads
--- "Beyond range" in amber (MOVE_PREVIEW_COLORS.unknown): the drop clamps it and
--- is accepted, but shortened (owner, 2026-12-03: green within range, amber
--- beyond the limit but accepted, red refused). The tolerance is the hint's own
--- rounding (a 5.04" hold still prints 5"), so the line never contradicts the
--- number it would otherwise show.
Bridge.MOVE_PREVIEW_BEYOND_INCHES = 0.05

-- =========================================================
-- S237: the CHARGE AID (owner, 2026-12-13)
-- =========================================================
--
-- Two overlays, no button, no panel. (1) While the HUMAN's active unit is in
-- Charge mode, a ring round every enemy within charge range: green when the
-- charge door would accept a landing on it, red when it would not
-- (Movement.charge_targets). Drawn by Bridge._render_overlays, so every seat
-- sees them (vector lines are global, like the range circle). Computed once
-- per board (Movement._board_snapshot / _board_same), not per render. (2)
-- While that unit is held in Charge mode, the live move preview draws the
-- swept lane instead of a route (Bridge.charge_preview_compute): green
-- exactly when the drop would be accepted, red when refused, with the reason
-- on the hint line and a blocking unit or husk outlined.

--- Ring / outline thickness of the charge aid.
Bridge.CHARGE_AID_THICKNESS = 0.08
--- How far (inches) outside an enemy's base its ring sits, so it shows past the base.
Bridge.CHARGE_AID_RING_GAP = 0.15

--- The classification cache: { uid, gate, board, list } or nil.
Bridge._charge_aid = nil

---The unit whose charge targets are ringed now, or nil: the active unit, in
---Charge mode (the plain toggle or an armed Rushdown), while its range circle
---is up (so every teardown that clears the circle clears the rings), before
---its charge is committed (`is_charging`), while the live decision is its
---action menu (round 3: not while the menu waits in the queue), and only for
---a human seat.
---@return string|nil
function Bridge.charge_aid_unit()
    if State.current_phase ~= "action" or not Phases or Phases._action_mode ~= "charge" then
        return nil
    end
    local act = State.current_activation
    local mr = Bridge._movement_range
    if type(act) ~= "table" or not act.unit_id or type(mr) ~= "table" or mr.unit_id ~= act.unit_id then
        return nil
    end
    if act.is_charging then
        return nil
    end
    -- Round 3 (R5): only while the live decision is the unit's own menu -- not
    -- while it is queued behind another prompt (a reaction, a Cleave pick).
    local d = State.pending_decision
    if type(d) ~= "table" or d.type ~= "action_choose_action" then
        return nil
    end
    local unit = State.units and State.units[act.unit_id]
    if type(unit) ~= "table" or not unit.position then
        return nil
    end
    if State.is_bot and State.is_bot(unit.owner) then
        return nil
    end
    return act.unit_id
end

---Movement.charge_targets for `uid`, recomputed only when the board changed
---since the cached answer (positions, health, the activation and its AP, the
---effect store, terrain -- Movement._board_same).
---@param uid string
---@return table[]
function Bridge._charge_aid_entries(uid)
    -- Round 2 (F2): the door's pre-target refusal (Single Minded, an armed
    -- Rushdown that cannot be used, AP) is part of the key -- the board
    -- snapshot does not see Single Minded's choice or the arm.
    local okg, gate = pcall(function()
        return Phases and Phases.charge_door_refusal and Phases.charge_door_refusal(uid, { ap = true }) or nil
    end)
    local gate_key = okg and tostring(gate) or "?"
    local c = Bridge._charge_aid
    if
        type(c) == "table"
        and c.uid == uid
        and c.gate == gate_key
        and c.board
        and Movement._board_same
        and Movement._board_same(c.board)
    then
        return c.list
    end
    local ok, list = pcall(Movement.charge_targets, uid)
    if not ok or type(list) ~= "table" then
        list = {}
    end
    local board = Movement._board_snapshot and Movement._board_snapshot() or false
    Bridge._charge_aid = { uid = uid, gate = gate_key, board = board, list = list }
    return list
end

---The rings for `uid`'s charge targets.
---@param uid string
---@return table[] lines
function Bridge._charge_aid_lines(uid)
    local lines = {}
    for _, e in ipairs(Bridge._charge_aid_entries(uid)) do
        local enemy = State.units and State.units[e.target_id]
        if type(enemy) == "table" and enemy.position then
            local x, _, z = Movement.xyz(enemy.position)
            if type(x) == "number" and type(z) == "number" then
                local color = (e.status == "ok") and Bridge.MOVE_PREVIEW_COLORS.ok or Bridge.MOVE_PREVIEW_COLORS.refused
                local r = Movement.to_tts(Movement.base_radius_of(enemy) + Bridge.CHARGE_AID_RING_GAP)
                table.insert(lines, _circle_outline(x, z, r, Bridge.MOVE_PREVIEW_Y, color, Bridge.CHARGE_AID_THICKNESS))
            end
        end
    end
    return lines
end

---Inches as the hint line prints them (the move preview's rounding; its own
---formatter is declared further down this file).
---The first letter upper-cased (a hint line starts with a capital).
---@param text string|nil
---@return string|nil
local function _aid_cap(text)
    if type(text) ~= "string" then
        return text
    end
    return (text:gsub("^%l", string.upper))
end

local function _aid_fmt(n)
    if type(n) ~= "number" or n ~= n then
        return "?"
    end
    local rounded = math.floor(n + 0.5)
    if math.abs(n - rounded) < 0.05 then
        return tostring(rounded)
    end
    return string.format("%.1f", n)
end

---`out.text` fitted to the hint line's budget (nil stays nil). The caller
---drops it for a green lane, so the line keeps its usual text.
---@param out table the compute's result
---@return string|nil
local function _charge_lane_text(out)
    local text = out.text
    if type(text) == "string" and UI_Engine and UI_Engine._fit and UI_Engine.ATTENTION_HINT_MAX then
        text = UI_Engine._fit(text, UI_Engine.ATTENTION_HINT_MAX)
    end
    return text
end

---S237: what a charge drop of `uid` at `dest` would do, for the live lane. The
---charge door's own checks in its order -- the activation gate
---(Phases.action_gate_refusal, "charge"), an armed charge skill's check, then
---Phases.charge_drop_verdict (the drag door's pure core, which runs
---Phases._charge_landing), then the AP the executor spends -- all inside
---Movement.pure_query, so nothing is written.
---@param uid string
---@param dest table {x, y, z}
---@return table|nil { kind = "charge", state = "ok"|"refused", origin, dest, path, reason, text, blocker_id }
function Bridge.charge_preview_compute(uid, dest)
    local unit = State.units and State.units[uid]
    if not (unit and unit.position and dest and Phases and Phases.charge_drop_verdict) then
        return nil
    end
    local origin = Movement.copy_xyz(unit.position)
    local out = { kind = "charge", state = "refused", origin = origin, dest = Movement.copy_xyz(dest) }
    local ok, v = Movement.pure_query(function()
        -- Round 2: the door's pre-target refusal, shared with the rings.
        local why = Phases.charge_door_refusal and Phases.charge_door_refusal(uid)
        if why then
            return { door = why }
        end
        return Phases.charge_drop_verdict(uid, dest)
    end)
    if not ok or type(v) ~= "table" then
        return nil
    end
    if v.door then
        out.reason = v.door
        out.text = _aid_cap(Movement.plain_charge_reason(v.door))
    elseif v.stage == "no_speed" then
        out.reason = v.message
        out.text = v.message
    else
        out.dest = Movement.copy_xyz(v.dest or dest)
        if v.stage == "too_far" then
            out.reason = v.message
            out.text = "Too far: " .. _aid_fmt(v.dist_inches) .. '" of ' .. _aid_fmt(v.max_inches) .. '"'
        elseif v.stage == "no_candidate" then
            out.reason = v.message
            out.text = "No enemy in reach at this landing"
        elseif v.ok then
            out.state = "ok"
            out.target_id = v.target_id
            if v.stage == "landing" and v.land and v.land.dest then
                out.dest = Movement.copy_xyz(v.land.dest)
            end
            -- S246: a landing reached round an obstacle draws its route.
            local land = v.land or (v.lands and v.lands[v.target_id])
            if land and type(land.path) == "table" and #land.path >= 2 then
                out.route = land.path
            end
            local act = State.current_activation
            if not act or (tonumber(act.ap) or 0) < (Config.AP_COST_SHIFT or 2) then
                out.state = "refused"
                out.reason = "insufficient AP"
                out.text = "Not enough AP"
            end
        else
            local land = v.land
            if not land and v.lands then
                for _, cid in ipairs(v.candidates or {}) do
                    if v.lands[cid] then
                        land = v.lands[cid]
                        break
                    end
                end
            end
            land = land or { reason = "refused" }
            out.reason = land.reason
            -- Round 4: the plain wording, and a blocking terrain piece's guid.
            out.terrain_id = land.terrain_blocker
            if land.path_blocked and land.blocker ~= nil then
                out.text = "Path blocked by " .. tostring(Movement.display_name_of(land.blocker))
                local id = land.blocker
                if (State.units and State.units[id]) or (State.husks and State.husks[id]) then
                    out.blocker_id = id
                end
            else
                out.text = _aid_cap(Movement.plain_charge_reason(land.reason))
            end
        end
    end
    out.path = out.route or { origin, out.dest }
    out.route = nil
    out.text = _charge_lane_text(out)
    if out.state == "ok" then
        out.text = nil
    end
    return out
end

---S248: the traced line of sight of an adjusted charge (Bridge.charge_flash's
---`trace`): white, a little heavier than the lane's edges.
Bridge.CHARGE_TRACE_COLOR = { r = 1, g = 1, b = 1, a = 0.95 }
Bridge.CHARGE_TRACE_THICKNESS = 0.12

---The lane layer: two lines a base radius either side of each leg of the
---charge's route (S246: the dodge route when the landing has one, else the
---straight line), a base-sized ring at the landing, and a blocking unit / husk
---outlined.
---@param p table the live preview
---@param r table its result
---@return table[]
local function _charge_lane_lines(p, r)
    -- Round 4: an armed click's held lane ("armed") is green too.
    local color = (r.state ~= "refused") and Bridge.MOVE_PREVIEW_COLORS.ok or Bridge.MOVE_PREVIEW_COLORS.refused
    local y = Bridge.MOVE_PREVIEW_Y
    local unit = State.units and State.units[p.uid]
    local rt = Movement.to_tts(unit and Movement.base_radius_of(unit) or 0.75)
    local dx, _, dz = Movement.xyz(r.dest)
    local lines = {}
    local legs = (type(r.path) == "table" and #r.path >= 2) and r.path or { r.origin, r.dest }
    for i = 1, #legs - 1 do
        local ax, _, az = Movement.xyz(legs[i])
        local bx, _, bz = Movement.xyz(legs[i + 1])
        local vx, vz = bx - ax, bz - az
        local len = math.sqrt(vx * vx + vz * vz)
        if len > 1e-6 then
            local nx, nz = -vz / len * rt, vx / len * rt
            for _, s in ipairs({ 1, -1 }) do
                table.insert(lines, {
                    points = { { ax + s * nx, y, az + s * nz }, { bx + s * nx, y, bz + s * nz } },
                    color = color,
                    thickness = Bridge.MOVE_PREVIEW_THICKNESS,
                    rotation = { 0, 0, 0 },
                })
            end
        end
    end
    table.insert(lines, _circle_outline(dx, dz, rt, y, color, Bridge.MOVE_PREVIEW_THICKNESS * 0.6))
    -- S248: the traced line of sight (charger's centre to a point of the
    -- target's base) the base stays on, over the lane.
    if type(r.trace) == "table" and r.trace[1] and r.trace[2] then
        local ax, _, az = Movement.xyz(r.trace[1])
        local bx, _, bz = Movement.xyz(r.trace[2])
        if ax and az and bx and bz then
            table.insert(lines, {
                points = { { ax, y, az }, { bx, y, bz } },
                color = Bridge.CHARGE_TRACE_COLOR,
                thickness = Bridge.CHARGE_TRACE_THICKNESS,
                rotation = { 0, 0, 0 },
            })
        end
    end
    local id = r.blocker_id
    local ent = id ~= nil and ((State.units and State.units[id]) or (State.husks and State.husks[id])) or nil
    if type(ent) == "table" and ent.position then
        local bx, _, bz = Movement.xyz(ent.position)
        -- A unit, or a husk with a standee: its measured base; a standee-less
        -- husk: the logical 0.4" has_clear_charge_path sweeps it with.
        local measured = (State.units and State.units[id]) or (ent.guid and ent.guid ~= "")
        local br = measured and Movement.base_radius_of(ent) or ((Placement and Placement.HUSK_BASE_RADIUS) or 0.4)
        table.insert(
            lines,
            _circle_outline(
                bx,
                bz,
                Movement.to_tts(br + Bridge.CHARGE_AID_RING_GAP),
                y,
                Bridge.MOVE_PREVIEW_COLORS.refused,
                Bridge.CHARGE_AID_THICKNESS
            )
        )
    end
    -- Round 4: a blocking terrain piece -- its footprint, one red outline.
    if r.terrain_id ~= nil and Terrain and Terrain._ensure_footprint then
        for _, entry in ipairs(State.terrain_pieces or {}) do
            if entry.guid == r.terrain_id then
                local fp = Terrain._ensure_footprint(entry)
                for _, poly in ipairs((fp and fp.polygons) or {}) do
                    if #poly >= 3 then
                        local pts = {}
                        for _, v in ipairs(poly) do
                            pts[#pts + 1] = { v[1], y, v[2] }
                        end
                        pts[#pts + 1] = { poly[1][1], y, poly[1][2] }
                        table.insert(lines, {
                            points = pts,
                            color = Bridge.MOVE_PREVIEW_COLORS.refused,
                            thickness = Bridge.CHARGE_AID_THICKNESS,
                            rotation = { 0, 0, 0 },
                        })
                    end
                end
                break
            end
        end
    end
    return lines
end

-- ---------------------------------------------------------
-- S237 round 2 (Part C): the Charge buttons and click-to-charge's lane
-- ---------------------------------------------------------

--- The Charge buttons' colours: green for a chargeable enemy, the attack Target red otherwise.
Bridge.CHARGE_BUTTON_OK_COLOR = { 0.15, 0.55, 0.2, 0.9 }
Bridge.CHARGE_BUTTON_BLOCKED_COLOR = { 0.7, 0.1, 0.1, 0.9 }
--- Seconds a refused click's red lane stays up (a newer click, a pickup or
--- leaving Charge mode clears it sooner).
Bridge.CHARGE_FLASH_REFUSED_S = 4
--- Extra seconds the glide's green lane outlives the glide itself.
Bridge.CHARGE_FLASH_TAIL_S = 0.25

--- The click-to-charge lane: { uid, origin, dest, state, blocker_id, terrain_id, gen } or nil.
Bridge._charge_flash = nil
Bridge._charge_flash_gen = 0

---Clear the standee buttons when any of them is a Charge button (in Charge
---mode they are the only ones painted: Bridge.show_attack_target_buttons
---clears before it paints). A no-op otherwise, so no other picker's buttons
---are touched.
function Bridge.clear_charge_buttons()
    Bridge._charge_buttons_key = nil
    for _, e in ipairs(Bridge._unit_buttons or {}) do
        if e.btn_type == "charge" then
            Bridge.clear_unit_buttons()
            return
        end
    end
end

--- S237 round 4: the base radius (inches) whose standee's Charge button keeps
--- today's size -- the common small base (0.591", measured live: the bounds of
--- the pool's seeker-deck standees). A button lives in the standee's own frame,
--- so it grows with the base; the Charge buttons are scaled back by
--- REF / radius to one on-screen size (a 1.18" Thundersteps base: half).
Bridge.CHARGE_BUTTON_REF_RADIUS = 0.591

---The Charge button's scale on `unit`'s standee (see CHARGE_BUTTON_REF_RADIUS),
---clamped to [0.25, 2] so a bad measurement cannot make it vanish or explode.
---@param unit table
---@return number
function Bridge.charge_button_scale(unit)
    local r = Movement.base_radius_of(unit)
    if type(r) ~= "number" or r <= 0 then
        return 1
    end
    return math.max(0.25, math.min(2, Bridge.CHARGE_BUTTON_REF_RADIUS / r))
end

--- Which classification the painted Charge buttons show: { uid, list } (the
--- Bridge._charge_aid_entries table they were painted from) or nil.
Bridge._charge_buttons_key = nil

---A "Charge" button on every enemy the charge aid rings for `uid` (the same
---list: Bridge._charge_aid_entries): green on a chargeable one, red on one
---that is not, the tooltip saying why. When the charge aid is off for `uid`
---(a bot seat, no Charge mode, or -- round 3, R5 -- the live decision is not
---this unit's menu) only old Charge buttons are cleared: another picker's
---buttons are never touched.
---@param uid string
function Bridge.show_charge_buttons(uid)
    if Bridge.charge_aid_unit() ~= uid then
        Bridge._charge_buttons_key = nil
        Bridge.clear_charge_buttons()
        return
    end
    local list = {}
    local entries = Bridge._charge_aid_entries(uid)
    -- Round 4 (P4): while a charge is armed only its target keeps a button,
    -- "Confirm" (green, the same size); the rings stay.
    local armed = Bridge._charge_armed
    if armed and armed.uid ~= uid then
        armed = nil
    end
    do
        for _, e in ipairs(entries) do
            local u = State.units and State.units[e.target_id]
            if armed and e.target_id ~= armed.target_id then
                u = nil
            end
            if u then
                local name = tostring(u.card_name or e.target_id)
                local ok = e.status == "ok"
                list[#list + 1] = {
                    unit_id = e.target_id,
                    card_name = name,
                    attack_type = "melee",
                    label = armed and "Confirm" or "Charge",
                    button_color = ok and Bridge.CHARGE_BUTTON_OK_COLOR or Bridge.CHARGE_BUTTON_BLOCKED_COLOR,
                    button_scale = Bridge.charge_button_scale(u),
                    tooltip = armed and ("Confirm the charge on " .. name)
                        or (ok and ("Charge " .. name) or ("Cannot charge " .. name .. ": " .. tostring(e.reason))),
                }
            end
        end
    end
    Bridge.show_attack_target_buttons(list, "charge")
    Bridge._charge_buttons_key = { uid = uid, list = entries }
end

-- ---------------------------------------------------------
-- S237 round 4 (P4, owner): a green click ARMS the charge; Confirm runs it
-- ---------------------------------------------------------

--- The armed click-to-charge: { uid, target_id, landing, decision, list } or
--- nil. Transient UI state (VM only, never saved: a reload starts with none).
--- `decision` is the action menu it was armed on (any other prompt cancels),
--- `list` the classification it was checked against (a recompute re-checks).
Bridge._charge_armed = nil

---Repaint the action menu's prompt row (its text and buttons follow the arm).
function Bridge._charge_prompt_refresh()
    local d = State.pending_decision
    if type(d) == "table" and d.type == "action_choose_action" and UI_Decision and UI_Decision.show then
        pcall(UI_Decision.show, d)
    end
end

---Arm a click-to-charge on `target_id`: nothing is spent and nothing moves.
---The green lane and landing ring are held (no timer) at `landing`, only the
---target keeps a button ("Confirm"), and the prompt row reads "Charge
---<name>?" with Confirm and Cancel (UI_Decision._show_action_choose_action).
---@param uid string
---@param target_id string
---@param landing table
function Bridge.charge_arm(uid, target_id, landing)
    Bridge._charge_armed = {
        uid = uid,
        target_id = target_id,
        landing = Movement.copy_xyz(landing),
        decision = State.pending_decision,
        list = Bridge._charge_aid_entries(uid),
    }
    -- S246: the held lane follows the route the charge will walk.
    local okr, route = Movement.pure_query(Movement.charge_route, uid, target_id, landing)
    Bridge.charge_flash(uid, landing, "armed", nil, nil, okr and route or nil)
    pcall(Bridge.show_charge_buttons, uid)
    Bridge._charge_prompt_refresh()
end

---Cancel an armed charge: the held lane goes, the normal Charge buttons and
---the prompt row come back. A no-op (false) when none is armed.
---@param opts table|nil { no_render = true } from inside a render
---@return boolean cancelled
function Bridge.charge_disarm(opts)
    local a = Bridge._charge_armed
    if not a then
        return false
    end
    Bridge._charge_armed = nil
    local f = Bridge._charge_flash
    if f and f.state == "armed" then
        Bridge._charge_flash = nil
    end
    if Bridge.charge_aid_unit() == a.uid then
        pcall(Bridge.show_charge_buttons, a.uid)
    end
    Bridge._charge_prompt_refresh()
    if not (opts and opts.no_render) then
        pcall(Bridge._render_overlays)
    end
    return true
end

---Keep an armed charge honest (every render while the charge aid is on):
---cancelled when the live decision is no longer the menu it was armed on
---(Undo, End Activation, any other prompt), or when the board changed and its
---landing is no longer accepted (the buttons then repaint, red if refused).
---@param uid string the charge aid's unit
function Bridge._charge_arm_check(uid)
    local a = Bridge._charge_armed
    if not a then
        return
    end
    if a.uid ~= uid or State.pending_decision ~= a.decision then
        Bridge.charge_disarm({ no_render = true })
        return
    end
    local entries = Bridge._charge_aid_entries(uid)
    if entries == a.list then
        return
    end
    local still = false
    for _, e in ipairs(entries) do
        if e.target_id == a.target_id and e.status == "ok" then
            local ok, acc = Movement.pure_query(Phases.charge_landing_accepts, uid, a.target_id, a.landing)
            still = ok and acc == true
        end
    end
    if still then
        a.list = entries
    else
        Bridge.charge_disarm({ no_render = true })
    end
end

---Round 3 (R2, R5): keep the Charge buttons on the classification the rings
---show -- repainted when it was recomputed (a new list), or when the buttons
---are missing (a menu promoted from the queue, another picker's clear). One
---table compare and one short scan on a hit. Called by Bridge._render_overlays
---while the charge aid is on.
---@param uid string
function Bridge._charge_buttons_sync(uid)
    Bridge._charge_arm_check(uid)
    local entries = Bridge._charge_aid_entries(uid)
    local k = Bridge._charge_buttons_key
    if k and k.uid == uid and k.list == entries then
        if #entries == 0 then
            return
        end
        for _, e in ipairs(Bridge._unit_buttons or {}) do
            if e.btn_type == "charge" then
                return
            end
        end
    end
    Bridge.show_charge_buttons(uid)
end

---Show a click-to-charge lane from `uid`'s position to `dest`: "ok" (green,
---while the standee glides there; it outlives the glide by CHARGE_FLASH_TAIL_S)
---or "refused" (red, CHARGE_FLASH_REFUSED_S, and only while the charge aid is
---on for `uid`). A newer flash replaces it; Bridge.charge_flash_clear ends it.
---@param uid string
---@param dest table {x, y, z}
---@param state string "ok" | "refused" | "armed" (round 4: held, no timer, while the aid is on)
---@param blocker_id string|nil a unit / husk id to outline
---@param terrain_id string|nil a terrain piece's guid to outline (round 4)
---@param path table|nil S246: the charge's dodge route (Movement.charge_route), drawn leg by leg; nil = straight
---@param trace table|nil S248: { O, P }, the traced line of sight an adjusted charge keeps its base on
function Bridge.charge_flash(uid, dest, state, blocker_id, terrain_id, path, trace)
    local unit = State.units and State.units[uid]
    if not (unit and unit.position and dest) then
        return
    end
    Bridge._charge_flash_gen = Bridge._charge_flash_gen + 1
    local gen = Bridge._charge_flash_gen
    Bridge._charge_flash = {
        uid = uid,
        origin = Movement.copy_xyz(unit.position),
        dest = Movement.copy_xyz(dest),
        path = (type(path) == "table" and #path >= 2) and path or nil,
        trace = (type(trace) == "table" and #trace == 2) and trace or nil,
        state = state,
        blocker_id = blocker_id,
        terrain_id = terrain_id,
        gen = gen,
    }
    local secs = Bridge.CHARGE_FLASH_REFUSED_S
    if state == "armed" then
        secs = nil -- held while armed (round 4)
    elseif state == "ok" then
        secs = Bridge._glide_positive(Bridge.PATH_GLIDE_START_PAUSE_S, 0)
            + Bridge._glide_positive(Bridge.PATH_GLIDE_DURATION_S, 1.5)
            + Bridge.CHARGE_FLASH_TAIL_S
    end
    if secs and Wait and Wait.time then
        pcall(Wait.time, function()
            local f = Bridge._charge_flash
            if f and f.gen == gen then
                Bridge.charge_flash_clear()
            end
        end, secs)
    end
    pcall(Bridge._render_overlays)
end

---End the click-to-charge lane (a no-op, no render, when none is up).
function Bridge.charge_flash_clear()
    if Bridge._charge_flash == nil then
        return
    end
    Bridge._charge_flash = nil
    Bridge._charge_flash_gen = Bridge._charge_flash_gen + 1
    pcall(Bridge._render_overlays)
end

---The click-to-charge lane's lines (Bridge._render_overlays). A red lane
---whose unit is no longer the charge aid's (`aid_uid`: the mode was left, the
---activation ended) is dropped here.
---@param aid_uid string|nil Bridge.charge_aid_unit() of this render
---@return table[]
function Bridge._charge_flash_lines(aid_uid)
    local f = Bridge._charge_flash
    if type(f) ~= "table" then
        return {}
    end
    if f.state ~= "ok" and aid_uid ~= f.uid then
        Bridge._charge_flash = nil
        return {}
    end
    return _charge_lane_lines({ uid = f.uid }, f)
end

---Where a refused click's red lane ends, and what to outline: the straight-in
---landing on `target_id` (Movement.charge_landing_point) when there is one,
---else the point where the bases touch along the centre line; the blocker is
---the first unit or husk the swept base meets on the way. Round 4: the
---blocking terrain piece too (its guid) -- the swept lane's, else the one in
---the line of sight, else the one the landing overlaps.
---@param uid string
---@param target_id string
---@return table|nil dest
---@return string|nil blocker_id
---@return string|nil terrain_id
function Bridge.charge_refused_lane(uid, target_id)
    local unit = State.units and State.units[uid]
    local target = State.units and State.units[target_id]
    if not (unit and unit.position and target and target.position) then
        return nil, nil
    end
    local dest
    local okp, p = Movement.pure_query(Movement.charge_landing_point, uid, target_id)
    if okp and type(p) == "table" then
        dest = p
    else
        local ox, oy, oz = Movement.xyz(unit.position)
        local tx, _, tz = Movement.xyz(target.position)
        local dx, dz = tx - ox, tz - oz
        local center = math.sqrt(dx * dx + dz * dz)
        local touch = Movement.to_tts(Movement.base_radius_of(unit) + Movement.base_radius_of(target))
        local f = (center > 1e-6) and math.max(0, center - touch) / center or 0
        dest = { ox + dx * f, oy or 1, oz + dz * f }
    end
    local blocker, terrain = nil, nil
    -- S246: a landing the predicate accepts round an obstacle (a dodge route)
    -- has no blocked lane, so nothing in the straight lane is outlined.
    local okd, land0 = Movement.pure_query(Movement.validate_charge_destination, uid, target_id, dest)
    local routed = okd and type(land0) == "table" and land0.valid == true
    local okb, clear, who, piece = false, true, nil, nil
    if not routed then
        okb, clear, who, piece = pcall(
            Movement.has_clear_charge_path,
            unit.position,
            dest,
            Movement.base_radius_of(unit),
            { [uid] = true, [target_id] = true }
        )
    end
    if okb and clear == false and who ~= nil then
        if (State.units and State.units[who]) or (State.husks and State.husks[who]) then
            blocker = who
        else
            terrain = piece
        end
    end
    if not blocker and not terrain then
        local okv, check = Movement.pure_query(Movement.validate_charge, uid, target_id)
        if okv and type(check) == "table" and check.blocked_by_terrain then
            terrain = check.blocked_by_terrain
        else
            local okl, land = Movement.pure_query(Movement.validate_charge_destination, uid, target_id, dest)
            if okl and type(land) == "table" and land.terrain_blocker then
                terrain = land.terrain_blocker
            end
        end
    end
    return dest, blocker, terrain
end

-- ---------------------------------------------------------
-- S240: the equip aid (owner, 2026-12-13) -- the bearer pickers
-- ---------------------------------------------------------

--- The decisions whose bearer is picked by clicking a unit, and whose context
--- carries `equip_aid` rows (Phases.equip_aid_rows).
Bridge.EQUIP_AID_TYPES = {
    deploy_equip_target = true,
    action_select_skill_reforge_target = true,
    -- S241: Barter's and Call to Arms' ally slot (only a raise that carries
    -- `equip_aid`: every other spell's unit picker has none), the attachment
    -- swap's source and partner pickers, and the relic claim's unit pick.
    action_select_spell_target = true,
    deploy_swap_source = true,
    deploy_swap_target = true,
    relic_claim = true,
}

---S241: the reason line per picker -- `(ctx, unit name, reason)` -> text. A
---type not listed reads "Cannot equip <item> to <unit>: <reason>"
---(Bridge.equip_why_line).
Bridge.EQUIP_AID_WHY = {
    deploy_swap_source = function(_ctx, uname, reason)
        return "Cannot swap from " .. uname .. ": " .. reason
    end,
    deploy_swap_target = function(ctx, uname, reason)
        return "Cannot swap " .. tostring(ctx.attachment_name or "an attachment") .. " with " .. uname .. ": " .. reason
    end,
    relic_claim = function(_ctx, uname, reason)
        return uname .. " cannot claim a relic: " .. reason .. "."
    end,
}
--- S242: the hover area's height on its standee (local y): low, at the ring.
Bridge.EQUIP_WHY_Y = 0.1
--- S242, measured live in TTS: a button of `width` W on an object whose
--- scale.x is s spans about W * s / 416 world units.
Bridge.BUTTON_UNITS_PER_WORLD = 416
--- S242: the swap partner picker's ring round the source already chosen --
--- amber, apart from the aid's green (ok) and red (refused).
Bridge.EQUIP_AID_CHOSEN_COLOR = { 1, 0.8, 0.1, 0.95 }

--- A reason click's outline of the enemy a unit is engaged with: { blocker_id, gen } or nil.
Bridge._equip_flash = nil
Bridge._equip_flash_gen = 0

---The live bearer picker the equip aid draws for, or nil: the pending decision
---is one of EQUIP_AID_TYPES with `equip_aid` rows, its equip-confirm dialog is
---not up (the click that opens it clears the buttons), and the seat is a human
---one (Charge's gate: not State.is_bot, which an agent seat also is).
---@return table|nil
function Bridge.equip_aid_decision()
    local d = State.pending_decision
    if type(d) ~= "table" or not Bridge.EQUIP_AID_TYPES[d.type] then
        return nil
    end
    if type(d.context) ~= "table" or type(d.context.equip_aid) ~= "table" then
        return nil
    end
    if UI_Decision and UI_Decision.is_equip_confirm_active and UI_Decision.is_equip_confirm_active() then
        return nil
    end
    -- S241: the relic claim's second step (which relic) has no unit to pick.
    if
        d.type == "relic_claim"
        and UI_Decision
        and UI_Decision.get_relic_claim_sub_step
        and UI_Decision.get_relic_claim_sub_step() ~= nil
    then
        return nil
    end
    if State.is_bot and State.is_bot(d.player_key) then
        return nil
    end
    return d
end

---S242: the line a blocked row's hover area shows as its tooltip AND prints
---on its click (Bridge.equip_why) -- one function, so the two cannot drift.
---The swap and claim pickers read Bridge.EQUIP_AID_WHY; every equip picker
---(deploy, Reforge, Barter, Call to Arms) reads "Cannot equip <item> to
---<unit>: <reason>", the item from `ctx.item_name` or `ctx.equip_aid_item`.
---@param dtype string|nil the picker's decision type
---@param ctx table|nil the picker's context (or the fields it will carry)
---@param uname string the unit's name
---@param reason string the row's reason
---@return string
function Bridge.equip_why_line(dtype, ctx, uname, reason)
    ctx = ctx or {}
    local say = dtype and Bridge.EQUIP_AID_WHY[dtype] or nil
    if say then
        return say(ctx, uname, reason)
    end
    return "Cannot equip "
        .. tostring(ctx.item_name or ctx.equip_aid_item or "the item")
        .. " to "
        .. uname
        .. ": "
        .. reason
end

---S241 / S242: the hover-area entries for a picker's blocked rows -- none for
---a bot or agent seat. Each paints as an invisible button the size of the red
---ring (Bridge._paint_why) that answers through onUnitTargetClick
---(Bridge.equip_why); its tooltip is Bridge.equip_why_line, the click's line.
---The swap partner picker's chosen source (`ctx.source_id`) gets none: it is
---ringed in Bridge.EQUIP_AID_CHOSEN_COLOR instead.
---@param pk string the picking seat
---@param rows table[]|nil Phases.equip_aid_rows (or a verdict's rows)
---@param dtype string|nil the picker's decision type (selects the wording)
---@param ctx table|nil the context that line reads (item_name / equip_aid_item / attachment_name / source_id)
---@return table[] entries {unit_id, card_name, attack_type="equip_why", tooltip}
function Bridge.equip_why_entries(pk, rows, dtype, ctx)
    local out = {}
    if State.is_bot and State.is_bot(pk) then
        return out
    end
    local chosen = (dtype == "deploy_swap_target" and type(ctx) == "table") and ctx.source_id or nil
    for _, r in ipairs(rows or {}) do
        local u = type(r) == "table" and State.units and State.units[r.unit_id]
        if u and r.status == "blocked" and (chosen == nil or r.unit_id ~= chosen) then
            local uname = tostring(u.card_name or r.card_name or r.unit_id)
            out[#out + 1] = {
                unit_id = r.unit_id,
                card_name = uname,
                attack_type = "equip_why",
                tooltip = Bridge.equip_why_line(dtype, ctx, uname, tostring(r.reason)),
            }
        end
    end
    return out
end

---S242: the side (button units) of a unit's hover area: the diameter of its
---red ring (Bridge._equip_aid_lines' radius) in world units, times
---Bridge.BUTTON_UNITS_PER_WORLD, over the standee's scale.x (a missing or
---non-positive scale reads as 1). At least 1. Never throws.
---@param unit table
---@param obj userdata|table
---@return integer
function Bridge.equip_why_side(unit, obj)
    local r = Movement.to_tts(Movement.base_radius_of(unit) + Bridge.CHARGE_AID_RING_GAP)
    local s = 1
    pcall(function()
        local sc = obj.getScale and obj.getScale() or nil
        local x = sc and tonumber(sc.x or sc[1]) or nil
        if x and x > 0 then
            s = x
        end
    end)
    return math.max(1, math.floor(2 * r * Bridge.BUTTON_UNITS_PER_WORLD / s))
end

---S242: paint one Bridge.equip_why_entries entry -- the hover area -- on its
---unit's standee. THE one painter of it, for all three pickers' painters
---(show_attack_target_buttons, show_spell_target_buttons, show_claim_buttons);
---call it inside that painter's repaint bracket, after its real buttons.
---
---An invisible square (label "", colour and font alpha 0) centred on the
---unit at Bridge.EQUIP_WHY_Y, as wide as the red ring, carrying the reason as
---its tooltip. It is NOT spread (Bridge._spread_button_z) and takes no spot on
---the painter's `placed` list, so it never pushes a neighbour's button. No
---`scale` key at all (a nil-valued key reaches TTS as a zero vector), and the
---tooltip is set only when there is one.
---
---🔴 Measured live in TTS (2026-12-14), and both facts are load-bearing:
---  (a) on the SAME object a large invisible button takes the click from any
---      other button on that object, whatever their heights or creation
---      order -- so a unit that got a real button (`buttoned`) never gets an
---      area as well;
---  (b) across DIFFERENT objects the higher button wins, so an area at y=0.1
---      loses to a neighbour's Target / Claim at y=2 where they overlap.
---@param entry table
---@param facing_pk string|nil passed to Bridge.button_facing
---@param buttoned table<string, boolean>|nil the unit ids the painter gave a real button
---@return boolean painted
function Bridge._paint_why(entry, facing_pk, buttoned)
    if buttoned and buttoned[entry.unit_id] then
        return false
    end
    local unit = State.units and State.units[entry.unit_id]
    local obj = unit and getObjectFromGUID(unit.guid)
    if not obj then
        return false
    end
    local side = Bridge.equip_why_side(unit, obj)
    local params = {
        click_function = "onUnitTargetClick",
        function_owner = Global,
        label = "",
        position = { 0, Bridge.EQUIP_WHY_Y, 0 },
        rotation = Bridge.button_facing(obj, facing_pk),
        width = side,
        height = side,
        font_size = 100,
        color = { 1, 1, 1, 0 },
        font_color = { 1, 1, 1, 0 },
    }
    if entry.tooltip ~= nil then
        params.tooltip = entry.tooltip
    end
    obj.createButton(params)
    table.insert(Bridge._unit_buttons, {
        guid = unit.guid,
        unit_id = entry.unit_id,
        attack_type = "equip_why",
        btn_type = "equip_why",
    })
    Bridge._hold_marker(obj)
    return true
end

---Paint a bearer picker's buttons. A human seat: the Target button on each
---offered unit (`valid`, unchanged) and a hover area (Bridge._paint_why) on
---each blocked row. A bot or agent seat: the offered units' Target buttons
---only, as before.
---@param pk string the picking seat
---@param valid table[] the offered list (the click's own check)
---@param rows table[] Phases.equip_aid_rows
---@param btn_type string "equip" | "reforge" | "swap"
---@param dtype string|nil S241: the decision type, for the reason tooltips (Bridge.equip_why_entries)
---@param ctx table|nil S241: the context those tooltips read (S242: the decision's own fields)
function Bridge.show_equip_buttons(pk, valid, rows, btn_type, dtype, ctx)
    if State.is_bot and State.is_bot(pk) then
        Bridge.show_attack_target_buttons(valid, btn_type)
        return
    end
    local list = {}
    for _, e in ipairs(valid or {}) do
        list[#list + 1] = e
    end
    for _, e in ipairs(Bridge.equip_why_entries(pk, rows, dtype, ctx)) do
        list[#list + 1] = e
    end
    Bridge.show_attack_target_buttons(list, btn_type)
end

---Redraw the overlays (the rings follow Bridge.equip_aid_decision). Never throws.
function Bridge.equip_aid_refresh()
    pcall(Bridge._render_overlays)
end

---The rings: green round each offered unit, red round each blocked one, and
---a reason click's outline of an enemy while it lasts. S242: the swap partner
---picker (deploy_swap_target) rings its chosen source (`source_id`) in
---Bridge.EQUIP_AID_CHOSEN_COLOR, in place of any row ring that unit has.
---@param d table Bridge.equip_aid_decision()
---@return table[] lines
function Bridge._equip_aid_lines(d)
    local lines = {}
    local function ring(id, color)
        local u = State.units and State.units[id]
        if type(u) == "table" and u.position then
            local x, _, z = Movement.xyz(u.position)
            if type(x) == "number" and type(z) == "number" then
                local r = Movement.to_tts(Movement.base_radius_of(u) + Bridge.CHARGE_AID_RING_GAP)
                table.insert(lines, _circle_outline(x, z, r, Bridge.MOVE_PREVIEW_Y, color, Bridge.CHARGE_AID_THICKNESS))
            end
        end
    end
    local chosen = (d.type == "deploy_swap_target") and d.context.source_id or nil
    if chosen ~= nil then
        ring(chosen, Bridge.EQUIP_AID_CHOSEN_COLOR)
    end
    for _, row in ipairs(d.context.equip_aid) do
        if type(row) == "table" and (chosen == nil or row.unit_id ~= chosen) then
            ring(
                row.unit_id,
                (row.status == "ok") and Bridge.MOVE_PREVIEW_COLORS.ok or Bridge.MOVE_PREVIEW_COLORS.refused
            )
        end
    end
    local f = Bridge._equip_flash
    if type(f) == "table" and f.blocker_id then
        ring(f.blocker_id, Bridge.MOVE_PREVIEW_COLORS.refused)
    end
    return lines
end

---Outline `blocker_id` red for Bridge.CHARGE_FLASH_REFUSED_S (the refused
---charge click's timer); a newer outline replaces it, the picker's end drops it.
---@param blocker_id string
function Bridge.equip_flash(blocker_id)
    Bridge._equip_flash_gen = Bridge._equip_flash_gen + 1
    local gen = Bridge._equip_flash_gen
    Bridge._equip_flash = { blocker_id = blocker_id, gen = gen }
    if Wait and Wait.time then
        pcall(Wait.time, function()
            local f = Bridge._equip_flash
            if f and f.gen == gen then
                Bridge._equip_flash = nil
                Bridge._equip_flash_gen = Bridge._equip_flash_gen + 1
                pcall(Bridge._render_overlays)
            end
        end, Bridge.CHARGE_FLASH_REFUSED_S)
    end
    pcall(Bridge._render_overlays)
end

---A click on a blocked unit's hover area (S242; a small red button before it)
---in a bearer picker: nothing is spent and the decision stays pending; the
---picking seat alone is told why (Bridge.tell) in the very line the area's
---tooltip shows (Bridge.equip_why_line), and the enemy a unit is engaged with
---is outlined a while. The swap partner picker's chosen source is no answer.
---@param d table the pending decision
---@param uid string the clicked unit
---@return boolean handled true when `uid` is a blocked row of a live equip aid
function Bridge.equip_why(d, uid)
    if Bridge.equip_aid_decision() ~= d then
        return false
    end
    for _, e in ipairs((d.context and d.context.valid_targets) or {}) do
        if type(e) == "table" and e.unit_id == uid then
            return false
        end
    end
    if d.type == "deploy_swap_target" and d.context.source_id ~= nil and d.context.source_id == uid then
        return false
    end
    for _, row in ipairs(d.context.equip_aid) do
        if type(row) == "table" and row.unit_id == uid and row.status == "blocked" then
            local u = State.units and State.units[uid]
            local uname = tostring((u and u.card_name) or row.card_name or uid)
            local msg = Bridge.equip_why_line(d.type, d.context, uname, tostring(row.reason))
            pcall(Bridge.tell, d.player_key, msg, { r = 1, g = 0.7, b = 0.4 })
            if row.blocker_id then
                Bridge.equip_flash(row.blocker_id)
            end
            return true
        end
    end
    return false
end

--- The live preview, or nil: { gen, guid, uid, cap, kind, ticks, max_ticks,
--- last, tick_point, sig, final, result, text }.
Bridge._move_preview = nil
--- Bumped by every start and stop; a tick whose generation is stale dies.
Bridge._move_preview_gen = 0
--- True while a tick runs, so an INLINE Wait.time (no real scheduler -- the
--- busted mock's default) cannot recurse the loop: the nested tick returns.
local _move_preview_in_tick = false

---Is a move preview live?
---@return boolean
function Bridge.move_preview_active()
    return Bridge._move_preview ~= nil
end

---The ONE unit-and-decision gate (the seat gate is main.lua's, which owns
---`_drop_owner_ok`). True when `uid` is the standee the live action-phase
---door would MOVE on its drop: the active unit at its action menu on a plain
---move (`_action_mode` nil or "move" -- never shift or a skill / spell
---position pick), the active unit at its menu in Charge mode (S237: the charge
---lane; not the granted charge), or the granted ally of a granted move /
---granted AP move. The second return is the grant's hard cap (nil otherwise),
---the third which door it is: "active" (the menu's move door, with its own
---pre-checks), "charge" (the menu's charge door) or "granted" (the grant pays;
---no AP or activation gate).
---@param uid string|nil
---@return boolean ok
---@return number|nil cap
---@return string|nil kind "active" | "charge" | "granted"
function Bridge.move_preview_gate(uid)
    if not uid or State.current_phase ~= "action" or not (State.units and State.units[uid]) then
        return false, nil, nil
    end
    local d = State.pending_decision
    if not d then
        return false, nil, nil
    end
    local mode = Phases and Phases._action_mode or nil
    if mode == "granted_move" or mode == "granted_ap_move" then
        local granted = d.type == "action_granted_move"
            or d.type == "action_granted_ap_choose"
            or d.type == "action_granted_choose"
        if granted and d.context and d.context.unit_id == uid then
            -- Only _prompt_granted_move's grant carries a cap; the other two
            -- doors pass nil to Phases._granted_destination.
            local cap = (d.type == "action_granted_move") and d.context.max_inches or nil
            return true, (type(cap) == "number") and cap or nil, "granted"
        end
        return false, nil, nil
    end
    -- S237: the active unit in Charge mode at its menu: the live charge lane
    -- (Bridge.charge_preview_compute). The granted charge (granted_ap_charge)
    -- is not previewed.
    if mode == "charge" then
        local act_c = State.current_activation
        if d.type == "action_choose_action" and act_c and act_c.unit_id == uid then
            return true, nil, "charge"
        end
        return false, nil, nil
    end
    if mode ~= nil and mode ~= "move" then
        return false, nil, nil
    end
    if d.type ~= "action_choose_action" then
        return false, nil, nil
    end
    local act = State.current_activation
    if act and act.unit_id == uid then
        return true, nil, "active"
    end
    return false, nil, nil
end

local function _preview_fmt(n)
    if type(n) ~= "number" or n ~= n then
        return "?"
    end
    local rounded = math.floor(n + 0.5)
    if math.abs(n - rounded) < 0.05 then
        return tostring(rounded)
    end
    return string.format("%.1f", n)
end

---A blocker id from a validate_move reason, in words.
local function _preview_blocker_name(id)
    local u = id and State.units and State.units[id]
    if u then
        return tostring(u.card_name or id)
    end
    if id and State.husks and State.husks[id] then
        return "a husk"
    end
    return tostring(id or "an obstacle")
end

---The hint line for a computed result.
---@param r table
---@return string
function Bridge.move_preview_text(r)
    local text
    if r.door_message then
        -- A door pre-check refusal: the door's own line, word for word.
        text = r.door_message
    elseif r.beyond and r.state == "ok" then
        -- S191: the drop is accepted but shortened to the limit. Only a
        -- VALIDATED clamped point promises where the move stops: a refusal,
        -- an unsearched route ("checking") and a search that gave up
        -- ("unknown") keep their own lines (the branches below).
        text = "Beyond range: the move will stop at " .. _preview_fmt(r.max_inches) .. '"'
        if type(r.hazard) == "number" and r.hazard > 0 then
            local where = (type(r.hazard_names) == "table" and r.hazard_names[1]) or "Hazardous terrain"
            text = text .. " - takes Hazardous " .. _preview_fmt(r.hazard) .. " (" .. tostring(where) .. ")"
        end
    elseif r.state == "ok" then
        text = "Move " .. _preview_fmt(r.path_inches) .. '" of ' .. _preview_fmt(r.max_inches) .. '"'
        -- S185 (B): said before the drop commits the move (the damage first:
        -- the hint line's budget trims the END, the piece's name).
        if type(r.hazard) == "number" and r.hazard > 0 then
            local where = (type(r.hazard_names) == "table" and r.hazard_names[1]) or "Hazardous terrain"
            text = text .. " - takes Hazardous " .. _preview_fmt(r.hazard) .. " (" .. tostring(where) .. ")"
        elseif r.routed then
            text = text .. " (around Hazardous)"
        end
    elseif r.state == "unknown" then
        text = r.wet_unknown and "Long way round Hazardous: drop to check" or "Long detour: drop to check"
    elseif r.state == "checking" then
        text = "Checking route..."
    else
        local reason = tostring(r.reason or "refused")
        if reason == "exceeds speed" then
            -- The straight line itself is longer than the bound.
            text = "Too far: " .. _preview_fmt(r.chord_inches) .. '" of ' .. _preview_fmt(r.max_inches) .. '"'
        elseif reason:find("no path within", 1, true) then
            -- The straight line fits, but no route round the blocker does.
            local who = reason:match("^path blocked by (.-) %-%-")
            local round = who and (" (around " .. _preview_blocker_name(who) .. ")")
                or (reason:find("^path blocked %-%-") and " (around tall terrain)" or "")
            text = "No route within " .. _preview_fmt(r.max_inches) .. '"' .. round
        else
            local who = reason:match("^path blocked by (.+)$")
            if who then
                reason = "path blocked by " .. _preview_blocker_name(who)
            end
            text = "Blocked: " .. reason
        end
    end
    if UI_Engine and UI_Engine._fit and UI_Engine.ATTENTION_HINT_MAX then
        text = UI_Engine._fit(text, UI_Engine.ATTENTION_HINT_MAX)
    end
    return text
end

---What the drop would do with the point `dest`.
---
---In the door's order: (active unit only) the menu's activation gates
---(Phases.action_gate_refusal -- Frenzied, Single Minded); the pure clamp core;
---Movement.validate_move with the door's opts plus the preview's search cap;
---then (active unit only) the pay step (Phases.move_ap_refusal). A door
---pre-check refusal carries the door's printed line as `door_message`.
---
---`opts.search == false` is the CHEAP check the poll runs while the hand moves
---(S97 review MAJOR 3): every clause is answered as the drop would, but a
---blocked chord is NOT searched round -- the result is "checking", never a
---verdict. Writes no engine state (a search records Movement._last_path_stats).
---@param uid string
---@param dest table {x, y, z}
---@param cap number|nil the grant's hard cap
---@param opts table|nil { search = bool (default true), door = bool (default
---  false: run the active-unit door's pre-checks) }
---@return table|nil { state = "ok"|"refused"|"unknown"|"checking", dest, path,
---  path_inches, max_inches, chord_inches, reason, door_message, beyond (S191:
---  the held point is past max_inches and the drop will be clamped) }
function Bridge.move_preview_compute(uid, dest, cap, opts)
    opts = opts or {}
    local unit = State.units and State.units[uid]
    if not (unit and unit.position and Movement and Movement.validate_move) then
        return nil
    end
    local spd = unit.stats and unit.stats.spd
    if type(spd) == "number" and Combat and Combat.effective_stat then
        spd = Combat.effective_stat(uid, "spd") or spd
    end
    local vopts = { node_cap = Movement.PREVIEW_NODE_CAP }
    if opts.search == false then
        vopts.no_search = true
    end
    if cap ~= nil and Movement.grant_move_opts then
        local g = Movement.grant_move_opts(uid, cap)
        if g then
            vopts.max_inches = g.max_inches
        end
    end
    local max_inches = vopts.max_inches or spd
    local origin = Movement.copy_xyz(unit.position)
    if opts.door and Phases and Phases.action_gate_refusal then
        local gate_reason = Phases.action_gate_refusal(uid, "move")
        if gate_reason then
            return {
                state = "refused",
                dest = Movement.copy_xyz(dest),
                path = { origin, Movement.copy_xyz(dest) },
                max_inches = max_inches,
                reason = gate_reason,
                door_message = gate_reason,
            }
        end
    end
    local clamped, clamp_flags = dest, nil
    if Phases and Phases.move_clamp_core then
        clamped, clamp_flags = Phases.move_clamp_core(uid, dest, cap)
    end
    -- S191 (owner, 2026-12-03): the held point is BEYOND the allowed distance
    -- when a distance clamp (the grant's cap, or the SPD overshoot fixup)
    -- shortened it by more than the preview's rounding. The drop still clamps
    -- and is accepted; the preview says so in amber instead of reading green.
    local beyond = false
    if
        type(clamp_flags) == "table"
        and (clamp_flags.max_clamped or clamp_flags.spd_clamped)
        and type(max_inches) == "number"
    then
        local held = Movement.to_inches(Movement.distance(unit.position, dest))
        beyond = held > max_inches + (Bridge.MOVE_PREVIEW_BEYOND_INCHES or 0.05)
    end
    if clamped == nil then
        return {
            state = "refused",
            dest = Movement.copy_xyz(dest),
            path = { origin, Movement.copy_xyz(dest) },
            max_inches = max_inches,
            reason = "would stack on another unit",
        }
    end
    local res = Movement.validate_move(uid, clamped, vopts)
    local out = {
        dest = Movement.copy_xyz(clamped),
        max_inches = max_inches,
        chord_inches = Movement.to_inches(Movement.distance(unit.position, clamped)),
        reason = res.reason,
        beyond = beyond or nil,
    }
    if res.valid and res.route_unknown then
        -- S185 fix round (review M1): the preview's capped search stopped
        -- before finding (or ruling out) a dry route; the drop searches with
        -- the full PATH_NODE_CAP. Not a promise either way: the S97 "unknown".
        out.state = "unknown"
        out.wet_unknown = true
        out.path = { origin, out.dest }
    elseif res.valid and res.route_unsearched then
        -- S185: the chord is legal but crosses Hazardous terrain and the cheap
        -- check did not look for the route round it: not a verdict yet (the
        -- resting poll's full check searches, as for a blocked chord).
        out.state = "checking"
        out.path = { origin, out.dest }
    elseif res.valid then
        out.state = "ok"
        out.path = res.path or { origin, out.dest }
        out.path_inches = res.path_inches or out.chord_inches
        -- S185 (B): the route the drop will walk, and the Hazardous damage on
        -- it (Movement.path_hazard_damage: the move handler's own read), so
        -- the hint warns BEFORE the drop commits the move.
        out.routed = res.routed == true
        if Movement.path_hazard_damage then
            local okh, dmg, names = pcall(Movement.path_hazard_damage, uid, out.path)
            if okh and type(dmg) == "number" and dmg > 0 then
                out.hazard = dmg
                out.hazard_names = names
            end
        end
        -- The pay step runs after validation in Phases._action_move, so a
        -- refused validation keeps ITS reason (as the drop's chat line does).
        local ap_reason = opts.door and Phases and Phases.move_ap_refusal and Phases.move_ap_refusal()
        if ap_reason then
            out.state = "refused"
            out.reason = ap_reason
            out.door_message = "Move failed: " .. ap_reason
        end
    elseif res.unsearched then
        out.state = "checking"
        out.path = { origin, out.dest }
    else
        -- validate_move adds this suffix exactly when find_move_path stopped at
        -- its node cap (why == "node cap", Movement._last_path_stats.cap_hit).
        -- The reason is read rather than the stats table: when the chord or a
        -- destination clause answers, find_move_path never runs and the stats
        -- still describe the PREVIOUS search.
        local capped = type(res.reason) == "string" and res.reason:find("search limit reached", 1, true) ~= nil
        out.state = capped and "unknown" or "refused"
        out.path = { origin, out.dest }
    end
    return out
end

---The preview layer for Bridge._render_overlays: the route polyline and a
---ring the size of the unit's base at the destination.
---@return table[] lines
function Bridge._move_preview_lines()
    local p = Bridge._move_preview
    local r = p and p.result
    if not (r and r.path and #r.path >= 2) then
        return {}
    end
    if r.kind == "charge" then
        return _charge_lane_lines(p, r)
    end
    local color = Bridge.MOVE_PREVIEW_COLORS[r.state] or Bridge.MOVE_PREVIEW_COLORS.refused
    if r.state == "ok" and type(r.hazard) == "number" and r.hazard > 0 and Bridge.MOVE_PREVIEW_COLORS.hazard then
        color = Bridge.MOVE_PREVIEW_COLORS.hazard
    end
    -- S191 (owner, 2026-12-03): held beyond the limit, and the clamped point
    -- validated, reads amber: accepted, but shortened. Every other state keeps
    -- its own colour (red refused, grey checking, amber unknown).
    if r.beyond and r.state == "ok" then
        color = Bridge.MOVE_PREVIEW_COLORS.unknown
    end
    local y = Bridge.MOVE_PREVIEW_Y
    local points = {}
    for _, wp in ipairs(r.path) do
        local x, _, z = Movement.xyz(wp)
        table.insert(points, { x, y, z })
    end
    local lines = {
        { points = points, color = color, thickness = Bridge.MOVE_PREVIEW_THICKNESS, rotation = { 0, 0, 0 } },
    }
    local unit = State.units and State.units[p.uid]
    local radius_in = unit and Movement.base_radius_of and Movement.base_radius_of(unit) or 0.75
    local ex, _, ez = Movement.xyz(r.dest or r.path[#r.path])
    table.insert(
        lines,
        _circle_outline(ex, ez, Movement.to_tts(radius_in), y, color, Bridge.MOVE_PREVIEW_THICKNESS * 0.6)
    )
    return lines
end

---The hint-line text while a preview is live (UI_Engine.hint_text reads it
---first), else nil.
---@return string|nil
function Bridge.move_preview_hint()
    local p = Bridge._move_preview
    return p and p.text or nil
end

---Repaint the hint line from UI_Engine.hint_text (the preview's text while
---live, the attention / phase hint otherwise -- which is how a stop RESTORES it).
function Bridge._move_preview_paint_hint()
    if UI and UI.setAttribute and UI_Engine and UI_Engine.hint_text then
        pcall(function()
            UI.setAttribute("engineHintText", "text", UI_Engine.hint_text())
        end)
    end
end

---Drop the preview state and bump the generation. No render.
---@return boolean had_text whether the hint line carried preview text
function Bridge._move_preview_clear()
    local p = Bridge._move_preview
    if not p then
        return false
    end
    Bridge._move_preview = nil
    Bridge._move_preview_gen = Bridge._move_preview_gen + 1
    return p.text ~= nil
end

---The held point of the preview's standee, re-fetched by GUID.
---@return boolean fetched false when the object is gone (nil, or the fetch threw)
---@return table|nil point {x, y, z}, nil when the position is unreadable
local function _preview_held_point(guid)
    local ok, obj = pcall(function()
        return getObjectFromGUID and getObjectFromGUID(guid)
    end)
    if not ok or obj == nil then
        return false, nil
    end
    local ok_pos, pos = pcall(function()
        return obj.getPosition()
    end)
    if not ok_pos then
        return false, nil
    end
    if type(pos) ~= "table" then
        return true, nil
    end
    local x, y, z = pos.x or pos[1], pos.y or pos[2] or 1, pos.z or pos[3]
    if type(x) ~= "number" or type(z) ~= "number" then
        return true, nil
    end
    return true, { x, y, z }
end

---Cheap fingerprint of the engine inputs the verdict depends on, so a state
---change while the hand rests (Undo moved the unit, AP spent, a free move
---granted, the mode or the decision changed, ANOTHER model moved) recomputes
---(S97 review MINOR 2; fix round 2 adds the other models). The other models
---enter as order-free sums over State.units and State.husks -- one pass over a
---few dozen entries every 0.2 s, nothing next to a single compute.
---@param p table the live preview
---@return string
local function _preview_signature(p)
    local unit = State.units and State.units[p.uid]
    local ux, uz = 0, 0
    if unit and unit.position then
        ux = unit.position[1] or unit.position.x or 0
        uz = unit.position[3] or unit.position.z or 0
    end
    local sx, sz, sq, n = 0, 0, 0, 0
    for _, tbl in ipairs({ State.units or {}, State.husks or {} }) do
        for id, other in pairs(tbl) do
            if id ~= p.uid and type(other) == "table" and type(other.position) == "table" then
                local ox = other.position[1] or other.position.x or 0
                local oz = other.position[3] or other.position.z or 0
                if type(ox) == "number" and type(oz) == "number" then
                    sx, sz, sq, n = sx + ox, sz + oz, sq + ox * oz, n + 1
                end
            end
        end
    end
    local act = State.current_activation
    local d = State.pending_decision
    local free = Actions and Actions.has_free_move and Actions.has_free_move() or false
    return string.format(
        "%.4f|%.4f|%s|%s|%s|%s|%s|%s|%d|%.4f|%.4f|%.4f",
        ux,
        uz,
        tostring(act and act.ap),
        tostring(act and act.sm_choice),
        tostring(free and true or false),
        tostring(Phases and Phases._action_mode),
        tostring(d and d.type),
        tostring(act and act.charged_this_activation),
        n,
        sx,
        sz,
        sq
    )
end

--- S185 fix round: the signature, for the spec that pins what it reads (the straight-line toggle among them).
Bridge._preview_signature = _preview_signature

local function _dist_inches(a, b)
    local dx, dz = a[1] - b[1], a[3] - b[3]
    return Movement.to_inches(math.sqrt(dx * dx + dz * dz))
end

---Run one compute (no paint). nil when it threw or had no answer.
local function _preview_run(p, point, full)
    if p.kind == "charge" then
        -- S237: a charge is a straight line: every compute is final (no search).
        local okc, res = pcall(Bridge.charge_preview_compute, p.uid, point)
        if okc and res then
            return res
        end
        return nil
    end
    local ok, result =
        pcall(Bridge.move_preview_compute, p.uid, point, p.cap, { search = full, door = p.kind == "active" })
    if ok and result then
        return result
    end
    return nil
end

---Show a result for `point` and record what it was computed from.
---@param final boolean nothing a further settle at this point could add
local function _preview_show(p, point, sig, result, final)
    p.last = point
    p.sig = sig
    p.final = final
    if not result then
        return
    end
    p.result = result
    if result.kind == "charge" then
        p.text = result.text
    else
        p.text = Bridge.move_preview_text(result)
    end
    pcall(Bridge._render_overlays)
    Bridge._move_preview_paint_hint()
end

---One poll's work.
---
---MOVING -- the point moved more than MOVE_PREVIEW_SETTLE_INCHES since the
---previous tick, or has not yet been still for TWO consecutive ticks: the cheap
---check (no curve search), and only once the point is
---MOVE_PREVIEW_THRESHOLD_INCHES from the last compute (or the state changed).
---
---RESTING -- two or more consecutive still ticks. When the point drifted past
---the settle distance from the last compute, the state changed, or the last
---verdict was not final, the cheap check runs again (it settles every
---destination clause -- the SPD bound, the edge, a stack). Only when it says
---"checking" (the chord is blocked) may the curve search run, and then only
---ONCE per rest episode, or again after the point drifted
---MOVE_PREVIEW_THRESHOLD_INCHES from the last searched point, or on a state
---change (fix round 2: a slow creep counts as resting every tick and used to
---search every other tick). Otherwise the last searched verdict stands -- it was
---made within the threshold of here. A rest episode ends with any moving tick.
---@param p table the live preview
---@return string|nil "gone" when the standee can no longer be fetched
local function _preview_refresh(p)
    local fetched, point = _preview_held_point(p.guid)
    if not fetched then
        return "gone"
    end
    if not point then
        -- Unreadable position: keep the last verdict, keep polling.
        return nil
    end
    local sig = _preview_signature(p)
    local sig_changed = sig ~= p.sig
    local prev = p.tick_point
    p.tick_point = point
    if prev ~= nil and _dist_inches(point, prev) <= Bridge.MOVE_PREVIEW_SETTLE_INCHES then
        p.still = (p.still or 0) + 1
    else
        p.still = 0
        p.episode_searched = false
    end
    if p.still < 2 then
        if sig_changed or not p.last or _dist_inches(point, p.last) >= Bridge.MOVE_PREVIEW_THRESHOLD_INCHES then
            local r = _preview_run(p, point, false)
            _preview_show(p, point, sig, r, r == nil or r.state ~= "checking")
        end
        return nil
    end
    local drifted = not p.last or _dist_inches(point, p.last) > Bridge.MOVE_PREVIEW_SETTLE_INCHES
    if not (sig_changed or drifted or not p.final) then
        return nil
    end
    -- The cheap answer for this exact point and state is already on screen when
    -- the last compute was a "checking" one here; do not repeat it.
    local cheap
    if not sig_changed and not drifted and p.result and p.result.state == "checking" then
        cheap = p.result
    else
        cheap = _preview_run(p, point, false)
    end
    if not cheap or cheap.state ~= "checking" then
        _preview_show(p, point, sig, cheap, true)
        return nil
    end
    local may_search = sig_changed
        or not p.episode_searched
        or not p.last_full
        or _dist_inches(point, p.last_full) >= Bridge.MOVE_PREVIEW_THRESHOLD_INCHES
    if may_search then
        local full = _preview_run(p, point, true)
        p.episode_searched = true
        p.last_full = point
        p.full_result = full
        _preview_show(p, point, sig, full, true)
    else
        _preview_show(p, point, sig, p.full_result or cheap, true)
    end
    return nil
end

local function _schedule_tick(gen)
    if Wait and Wait.time then
        pcall(Wait.time, function()
            Bridge._move_preview_tick(gen)
        end, Bridge.MOVE_PREVIEW_INTERVAL)
    end
end

---One poll. A stale generation (a newer pickup, or a stop) dies silently.
---@param gen integer
function Bridge._move_preview_tick(gen)
    local p = Bridge._move_preview
    if _move_preview_in_tick or not p or p.gen ~= gen then
        return
    end
    p.ticks = p.ticks + 1
    local ok_gate = Bridge.move_preview_gate(p.uid)
    if not ok_gate or p.ticks >= p.max_ticks then
        Bridge.move_preview_stop()
        return
    end
    -- The flag spans the re-arm too: an inline Wait.time runs the next tick
    -- right here, and it must return at once instead of recursing.
    _move_preview_in_tick = true
    local ok, status = pcall(_preview_refresh, p)
    if ok and status == "gone" then
        -- S97 review MINOR 1: the standee was bagged, deleted or swapped.
        _move_preview_in_tick = false
        Bridge.move_preview_stop()
        return
    end
    if Bridge._move_preview == p then
        _schedule_tick(gen)
    end
    _move_preview_in_tick = false
end

---Start a preview for the standee `guid` of unit `uid` (main.lua's
---onObjectPickUp, after the unit gate and the seat gate). Runs the cheap check
---at once, then polls. A previous preview is replaced (its loop dies on the
---generation).
---@param guid string
---@param uid string
---@param cap number|nil the grant's hard cap (Bridge.move_preview_gate's 2nd)
---@param kind string|nil "active" | "granted" | "charge" (the gate's 3rd; S237:
---  "charge" draws the charge lane, Bridge.charge_preview_compute); nil = "active"
function Bridge.move_preview_start(guid, uid, cap, kind)
    -- S237 round 2: a drag ends a click-to-charge's red lane; round 4: and
    -- cancels an armed one (picking the charger up).
    pcall(Bridge.charge_disarm, { no_render = true })
    if Bridge._charge_flash and Bridge._charge_flash.state ~= "ok" then
        Bridge._charge_flash = nil
    end
    Bridge._move_preview_clear()
    Bridge._move_preview_gen = Bridge._move_preview_gen + 1
    local gen = Bridge._move_preview_gen
    local p = {
        gen = gen,
        guid = guid,
        uid = uid,
        cap = cap,
        kind = kind or "active",
        ticks = 0,
        max_ticks = math.floor(Bridge.MOVE_PREVIEW_TIMEOUT_SECONDS / Bridge.MOVE_PREVIEW_INTERVAL + 0.5),
    }
    Bridge._move_preview = p
    -- The flag spans the re-arm too: an inline Wait.time runs the next tick
    -- right here, and it must return at once instead of recursing.
    _move_preview_in_tick = true
    pcall(function()
        local fetched, point = _preview_held_point(guid)
        if fetched and point then
            p.tick_point = point
            p.still = 0
            local r = _preview_run(p, point, false)
            _preview_show(p, point, _preview_signature(p), r, r == nil or r.state ~= "checking")
        end
    end)
    if Bridge._move_preview == p then
        _schedule_tick(gen)
    end
    _move_preview_in_tick = false
end

---Stop the preview: clear its lines and restore the hint line. With `guid`,
---only when the preview is that standee's (onObjectDrop passes the dropped
---object's). A no-op when nothing is live -- no render, no hint write.
---@param guid string|nil
function Bridge.move_preview_stop(guid)
    local p = Bridge._move_preview
    if not p or (guid ~= nil and p.guid ~= guid) then
        return
    end
    local had_text = Bridge._move_preview_clear()
    pcall(Bridge._render_overlays)
    if had_text then
        Bridge._move_preview_paint_hint()
    end
end

---@deprecated use Bridge._render_overlays
function Bridge._render_bid_zone_outlines()
    Bridge._render_overlays()
end

---Show or hide the deployment-zone outlines for both players.
---@param active boolean
function Bridge.show_deployment_zones(active)
    Bridge._deployment_zones_visible = active and true or false
    Bridge._render_overlays()
end

---Show or hide the four all-corner placement keep-out wedges.
---
---Turn ON for the duration of terrain + husk placement and OFF when placement
---ends. After the D1 reorder placement runs before the setup bid, so no
---deployment zone is assigned while pieces are being dropped -- but
---`Placement.validate_terrain_placement` and `validate_husk_placement` still
---reject overlap with every one of `Config.DEPLOYMENT_CORNERS`. Without this
---the player is asked to respect four 6" keep-outs with nothing on screen to
---show where they are.
---
---This flag is the SWITCH ONLY -- it draws nothing itself. placement.lua owns
---the corner geometry (`Placement.build_keepout_hatch`: grey boundary arc +
---red 45-degree stripes) and reads this flag back through
---`Placement._zone_keepout_visible`; `Bridge._render_overlays` composes those
---lines into the shared line set. Bridge draws corner arcs for exactly one
---thing now: the per-player ASSIGNED zones after the bid.
---
---Safe to leave on: `Placement._zone_keepout_visible` suppresses the layer as
---soon as either player has a zone assigned, so the per-player arcs always win.
---@param active boolean
function Bridge.show_placement_keepout_zones(active)
    Bridge._placement_keepout_zones_visible = active and true or false
    Bridge._render_overlays()
end

---Identify a card object dropped into a zone by matching its name to a player's hand.
---Resolution order: (1) Config.map_card_id(getData().CardID, CustomDeck) — which
---refuses importer-spawned cards so their colliding TTS-assigned IDs never win —
---(2) getName, (3) getNickname.
---@param _zone_guid string GUID of the zone (unused, kept for API symmetry)
---@param card_obj userdata TTS card object
---@return string|nil card_name, string|nil player_key
function Bridge.detect_zone_card(_zone_guid, card_obj)
    if not card_obj then
        return nil, nil
    end

    local function safe_call(method_name)
        local ok, result = pcall(function()
            return card_obj[method_name]()
        end)
        if ok and type(result) == "string" then
            return result
        end
        return nil
    end

    -- 1. Preferred: resolve via CardID so sprite-sheet cards without a nickname still work.
    local name = nil
    local ok_data, data = pcall(function()
        return card_obj.getData()
    end)
    if ok_data and type(data) == "table" and data.CardID then
        local mapped = Config.map_card_id(data.CardID, data.CustomDeck)
        if type(mapped) == "string" and mapped ~= "" then
            name = mapped
        end
    end

    -- 2. Fall back to the old string-accessor path for named objects (relics, seekers).
    if not name or name == "" then
        name = safe_call("getName") or ""
    end
    if name == "" then
        name = safe_call("getNickname") or ""
    end
    if name == "" then
        return nil, nil
    end
    name = name:match("^%s*(.-)%s*$")

    -- Resolve owner by GUID first when available (handles duplicate deck
    -- scenario where both players chose the same seeker and hands share names).
    local guid_owner = nil
    local ok_guid, guid = pcall(function()
        return card_obj.getGUID()
    end)
    if ok_guid and type(guid) == "string" and guid ~= "" then
        guid_owner = Bridge._card_owners[guid]
    end

    local search_order
    if guid_owner == "player1" then
        search_order = { "player1", "player2" }
    elseif guid_owner == "player2" then
        search_order = { "player2", "player1" }
    else
        search_order = { "player1", "player2" }
    end

    for _, pk in ipairs(search_order) do
        local hand = State.players[pk].hand
        for _, c in ipairs(hand) do
            if c == name then
                return name, pk
            end
        end
    end

    -- Seeker fallback: the card lives at the seeker zone slot, not the hand.
    -- Match against State.players[pk].seeker_card. When both players picked
    -- the same seeker (duplicate scenario), prefer the GUID-tagged owner
    -- if it's one of the matches; otherwise disambiguate by physical
    -- position relative to SEEKER_ZONE_POSITIONS so the closer slot wins.
    local seeker_matches = {}
    for _, pk in ipairs(search_order) do
        if State.players[pk].seeker_card == name then
            table.insert(seeker_matches, pk)
        end
    end
    if #seeker_matches == 1 then
        return name, seeker_matches[1]
    elseif #seeker_matches > 1 then
        if guid_owner then
            for _, pk in ipairs(seeker_matches) do
                if pk == guid_owner then
                    return name, guid_owner
                end
            end
        end
        local ok_pos, pos = pcall(function()
            return card_obj.getPosition()
        end)
        if ok_pos and pos then
            local x = pos.x or pos[1] or 0
            local best_pk, best_dist = nil, math.huge
            for _, pk in ipairs(seeker_matches) do
                local slot = SEEKER_ZONE_POSITIONS[pk]
                if slot then
                    local dist = math.abs(x - slot[1])
                    if dist < best_dist then
                        best_dist = dist
                        best_pk = pk
                    end
                end
            end
            if best_pk then
                return name, best_pk
            end
        end
        return name, seeker_matches[1]
    end

    -- 🪦 A SPECULATIVE HAND-RESYNC RECOVERY USED TO LIVE HERE. It is deleted,
    -- deliberately, and it must not be "restored" — the reasons are recorded so
    -- nobody has to rediscover them:
    --
    --  * It NEVER RAN. `Bridge.resync_hand_from_physical` was gated on
    --    `type(_G.Player) ~= "table"`, impossible in TTS where `Player` is
    --    userdata, so from the day it was written this block resynced nothing
    --    and returned through the same `return nil, nil` below. Its stated
    --    justification — a desync "seen historically after shuffle-without-
    --    resync paths" — therefore cannot be evidence for THIS mechanism,
    --    because this mechanism had never once executed.
    --
    --  * Switched on (S28 Stage C repaired the gate), it produced three
    --    DATA-LOSS defects in its first review round. A SUCCESSFUL recovery
    --    committed BOTH rebuilt hands, so the seat that did not match kept an
    --    unvalidated rebuild — measured: player2's {Amulet of Vigor, Great
    --    Shield} struck to empty while player1's recovery succeeded, i.e. a
    --    player who touched nothing lost cards. The retry searched BOTH seats,
    --    so a name found only in the OPPONENT's rebuilt hand counted as
    --    success and misattributed the drop. And `Bridge._card_owners` writes
    --    made during the speculative pass were never rolled back, leaking on
    --    the routine failure branch.
    --
    --  * There is no measured desync for it to repair. Driving the mod's own
    --    startup chain in S28, logical and physical hands matched 7/7 with the
    --    resync returning 0 throughout.
    --
    --  * The asymmetry that settles it: WITHOUT the recovery an unresolvable
    --    drop fails VISIBLY and RECOVERABLY — EVERY card-drop path in main.lua
    --    prints a diagnostic naming the card and its CardID. They all call the
    --    shared `_warn_unresolved_card_drop`: `_handle_deploy_drop`,
    --    `_handle_deploy_equip_drop`, `_handle_action_card_drop`, and the
    --    wrong-prompt card branch in `onObjectDrop` that refuses a card dropped
    --    while some other decision type owns the slot. In every case the card
    --    is still physically on the table for the player to pick back up. WITH
    --    the recovery, the same situation could fail SILENTLY and PERMANENTLY,
    --    because a hand short by one card is still a plausible hand.
    --
    --    🔴 THIS CLAUSE GOT STRONGER, NOT WEAKER — S30 fix round F4. It used to
    --    concede that only the deploy handler printed and "the other drop
    --    handlers simply ignore the drop", which was the one foothold a future
    --    session re-litigating this deletion could stand on: silence WAS still
    --    a live problem for three of the four paths. S30 B3 closed that by
    --    routing every handler through the shared diagnostic. There is now no
    --    silent unresolvable drop anywhere for a speculative recovery to
    --    justify itself against.
    --
    -- The resync function itself is KEPT, as a manual repair tool with no
    -- production caller; see its doc comment. Fall through.
    return nil, nil
end

---Map a zone GUID back to a player key.
---@param zone_guid string
---@return string|nil player_key "player1", "player2", or nil
function Bridge.get_bid_zone_player(zone_guid)
    for _, pk in ipairs({ "player1", "player2" }) do
        if Bridge._bid_zone_guids[pk] == zone_guid then
            return pk
        end
    end
    return nil
end

---Show or hide a bid zone's visible outline on the table.
---@param player_key string
---@param active boolean
function Bridge.highlight_bid_zone(player_key, active)
    Bridge._bid_zone_highlighted[player_key] = active and true or false
    Bridge._render_overlays()
end

---Move a physical card to the banish position for a player. Flips face-up.
---@param player_key string
---@param card_obj userdata TTS card object
function Bridge.banish_bid_card(player_key, card_obj)
    -- S193 (online fix 2.1): public on the banish pile.
    if card_obj and Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end
    local pos = BANISH_POSITIONS[player_key]
    if pos then
        card_obj.setPositionSmooth({ x = pos[1], y = pos[2], z = pos[3] })
        card_obj.setRotation({ x = 0, y = 0, z = 0 })
    end
end

---Store a card object reference for post-resolution banishment.
---
---A player CAN drop a second card in the bid zone before confirming the first.
---The confirm dialog is module-local state in UI_Decision (`_bid_confirm`), not
---a pending decision, so the second drop passes every guard in
---`onObjectEnterZone` and simply overwrites this slot. The first card is then
---orphaned on the battlefield while still sitting in the player's LOGICAL hand
---— and since D12 it is FACE-DOWN, so neither player can even identify the
---stray. Send the displaced card home before taking the new one.
---@param player_key string
---@param card_obj userdata
function Bridge.store_bid_card(player_key, card_obj)
    local displaced = Bridge._bid_card_objects[player_key]
    if displaced and displaced ~= card_obj then
        Bridge.return_bid_card_to_hand(player_key, displaced)
    end
    Bridge._bid_card_objects[player_key] = card_obj
end

---Is `card_obj` still one of the two cards currently held in a bid slot?
---
---The deferred release-flip in `Bridge.conceal_bid_card` needs this: without
---it the flip is scoped only to "the dragger let go", so it fires wherever the
---card happens to be by then — including back in the owner's hand after a
---cancel.
---@param card_obj userdata|nil
---@return boolean
function Bridge._is_stored_bid_card(card_obj)
    if not card_obj then
        return false
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        if Bridge._bid_card_objects[pk] == card_obj then
            return true
        end
    end
    return false
end

---S277: is this card object in either seat's hand right now? Both hands are
---read (in hot seat one host answers for both seats). Never throws: `Player`
---is userdata and an unseated colour may have no hand.
---@param card_obj userdata|nil
---@return boolean
function Bridge._card_in_a_hand(card_obj)
    if not card_obj or not Player then
        return false
    end
    for _, color in ipairs({ "Red", "Blue" }) do
        local ok, list = pcall(function()
            return Player[color].getHandObjects()
        end)
        if ok and type(list) == "table" then
            for _, held in ipairs(list) do
                if held == card_obj then
                    return true
                end
            end
        end
    end
    return false
end

---Retrieve and clear the stored bid card object.
---
---⚠ The CLEAR is load-bearing, not a tidy-up: it is the whole reason
---`Bidding._banish_card_physical` is idempotent (a second call finds an empty
---slot and does nothing), which is what makes it safe to sit behind a `Wait`
---whose one-shot guard is the only promise it runs once. See the comment at
---bidding.lua's `_banish_card_physical`. If you want to LOOK at the slot, use
---Bridge.peek_bid_card.
---@param player_key string
---@return userdata|nil
function Bridge.get_bid_card(player_key)
    local obj = Bridge._bid_card_objects[player_key]
    Bridge._bid_card_objects[player_key] = nil
    return obj
end

---The stored bid card object, WITHOUT consuming the slot.
---
---S28 #15. `Bidding._record_bid_card` has to name the object at CONFIRM time so
---a reload can find it again, and doing that through `get_bid_card` would
---disarm the banish that comes later — so it reached at
---`Bridge._bid_card_objects` directly, and said in its own comment that the
---alternative was "a new Bridge accessor, i.e. a hand-off into a file this
---change does not own". This is that accessor.
---@param player_key string "player1" or "player2"
---@return userdata|nil
function Bridge.peek_bid_card(player_key)
    return Bridge._bid_card_objects[player_key]
end

---Undo a bid-zone drop: turn the card face-up again, move it back to the
---player's hand zone, and clear the stored bid slot. Used when the player
---rejects their own bid at confirmation time.
---
---THE FACE-UP RESTORE IS NOT COSMETIC. D12 moved the concealing flip from
---Confirm time to zone-entry time, so every bid card is face-down from the
---moment it lands. An undo that only calls setPositionSmooth therefore hands
---the player back a card they cannot read — and unlike the leak D12 closed,
---which lasted until Confirm, this one lasts for the rest of the game.
---
---It runs BEFORE the hand-zone lookup on purpose: a missing or unresolvable
---hand zone aborts the MOVE (best-effort), and must not take the orientation
---down with it. The card is out of the bid slot either way, so leaving it
---face-down is never the right end state.
---@param player_key string
---@param card_obj userdata|nil
function Bridge.return_bid_card_to_hand(player_key, card_obj)
    Bridge._bid_card_objects[player_key] = nil
    if not card_obj then
        return
    end
    -- S193 (online fix 2.1): home again, so no longer hidden from the
    -- opponent. Before the hand-zone lookup, for the face-up restore's reason.
    -- S193 review R-H1: hidden for the flight (it is turned face up below),
    -- lifted once it has landed in the hand (Bridge._reveal_on_hand_arrival).
    if Bridge._reveal_on_hand_arrival then
        pcall(Bridge._reveal_on_hand_arrival, player_key, card_obj)
    end
    pcall(function()
        local r = card_obj.getRotation and card_obj.getRotation() or nil
        local y = (r and (r.y or r[2])) or 0
        card_obj.setRotation({ x = 0, y = y, z = 0 })
    end)
    local hz_guid = Bridge._hand_zone_guids[player_key]
    local hz = hz_guid and getObjectFromGUID(hz_guid)
    if not hz then
        return
    end
    local ok_pos, hand_pos = pcall(function()
        return hz.getPosition()
    end)
    if not ok_pos or not hand_pos then
        return
    end
    pcall(function()
        card_obj.setPositionSmooth(hand_pos)
    end)
end

-- =========================================================
-- Blind bid (S25 Stage C: D12)
-- =========================================================
--
-- game_rules.md:102 and :117 -- "place one card face-down. Reveal
-- simultaneously". The REVEAL half already worked: both cards are turned
-- face-up only after player 2's decision callback runs. These two functions
-- close the two physical leaks on either side of it.
--
-- WHY ROTATION AND NOT setInvisibleTo / setHiddenFrom. Those APIs key on a
-- SEAT COLOUR. Bridge.switch_seat_for_player relocates the single human
-- between Red and Blue between prompts, so a per-colour hide applied when the
-- card lands names a seat that the very next hand-off reassigns -- it would
-- hide the card from the WRONG person, and (worse) leave it readable by the
-- one it was meant to hide it from. A face-down card is hidden from everyone,
-- in every seating arrangement, and needs nothing cleared afterwards.

---Flip a bid card face-down as soon as it lands in the shared bid zone.
---
---The bid zone is ONE trigger covering the whole battlefield (see
---BID_ZONE_POSITION / spawn_bid_zones: both `_bid_zone_guids` entries point at
---the same spawned GUID), so a card dropped face-up is in plain sight of the
---opponent for as long as the bidder takes to press Confirm. The confirm-time
---flip in UI_Decision.resolve_bid_confirm stays as a backstop -- it is
---idempotent, and it is the one flip that cannot lose the race below.
---
---TTS's drop-snap reverts any setRotation issued while `held_by_color` is
---still set (which is exactly why the confirm-time flip was written to run
---after the card settles). So when the card is still in the dragger's grip
---this schedules ONE more flip for the moment they let go, via Wait.condition.
---
---NO TIMEOUT ARGUMENT, deliberately. `Wait.condition`'s 4th argument is
---timeoutFunc, and TTS calls it INSTEAD OF toRunFunc when the window expires —
---so by the time it runs the card is BY DEFINITION still held. This used to
---pass `10, flip`, which meant: at t=10 flip a held card (the drop-snap
---reverts it at release), and consume the registration so nothing is left to
---redo it. That is the original leak, restored in full. Ten seconds is not a
---generous window either: the bid zone is a 15x4x15 trigger centred at y=1.5,
---so a card held a couple of units above the table is already inside it and
---`onObjectEnterZone` fires at t=0, while the player is still hovering and
---comparing echo costs.
---
---Without a timeout the registration simply waits on its predicate, the same
---shape `combat.lua`'s die-settle wait uses. It cannot leak: a destroyed or
---stale card makes `card_obj.held_by_color` throw inside the pcall, `h` stays
---nil, the predicate reads that as released, and the wait retires on its next
---poll with a no-op flip.
---
---The scheduled flip is scoped to the card still OCCUPYING a bid slot. Zone
---entry fires while the card is held, so dragging a card across the
---battlefield arms this even when the player never meant to bid; if they pull
---it back and let go by their hand, an unscoped flip turns it face-down there.
---`Bridge.return_bid_card_to_hand` nils the slot, which is what makes the
---cancel path observable from here.
---@param card_obj userdata|nil TTS card object that just entered the bid zone
---@return boolean issued true when a face-down rotation was issued
function Bridge.conceal_bid_card(card_obj)
    if not card_obj then
        return false
    end
    local function flip()
        pcall(function()
            local r = card_obj.getRotation and card_obj.getRotation() or nil
            local y = (r and (r.y or r[2])) or 0
            card_obj.setRotation({ x = 0, y = y, z = 180 })
        end)
    end
    flip()
    local held = nil
    pcall(function()
        held = card_obj.held_by_color
    end)
    if held and held ~= "" and Wait and Wait.condition then
        -- S46 F8: the poller reads the HANDLE every frame until release. Gate
        -- every read on `isDestroyed()` (see Bridge._lock_after_frames for the
        -- measurements): a card the new-game teardown destroys ends the poll
        -- (`true`) and the body then finds it gone and does nothing.
        local function gone()
            return Bridge._handle_is_destroyed(card_obj)
        end
        pcall(function()
            Wait.condition(function()
                if gone() or not Bridge._is_stored_bid_card(card_obj) then
                    return
                end
                -- S277: let go over a hand, the card was taken back (main.lua's
                -- onObjectDrop cancels the confirm). This poll and that event
                -- race, so the flip itself must not turn a hand card face-down:
                -- its owner could not read it for the rest of the game.
                if Bridge._card_in_a_hand(card_obj) then
                    return
                end
                flip()
            end, function()
                if gone() then
                    return true
                end
                local h = nil
                pcall(function()
                    h = card_obj.held_by_color
                end)
                return h == nil or h == ""
            end)
        end)
    end
    return true
end

---Run `fn` once nobody holds `card_obj`: now when it is already released,
---else on release (S50 round 2, P2a).
---
---onObjectEnterZone fires while a card can still be in the dragger's grip, and
---TTS's drop-snap reverts a transform issued on a HELD card -- which is why the
---bid branch never moves a card directly (see Bridge.conceal_bid_card). A card
---the bid branch REFUSES must still go home, so the move waits for the
---release, exactly like conceal_bid_card's deferred flip: no timeout (the
---timeout func would run INSTEAD of fn, on a card still held) and every read
---gated on isDestroyed, so a card destroyed mid-drag retires the wait with a
---no-op. `fn` is the caller's own guarded move; it is never called with a
---destroyed handle.
---@param card_obj userdata|nil
---@param fn function
function Bridge.after_bid_card_released(card_obj, fn)
    if not card_obj then
        return
    end
    local function gone()
        return Bridge._handle_is_destroyed(card_obj)
    end
    local function released()
        if gone() then
            return true
        end
        local h = nil
        pcall(function()
            h = card_obj.held_by_color
        end)
        return h == nil or h == ""
    end
    if released() then
        if not gone() then
            fn()
        end
        return
    end
    if Wait and Wait.condition then
        pcall(function()
            Wait.condition(function()
                if not gone() then
                    fn()
                end
            end, released)
        end)
    end
end

---Turn every stored bid card face-up IN PLACE -- the simultaneous reveal.
---
---NON-DESTRUCTIVE on purpose, in two separate ways:
---  * it reads `Bridge._bid_card_objects` directly rather than through
---    Bridge.get_bid_card, which CLEARS the slot as it reads it. The banish
---    that follows needs those same objects; consuming them here would strand
---    both physical cards on the battlefield for the rest of the game.
---  * it does not move anything. Bridge.banish_bid_card flips face-up and
---    setPositionSmooth's to the banish pile in consecutive statements, so
---    before this existed the reveal and the fly-away were the same frame and
---    nobody ever saw the comparison they had just bid blind on.
---
---S98 round 5 (owner: "it immediately snaps them to front facing, instead of
---playing the card flip animation"): each card is TURNED over
---(Bridge._flip_bid_card_up), not written face-up in one step.
---@return integer revealed How many cards were turned face-up
function Bridge.reveal_bid_cards()
    local revealed = 0
    for _, pk in ipairs({ "player1", "player2" }) do
        local obj = Bridge._bid_card_objects[pk]
        if obj then
            -- S193 (online fix 2.1): the bid is revealed to both seats now.
            if Bridge.reveal_card then
                pcall(Bridge.reveal_card, obj)
            end
            local ok = pcall(function()
                local r = obj.getRotation and obj.getRotation() or nil
                local y = (r and (r.y or r[2])) or 0
                local z = (r and (r.z or r[3])) or 0
                if not Bridge._flip_bid_card_up(pk, obj, y, z) then
                    obj.setRotation({ x = 0, y = y, z = 0 })
                end
            end)
            if ok then
                revealed = revealed + 1
            end
        end
    end
    return revealed
end

--- S98 round 5: the reveal's flip. BID_REVEAL_FLIP_S of real time (well inside
--- Bidding.REVEAL_PAUSE_SECONDS, so the card lies face-up and still for most of
--- the pause); the card's centre rises BID_REVEAL_FLIP_LIFT at the half-way
--- point -- a card is 2.2" wide, so edge-on it needs 1.1" of air.
Bridge.BID_REVEAL_FLIP_S = 0.6
Bridge.BID_REVEAL_FLIP_LIFT = 1.3

---Turn a stored bid card face-up where it lies: a rotation and a height
---written every frame (the motion clock times it, as every S98 motion), the
---card locked for the turn so physics does not fight the writes, then set
---back exactly where it lay with its lock as it was. Stops without another
---write when the card is destroyed or has left its bid slot (a cancel, the
---banish); a throw inside a tick writes the card face-up.
---@param player_key string
---@param obj userdata
---@param yaw number the card's yaw, kept
---@param z0 number its roll now (180 = face-down)
---@return boolean started false -> the caller writes the rotation itself
function Bridge._flip_bid_card_up(player_key, obj, yaw, z0)
    local turn = ((z0 % 360) + 360) % 360
    if turn > 180 then
        turn = turn - 360 -- the short way round
    end
    if math.abs(turn) < 1 or not (Wait and Wait.time) then
        return false
    end
    local okp, p = pcall(function()
        return obj.getPosition()
    end)
    local px, py, pz = nil, nil, nil
    if okp and p then
        px, py, pz = p.x or p[1], p.y or p[2], p.z or p[3]
    end
    if type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" then
        return false
    end
    local was_locked = false
    pcall(function()
        was_locked = obj.getLock and obj.getLock() and true or false
        obj.setLock(true)
    end)
    local duration = Bridge._glide_positive(Bridge.BID_REVEAL_FLIP_S, 0.6)
    local lift = Bridge._glide_positive(Bridge.BID_REVEAL_FLIP_LIFT, 1.3)
    local tick_s = Bridge._glide_positive(Bridge.PATH_GLIDE_TICK_S, 0.03)
    local max_ticks = Bridge._glide_max_ticks(duration, tick_s)
    local t0 = Bridge._clock_now()
    local function finish()
        obj.setRotation({ x = 0, y = yaw, z = 0 })
        obj.setPosition({ x = px, y = py, z = pz })
        if not was_locked then
            obj.setLock(false)
        end
    end
    local function tick(k)
        local gone = true
        pcall(function()
            gone = obj.isDestroyed and obj.isDestroyed() and true or false
        end)
        if gone or Bridge._bid_card_objects[player_key] ~= obj then
            return
        end
        local u = Bridge._motion_elapsed(t0, k * tick_s) / duration
        if u >= 1 - 1e-9 or k >= max_ticks then
            pcall(finish)
            return
        end
        local v = u * u * (3 - 2 * u)
        local ok = pcall(function()
            obj.setRotation({ x = 0, y = yaw, z = turn * (1 - v) })
            obj.setPosition({ x = px, y = py + lift * math.sin(math.pi * v), z = pz })
        end)
        if not ok then
            pcall(finish)
            return
        end
        Bridge._motion_next(function()
            tick(k + 1)
        end, tick_s, t0)
    end
    tick(1)
    return true
end

-- =========================================================
-- Hot-seat
-- =========================================================

---Is a human actually sitting at `color`? Indexes Player and reads
---`.seated` inside the caller's pcall.
---
---`Player` is USERDATA in the TTS VM, not a table: `type(Player) == "table"`
---style gates always evaluate false in TTS and have silently disabled whole
---functions in this codebase before. So this only ever INDEXES it, never
---type-checks it, and every access is made under the caller's pcall -- a
---stale/destroyed seat reference throws a CLR NRE that no type check would
---have predicted anyway.
---@param color string|nil TTS seat colour
---@return boolean
local function _seat_occupied(color)
    if not color then
        return false
    end
    local seat = Player[color]
    return (seat and seat.seated) == true
end

---Detect whether the table is in hot-seat play, from the LIVE seat map.
---Hot seat is FALSE only when a human is seated at BOTH player colours (a
---genuine two-human game, where the per-seat prompt layer in lua/ui.lua
---must engage); it is TRUE for one human, zero humans, an unconfigured
---player colour, or any failure to read the seat map at all.
---
---The asymmetry is deliberate and is the whole safety argument: a wrong
---`true` only means both players can see each other's prompts (the
---behaviour that shipped for the entire life of the project), while a
---wrong `false` hides a prompt behind a colour nobody is sitting at, which
---is a silent game freeze. So every uncertain answer resolves to true.
---
---S193 R-S1 (sticky online): while the table is LOCKED online
---(Bridge.online_locked: a game in progress that has had two seated humans,
---and no bot seat), this keeps answering false whoever is seated. The
---asymmetry above is about a table that never was online; once it has been,
---a wrong `true` is the worse error -- switch_seat_for_player would move the
---remaining human into the empty seat (and its hand), and every per-seat gate
---would open. A prompt owned by the empty seat waits for it instead
---(Bridge.seat_ok, Bridge.seat_absent). Both colours must still be configured:
---an owner with no colour can never be gated to a seat.
---@return boolean hot_seat true = hot seat / solo / unknown, false = two seated humans (or locked online)
function Bridge.detect_hot_seat()
    if Bridge.online_locked() and Bridge._both_colours_configured() then
        return false
    end
    local ok, both_seated = pcall(function()
        for _, pk in ipairs({ "player1", "player2" }) do
            local pdata = State.players and State.players[pk]
            if not _seat_occupied(pdata and pdata.color) then
                return false
            end
        end
        return true
    end)
    if not ok then
        return true
    end
    return not both_seated
end

---Recompute State.hot_seat from the live seat map and store it.
---
---Must be re-run on EVERY load path, not just once at game start:
---State.init() re-forces hot_seat = true on every onLoad (correctly -- it
---is the pre-detection default), so a mid-game Global-script re-push in a
---real two-human game would otherwise drop that game back into hot-seat
---mode, silently disarming every per-seat gate in lua/ui.lua. Call sites:
---main.lua onLoad (after State.init + State.deserialize) and
---Setup.commit_start_game.
---
---Announces only on a CHANGE: the mode decides whether one player can click
---the other's prompts, so a flip is worth a table-visible line, but a
---no-change recompute (the solo case, every single load) must stay silent.
---
---Swallows its own failures end to end, which is what lets both callers invoke
---it bare on a load path (main.lua onLoad, setup.lua:839 -- the latter says so
---in as many words). detect_hot_seat pcalls its own seat reads and set_hot_seat
---is a pure setter, so the announce was the ONLY unguarded surface left: a
---missing printToAll would have thrown out of a function documented not to.
---@return boolean hot_seat The value now stored on State
function Bridge.refresh_hot_seat()
    local previous = State.hot_seat
    local hot_seat = State.set_hot_seat(Bridge.detect_hot_seat())
    -- S193 R-S1: two seated humans in a game in progress lock the table online
    -- for the rest of that game (State.online_locked; cleared by State.init,
    -- i.e. a new game, Play Again and the manual hand-over). Not before the
    -- game has started: the seeker menu is no game yet, and nothing there is
    -- hidden or owned.
    if hot_seat == false and Bridge._game_in_progress() then
        State.online_locked = true
    end
    -- S193 R-H4. With the lock, the only fall back to hot seat in a game is a
    -- bot taking the empty seat (the lock gives way to a bot seat), and then
    -- nothing needs revealing: every hide is "from all but the owner", the
    -- bot's cards stay out of the human's sight and the human's are theirs.
    -- A fall back with NO bot seat (an unlocked table) suspends the hides --
    -- switch_seat_for_player may move the single human into either colour --
    -- and keeps them tracked; going online again re-applies them.
    if hot_seat and not Bridge.any_bot_seat() and Bridge.suspend_hidden_cards then
        Bridge.suspend_hidden_cards()
    elseif hot_seat == false and previous ~= false and Bridge.rehide_tracked_cards then
        Bridge.rehide_tracked_cards()
    end
    if previous ~= hot_seat and printToAll then
        if hot_seat then
            printToAll("[Engine] Hot-seat mode ON (one seat in use): prompts are visible to everyone.", { 0.7, 1, 0.7 })
        else
            printToAll("[Engine] Two seated players detected: prompts are now per-seat.", { 0.7, 1, 0.7 })
        end
    end
    return hot_seat
end

---Tell ONE seat something the other seat must not read.
---
---🔴 WHY THIS IS NOT A BARE `broadcastToColor`, MEASURED LIVE IN S32. TTS's
---`broadcastToColor` THROWS -- "Player Blue does not exist" -- whenever nobody is
---seated at the colour it is handed. In HOT SEAT, this mod's normal mode, that
---is the common case rather than an edge one: `Bridge.switch_seat_for_player`
---(below) moves the single human between Red and Blue, so whichever seat is not
---currently acting is unoccupied.
---
---What that cost: S32's suppressed-reaction notice fires from inside
---`SpellsSwift.check_timing_window`, which `Combat.process_defeat` calls from
---`_finalize_defeat` -- OUTSIDE the continuation drain's pcall. The throw
---unwound the whole defeat. Driven live: the victim sat on the board at 0 HP
---with `_defeating = true`, its card never reached the discard, no mastery was
---awarded, and nothing was pending. A hard freeze, produced by a courtesy line.
---
---THREE OUTCOMES, and the middle one is the reason this is a helper rather than
---a pcall at the call site:
--- * a human IS seated at that colour -> whisper to them, privately;
--- * nobody is, and we are in HOT SEAT -> fall back to the PUBLIC chat. There is
---   one human playing both seats, so there is no hidden information between
---   them, and staying silent would make every such message invisible in the
---   mode the game is normally played in. Same reasoning `_paint_seat_cue`
---   (ui.lua) already uses when it announces an empty seat to the table;
--- * nobody is, and we are ONLINE -> say nothing at all. There is genuinely
---   nobody to tell, and the message is by construction something the OPPONENT
---   must not read.
---
---Swallows its own failures end to end, like `Bridge.refresh_hot_seat` above and
---for the same reason: no caller should have to defend against a chat line.
---@param player_key string|nil "player1" or "player2"
---@param message string
---@param tint? table Message colour, e.g. { r = 1, g = 0.7, b = 0.4 }
---@return boolean delivered false when nobody could be told
function Bridge.whisper(player_key, message, tint)
    local pdata = player_key and State.players and State.players[player_key]
    local color = pdata and pdata.color
    if not color or type(message) ~= "string" then
        return false
    end
    local seat = Player and Player[color]
    if seat and seat.seated and broadcastToColor then
        local ok = pcall(broadcastToColor, message, color, tint)
        if ok then
            return true
        end
        -- It threw anyway (a stale Player wrapper, a colour TTS disagrees about).
        -- Fall through rather than reporting success we did not get.
    end
    if State.hot_seat ~= false and printToAll then
        local ok = pcall(printToAll, message, tint)
        return ok and true or false
    end
    return false
end

-- =========================================================
-- S193 online helpers (stage S1D)
-- =========================================================
--
-- Online = State.hot_seat == false. Every helper below leaves hot seat, bot
-- games and nil-colour (scripted) calls as they were, and falls open for an
-- owner with no colour or an unseated colour (a bot seat, a disconnect): a
-- wrong refusal there is a game nobody can move.

---Resolve a player_key OR a colour to a seat colour. A configured player_key
---maps through State.players[pk].color (the one forward mapping, as in
---Bridge.switch_seat_for_player); any other string is taken as a colour.
---@param color_or_pk string|nil
---@return string|nil color
function Bridge._seat_color_of(color_or_pk)
    if type(color_or_pk) ~= "string" or color_or_pk == "" then
        return nil
    end
    local pdata = State.players and State.players[color_or_pk]
    if type(pdata) == "table" then
        return pdata.color
    end
    return color_or_pk
end

---Is a human seated at `color`? Never throws; any failure reads false.
---@param color string|nil
---@return boolean
function Bridge._color_seated(color)
    if not color then
        return false
    end
    local ok, seated = pcall(function()
        local p = Player and Player[color]
        return (p and p.seated) == true
    end)
    return ok and seated == true
end

---S193: THE shared seat predicate -- may the seat `player_color` act on
---something owned by `owner` (a prompt, a drop, a die, a door)?
---
---Contract, in order:
---  1. hot seat (State.hot_seat ~= false, so nil reads as hot seat) -> true;
---  2. `player_color` nil (the bot, the S68 drivers, an agent exec) -> true;
---  3. `owner` resolves to no colour (nil, or a player_key with no colour) -> true;
---  4. nobody is seated at the owner's colour (a bot seat, a disconnect), or
---     the seat map cannot be read -> true (the fall-open rule) -- EXCEPT
---  4a. (S193 R-S1) the owner's seat is ABSENT in a locked online game
---     (Bridge.seat_absent: no bot seat, the colour configured and read as
---     empty) -> false plus the owner's colour: the thing waits for that
---     human to come back rather than opening to the other seat. A bot seat
---     lifts the lock (Bridge.online_locked), so a bot / agent seat and an
---     unlocked table keep arm 4;
---  5. otherwise true only when `player_color` IS the owner's colour; a refusal
---     returns false plus the owner's colour, for the refusal line.
---
---The BOT arm is NOT here. ui.lua's `_prompt_owner_ok` and main.lua's
---`_drop_owner_ok` both refuse a coloured click on a bot seat's prompt FIRST,
---hot seat included, and they disagree on how (the HUD notes it with an amber
---line; the drop door prints nothing and returns a third value). A caller keeps
---its own bot arm in front of this call.
---
---How the callers differ (R-D3, re-measured 2026-12-05 review):
---  * `_drop_owner_ok` (main.lua) DELEGATES here after its bot arm, so it now
---    lets a nil colour through like arm 2 (a scripted drop);
---  * `_prompt_owner_ok` (ui.lua) still REFUSES a nil colour online while the
---    owner is seated -- the one deliberate difference: a HUD click that
---    cannot say who made it must not answer a seated player's prompt. It
---    reads the PAINTED owner (_current_prompt_owner) and passes it here;
---    for an unseated owner it decides without calling this (see its own
---    comment), so arm 4a reaches the HUD through Bridge.seat_absent.
---This one pcalls the seat read (a throw falls open).
---@param player_color string|nil the colour that acted (nil = scripted)
---@param owner_pk_or_color string|nil "player1"/"player2" or a seat colour
---@return boolean ok
---@return string|nil owner_color the owner's colour, only when refused
function Bridge.seat_ok(player_color, owner_pk_or_color)
    if State.hot_seat ~= false then
        return true
    end
    if player_color == nil then
        return true
    end
    local color = Bridge._seat_color_of(owner_pk_or_color)
    if not color then
        return true
    end
    if not Bridge._color_seated(color) then
        if Bridge.seat_absent(owner_pk_or_color) then
            return false, color
        end
        return true
    end
    if player_color == color then
        return true
    end
    return false, color
end

---S193: tell ONE seat something (a refusal, a private notice).
---
---  * hot seat (State.hot_seat ~= false) -> printToAll, whoever it is for: one
---    human plays both seats, and this is what the call sites print today;
---  * a nil target -> printToAll in both modes (unchanged behaviour for a line
---    with no addressee);
---  * online, a seated colour -> printToColor to that colour only;
---  * online, an unseated colour (or a player_key with no colour) -> dropped:
---    there is nobody to tell and the opponent must not read it.
---Accepts a colour or a player_key. Never throws (see Bridge.whisper for why a
---chat line must never unwind a game flow); a throwing printToColor reports
---false and does NOT fall back to the public channel online.
---@param color_or_pk string|nil a seat colour, "player1"/"player2", or nil
---@param msg string
---@param rgb? table message colour, e.g. { 1, 0.7, 0.3 } or { r =, g =, b = }
---@return boolean delivered
function Bridge.tell(color_or_pk, msg, rgb)
    if type(msg) ~= "string" then
        return false
    end
    if State.hot_seat ~= false or color_or_pk == nil then
        if not printToAll then
            return false
        end
        local ok = pcall(printToAll, msg, rgb)
        return ok and true or false
    end
    local color = Bridge._seat_color_of(color_or_pk)
    if not color or not Bridge._color_seated(color) or not printToColor then
        return false
    end
    local ok = pcall(printToColor, msg, color, rgb)
    return ok and true or false
end

---S193 R-S1: is the table LOCKED online right now? True when State.online_locked
---is set (Bridge.refresh_hot_seat sets it once a game in progress has had two
---seated humans) and NO seat is a bot. A bot seat (the owner handed the empty
---seat to the bot, or an agent seat) lifts the lock without clearing it: the
---table is then a one-human bot game and behaves exactly as one today. Never
---throws.
---@return boolean
function Bridge.online_locked()
    if not (State and State.online_locked == true) then
        return false
    end
    local ok, bot = pcall(Bridge.any_bot_seat)
    return not (ok and bot)
end

---Both seats have a configured colour.
---@return boolean
function Bridge._both_colours_configured()
    for _, pk in ipairs({ "player1", "player2" }) do
        local p = State.players and State.players[pk]
        if not (type(p) == "table" and p.color) then
            return false
        end
    end
    return true
end

---A game is in progress: the seekers are confirmed (State.setup_started) or the
---phase machine is past setup -- the same test main.lua's onLoad uses.
---@return boolean
function Bridge._game_in_progress()
    return State.setup_started == true or (State.current_phase ~= nil and State.current_phase ~= "setup")
end

---S193 R-S1: is `pk`'s seat EMPTY in a locked online game -- a human who left
---(a disconnect, a colour change), whose prompts, rolls, drops and doors now
---wait for them instead of falling open to the other seat?
---
---Contract (for ui.lua's waiting line, "Waiting for <Color> to return to their
---seat", and every seat gate through Bridge.seat_ok):
---  * true only when ALL hold: the table is online (State.hot_seat == false),
---    it is locked (Bridge.online_locked: no bot seat), `pk` is a seat whose
---    colour is configured and not a bot, and nobody is seated at that colour;
---  * false otherwise -- hot seat, unlocked online, a bot / agent seat, a
---    seated colour, an unknown key, nil. A throwing seat read reads false.
---Accepts a player_key or a seat colour. Never throws.
---@param pk_or_color string|nil "player1"/"player2" or a seat colour
---@return boolean absent
---@return string|nil color the absent seat's colour, only when absent
function Bridge.seat_absent(pk_or_color)
    if State.hot_seat ~= false or not Bridge.online_locked() then
        return false
    end
    local pk = nil
    for _, k in ipairs({ "player1", "player2" }) do
        local p = State.players and State.players[k]
        if k == pk_or_color or (type(p) == "table" and p.color ~= nil and p.color == pk_or_color) then
            pk = k
        end
    end
    -- (A bot / agent seat needs no check here: any bot seat lifts the lock.)
    if not pk then
        return false
    end
    local color = Bridge._seat_color_of(pk)
    if not color then
        return false
    end
    -- Only a READ that says "nobody there" counts as absent; a throwing seat
    -- map is not evidence (Bridge._color_seated would read it as unseated).
    local ok, empty = pcall(function()
        local p = Player[color]
        return p ~= nil and p.seated ~= true
    end)
    if not (ok and empty) then
        return false
    end
    return true, color
end

---The colours a card is hidden from: every TTS colour but the owner's
---(spectators and Black included -- R-H4).
Bridge.ALL_SEAT_COLOURS =
    { "White", "Brown", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Grey", "Black" }

---Every colour except `own`.
---@param own string
---@return string[]
function Bridge._colours_except(own)
    local out = {}
    for _, c in ipairs(Bridge.ALL_SEAT_COLOURS) do
        if c ~= own then
            table.insert(out, c)
        end
    end
    return out
end

---GUIDs of cards the engine hid with setHiddenFrom (S193), so a reveal can
---clear exactly those. Each entry is { owner = <colour>, gen = <n> } (a legacy
---`true` reads as tracked with no owner). `gen` changes on every hide, so a
---delayed reveal (a card arriving in its hand) cannot clear a newer hide.
---
---NOT SAVED (R-H4). After a reload (a Global re-push or a save load) this
---table starts empty, so nothing is tracked. NOT MEASURED: whether TTS keeps a
---setHiddenFrom on an object across a load. If it does not, a card hidden at
---save time (a staged deploy card, a bid card) comes back visible to everyone
---until it is picked up again (main.lua's pickup door hides it anew). If it
---does, the card stays hidden from all but its owner, untracked: online,
---Bridge.reveal_card still clears it when it goes public (it clears whatever
---it is handed online); in hot seat an untracked card is not cleared, and
---Bridge.rehide_tracked_cards / suspend_hidden_cards cannot reach it.
---@type table<string, table|boolean>
Bridge._hidden_card_guids = Bridge._hidden_card_guids or {}

---Bumped on every hide (see _hidden_card_guids' `gen`).
local _hide_gen = 0

---Read a card's GUID, or nil. Never throws.
---@param card_obj any
---@return string|nil
function Bridge._card_guid_of(card_obj)
    local ok, g = pcall(function()
        return card_obj.getGUID()
    end)
    if ok and type(g) == "string" and g ~= "" then
        return g
    end
    return nil
end

---S193: hide a card's face from everyone but its OWNER while it is out of
---its owner's hand (a staged deploy card, a bid card in flight).
---
---R-H4: from EVERY colour except the owner's -- the opponent, spectators
---(Grey, the unused seat colours) and Black alike -- not just the opponent.
---
---ONLINE ONLY. In hot seat this is a no-op returning false: setHiddenFrom keys
---on a colour, and Bridge.switch_seat_for_player moves the single human
---between Red and Blue, so a per-colour hide would hide the card from the
---wrong person (bridge.lua's blind-bid note, "WHY ROTATION AND NOT
---setInvisibleTo / setHiddenFrom"). Online each colour is one person, so it is
---exact. The hide is recorded with its owner; Bridge.reveal_card clears it,
---Bridge.suspend_hidden_cards lifts it on a fall back to hot seat with no bot
---seat, and Bridge.rehide_tracked_cards puts it back when the table goes
---online again.
---@param card_obj userdata|table|nil the TTS card
---@param owner_pk string|nil the card owner's player_key (or colour)
---@return boolean hidden
function Bridge.hide_card_from_opponent(card_obj, owner_pk)
    if State.hot_seat ~= false or not card_obj then
        return false
    end
    local own = Bridge._seat_color_of(owner_pk)
    if not own then
        return false
    end
    local is_seat = false
    for _, pk in ipairs({ "player1", "player2" }) do
        local c = State.players and State.players[pk] and State.players[pk].color
        if c == own then
            is_seat = true
        end
    end
    if not is_seat then
        return false
    end
    local ok = pcall(function()
        card_obj.setHiddenFrom(Bridge._colours_except(own))
    end)
    if not ok then
        return false
    end
    local g = Bridge._card_guid_of(card_obj)
    if g then
        _hide_gen = _hide_gen + 1
        Bridge._hidden_card_guids[g] = { owner = own, gen = _hide_gen }
    end
    return true
end

---S193: show a card to everyone again (deploy confirm, the bid reveal, a pile,
---a unit or attachment on the table). Online it always clears; in hot seat it
---clears only a card the engine hid (tracked), otherwise a no-op returning
---false. Never throws.
---@param card_obj userdata|table|nil
---@return boolean cleared
function Bridge.reveal_card(card_obj)
    if not card_obj then
        return false
    end
    local g = Bridge._card_guid_of(card_obj)
    local tracked = g and Bridge._hidden_card_guids[g]
    if State.hot_seat ~= false and not tracked then
        return false
    end
    local ok = pcall(function()
        card_obj.setHiddenFrom({})
    end)
    if g then
        Bridge._hidden_card_guids[g] = nil
    end
    return ok and true or false
end

---S193 R-H1: a card is on its way back to `player_key`'s hand.
---
---  * a card the engine hid for THAT seat (the tracked owner is the hand's
---    colour) keeps its hide for the flight -- it used to be cleared as the
---    flight started, so it flew face up across the table -- and the hide
---    is lifted once the card has stopped moving (the hand bar shows a hand
---    card to its owner only). A newer hide made meanwhile (the owner picked
---    it up again) is left alone (`gen`);
---  * a card going to ANOTHER seat's hand is revealed now (it is no longer
---    its old owner's secret, and the new owner must be able to read it);
---  * an untracked card: Bridge.reveal_card as before (online it clears).
---Never throws.
---@param player_key string the seat whose hand the card is going to
---@param card_obj userdata|table|nil
function Bridge._reveal_on_hand_arrival(player_key, card_obj)
    if not card_obj then
        return
    end
    local g = Bridge._card_guid_of(card_obj)
    local entry = g and Bridge._hidden_card_guids[g]
    local dest = Bridge._seat_color_of(player_key)
    if type(entry) ~= "table" or entry.owner == nil or entry.owner ~= dest then
        pcall(Bridge.reveal_card, card_obj)
        return
    end
    local gen = entry.gen
    local function still_this_hide()
        local now = Bridge._hidden_card_guids[g]
        return type(now) == "table" and now.gen == gen
    end
    local function lift()
        if still_this_hide() then
            pcall(Bridge.reveal_card, card_obj)
        end
    end
    local function landed()
        if not still_this_hide() then
            return true
        end
        local ok, moving = pcall(function()
            return card_obj.isSmoothMoving()
        end)
        -- A handle that cannot say (destroyed, a stand-in) counts as landed.
        return not (ok and moving == true)
    end
    if not (Wait and Wait.condition and Wait.frames) then
        lift()
        return
    end
    -- One frame first: callers schedule this BEFORE their setPositionSmooth
    -- (so a missing hand zone cannot leave the hide on), and a condition read
    -- in the same frame would see a card that has not started moving yet.
    local ok = pcall(Wait.frames, function()
        if not pcall(Wait.condition, lift, landed, Bridge.HAND_ARRIVAL_TIMEOUT_S, lift) then
            lift()
        end
    end, 1)
    if not ok then
        lift()
    end
end

---Seconds a hand-bound flight may take before its hide is lifted anyway.
Bridge.HAND_ARRIVAL_TIMEOUT_S = 5

---S193 R-H4: lift every tracked hide but KEEP tracking it (a fall back to hot
---seat with no bot seat: switch_seat_for_player may move the single human into
---either colour). Bridge.rehide_tracked_cards puts them back. Never throws.
---@return integer lifted
function Bridge.suspend_hidden_cards()
    local n = 0
    for g in pairs(Bridge._hidden_card_guids) do
        local obj = getObjectFromGUID and getObjectFromGUID(g) or nil
        if obj and pcall(function()
            obj.setHiddenFrom({})
        end) then
            n = n + 1
        end
    end
    return n
end

---S193 R-H4: the table is online again: re-apply every tracked hide (from all
---but its owner). An entry whose card is gone is dropped. Never throws.
---@return integer rehidden
function Bridge.rehide_tracked_cards()
    local n = 0
    for g, entry in pairs(Bridge._hidden_card_guids) do
        local obj = getObjectFromGUID and getObjectFromGUID(g) or nil
        local own = type(entry) == "table" and entry.owner or nil
        if not obj then
            Bridge._hidden_card_guids[g] = nil
        elseif own and pcall(function()
            obj.setHiddenFrom(Bridge._colours_except(own))
        end) then
            n = n + 1
        end
    end
    return n
end

---S193: clear AND FORGET every hide the engine made (a new game, the manual
---hand-over: Bridge.reset_session_caches). Never throws.
---@return integer cleared
function Bridge.reveal_all_hidden_cards()
    local n = 0
    for g in pairs(Bridge._hidden_card_guids) do
        local obj = getObjectFromGUID and getObjectFromGUID(g) or nil
        if obj then
            local ok = pcall(function()
                obj.setHiddenFrom({})
            end)
            if ok then
                n = n + 1
            end
        end
    end
    Bridge._hidden_card_guids = {}
    return n
end

---S193 (6.9): is either seat a bot? For the UI stage, which hides the
---"Blue: Human" bot toggle online when no seat is a bot.
---@return boolean any
---@return string|nil player_key the first bot seat
function Bridge.any_bot_seat()
    for _, pk in ipairs({ "player1", "player2" }) do
        if State.is_bot and State.is_bot(pk) then
            return true, pk
        end
    end
    return false, nil
end

---Move the single human between Red and Blue when a decision hands off to
---a different player. Noop when hot_seat is disabled, when the target color
---already has a seated player (online play), when no human is seated at the
---other player color (bot play / idle), or when the human is already sitting
---at the target color.
---@param player_key string "player1" or "player2"
function Bridge.switch_seat_for_player(player_key)
    if not State.hot_seat then
        return
    end
    -- S193 R-S1: a table locked online never moves a human between seats --
    -- being seated AS a player is what shows you that player's hand. Checked
    -- on its own (not only through State.hot_seat) because the flag can read
    -- true for a moment on a load path before refresh_hot_seat has run.
    if Bridge.online_locked() then
        return
    end
    -- S35 RP-9. A bot's own prompt must not pull the human across: being
    -- seated AS a player is what shows you that player's hand, so the camera
    -- move would leak the bot's hand as a side effect. Guarded here rather
    -- than at the three call sites (main.lua's decision hook, placement) so a
    -- future caller inherits it. State.is_bot carries the reasoning.
    if State.is_bot and State.is_bot(player_key) then
        return
    end
    local target = State.players[player_key] and State.players[player_key].color
    if not target then
        return
    end
    local target_player = Player[target]
    if target_player and target_player.seated then
        return
    end
    -- Prefer: swap from the other player's seat color if occupied.
    for _, pk in ipairs({ "player1", "player2" }) do
        local color = State.players[pk].color
        if color ~= target and Player[color] and Player[color].seated then
            Player[color].changeColor(target)
            printToAll("Hand-off: " .. color .. " -> " .. target, { 0.7, 1, 0.7 })
            return
        end
    end
    -- Fallback: the human is seated at a non-player color (e.g. Grey from a
    -- fresh save-reload). Grab any seated human (Grey, Black, spectator-ish
    -- colors) and seat them at the target.
    local seated_colors = getSeatedPlayers and getSeatedPlayers() or {}
    for _, color in ipairs(seated_colors) do
        if color ~= target and Player[color] and Player[color].seated then
            Player[color].changeColor(target)
            printToAll("Hand-off: " .. color .. " -> " .. target, { 0.7, 1, 0.7 })
            return
        end
    end
end

-- =========================================================
-- Dice discovery
-- =========================================================

-- Per-session cache: resolved battlefield d20 GUID for each player. Cleared
-- by Bridge.reset_die_cache() if the dice ever go missing / regen.
local _die_guid_cache = {}

---S96 F2: GUID -> seat of every die `get_player_die` healed onto the table.
---A PHYSICAL ledger, so `reset_session_caches` deliberately leaves it alone
---(as it does `_pool_taken`; the manual hand-over runs that reset and must
---keep the die in play). A new game's teardown (setup.lua sweep 2,
---`_sweep_tracked_clones`) destroys every die listed and empties it. Not saved:
---after a VM reload a healed die is untracked, the same accepted leak as
---Setup's clones.
Bridge._healed_dice = {}

---Find the d20 assigned to a player. Prefers a battlefield-position
---clone with the player's tint when one exists (the setup flow clones
---dice from source originals into battlefield positions). S96: when no die
---of the tint is on the table, clones the (locked) storage source at |x| ≈ 145
---onto the seat's spot, unlocked; if that clone fails, returns nil, uncached
---(never the locked source). TTS regenerates clone GUIDs per save reload, so
---scanning by tint is required.
---
---Engine callers: `Bot.roll_physical`, and since S99 `Combat.await_player_roll`
---(every physical roll of every seat), so a human seat reaches the heal too.
---(The trailer driver's `ME_roll` is the third caller.)
---@param player_key string "player1" (Red) or "player2" (Blue)
---@return userdata|nil TTS die object, or nil if not found
function Bridge.get_player_die(player_key)
    local cached_guid = _die_guid_cache[player_key]
    if cached_guid then
        local cached = getObjectFromGUID(cached_guid)
        if cached then
            return cached
        end
        _die_guid_cache[player_key] = nil
    end

    local want_red = (player_key == "player1")
    local battlefield, storage = nil, nil
    local healed_on_table = {}
    for _, obj in ipairs(getAllObjects()) do
        if obj.name == "Die_20" then
            local t = obj.getColorTint() or {}
            local r, g, b = t.r or 0, t.g or 0, t.b or 0
            local tint_matches = want_red and (r > 0.5 and g < 0.3 and b < 0.3)
                or (not want_red and (b > 0.5 and r < 0.3))
            if tint_matches then
                local pos = obj.getPosition() or { x = 0 }
                if math.abs(pos.x or 0) < 20 then
                    if Bridge._healed_dice[obj.getGUID()] then
                        table.insert(healed_on_table, obj)
                    else
                        battlefield = battlefield or obj
                    end
                else
                    storage = storage or obj
                end
            end
        end
    end

    -- S96 F2: a healed die still listed in the ledger. A new game's teardown
    -- destroys and forgets every healed die first (setup.lua sweep 2), so this
    -- is the defensive arm for a listed die that is still on the table beside
    -- another die of its tint (for example, a seat's original die that turns up
    -- again mid-game). That other die wins and the stand-in is destroyed; when
    -- the stand-in is the only die of the tint on the table, it IS the table
    -- die and is reused.
    for _, healed in ipairs(healed_on_table) do
        if battlefield then
            local guid = healed.getGUID()
            Bridge._healed_dice[guid] = nil
            if destroyObject then
                pcall(destroyObject, healed)
            end
        else
            battlefield = healed
        end
    end

    local die = battlefield
    if not die and storage then
        -- S96: no die of this seat's tint on the table (the start chain's clone
        -- is gone). The storage SOURCE is locked and never tumbles -- live S95,
        -- both bots rolled their sources, read 20 forever and a tied roll
        -- looped -- so put a fresh unlocked clone at the seat's spot instead.
        local spot = Bridge.DIE_SPOTS[player_key]
        local ok, clone = pcall(function()
            local c = storage.clone({ position = { spot[1], spot[2], spot[3] } })
            c.setLock(false)
            return c
        end)
        if ok and clone then
            die = clone
            Bridge._healed_dice[clone.getGUID()] = player_key
            if printToAll then
                printToAll(
                    "[Engine] "
                        .. (want_red and "Red" or "Blue")
                        .. "'s d20 was missing from the table; a fresh one was placed.",
                    { 0.9, 0.8, 0.4 }
                )
            end
        else
            -- S96 F3: the clone failed. NEVER the locked source (it never
            -- tumbles), and nothing cached, so the next call retries the heal.
            -- The only caller, Bot.roll_physical, falls back to a virtual d20
            -- on nil.
            return nil
        end
    end
    if die then
        _die_guid_cache[player_key] = die.getGUID()
    end
    return die
end

---S96: where a seat's table d20 sits (Setup's VETERAN_EXTRAS clone positions).
Bridge.DIE_SPOTS = {
    player1 = { 5.00, 1.05, -16.5 },
    player2 = { -5.00, 1.05, 16.5 },
}

---Clear the per-session die-GUID cache. Call after reload when objects
---may have been respawned.
function Bridge.reset_die_cache()
    _die_guid_cache = {}
end

-- =========================================================
-- Initiative token (S51 CA-36)
-- =========================================================

---Where the physical Initiative token sits for each holder. Measured live
---2026-10-03 with `getBounds` on the real clones: the token is 2.06 x 2.02;
---the red d20 spans x in [4.47, 5.53]; the red Mastery Tracker x in [7.54,
---14.48] (z in [-17.28, -15.55]); the first reserve standee starts at x =
---15.91. Neither gap on that row fits the token (d20 -> tracker 2.01, tracker ->
---standees 1.43), so it sits INBOARD of the die: x = 2.0 leaves 1.44 clearance
---to the die and keeps it on the same side of the table as that seat's tracker.
---Blue mirrors through the centre. Before the setup bid the token stays on its
---neutral home (-22, 1, 0), where `Setup.start_standard` clones it.
Bridge.INITIATIVE_TOKEN_POSITIONS = {
    player1 = { 2.0, 1.0, -16.5 },
    player2 = { -2.0, 1.0, 16.5 },
}

---The token's save Nickname (the storage source bb6351, a Custom_Token at x =
----155, carries the same name -- hence the |x| filter below).
local INITIATIVE_TOKEN_NAME = "Initiative"

---Anything at or beyond this |x| is off-table storage and is never the token.
local INITIATIVE_TOKEN_OFF_TABLE_X = 100

---Cached GUID of the on-table token found by NAME (the reload case). A field,
---not a file local, so `_tts_mock.snapshot()` isolates it between specs; the
---teardown (`Setup` `_sweep_active_trackers`) clears it.
Bridge._initiative_token_guid = nil

---Find the on-table Initiative token. `Config.GUIDS.initiative_token_active`
---(written by `Setup.start_standard`) first; else the cached name match; else a
---`getAllObjects()` scan for the name at |x| < 100 -- `Config.GUIDS` is not
---saved, so a reloaded VM only has the name. Never returns the x = -155 storage
---source. nil when nothing is found (headless). Never throws.
---@return userdata|nil
function Bridge.find_initiative_token()
    local guids = Config and Config.GUIDS
    local active = guids and guids.initiative_token_active
    if type(active) == "string" and getObjectFromGUID then
        local ok, obj = pcall(getObjectFromGUID, active)
        if ok and obj then
            return obj
        end
    end
    local cached = Bridge._initiative_token_guid
    if cached and getObjectFromGUID then
        local ok, obj = pcall(getObjectFromGUID, cached)
        if ok and obj then
            return obj
        end
        Bridge._initiative_token_guid = nil
    end
    if not getAllObjects then
        return nil
    end
    local ok_all, all = pcall(getAllObjects)
    if not ok_all or type(all) ~= "table" then
        return nil
    end
    for _, obj in ipairs(all) do
        local ok, found = pcall(function()
            if obj.getName() ~= INITIATIVE_TOKEN_NAME then
                return false
            end
            local pos = obj.getPosition() or {}
            local x = pos.x or pos[1]
            return type(x) == "number" and math.abs(x) < INITIATIVE_TOKEN_OFF_TABLE_X
        end)
        if ok and found then
            local ok_g, g = pcall(function()
                return obj.getGUID()
            end)
            if ok_g and type(g) == "string" then
                Bridge._initiative_token_guid = g
            end
            return obj
        end
    end
    return nil
end

---Move the token to `holder`'s spot: unlock, smooth move, relock 60 frames
---later. Silent when the token or the position cannot be resolved.
---@param holder string "player1"|"player2"
local function _move_initiative_token(holder)
    local target = Bridge.INITIATIVE_TOKEN_POSITIONS[holder]
    if not target then
        return
    end
    local tok = Bridge.find_initiative_token()
    if not tok then
        return
    end
    local ok = pcall(function()
        tok.setLock(false)
        tok.setPositionSmooth(target, false, false)
    end)
    if ok then
        Bridge._lock_after_frames(tok, 60)
    end
end

---`on_initiative_changed` listener (registered in `Bridge.register_event_handlers`):
---the physical token follows `payload.new_holder`, then the HUD repaints so the
---`[INIT]` marker follows too. Fired only by `Bidding.set_initiative` -- on a
---change, or forced by the setup bid (old_holder == new_holder: the moment the
---marker first appears, so the repaint is unconditional).
---
---The repaint is here because nothing else does it promptly: after a per-round
---bid the continuation is `Phases.advance()` and the next paint is the first
---staged deploy card; after Seize, `_prompt_activate`'s non-queued branch never
---paints. It is pcall'd because this listener can run inside a resolver/drain
---pcall (the N1 rule in phases.lua) -- a HUD fault must not unwind the bid.
---@param payload table {old_holder, new_holder, reason}
function Bridge._on_initiative_changed(payload)
    if type(payload) ~= "table" then
        return
    end
    _move_initiative_token(payload.new_holder)
    if UI_Engine and UI_Engine.update then
        pcall(UI_Engine.update)
    end
end

---Put the token where `State.initiative` says. For a resumed game whose token
---is not where the holder is. A NO-OP until somebody HOLDS initiative
---(`State.initiative_assigned`, set by `Bidding.set_initiative` and
---serialized): before that `State.initiative` is `State.init`'s "player1"
---seed, not a holder, and the token belongs on its neutral home.
---
---Not `State.deployment_zone` (the S51 Stage 2 proxy, retired by F1/ENG-3):
---the legacy `Setup.choose_deployment_zone` writes zones with no initiative,
---and the setup bid assigns initiative one prompt BEFORE it writes the zone,
---so a reload in that window has a holder and no zones.
---
---One caller: main.lua's onLoad rehydration block -- the mid-game reload this
---function exists for.
function Bridge.sync_initiative_token()
    if not (State and State.initiative_assigned == true) then
        return
    end
    _move_initiative_token(State.initiative)
end

-- =========================================================
-- Deploy helpers
-- =========================================================

-- Counter for unique deployed unit IDs
local _deploy_counter = 0

---Map CARD_DB long stat names to engine-internal abbreviated names.
---@param card table CARD_DB entry with stats subtable
---@return table stats { acc, pow, rng, spd, def, hp }
function Bridge._map_card_stats(card)
    local s = card.stats or {}
    return {
        acc = s.accuracy or 0,
        pow = (s.power_hit or 0) .. "/" .. (s.power_graze or 0),
        rng = s.range or 0,
        -- NO default. A missing speed is meaningful, not absent data: stationary
        -- units (Arcane Sentinel, Primal Totem) print no SPD at all, and the
        -- engine encodes "cannot move" as exactly that nil — Movement.validate_move
        -- (movement.lua:326-329), validate_charge (:493) and validate_shift (:607)
        -- all reject a nil/"-" speed with "null speed stat". Substituting a
        -- default here silently defeats that guard and lets a Sentinel walk.
        -- Every other consumer already gates on type(spd) == "number".
        spd = s.speed,
        def = s.defense or 3,
        hp = s.health or 5,
    }
end

---Compute the effective echo cost of playing/deploying a unit card, applying
---the Undertaker skill discount. Undertaker (Level 2) reduces the cost by 2 if
---the player has at least 2 unit cards in their discard pile.
---@param player_key string
---@param card table CARD_DB entry for the unit being played
---@return integer effective_cost
local function _effective_unit_cost(player_key, card)
    -- S78 F2 (LD-d): a number always -- `Bridge.effective_unit_cost` is public
    -- and handed back CARD_DB's raw "X" for Liastrum Decimation.
    local cost = Config.printed_echo_cost(card)
    if not card or not card.skills then
        return cost
    end
    local has_undertaker = false
    for _, skill in ipairs(card.skills) do
        local name = (type(skill) == "table") and skill.name or skill
        local level = (type(skill) == "table") and (skill.level or 1) or 1
        if name == "Undertaker" and level >= 2 then
            has_undertaker = true
            break
        end
    end
    if not has_undertaker then
        return cost
    end
    local player = State.players[player_key]
    if not player or not player.discard then
        return cost
    end
    local unit_count = 0
    for _, discarded in ipairs(player.discard) do
        local dc = CARD_DB and CARD_DB[discarded]
        if dc and dc.card_type == "unit" then
            unit_count = unit_count + 1
        end
    end
    if unit_count >= 2 then
        return math.max(0, cost - 2)
    end
    return cost
end

---Public accessor for the deploy cost a player will actually pay for a card,
---including the Undertaker discount. Used by the deploy-confirm UI so the panel
---label matches what stage_unit/deploy_unit charge (and the chat-log prompt).
---@param player_key string "player1" or "player2"
---@param card_name string
---@return number
function Bridge.effective_unit_cost(player_key, card_name)
    local card = CARD_DB and CARD_DB[card_name]
    return _effective_unit_cost(player_key, card)
end

---S27-D3: is `card_name` this player's seeker, still available to stage from
---the seeker zone?
---
---THE single seeker-eligibility predicate. `Bridge.stage_unit` validates with
---it and `Bridge.get_deployable_cards` lists with it, so the deploy HUD's
---"N deployable" count and the validator that answers the drop cannot drift.
---Before this existed the lister walked `player.hand` only -- and the seeker
---never enters the hand, it sits at the seeker-zone slot -- so a seeker that
---staged perfectly well was simply absent from the count.
---
---Cost/affordability is deliberately NOT checked here: stage_unit applies the
---echo test to units and seekers alike, further down its own body, and
---duplicating it would recreate exactly the drift this helper exists to stop.
---@param player_key string "player1" or "player2"
---@param card_name string
---@return boolean available
---@return string|nil reason Rejection reason, in stage_unit's own wording
local function _seeker_available(player_key, card_name)
    local player = State.players[player_key]
    if not player or player.seeker_card ~= card_name then
        return false, "card is not this player's seeker"
    end
    for _, u in pairs(State.units) do
        if u.owner == player_key and u.card_name == card_name then
            return false, "seeker already deployed"
        end
    end
    -- S81 F-1: a seeker queued on the staging list but not yet placed is
    -- spoken for too. Without this the lister kept offering it and stage_unit
    -- accepted it again -- live, the bot staged its seeker twice in one round
    -- (two entries, one card_guid, the echo paid twice).
    local ds = State.deploy_state
    local staged = ds and ds.staged and ds.staged[player_key]
    for _, entry in ipairs(staged or {}) do
        if entry.card_name == card_name then
            return false, "seeker already staged"
        end
    end
    return true, nil
end

---S103: the same predicate, public, for the "Play a unit" channels (Answer the
---Call, Dimension Breach): a Seeker "can be played from the Seeker zone like a
---unit from hand" (game_rules §2.1), so their slot-1 picker and resolvers ask
---the deploy door's own question rather than a copy of it.
---@param player_key string
---@param card_name string
---@return boolean available
---@return string|nil reason
function Bridge.seeker_in_zone(player_key, card_name)
    return _seeker_available(player_key, card_name)
end

---Query which cards a player can deploy: affordable unit/seeker cards in hand,
---plus the seeker sitting at the seeker-zone slot (S27-D3 — it is never in the
---hand, so the hand walk alone under-counted the deploy HUD by one).
---Echo costs reflect the Undertaker discount so the deploy UI shows what the
---player will actually pay and does not hide a unit affordable only via it.
---@param player_key string "player1" or "player2"
---@return table[] Array of { card_name, echo_cost }
function Bridge.get_deployable_cards(player_key)
    local player = State.players[player_key]
    if not player then
        return {}
    end
    local result = {}
    local listed = {}
    for _, card_name in ipairs(player.hand) do
        local card = CARD_DB and CARD_DB[card_name]
        if card and (card.card_type == "unit" or card.card_type == "seeker") then
            local cost = _effective_unit_cost(player_key, card)
            if cost <= player.echo then
                table.insert(result, { card_name = card_name, echo_cost = cost })
                listed[card_name] = true
            end
        end
    end

    -- The seeker, from the seeker zone. Appended after the hand so the
    -- existing hand ordering is untouched. `listed` guards the degenerate case
    -- where the seeker card somehow also sits in hand -- one entry either way,
    -- because the HUD renders `#deployable` as the count the player reads.
    local seeker_name = player.seeker_card
    if seeker_name and not listed[seeker_name] and _seeker_available(player_key, seeker_name) then
        local card = CARD_DB and CARD_DB[seeker_name]
        if card and card.card_type == "seeker" then
            local cost = _effective_unit_cost(player_key, card)
            if cost <= player.echo then
                table.insert(result, { card_name = seeker_name, echo_cost = cost })
            end
        end
    end
    return result
end

---S212 (Mad Jonru stage 2): does `card_name` enter play exhausted? Drained
---("This unit is deployed exhausted."), read from the CARD's printed skills
---because no unit exists yet. Every unit constructor ORs it into its
---`exhausted` field (Bridge.place_unit, Bridge.deploy_unit,
---Spells._deploy_unit, skills.lua's summon; spec/s212 DR6 is the census).
---@param card_name string
---@return boolean
function Bridge.deploys_exhausted(card_name)
    local card = CARD_DB and CARD_DB[card_name]
    if type(card) ~= "table" or type(card.skills) ~= "table" then
        return false
    end
    for _, s in ipairs(card.skills) do
        local name = type(s) == "table" and s.name or s
        if name == "Drained" then
            return true
        end
    end
    return false
end

---Stage a single unit during the deploy phase: validate, remove from hand,
---deduct echo, and queue the entry on State.deploy_state.staged[pk]. The
---standee is NOT placed yet — that happens in the placing sub-phase via
---Bridge.place_unit. Seeker cards live at the seeker zone slot rather than
---the hand; they are accepted by name match against State.players[pk]
---.seeker_card and bypass the hand-removal step. A seeker that is already
---deployed (alive in State.units) is rejected to prevent double-deploy.
---@param player_key string
---@param card_name string
---@param card_obj userdata|nil Physical TTS card object
---@param drop_position table|nil Card-drop position (informational)
---@return table { valid = bool, reason = string|nil }
function Bridge.stage_unit(player_key, card_name, card_obj, drop_position)
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return { valid = false, reason = "card not found in database" }
    end
    if card.card_type ~= "unit" and card.card_type ~= "seeker" then
        return { valid = false, reason = "card is not a unit or seeker" }
    end
    local player = State.players[player_key]
    if not player then
        return { valid = false, reason = "invalid player" }
    end
    if not State.deploy_state then
        return { valid = false, reason = "not in deploy phase" }
    end

    local is_seeker = card.card_type == "seeker"
    local hand_idx = nil

    if is_seeker then
        -- Seeker comes from the seeker zone, not the hand. S27-D3: the rule
        -- lives in _seeker_available so Bridge.get_deployable_cards lists
        -- exactly what this accepts.
        local seeker_ok, seeker_reason = _seeker_available(player_key, card_name)
        if not seeker_ok then
            return { valid = false, reason = seeker_reason }
        end
    else
        for i, c in ipairs(player.hand) do
            if c == card_name then
                hand_idx = i
                break
            end
        end
        if not hand_idx then
            return { valid = false, reason = "card not in hand" }
        end
    end

    local cost = _effective_unit_cost(player_key, card)
    if cost > player.echo then
        return { valid = false, reason = "insufficient echo" }
    end

    -- Commit: remove from hand (units only — seekers stay tracked via
    -- player.seeker_card), deduct echo, queue staging entry.
    if hand_idx then
        table.remove(player.hand, hand_idx)
    end
    if Actions and Actions.deduct_echo then
        Actions.deduct_echo(player_key, cost)
    else
        player.echo = player.echo - cost
    end

    local card_guid = nil
    if card_obj then
        local ok_g, g = pcall(function()
            return card_obj.getGUID()
        end)
        if ok_g and type(g) == "string" and g ~= "" then
            card_guid = g
        end
    end

    State.deploy_state.staged[player_key] = State.deploy_state.staged[player_key] or {}
    table.insert(State.deploy_state.staged[player_key], {
        card_name = card_name,
        echo_paid = cost,
        card_guid = card_guid,
        drop_position = drop_position,
    })

    -- Card stays at the drop position. The player can use it as a planning
    -- marker for the standee placement that follows; the deployed-card area
    -- is no longer used for staged-but-unplaced cards.

    Events.fire("on_unit_staged", {
        card_name = card_name,
        owner = player_key,
        echo_paid = cost,
    })

    if printToAll then
        printToAll(player_key .. " stages " .. card_name .. " (echo: " .. cost .. ")", { r = 0.6, g = 1, b = 0.6 })
    end

    return { valid = true }
end

---S103: the inverse of Bridge.stage_unit, for a staged entry that is never
---placed. Staging took the card out of the hand and the echo out of the pool;
---a seat that finished placement with the entry still staged used to lose
---both (the card in no zone, the echo gone, nothing said). Now: the entry
---leaves the staged list, the card goes back where staging took it from -- a
---unit to the hand (State + the physical card through Bridge.move_card_to_hand,
---the engine's one hand door), a Seeker to its Seeker zone
---(Bridge.move_card_to_seeker_zone; `seeker_card` was never touched, so
---removing the entry is what makes it stageable again) -- and `echo_paid` is
---refunded. Removing the entry FIRST is what makes a second call a no-op.
---@param player_key string
---@param idx integer Index into State.deploy_state.staged[player_key]
---@return table|nil entry The unstaged entry, or nil when there was none
function Bridge.unstage_unit(player_key, idx)
    local ds = State.deploy_state
    local list = ds and ds.staged and ds.staged[player_key]
    local entry = list and list[idx]
    local player = State.players[player_key]
    if type(entry) ~= "table" or not player then
        return nil
    end
    table.remove(list, idx)
    local card_name = entry.card_name
    local card = CARD_DB and CARD_DB[card_name]
    local is_seeker = card and card.card_type == "seeker"
    local refund = tonumber(entry.echo_paid) or 0
    if not is_seeker then
        table.insert(player.hand, card_name)
    end
    player.echo = (player.echo or 0) + refund
    local guid = entry.card_guid
    if type(guid) == "string" and guid ~= "" then
        if is_seeker then
            pcall(Bridge.move_card_to_seeker_zone, player_key, guid)
        else
            pcall(Bridge.move_card_to_hand, player_key, guid)
        end
    end
    Events.fire("on_unit_unstaged", { card_name = card_name, owner = player_key, echo_refunded = refund })
    if printToAll then
        printToAll(
            tostring(card_name)
                .. " was not placed: returned to "
                .. (is_seeker and "Seeker zone" or "hand")
                .. ", "
                .. tostring(refund)
                .. " echo refunded",
            { r = 1, g = 0.75, b = 0.2 }
        )
    end
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    return entry
end

---Diagonal-opposite zone pairing, used only to complete the legacy shape below.
---Third copy of the table in bidding.lua:143 / setup.lua:359 -- all three are
---file-locals, no module can see another's, and Config is not ours to extend.
local LEGACY_OPPOSITE_ZONE = { [1] = 4, [2] = 3, [3] = 2, [4] = 1 }

---Look up the player's deployment zone id (1-4). Handles both the table form
---{ player1 = N, player2 = M } and the legacy single-integer form.
---@param player_key string
---@return integer|nil
function Bridge._zone_id_for(player_key)
    local dz = State.deployment_zone
    if type(dz) == "table" then
        return dz[player_key]
    elseif type(dz) == "number" then
        -- Legacy single-zone setup: one bare integer, written by the pre-S25
        -- Setup.choose_deployment_zone and reachable today only from a save
        -- deserialized out of such a build (state.lua:1056). It records no
        -- OWNER -- State.deployment_player is not in State.serialize's list --
        -- so player1 is taken as the recorder and player2 gets the diagonal
        -- opposite, the pairing every live writer uses.
        --
        -- Returning `dz` for ANY player_key (what this did) painted a red arc
        -- and a blue arc on the SAME corner and let Bridge.validate_placement
        -- deploy both armies into it. Returning nil for the non-recorder would
        -- be the honest alternative but is strictly worse in play: with no zone
        -- at all that player's every deploy drop is rejected and the game is
        -- stuck, whereas an opposite corner is at minimum a legal, playable
        -- board.
        if player_key == "player1" then
            return dz
        end
        return LEGACY_OPPOSITE_ZONE[dz] or ((dz == 1) and 2 or 1)
    end
    return nil
end

---Pure position-validation helper for deployment placement. Mirrors the
---logic in Bridge.place_unit but does not mutate state, so the place-confirm
---dialog can reject a bad position before consuming the staged entry.
---Round 1: must be inside the player's deployment-zone arc.
---Round 2+: deployment-zone arc OR reinforcement (within 1" of an
---unengaged owned ally from a previous round).
---@param player_key string
---@param position table {x, y, z}
---@return boolean valid
---@return string|nil reason
--- Per-GUID cache of standee base radius (inches). Filled lazily on first
--- query via Bridge.get_base_radius; bases don't change at runtime so we
--- never invalidate. Cleared entries (object destroyed) get re-queried on
--- demand, harmless overhead.
Bridge._base_radius_cache = {}

--- Fallback base radius when getBoundsNormalized fails (object missing,
--- TTS API call errors, etc). Same value as the prior fixed constant.
local FALLBACK_BASE_RADIUS_INCHES = 0.75

---Read a standee's base radius in game inches. Uses TTS getBoundsNormalized
---(world-space, ignores rotation) and returns half the max horizontal extent.
---Cached per GUID since base size never changes during play.
---@param guid string
---@return number radius in inches
function Bridge.get_base_radius(guid)
    if not guid or guid == "" then
        return FALLBACK_BASE_RADIUS_INCHES
    end
    local cached = Bridge._base_radius_cache[guid]
    if cached then
        return cached
    end
    local obj = getObjectFromGUID(guid)
    if not obj then
        return FALLBACK_BASE_RADIUS_INCHES
    end
    local size_x, size_z = nil, nil
    pcall(function()
        local b = obj.getBoundsNormalized()
        if b and b.size then
            size_x = b.size.x or b.size[1]
            size_z = b.size.z or b.size[3]
        end
    end)
    if not size_x or not size_z then
        return FALLBACK_BASE_RADIUS_INCHES
    end
    local radius = math.max(size_x, size_z) / 2
    if Movement and Movement.to_inches then
        radius = Movement.to_inches(radius)
    end
    Bridge._base_radius_cache[guid] = radius
    return radius
end

---The deploy door's reinforcement check: read the placed standee's base
---radius (TTS getBoundsNormalized via Bridge.get_base_radius) and ask
---Movement.validate_reinforcement -- rim-to-rim, the anchor radii read the
---same way. Tabletop convention reads "within 1\"" as base-edge to base-edge;
---without accounting for base size a player would have to put model CENTERS
---within 1" — impossible with full-size standees.
---
---S58 (audit CA-21): this used to be a second, private copy of the rule
---while the public Movement predicate measured centres and had no caller.
---One rule now; this is the adapter that knows about standee objects.
---@param position table
---@param owner string
---@param standee_obj userdata|nil The standee being placed (for its base radius)
---@return boolean valid
---@return string|nil reason
local function _validate_reinforcement_rim(position, owner, standee_obj, radius_override)
    local placed_radius = FALLBACK_BASE_RADIUS_INCHES
    if radius_override then
        placed_radius = radius_override
    elseif standee_obj then
        local guid = nil
        pcall(function()
            guid = standee_obj.getGUID()
        end)
        if guid and guid ~= "" then
            placed_radius = Bridge.get_base_radius(guid)
        end
    end
    local result = Movement.validate_reinforcement(position, owner, placed_radius)
    if result and result.valid then
        return true, nil
    end
    return false, (result and result.reason) or "no valid reinforcement anchor nearby"
end

---Read the placed standee's base radius (inches), or fall back to the
---constant when no standee is provided.
---@param standee_obj userdata|nil
---@return number radius_inches
local function _placed_standee_radius(standee_obj)
    if not standee_obj then
        return FALLBACK_BASE_RADIUS_INCHES
    end
    local guid = nil
    pcall(function()
        guid = standee_obj.getGUID()
    end)
    if not guid or guid == "" then
        return FALLBACK_BASE_RADIUS_INCHES
    end
    return Bridge.get_base_radius(guid)
end

--- Same function on the module table.
---
--- 🔴 ITS ORIGINAL REASON IS GONE -- S30 fix round F3. This alias was added so
--- `Bridge._render_overlays` (defined ~1200 lines ABOVE, where the file-local
--- is out of scope) could erode the Ambush ring by the exact radius the
--- validator tests with: one function, two names, no second copy of the
--- fallback rule. B5 then rerouted that caller to
--- `Bridge._ambush_deploy_radius`, so the alias has had ZERO callers since
--- (grepped over lua/, spec/ and scripts/ on 2026-08-16: this definition and
--- comments only).
---
--- What it is NOW: the validator's radius under a public name. The five live
--- callers of the file-local are all validators (`ambush_deploy_ok`,
--- `clamp_to_deployment_zone`, `validate_placement` and friends), and a spec
--- cannot reach a file-local, so this is the only handle a test has on "the
--- radius `Terrain.concealing_deploy_ok` will actually be given".
---
--- 🔴 AND THE INVARIANT IT USED TO DEFEND IS NOW MAINTAINED BY HAND. The
--- affordance no longer shares this code path. `_ambush_deploy_radius` has its
--- OWN rule -- measure the largest staged Ambush model, and return nil rather
--- than guess -- and nothing makes the two agree automatically. If you change
--- what radius the validator uses, change that function to match, or the ring
--- starts lying again in exactly the way B5 removed.
Bridge._placed_standee_radius = _placed_standee_radius

---Base radius (inches) the Ambush deploy affordance must erode by, or `nil`
---when no matching standee could be MEASURED.
---
---🔴 nil IS A CONTRACT, NOT AN OVERSIGHT -- S30 fix round F2. Every exit that
---cannot measure a real model returns nil and `Bridge._render_overlays` then
---draws no Concealing rings at all. It used to return
---FALLBACK_BASE_RADIUS_INCHES (0.75") on all six of those exits, which put the
---pre-S30 over-promise straight back: the ring is `offset_polygon(poly, -r)`
---and geometry.lua defines a NEGATIVE delta as inward, so a SMALLER r leaves a
---LARGER polygon -- more promised ground, against a validator measuring the
---real ~1.15" base. Nothing was printed to say a fallback had been taken.
---
---The six exits are all reachable while `Bridge._staged_has_ambush` is still
---true, because that sibling tests the staged CARD name and this one has to
---find the MODEL: a Nickname outside STANDEE_NAME_ALIASES, a standee still
---inside a container, `getAllObjects` absent or faulting, or a stale-userdata
---throw swallowed by the pcall arms below.
---
---Callers must therefore treat nil as "draw nothing / do not erode", never as
---"use the default". Nothing may quietly substitute 0.75" for it: that
---substitution IS the bug.
---
---🔴 S30 B5. The affordance used to call `_placed_standee_radius(nil)`, i.e.
---FALLBACK_BASE_RADIUS_INCHES (0.75"), because no standee is in hand while the
---ring is up. But the VALIDATOR -- `Bridge.ambush_deploy_ok` -> `Terrain.
---concealing_deploy_ok(position, _placed_standee_radius(standee_obj))` -- runs
---with the REAL standee, whose measured base on this table is ~1.15". The ring
---therefore promised a 0.4"-wide band all the way round the piece that the
---validator then refused: the exact overlay-lies-to-the-player failure the ring
---block's own comment says the rings exist to prevent.
---
---No standee is in hand, but the STAGED entries are known, so the models that
---could still be dropped are known too. Sibling of `Bridge._staged_has_ambush`:
---same walk over `State.deploy_state.staged[player_key]`, same
---`EffectRegistry.card_has_skill(entry.card_name, "Ambush")` test.
---
---🔴 MAXIMUM, NOT MINIMUM, and the asymmetry is the whole point. Eroding by too
---MUCH under-promises ground -- the player simply gets a smaller legal area
---than they could have had, and every point inside it is still accepted.
---Eroding by too LITTLE over-promises it, which is the bug. When several
---Ambush units are staged with different base sizes the ring must therefore be
---the one the biggest of them fits inside.
---
---Object identity goes through `Bridge.is_standee_object` and names through
---`Bridge.standee_name_matches` -- the existing, alias-aware matcher, so a
---mod-side Nickname typo still resolves and a unit's renamed physical CARD
---(place_unit renames it to the standee's name) is not measured instead of the
---model. A second name rule here would drift from the claim scan's.
---
---Every TTS call individually pcall-guarded, matching `Bridge.get_base_radius`:
---`getAllObjects()` can hand back a wrapper for an object TTS already
---destroyed, and touching any field on it can fault
---(feedback_tts_stale_userdata). A faulting object is skipped, never fatal.
---@param player_key string|nil
---@return number|nil radius_inches nil when no matching standee could be measured
function Bridge._ambush_deploy_radius(player_key)
    local ds = State and State.deploy_state
    local staged = player_key and ds and ds.staged and ds.staged[player_key]
    if type(staged) ~= "table" or #staged == 0 then
        return nil
    end
    if not (EffectRegistry and EffectRegistry.card_has_skill) then
        return nil
    end
    local wanted = {}
    for _, entry in ipairs(staged) do
        if
            type(entry) == "table"
            and type(entry.card_name) == "string"
            and EffectRegistry.card_has_skill(entry.card_name, "Ambush")
        then
            table.insert(wanted, entry.card_name)
        end
    end
    if #wanted == 0 then
        return nil
    end
    if type(getAllObjects) ~= "function" then
        return nil
    end
    local objects = nil
    pcall(function()
        objects = getAllObjects()
    end)
    if type(objects) ~= "table" then
        return nil
    end
    local biggest = nil
    for _, obj in ipairs(objects) do
        if Bridge.is_standee_object(obj) then
            local name = nil
            pcall(function()
                name = obj.getName()
            end)
            if type(name) == "string" and name ~= "" then
                for _, card_name in ipairs(wanted) do
                    if Bridge.standee_name_matches(name, card_name) then
                        local guid = nil
                        pcall(function()
                            guid = obj.getGUID()
                        end)
                        if type(guid) == "string" and guid ~= "" then
                            local r = Bridge.get_base_radius(guid)
                            if type(r) == "number" and (not biggest or r > biggest) then
                                biggest = r
                            end
                        end
                        break
                    end
                end
            end
        end
    end
    return biggest
end

-- =========================================================
-- Rim-distance helpers
-- =========================================================

---Rim-to-rim distance between two units in game inches. Subtracts both
---base radii from the center-to-center distance (clamped at 0). When a
---unit has no standee (headless unit test), its base radius falls back
---to FALLBACK_BASE_RADIUS_INCHES. Used for melee / ranged / charge /
---engagement / spell-aura range checks so a unit with a large base isn't
---arbitrarily further away than its body suggests.
---@param uid_a string
---@param uid_b string
---@return number rim_inches
function Bridge.rim_distance_inches(uid_a, uid_b)
    local ua = State.units and State.units[uid_a]
    local ub = State.units and State.units[uid_b]
    if not ua or not ub or not ua.position or not ub.position then
        return math.huge
    end
    local center_inches = Movement.to_inches(Movement.distance(ua.position, ub.position))
    local ra = (ua.guid and Bridge.get_base_radius(ua.guid)) or FALLBACK_BASE_RADIUS_INCHES
    local rb = (ub.guid and Bridge.get_base_radius(ub.guid)) or FALLBACK_BASE_RADIUS_INCHES
    return math.max(0, center_inches - ra - rb)
end

---True when the rim-to-rim distance between two units is within the
---given range (game inches). Small 0.001" epsilon to absorb float jitter.
---@param uid_a string
---@param uid_b string
---@param range_inches number
---@return boolean
function Bridge.within_rim(uid_a, uid_b, range_inches)
    return Bridge.rim_distance_inches(uid_a, uid_b) <= range_inches + 0.001
end

---Check whether the standee's full base (centered at `position` with radius
---`base_radius` inches) fits entirely inside a deployment-zone arc. The
---deploying corner is at `Config.DEPLOYMENT_CORNERS[zone_id]`; the arc has
---radius `DEPLOYMENT_ZONE_RADIUS`. Full-base-inside means both:
---  * the center is within (zone_radius - base_radius) of the corner
---  * the center is at least base_radius away from each battlefield edge
---@param position table
---@param zone_id integer
---@param base_radius number inches
---@return boolean
local function _full_base_in_zone(position, zone_id, base_radius)
    local corner = Config.DEPLOYMENT_CORNERS[zone_id]
    if not corner then
        return false
    end
    local px = position[1] or position.x or 0
    local pz = position[3] or position.z or 0
    local cx, cz = corner[1], corner[3]
    local bounds = Config.BATTLEFIELD_BOUNDS
    if
        px - base_radius < bounds.min_x
        or px + base_radius > bounds.max_x
        or pz - base_radius < bounds.min_z
        or pz + base_radius > bounds.max_z
    then
        return false
    end
    local dx = px - cx
    local dz = pz - cz
    local dist = math.sqrt(dx * dx + dz * dz)
    return dist <= Movement.to_tts(Config.DEPLOYMENT_ZONE_RADIUS) - base_radius
end

---Reject if the placed standee would overlap any existing unit's standee
---(rim-to-rim distance < 0). Returns nil on success or a diagnostic
---string on failure.
---@param position table
---@param standee_obj userdata|nil
---@param radius_override number|nil S108: the placed base, when the caller knows it better
---@return string|nil reason
local function _check_no_stacking(position, standee_obj, radius_override)
    local placed_radius = radius_override or _placed_standee_radius(standee_obj)
    local placed_guid = nil
    if standee_obj then
        pcall(function()
            placed_guid = standee_obj.getGUID()
        end)
    end
    for uid, unit in pairs(State.units) do
        if unit.guid ~= placed_guid then
            local r = Bridge.get_base_radius(unit.guid)
            local center_dist = Movement.to_inches(Movement.distance(position, unit.position))
            if center_dist < placed_radius + r - 0.001 then
                return string.format('would overlap %s (rim-to-rim %.2f")', uid, center_dist - placed_radius - r)
            end
        end
    end
    return nil
end

---Recover which STAGED card a dropped standee stands for.
---
---Uses `Bridge.standee_name_matches` — the SAME matcher main.lua's
---`_handle_place_model_drop` uses to decide which staged entry the drop
---belongs to. Deliberately not a second name-resolution rule: if the gate and
---the drop handler disagreed, a standee would open a place-confirm dialog for
---a card the validator does not believe it is.
---@param player_key string
---@param standee_obj userdata|nil
---@return string|nil card_name
function Bridge._staged_card_name_for_standee(player_key, standee_obj)
    if not standee_obj then
        return nil
    end
    local ds = State.deploy_state
    local staged = ds and ds.staged and ds.staged[player_key]
    if not staged or #staged == 0 then
        return nil
    end
    local name = nil
    pcall(function()
        name = standee_obj.getName()
    end)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    for _, entry in ipairs(staged) do
        if Bridge.standee_name_matches(name, entry.card_name) then
            return entry.card_name
        end
    end
    return nil
end

---Is this drop a legal Ambush-onto-Concealing deploy?
---
---`SKILL_DB["Concealing"]`: "Units with Ambush may use this terrain as a deploy
---zone." Card-level, because the unit does not exist yet — deployment
---validates a STAGED entry and `State.units[uid]` is only created afterwards,
---inside `Bridge.place_unit`. That is why this reads a card name (via
---`EffectRegistry.card_has_skill`) and a base radius rather than a `unit_id`.
---
---🔴 KNOWN, DELIBERATE LIMITATION: Ambush granted by an ATTACHMENT can never
---fire here. `Shadow Shroud` (a real card, in Vorendal's real deck) grants
---Ambush, but equipping happens in the deploy phase's item sub-phase — AFTER
---placement — so at validation time the staged unit does not carry the skill
---and never can. Nothing to fix in this function: the fix would be a
---placement/equip reorder, which is a rules change, not a bug fix.
---@param player_key string
---@param position table {x, y, z}
---@param standee_obj userdata|nil
---@param card_name string|nil Explicit staged card; recovered from the standee when omitted.
---@param radius_override number|nil S108: the placed base, when the caller knows it better
---@return boolean ok
---@return string|nil reason Set only when the player was plainly aiming at Concealing terrain.
function Bridge.ambush_deploy_ok(player_key, position, standee_obj, card_name, radius_override)
    card_name = card_name or Bridge._staged_card_name_for_standee(player_key, standee_obj)
    if not card_name then
        return false, nil
    end
    if not (EffectRegistry and EffectRegistry.card_has_skill) then
        return false, nil
    end
    if not EffectRegistry.card_has_skill(card_name, "Ambush") then
        return false, nil
    end
    if not (Terrain and Terrain.concealing_deploy_ok) then
        return false, nil
    end
    return Terrain.concealing_deploy_ok(position, radius_override or _placed_standee_radius(standee_obj))
end

---S108: the base radius a unit placed WITHOUT a standee object will read once
---it exists -- the radius the deploy door must judge it at.
---
---🔴 WHY: Bridge.place_unit binds `unit.guid = standee_guid or entry.card_guid
---or "guid_<uid>"`, and every movement / engagement reader then measures that
---guid (Movement.base_radius_of -> Bridge.get_base_radius). With no standee the
---door used to judge the 0.75" fallback instead, so it accepted points the
---movement code then treats as stacked: two bases 0.024" inside each other,
---both units "path blocked by" the other for the rest of the game (play2 G-E1,
---E-1, F-E7: raw `{position, staged_idx}` answers from the play console). A
---player's drop and the bot's claim both pass the real standee, and are not
---affected.
---
---  * the staged entry's physical CARD (`entry.card_guid`): that object becomes
---    unit.guid, so its base is exactly what movement will read;
---  * else the card's MODEL on the table -- the widest standee of that card
---    (Bridge.is_standee_object + Bridge.standee_name_matches, bound or not: one
---    card's models share a base). Headless, the match harness world serves a
---    model-less unit's guid_<uid> with that same model's base;
---  * else nil: the caller keeps its 0.75" fallback.
---Never throws (every TTS read pcall'd, the _ambush_deploy_radius idiom).
---@param entry table|nil the staged entry { card_name, card_guid? }
---@return number|nil radius_inches
function Bridge.modelless_place_radius(entry)
    if type(entry) ~= "table" then
        return nil
    end
    if type(entry.card_guid) == "string" and entry.card_guid ~= "" then
        local r = Bridge.get_base_radius(entry.card_guid)
        if type(r) == "number" and r > 0 then
            return r
        end
    end
    local card_name = entry.card_name
    if type(card_name) ~= "string" or type(getAllObjects) ~= "function" then
        return nil
    end
    local objects = nil
    pcall(function()
        objects = getAllObjects()
    end)
    local biggest = nil
    for _, obj in ipairs(type(objects) == "table" and objects or {}) do
        if Bridge.is_standee_object(obj) then
            local name, guid = nil, nil
            pcall(function()
                name = obj.getName()
                guid = obj.getGUID()
            end)
            if
                type(name) == "string"
                and type(guid) == "string"
                and guid ~= ""
                and Bridge.standee_name_matches(name, card_name)
            then
                local r = Bridge.get_base_radius(guid)
                if type(r) == "number" and r > 0 and (not biggest or r > biggest) then
                    biggest = r
                end
            end
        end
    end
    return biggest
end

-- Small-overshoot drops inside the arc / onto another base get projected back
-- to a valid spot; larger overshoots fall through to validation and are
-- rejected.
--
-- D13 (S25 Stage B): the auto-nudge allowance is ONE concept, shared with
-- Movement.clamp_to_speed and with terrain/husk placement. It now lives in
-- Config.PLACEMENT_AUTOCORRECT_TOLERANCE; the two fields below are only the
-- fallback for a build whose Config predates that key, and are read through
-- Bridge.autocorrect_tolerance() at CALL time so a Config change takes effect
-- without reloading the module tables.
--
-- NOT to be confused with the 0.001" epsilons in _check_no_stacking /
-- _worst_overlap: those are float-comparison guards on a REJECTION test, a
-- different concept, and are deliberately left alone.
Bridge.DEPLOY_CLAMP_TOLERANCE_INCHES = 0.5
Bridge.OVERLAP_CLAMP_TOLERANCE_INCHES = 0.5

---Resolve the shared auto-nudge tolerance in inches.
---@param fallback number|nil module-local default when Config lacks the key
---@return number inches
function Bridge.autocorrect_tolerance(fallback)
    local configured = Config and Config.PLACEMENT_AUTOCORRECT_TOLERANCE
    if type(configured) == "number" then
        return configured
    end
    return fallback or 0.5
end

---Return the obstacle (unit or husk) at `position` with the deepest base
---overlap, or nil. Helper for clamp_to_no_overlap; iterates State.units AND
---State.husks (§9.1: both block movement). Returns the obstacle's effective
---base radius alongside so the caller can rim-clamp without a second lookup.
---
---Public since S58 (register D-13, Answer the Call): a spell that deploys a
---unit at a chosen point has no standee to nudge, so it asks this directly
---and refuses the point by the obstacle's name. The fourth return is the
---obstacle's id -- `uid` for a unit, the husk key for a husk -- for that
---message; the obstacle table itself carries no id.
---@param position table
---@param placed_radius number Inches
---@param placed_guid string|nil GUID to skip (the standee being placed)
---@return table|nil obstacle  Has `.position` and `.guid` (units) or just `.position` (husks)
---@return number   overlap    Inches; 0 if no overlap
---@return number   obstacle_r Effective base radius of the obstacle, in inches
---@return string|nil obstacle_id Unit id or husk key of the obstacle
function Bridge.worst_overlap(position, placed_radius, placed_guid)
    local worst, worst_overlap, worst_r, worst_id = nil, 0, 0, nil
    for uid, unit in pairs(State.units) do
        -- `not placed_guid or ...`, like the husk loop below: with no standee
        -- in hand (placed_guid nil) a guid-less unit must still block --
        -- `nil ~= nil` is false and used to skip it (S58 review, latent).
        if (not placed_guid or unit.guid ~= placed_guid) and unit.position then
            local r = Bridge.get_base_radius(unit.guid)
            local center_dist = Movement.to_inches(Movement.distance(position, unit.position))
            local needed = placed_radius + r
            if center_dist < needed - 0.001 then
                local overlap = needed - center_dist
                if overlap > worst_overlap then
                    worst, worst_overlap, worst_r, worst_id = unit, overlap, r, uid
                end
            end
        end
    end
    -- Husks. Read the actual physical base radius from TTS bounds via
    -- Bridge.get_base_radius — the husk standee in the mod is a full-size
    -- standee (~0.75"), much larger than Placement.HUSK_BASE_RADIUS (0.4")
    -- which is a logical placement-time constant for keep-out polygons /
    -- contested halos, not the physical collision radius. The 0.4 fallback
    -- only kicks in when the husk has no GUID (legacy or test data).
    if State.husks then
        for husk_id, husk in pairs(State.husks) do
            if husk.position and (not placed_guid or husk.guid ~= placed_guid) then
                local husk_r = (husk.guid and husk.guid ~= "" and Bridge.get_base_radius(husk.guid))
                    or (Placement and Placement.HUSK_BASE_RADIUS)
                    or 0.4
                local center_dist = Movement.to_inches(Movement.distance(position, husk.position))
                local needed = placed_radius + husk_r
                if center_dist < needed - 0.001 then
                    local overlap = needed - center_dist
                    if overlap > worst_overlap then
                        worst, worst_overlap, worst_r, worst_id = husk, overlap, husk_r, husk_id
                    end
                end
            end
        end
    end
    return worst, worst_overlap, worst_r, worst_id
end
local _worst_overlap = Bridge.worst_overlap

---Project a position slightly outside the deployment arc / battlefield
---bounds back to a valid spot. Clamps within DEPLOY_CLAMP_TOLERANCE_INCHES
---of overshoot; returns nil when the overshoot is larger.
---@param player_key string
---@param position table {x, y, z}
---@param standee_obj userdata|nil
---@return table|nil clamped_position
---@return boolean was_clamped
function Bridge.clamp_to_deployment_zone(player_key, position, standee_obj)
    if not position or not Movement then
        return position, false
    end
    -- S28-D: a legal Ambush drop on Concealing terrain is NOT in the arc, and
    -- must not be dragged into it. This runs BEFORE validation
    -- (UI_Decision.resolve_place_confirm clamps first, then validates) and
    -- physically moves the standee via setPositionSmooth when it fires, so
    -- without this early return a drop within DEPLOY_CLAMP_TOLERANCE of the arc
    -- would be pulled off the terrain and then rejected — the feature would
    -- work everywhere EXCEPT next to the deployer's own corner, which is
    -- exactly where a player would try it first. (Beyond the tolerance the
    -- clamp returns nil and ui.lua ignores it, so only the tolerance band is
    -- actually at risk; that band is 0.5".)
    if Bridge.ambush_deploy_ok(player_key, position, standee_obj) then
        return position, false
    end
    local zone_id = Bridge._zone_id_for(player_key)
    if not zone_id then
        return position, false
    end
    local corner = Config.DEPLOYMENT_CORNERS[zone_id]
    if not corner then
        return position, false
    end

    local placed_radius = _placed_standee_radius(standee_obj)
    local px = position[1] or position.x or 0
    local py = position[2] or position.y or 1
    local pz = position[3] or position.z or 0
    local tolerance_tts = Movement.to_tts(Bridge.autocorrect_tolerance(Bridge.DEPLOY_CLAMP_TOLERANCE_INCHES))
    local base_r_tts = Movement.to_tts(placed_radius)
    local was_clamped = false

    -- Edge clamps first. Battlefield bounds are authoritative — arc is
    -- pulled in afterwards.
    local bounds = Config.BATTLEFIELD_BOUNDS
    local function clamp_axis(val, lo, hi)
        if val - base_r_tts < lo then
            local overshoot = lo - (val - base_r_tts)
            if overshoot > tolerance_tts then
                return nil
            end
            was_clamped = true
            return lo + base_r_tts
        elseif val + base_r_tts > hi then
            local overshoot = (val + base_r_tts) - hi
            if overshoot > tolerance_tts then
                return nil
            end
            was_clamped = true
            return hi - base_r_tts
        end
        return val
    end
    px = clamp_axis(px, bounds.min_x, bounds.max_x)
    if px == nil then
        return nil, false
    end
    pz = clamp_axis(pz, bounds.min_z, bounds.max_z)
    if pz == nil then
        return nil, false
    end

    -- Arc clamp: if center is outside (arc_radius - base_radius) of corner,
    -- pull it in along the corner→position vector.
    local cx, cz = corner[1], corner[3]
    local dx, dz = px - cx, pz - cz
    local dist = math.sqrt(dx * dx + dz * dz)
    local max_center = Movement.to_tts(Config.DEPLOYMENT_ZONE_RADIUS) - base_r_tts
    if dist > max_center then
        local overshoot = dist - max_center
        if overshoot > tolerance_tts then
            return nil, false
        end
        local factor = max_center / dist
        px = cx + dx * factor
        pz = cz + dz * factor
        was_clamped = true
    end

    return { px, py, pz }, was_clamped
end

---Nudge a position away from an overlapping unit's base so the two
---rims touch exactly (rim-to-rim = 0). Clamps within
---OVERLAP_CLAMP_TOLERANCE_INCHES of overshoot; returns nil when deeper.
---Dead-center drops (zero separation vector) are not clampable — they
---return nil so the caller can reject.
---@param position table
---@param standee_obj userdata|nil
---@param radius_override number|nil S113: the placed base's radius when there
---is no standee yet (a summon judged at its card's real base, not the 0.75" fallback)
---@return table|nil clamped_position
---@return boolean was_clamped
function Bridge.clamp_to_no_overlap(position, standee_obj, radius_override)
    if not position or not Movement then
        return position, false
    end
    local placed_radius = _placed_standee_radius(standee_obj)
    if not standee_obj and type(radius_override) == "number" and radius_override > 0 then
        placed_radius = radius_override
    end
    local placed_guid = nil
    if standee_obj then
        pcall(function()
            placed_guid = standee_obj.getGUID()
        end)
    end

    local overlap_tolerance = Bridge.autocorrect_tolerance(Bridge.OVERLAP_CLAMP_TOLERANCE_INCHES)
    local worst_obs, worst_overlap, worst_r = _worst_overlap(position, placed_radius, placed_guid)
    if not worst_obs then
        return position, false
    end
    if worst_overlap > overlap_tolerance + 0.001 then
        return nil, false
    end

    local ox = worst_obs.position[1] or worst_obs.position.x or 0
    local oz = worst_obs.position[3] or worst_obs.position.z or 0
    local px = position[1] or position.x or 0
    local py = position[2] or position.y or 1
    local pz = position[3] or position.z or 0
    local dx, dz = px - ox, pz - oz
    local center_dist_tts = math.sqrt(dx * dx + dz * dz)
    if center_dist_tts < 0.0001 then
        -- Exactly on top — no direction to push. Reject.
        return nil, false
    end
    local needed_tts = Movement.to_tts(placed_radius + worst_r)
    local factor = needed_tts / center_dist_tts
    local nx = ox + dx * factor
    local nz = oz + dz * factor
    -- A single-pass clamp is usually enough; if the nudged spot still
    -- overlaps a different obstacle within tolerance, one more pass covers it.
    local second = { nx, py, nz }
    local still, second_overlap, still_r = _worst_overlap(second, placed_radius, placed_guid)
    if still and second_overlap > 0.001 then
        if second_overlap > overlap_tolerance + 0.001 then
            return nil, false
        end
        local ox2 = still.position[1] or still.position.x or 0
        local oz2 = still.position[3] or still.position.z or 0
        local ddx, ddz = nx - ox2, nz - oz2
        local d2 = math.sqrt(ddx * ddx + ddz * ddz)
        if d2 < 0.0001 then
            return nil, false
        end
        local need2 = Movement.to_tts(placed_radius + still_r)
        local f2 = need2 / d2
        nx = ox2 + ddx * f2
        nz = oz2 + ddz * f2
    end
    return { nx, py, nz }, true
end

---@param player_key string
---@param position table {x, y, z}
---@param standee_obj userdata|nil Standee being placed (for base-radius lookup)
---@param card_name string|nil S28-D: the staged card, when the caller already
---  knows it (Bridge.place_unit does). Omitted by ui.lua's place-confirm, which
---  only has the standee — the Ambush gate then recovers the name through the
---  same matcher the drop handler used. Affects nothing but that gate.
---@param placed_radius_override number|nil S108: the placed base in inches, when
---  the caller knows it better than the standee read -- Bridge.place_unit's
---  model-less placement (Bridge.modelless_place_radius). Judges every clause
---  (stacking, zone, Ambush, reinforcement) at that base. nil: as before.
---@return boolean valid
---@return string|nil reason
function Bridge.validate_placement(player_key, position, standee_obj, card_name, placed_radius_override)
    if not position or not Movement then
        return true, nil
    end
    local stack_reason = _check_no_stacking(position, standee_obj, placed_radius_override)
    if stack_reason then
        return false, stack_reason
    end
    local placed_radius = placed_radius_override or _placed_standee_radius(standee_obj)
    -- S113 (play-test M): no deploy -- zone, Ambush or reinforcement -- may put
    -- the base into an obstacle. Every placement path shares this function: the
    -- drag's place-confirm (ui.lua) and the scripted answer (Bridge.place_unit).
    local obstacle = Movement.base_obstacle_reason and Movement.base_obstacle_reason(position, placed_radius)
    if obstacle then
        return false, "standee base " .. obstacle
    end
    local zone_id = Bridge._zone_id_for(player_key)
    if zone_id and _full_base_in_zone(position, zone_id, placed_radius) then
        return true, nil
    end
    -- S28-D: Ambush + Concealing, checked BEFORE the round gate. Ambush is a
    -- round-1 rule (game_rules.md:515) — putting it inside the round>=2 branch
    -- beside the reinforcement escape hatch would silently make it a
    -- reinforcement-only ability, which is the opposite of how it is played.
    -- The no-stacking check above still applies: an ambusher may take cover,
    -- not share a base with somebody.
    local ambush_ok, ambush_reason =
        Bridge.ambush_deploy_ok(player_key, position, standee_obj, card_name, placed_radius_override)
    if ambush_ok then
        return true, nil
    end
    -- S321 (triage8 T8-L-E4): an AMBUSH unit's refusal says what Ambush needed too -- its words, beside the zone's or
    -- the reinforcement's, when no Concealing terrain touches the base at all (the "partly inside" case already
    -- carries its own). A unit without Ambush keeps the plain message.
    if not ambush_reason and EffectRegistry and EffectRegistry.card_has_skill then
        local ok_n, name = pcall(function()
            return card_name or Bridge._staged_card_name_for_standee(player_key, standee_obj)
        end)
        if ok_n and name and EffectRegistry.card_has_skill(name, "Ambush") then
            ambush_reason = "Ambush: no Concealing terrain holds its whole base here"
        end
    end
    -- The ambush detail is appended, never substituted: it is set only when the
    -- base actually touches a Concealing piece, so a player who simply missed
    -- their zone still gets the plain message and nothing about terrain. Both
    -- tails append it -- round 2+ used to `return false, reason` and drop
    -- `ambush_reason` on the floor one statement after computing it, so a
    -- player overhanging the mire in round 2 was told only "no reinforcement
    -- anchor nearby", the one message that cannot tell them to nudge inward.
    if (State.round or 1) >= 2 then
        local ok, reason = _validate_reinforcement_rim(position, player_key, standee_obj, placed_radius_override)
        if ok then
            return true, nil
        end
        if ambush_reason then
            return false, (reason or "invalid placement") .. " (" .. ambush_reason .. ")"
        end
        return false, reason
    end
    if ambush_reason then
        return false, "standee base not fully inside deployment zone (" .. ambush_reason .. ")"
    end
    return false, "standee base not fully inside deployment zone"
end

-- =========================================================
-- S193 (6.4): the standee tooltip
-- =========================================================
--
-- A standee's hover tooltip is its name plus its description, and the mod's
-- model script writes the description "RSS_Model" in its own onLoad
-- (mod_extracts/sample_model_script.lua:42). The name is already the unit's
-- display name ("Citadel Crossbowman 1"), and the engine's deploy matchers read
-- it (place_unit renames the card after it; the Ambush gate recovers the card
-- from it), so the NAME IS LEFT ALONE unless it is empty.
--
-- WHO READS "RSS_Model": nothing in the engine. The AUTHOR's Global does, to
-- find models -- its Play Again sweep (`obj.getDescription() == "RSS_Model"`,
-- global_script.lua:362) and its precon setup counting bag contents
-- (`containedObject.description`, :1495). Both run only with the engine off,
-- but a game handed over to manual play, or a labelled standee bagged back into
-- a pool, would reach them. Bridge.unlabel_standee / unlabel_all_standees put
-- "RSS_Model" back for those exits. The model script also rewrites it on every
-- load, so a reload needs Bridge.label_all_standees again.

---The value the mod's model script and the author's Global key on.
Bridge.STANDEE_MODEL_DESCRIPTION = "RSS_Model"

---Short printed stat line for a unit's standee tooltip, e.g.
---"Red | SPD 5  ACC 4  POW 3/2  RNG 1  DEF 3  HP 6". Printed stats, not live
---ones (the tooltip is not refreshed on damage). "" for an unknown card.
---@param card_name string|nil
---@param owner string|nil player_key
---@return string
function Bridge.standee_stat_line(card_name, owner)
    local card = card_name and CARD_DB and CARD_DB[card_name]
    if not card then
        return ""
    end
    local s = Bridge._map_card_stats(card)
    local color = owner and State.players and State.players[owner] and State.players[owner].color
    local parts = {}
    if type(s.spd) == "number" then
        table.insert(parts, "SPD " .. tostring(s.spd))
    end
    table.insert(parts, "ACC " .. tostring(s.acc))
    table.insert(parts, "POW " .. tostring(s.pow))
    table.insert(parts, "RNG " .. tostring(s.rng))
    table.insert(parts, "DEF " .. tostring(s.def))
    table.insert(parts, "HP " .. tostring(s.hp))
    local line = table.concat(parts, "  ")
    if color then
        line = color .. " | " .. line
    end
    return line
end

---S193 (6.4): write a bound standee's tooltip. The description becomes the
---stat line (Bridge.standee_stat_line); the name is kept, and set to the card
---name only when the standee has none. Never throws.
---@param obj userdata|table|nil the standee
---@param card_name string|nil the unit's card
---@param owner string|nil the unit's player_key
---@return boolean labelled
function Bridge.label_standee(obj, card_name, owner)
    if not obj then
        return false
    end
    local ok = pcall(function()
        local current = obj.getName and obj.getName() or ""
        if (current == nil or current == "") and type(card_name) == "string" then
            obj.setName(card_name)
        end
        obj.setDescription(Bridge.standee_stat_line(card_name, owner))
    end)
    return ok and true or false
end

---S193 (6.4): put "RSS_Model" back on one standee (manual-play hand-over, a
---standee going back into a pool). Never throws.
---@param obj userdata|table|nil
---@return boolean restored
function Bridge.unlabel_standee(obj)
    if not obj then
        return false
    end
    local ok = pcall(function()
        obj.setDescription(Bridge.STANDEE_MODEL_DESCRIPTION)
    end)
    return ok and true or false
end

---Run `fn(obj, unit)` over every live unit whose guid resolves to an object
---that is not its own card (a model-less unit binds the card; leave it be).
---@param fn fun(obj: any, unit: table): boolean
---@return integer count how many `fn` calls returned true
function Bridge._each_unit_standee(fn)
    local n = 0
    for _, unit in pairs(State.units or {}) do
        if type(unit) == "table" and unit.guid and unit.guid ~= unit.card_guid then
            local obj = getObjectFromGUID and getObjectFromGUID(unit.guid) or nil
            if obj and fn(obj, unit) then
                n = n + 1
            end
        end
    end
    return n
end

---S193 (6.4): label every live unit's standee -- after a reload, when each
---model script has written "RSS_Model" back in its own onLoad.
---@return integer labelled
function Bridge.label_all_standees()
    return Bridge._each_unit_standee(function(obj, unit)
        return Bridge.label_standee(obj, unit.card_name, unit.owner)
    end)
end

---S193 (6.4): restore "RSS_Model" on every live unit's standee -- before the
---engine hands a game to the author's scripts (manual play).
---@return integer restored
function Bridge.unlabel_all_standees()
    return Bridge._each_unit_standee(function(obj)
        return Bridge.unlabel_standee(obj)
    end)
end

---Place a staged unit on the battlefield. Validates the position against the
---player's deployment-zone arc (round 1) or, in round 2+, also against the
---reinforcement rule (within 1" of an unengaged owned unit from a previous
---round). On success, creates State.units[uid], registers skills, removes
---the staged entry, and fires on_unit_deployed.
---@param player_key string
---@param staged_idx integer Index into State.deploy_state.staged[pk]
---@param position table {x, y, z}
---@param standee_obj userdata|nil Physical model that was dropped
---@return table { valid = bool, unit_id = string|nil, reason = string|nil }
function Bridge.place_unit(player_key, staged_idx, position, standee_obj)
    if not State.deploy_state then
        return { valid = false, reason = "not in deploy phase" }
    end
    local staged_list = State.deploy_state.staged[player_key]
    if not staged_list or not staged_list[staged_idx] then
        return { valid = false, reason = "no staged entry at that index" }
    end
    local entry = staged_list[staged_idx]
    local card_name = entry.card_name
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return { valid = false, reason = "card not found in database" }
    end

    -- Position validation: deployment-zone arc, with reinforcement fallback in
    -- round 2+ and the S28-D Ambush/Concealing branch. The staged entry's own
    -- card_name is handed over rather than re-derived from the standee: this
    -- call site already KNOWS which card it is placing, and a headless caller
    -- (the Stage 3 bot, or a bridge `exec` driving a deploy) has no standee to
    -- read a name off at all.
    --
    -- S108: with no standee the unit will measure its card object's / card
    -- model's base (Bridge.modelless_place_radius), never the 0.75" fallback
    -- the door used to judge it at -- so judge it at that base here.
    local modelless_r = nil
    if not standee_obj then
        modelless_r = Bridge.modelless_place_radius(entry)
    end
    local pos_ok, pos_reason = Bridge.validate_placement(player_key, position, standee_obj, card_name, modelless_r)
    if not pos_ok then
        return { valid = false, reason = pos_reason }
    end

    -- Generate unique unit_id.
    _deploy_counter = _deploy_counter + 1
    local uid = "deployed_" .. card_name:gsub("%s+", "_"):lower() .. "_" .. _deploy_counter
    if State.units[uid] then
        uid = uid .. "_" .. tostring(math.random(1000, 9999))
    end

    local standee_guid = nil
    local standee_name = nil
    if standee_obj then
        pcall(function()
            standee_guid = standee_obj.getGUID()
            standee_name = standee_obj.getName()
        end)
        if type(standee_guid) ~= "string" or standee_guid == "" then
            standee_guid = nil
        end
    end

    -- The physical card, handled once: renamed, then parked.
    --
    -- Rename first — match the standee's full name (e.g. "Citadel Crossbowman
    -- 1") so distinct duplicates become distinguishable on the table, while
    -- the engine keeps the binding via card_guid + standee guid.
    --
    -- Then park it in the owner's deployed-card row. Until now this was the
    -- ONLY thing place_unit did to the card, and Bridge.stage_unit
    -- deliberately leaves it at the drop position — so every normally deployed
    -- unit's card stayed wherever the player happened to drag it and only
    -- SUMMONED units ever reached the row. Same allocator, same helper and
    -- same rotation convention as Bridge.take_card_to_deployed_area rather
    -- than a fourth copy of it.
    --
    -- SEEKERS are parked too, DELIBERATELY, not by oversight: Bridge.stage_unit
    -- accepts card_type == "seeker", so a seeker reaches here like any other
    -- unit, and leaving its card in the seeker zone while every other deployed
    -- card lines up in the row would make the seeker the one unit whose card
    -- says nothing about whether it is on the table. The round trip closes on
    -- defeat — Combat.process_defeat routes a seeker through
    -- Bridge.move_card_to_seeker_zone, which sends the card home again.
    if entry.card_guid then
        local card_obj = getObjectFromGUID(entry.card_guid)
        if card_obj then
            if standee_name and standee_name ~= "" and standee_name ~= card_name then
                pcall(function()
                    card_obj.setName(standee_name)
                end)
            end
            local target, slot, reason = Bridge._deployed_card_target(player_key, entry.card_guid)
            if target then
                -- S40: lift first when the card is still hand-owned (a
                -- scripted deploy); a dragged card is on the mat already and
                -- keeps its animation. See _card_is_in_seat_hand.
                _park_deployed_card(
                    card_obj,
                    target,
                    DEPLOYED_CARD_ROTATIONS[player_key] or { 0, 0, 0 },
                    _card_is_in_seat_hand(player_key, card_obj)
                )
                -- Remember the slot against the card that went there. The live
                -- table scan cannot see a setPositionSmooth that has not
                -- landed yet, which is exactly what a second deploy in the
                -- same frame hits; State.units[uid] does not exist yet at this
                -- point, and the entry is pruned as soon as its unit dies.
                Bridge._deployed_card_slots[player_key][slot] = entry.card_guid
            elseif printToAll then
                -- No target means the row is saturated (or a mis-set base put
                -- the next slot in the standee tray). Leaving the card where
                -- it lies is the honest degradation — the alternative is
                -- marching it through the reserve rack — but it must be SAID.
                -- Silently leaving the card at the drop position is the exact
                -- behaviour this whole park was added to fix, and capping the
                -- row at DEPLOYED_CARD_MAX_SLOTS reintroduced it at unit 13
                -- with no warning at all. Red's tray alone holds 17 named
                -- standees and a real two-seeker unpack places 27 models, so
                -- twelve IS exceedable in a normal game.
                printToAll(
                    "["
                        .. player_key
                        .. "] deployed-card row is full ("
                        .. tostring(DEPLOYED_CARD_MAX_SLOTS)
                        .. " slots, "
                        .. tostring(reason or "no slot")
                        .. "): "
                        .. tostring(card_name)
                        .. (
                            _card_is_in_seat_hand(player_key, card_obj) and "'s card was left in the hand bar."
                            or "'s card was left where it lies."
                        ),
                    { r = 1, g = 0.75, b = 0.2 }
                )
            end
        end
    end

    local stats = Bridge._map_card_stats(card)
    local max_health = stats.hp
    State.units[uid] = {
        -- guid = standee (used for movement, click handlers, getObjectFromGUID).
        -- card_guid = the physical card object, kept separate so death can
        -- discard the card while the standee is destroyed.
        guid = standee_guid or entry.card_guid or ("guid_" .. uid),
        card_guid = entry.card_guid,
        card_name = card_name,
        owner = player_key,
        position = position or { 0, 1, 0 },
        exhausted = Bridge.deploys_exhausted(card_name), -- S212: Drained
        health = max_health,
        max_health = max_health,
        conditions = {},
        attachments = {},
        deployed_this_round = true,
        stats = stats,
        skills = {},
    }

    if card.skills then
        for _, skill in ipairs(card.skills) do
            if type(skill) == "table" then
                table.insert(State.units[uid].skills, { name = skill.name, level = skill.level or 1 })
            elseif type(skill) == "string" then
                table.insert(State.units[uid].skills, { name = skill, level = 1 })
            end
        end
    end

    if EffectRegistry and EffectRegistry.register_unit_skills then
        EffectRegistry.register_unit_skills(uid)
    end

    -- Establish the model's HP bar. The standee keeps its OWN state.health
    -- inside the RSS_Model script, and every other engine write to it is a
    -- DELTA -- so whatever the model was holding when it hit the table (its
    -- baked save state, a previous occupant's numbers, a player's click on
    -- the mod's own HP-bar onClick handler) is the base every later damage
    -- push is applied to. This is the moment the engine decides the model IS
    -- this unit, so it is the moment to make the bar say so.
    --
    -- AFTER register_unit_skills deliberately: a Max Health skill fires
    -- EffectRegistry._sync_max_health, which pushes its own blind deltas at
    -- the same model. Converging last means the bar lands on the final
    -- statline and absorbs anything that pass got wrong.
    --
    -- Gated on `standee_guid`, NOT on unit.guid resolving. With no model
    -- dropped, unit.guid falls back to the CARD's guid above -- an object
    -- with no model script, where an HP push is a guaranteed miss that would
    -- also make a bodyless unit look like it has a healthy model.
    if standee_obj and standee_guid and HudCompat and HudCompat.set_health then
        HudCompat.set_health(standee_obj, State.units[uid].health, State.units[uid].max_health)
    end
    -- S193 (6.4): the tooltip reads the unit, not "RSS_Model".
    if standee_obj and standee_guid then
        Bridge.label_standee(standee_obj, card_name, player_key)
    end
    -- S212: a Drained unit lands exhausted; its model wears the mark as every
    -- other exhaust path pairs it (HudCompat.set_activated), pcall'd.
    if standee_obj and standee_guid and State.units[uid].exhausted and HudCompat and HudCompat.set_activated then
        pcall(HudCompat.set_activated, standee_obj, true)
    end

    table.remove(staged_list, staged_idx)

    Events.fire("on_unit_deployed", {
        unit_id = uid,
        card_name = card_name,
        owner = player_key,
        position = position,
        source = "deploy_phase",
    })

    if printToAll then
        printToAll(player_key .. " deploys " .. card_name, { r = 0.2, g = 1, b = 0.2 })
    end

    return { valid = true, unit_id = uid }
end

---Atomic deploy: validate, create unit, remove from hand, deduct echo, register skills.
---@param player_key string "player1" or "player2"
---@param card_name string Card name from CARD_DB
---@param position table {x, y, z} battlefield position
---@param card_obj userdata|nil Physical TTS card object (optional)
---@return table { valid = bool, unit_id = string|nil, reason = string|nil }
function Bridge.deploy_unit(player_key, card_name, position, card_obj)
    -- 1. Validate card exists and is unit/seeker
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return { valid = false, reason = "card not found in database" }
    end
    if card.card_type ~= "unit" and card.card_type ~= "seeker" then
        return { valid = false, reason = "card is not a unit or seeker" }
    end

    -- 2. Validate card is in hand
    local player = State.players[player_key]
    if not player then
        return { valid = false, reason = "invalid player" }
    end
    local hand_idx = nil
    for i, c in ipairs(player.hand) do
        if c == card_name then
            hand_idx = i
            break
        end
    end
    if not hand_idx then
        return { valid = false, reason = "card not in hand" }
    end

    -- 3. Validate echo (Undertaker may discount the effective cost)
    local cost = _effective_unit_cost(player_key, card)
    if cost > player.echo then
        return { valid = false, reason = "insufficient echo" }
    end

    -- Position is NOT validated here. Per the Deploy-phase UX: the card can
    -- be dropped anywhere on the table, the player explicitly confirms via
    -- the deploy-confirm dialog, and the standee model is placed separately
    -- within the visible deployment-zone outline. Validation of standee
    -- placement, if added later, belongs on the model-drop side, not here.

    -- 5. Generate unique unit_id
    _deploy_counter = _deploy_counter + 1
    local uid = "deployed_" .. card_name:gsub("%s+", "_"):lower() .. "_" .. _deploy_counter
    if State.units[uid] then
        uid = uid .. "_" .. tostring(math.random(1000, 9999))
    end

    -- 6. Create State.units entry with mapped stats
    local stats = Bridge._map_card_stats(card)
    local max_health = stats.hp
    local phys_guid = nil
    if card_obj then
        local ok_g, g = pcall(function()
            return card_obj.getGUID()
        end)
        if ok_g and type(g) == "string" and g ~= "" then
            phys_guid = g
        end
    end

    State.units[uid] = {
        guid = phys_guid or ("guid_" .. uid),
        -- card_guid as well as guid. This function has no standee, so `guid`
        -- IS the card here -- but the deployed-row ledger
        -- (Bridge._deployed_card_slots) is pruned against `card_guid` and
        -- nothing else, so leaving it unset meant a slot handed out in step 10
        -- was dropped again on the very next allocation and two consecutive
        -- calls both parked on slot 0, stacking one card on the other. It is
        -- also what Combat.process_defeat reads to send the card to the
        -- discard. Zero production callers today, so this was latent -- but a
        -- guard that is dead is a bug waiting for the day it goes live, and
        -- this function has already shipped two of those.
        card_guid = phys_guid,
        card_name = card_name,
        owner = player_key,
        position = position or { 0, 1, 0 },
        exhausted = Bridge.deploys_exhausted(card_name), -- S212: Drained
        health = max_health,
        max_health = max_health,
        conditions = {},
        attachments = {},
        deployed_this_round = true,
        stats = stats,
        skills = {},
    }

    -- Copy skills from card
    if card.skills then
        for _, skill in ipairs(card.skills) do
            if type(skill) == "table" then
                table.insert(State.units[uid].skills, { name = skill.name, level = skill.level or 1 })
            elseif type(skill) == "string" then
                table.insert(State.units[uid].skills, { name = skill, level = 1 })
            end
        end
    end

    -- 7. Remove card from hand
    table.remove(player.hand, hand_idx)

    -- 8. Deduct echo
    if Actions and Actions.deduct_echo then
        Actions.deduct_echo(player_key, cost)
    else
        player.echo = player.echo - cost
    end

    -- 9. Register skills
    if EffectRegistry and EffectRegistry.register_unit_skills then
        EffectRegistry.register_unit_skills(uid)
    end

    -- 10. Physical: move card_obj to deployed-card area
    if card_obj then
        -- One allocator, shared with Bridge.take_card_to_deployed_area. This
        -- used to carry its own copy of the convention -- base x plus one
        -- offset per owned unit -- which is the same non-monotonic count that
        -- stacked two summoned cards on one slot: it falls on a death and
        -- rises again on the next deploy, while the parked cards do not move.
        --
        -- Two guards that were dead only because nothing calls this: the
        -- rotation was hardcoded { 0, 0, 0 }, which lands Red's card
        -- upside-down in a row of cards at y = 180; and the target fell back
        -- to { 0, 1.05, 0 } — the table ORIGIN, mid-battlefield — whenever the
        -- allocator returned nil. A saturated row used to be unreachable, so
        -- that fallback never fired; capping the row at 12 slots makes nil a
        -- routine answer, and the honest response to it is the same one
        -- Bridge.place_unit and Bridge.take_card_to_deployed_area give: leave
        -- the card alone.
        --
        -- A third dead guard, now closed: the slot was never recorded in
        -- Bridge._deployed_card_slots, because that ledger is pruned against
        -- unit.card_guid and step 6 above only ever wrote unit.guid -- so the
        -- entry would have been dropped on the next allocation and two
        -- consecutive calls both parked on slot 0. Step 6 now sets card_guid
        -- as well, which makes the ledger entry below stick for as long as the
        -- unit lives, exactly as in Bridge.place_unit.
        local target, slot = Bridge._deployed_card_target(player_key)
        if target then
            -- S40: same lift-first rule as place_unit -- this function validates
            -- that the card IS in the hand, so a scripted caller's card_obj is
            -- hand-owned by construction.
            _park_deployed_card(
                card_obj,
                target,
                DEPLOYED_CARD_ROTATIONS[player_key] or { 0, 0, 0 },
                _card_is_in_seat_hand(player_key, card_obj)
            )
            if phys_guid then
                Bridge._deployed_card_slots[player_key][slot] = phys_guid
            end
        end
    end

    -- 11. Fire event
    Events.fire("on_unit_deployed", {
        unit_id = uid,
        card_name = card_name,
        owner = player_key,
        position = position,
        source = "deploy_phase",
    })

    if printToAll then
        printToAll(player_key .. " deploys " .. card_name .. " (echo: " .. cost .. ")", { r = 0.2, g = 1, b = 0.2 })
    end

    return { valid = true, unit_id = uid }
end

-- =========================================================
-- Action phase: unit operations
-- =========================================================

--- Tracked unit buttons for cleanup: array of {guid, index}.
Bridge._unit_buttons = {}

---Find a unit_id by its TTS object GUID.
---@param guid string
---@return string|nil unit_id
function Bridge.find_unit_by_guid(guid)
    if not guid then
        return nil
    end
    for uid, unit in pairs(State.units) do
        if unit.guid == guid then
            return uid
        end
    end
    return nil
end

--- GUID + owner + CARD NAME of the physical spell card most recently dropped
--- during the action_choose_action prompt. Set by Bridge.capture_spell_drop
--- from main._handle_action_card_drop, consumed by the on_spell_resolved
--- handler so the card auto-moves to discard once the spell flow settles.
--- nil when no spell drop is in flight (e.g., Runefold-style replays from
--- discard, which fire on_spell_resolved without a fresh card on the
--- battlefield).
---@type table|nil { guid = string, player_key = string, card_name = string|nil }
Bridge._pending_spell_drop = nil

---Capture the physical spell card the player just dropped so the
---on_spell_resolved handler can move it to the discard pile after the
---spell finishes resolving. No-op when the GUID is nil or empty.
---
---`card_name` is what lets `_on_spell_resolved_move_card` tell the caster's own
---resolution apart from somebody else's -- see the block on that function.
---
---🔴 PASS IT. The one production caller
---(`main._handle_action_card_drop`) always does. A capture armed with two
---arguments records no name and falls into the permissive
---consume-on-ANY-resolution branch in `_on_spell_resolved_move_card`, i.e. the
---pre-B1 behaviour the opponent's reactive swift used to break.
---
---🔴 THAT BRANCH IS SCAFFOLDING, NOT A FEATURE, and its own doc used to be the
---argument for keeping it -- it named two spec files as the REASON, which is
---the tail wagging the dog. MEASURED 2026-08-16: because those specs armed
---with two arguments, breaking the match test outright (`if true then`, i.e. a
---NAMED capture is NEVER consumed and the whole discard-on-resolve path is
---dead) left spec/bridge_spec.lua + spec/s29_stranded_spell_card_spec.lua at
---476 successes / 0 FAILURES. Both files now pass three arguments and the same
---mutation reddens 5 tests.
---
---The permissive branch therefore survives for exactly ONE reason: an explicit
---test of it, `spec/s30_drop_paths_spec.lua` -> "a capture armed WITHOUT a card
---name stays permissive (2-arg callers)". Retarget or delete that test and the
---`if pending.card_name then` wrapper below should go with it, making the match
---unconditional. Nothing in lua/ needs it.
---@param card_guid string|nil
---@param player_key string
---@param card_name string|nil name of the spell being cast, for match-on-consume
function Bridge.capture_spell_drop(card_guid, player_key, card_name)
    if not card_guid or card_guid == "" then
        return
    end
    Bridge._pending_spell_drop = {
        guid = card_guid,
        player_key = player_key,
        card_name = type(card_name) == "string" and card_name ~= "" and card_name or nil,
    }
end

---S29: the OTHER exit from a captured drop. `_on_spell_resolved_move_card`
---below is the only consumer of `_pending_spell_drop`, so until this existed
---every path where the cast did NOT resolve left the physical card lying on
---the battlefield while the LOGICAL hand still held it (Spells.play_spell only
---debits the hand inside `post_resolved`, strictly downstream of
---on_spell_resolved). Confirmed in live play by cancelling a targeted spell,
---and by refusals for "already played a channel this activation" and for an
---unmet condition.
---
---Contract: return the captured card to its owner's hand zone and DISARM the
---capture. Disarm-first, so it is naturally idempotent (a second call finds
---nothing armed) and naturally a no-op for flows that never dragged anything
---(Liastrum Transmuter, Runefold replays, reactive swifts clicked from the
---HUD) -- nothing is armed for those, so nothing moves.
---
---The LOGICAL hand is deliberately untouched: on every wired path the card is
---still listed in hand, and putting it back would double it.
---
---Every TTS touch is pcall-guarded. This runs from decision terminals, and the
---documented CLR/NRE class on stale userdata bypasses an unguarded call --
---a throw here would strand the prompt it was meant to hand back.
---@return boolean returned true only when a physical card was actually moved
function Bridge.release_spell_drop()
    local pending = Bridge._pending_spell_drop
    Bridge._pending_spell_drop = nil
    if not pending or not pending.guid then
        return false
    end
    local ok, moved = pcall(Bridge.move_card_to_hand, pending.player_key, pending.guid)
    return ok and moved == true
end

---on_spell_resolved listener: move the captured spell card to the
---player's discard pile, then clear the pending state so a subsequent
---resolve (e.g., a Runefold play-from-discard) doesn't re-trigger the
---move with a stale GUID.
---
---🔴 S30 B1 -- THE PAYLOAD IS LOAD-BEARING. This used to consume the capture on
---ANY on_spell_resolved, and four emitters fire that event:
---effects/spells.lua (the channel/proactive path), effects/skills.lua's Spell
---Recall, and BOTH swift emitters in effects/spells_swift.lua -- one of which
---is the REACTIVE swift, cast by the OPPONENT, mid-flight of the caster's
---drag. That event discarded the caster's dragged card and, worse, DISARMED
---the capture, so the real resolution moments later moved nothing at all.
---All four payloads carry `player_key` and `card_name`, so the fix is to
---consume only the resolution that matches the capture on both.
---
---A non-matching event leaves the capture ARMED. It is not ours to release:
---the drag is still in flight and its own terminal (resolution here, or
---`Bridge.release_spell_drop` on every non-resolving exit) still owns it.
---
---TWO QUESTIONS THIS RULE RAISES, answered here so nobody re-derives them:
---
--- * SAME PLAYER, SAME NAME, TWICE IN FLIGHT. `_pending_spell_drop` is a
---   single slot, so a second drag OVERWRITES the first (that is pre-S30
---   behaviour and is why the S29 release wiring matters). Two same-named
---   casts therefore cannot coexist: at most one capture is ever armed, the
---   first physical card is already stranded by the overwrite, and the match
---   test cannot make that better or worse. What it does guarantee is that
---   the surviving capture is consumed by a resolution of the RIGHT card --
---   which the old code could not promise even for a single cast.
---
--- * AN OLD CAPTURE THAT IS NEVER MATCHED. It stays armed until (a) the next
---   drag overwrites it, or (b) the same seat resolves the same-named card
---   again, which flies the stranded physical card to the discard -- i.e. it
---   cleans up rather than corrupts, and `move_card_to_discard` no-ops if the
---   GUID no longer resolves. NO STALENESS RULE IS ADDED: a timer or a
---   round-stamp would be machinery guarding a window in which the only
---   outcome is a stranded card being tidied away, and it could not be fenced
---   with a spec that goes red without it.
---
---   🔴 AND IT RESTS ON AN INVARIANT THAT LIVES ELSEWHERE -- S30 fix round F5.
---   "Cleans up rather than corrupts" is true only while the stranded card has
---   already left the LOGICAL hand. Every path that arms a capture and then
---   abandons the cast must call `Bridge.release_spell_drop`; if one does not,
---   the later same-seat/same-name resolution moves a card the engine still
---   believes is holdable, which is a permanent logical/physical desync, not a
---   tidy-up. `Phases._action_execute`'s activation-ended branch (`act == nil`)
---   was exactly that path -- it printed the refusal and handed off without
---   releasing -- and it was wired in the same stage that added this bullet.
---   Break that invariant again and this paragraph becomes false, not merely
---   incomplete.
---@param data table|nil on_spell_resolved payload {player_key, card_name, ...}
function Bridge._on_spell_resolved_move_card(data)
    local pending = Bridge._pending_spell_drop
    if not pending or not pending.guid then
        Bridge._pending_spell_drop = nil
        return
    end
    -- 🔴 SCAFFOLDING, KEPT UNDER PROTEST -- S30 fix round F1. A capture armed
    -- by the legacy two-argument call has no name to match on, and this branch
    -- gives it the old permissive consume-on-any-resolution behaviour. NO
    -- PRODUCTION CALLER can produce that shape: main._handle_action_card_drop
    -- passes all three arguments. Its only remaining constituency is one spec
    -- that tests the branch itself (spec/s30_drop_paths_spec.lua, "a capture
    -- armed WITHOUT a card name stays permissive"). Delete the wrapper with
    -- that test and the match becomes unconditional, which is what it should
    -- be. See Bridge.capture_spell_drop.
    if pending.card_name then
        data = data or {}
        if data.player_key ~= pending.player_key or data.card_name ~= pending.card_name then
            -- Somebody else's spell (or this player's other spell) resolved
            -- while the drag is in flight. Leave the capture armed.
            return
        end
    end
    Bridge._pending_spell_drop = nil
    Bridge.move_card_to_discard(pending.player_key, pending.guid)
end

---on_card_discarded listener for reactive swifts (Phase 2H-49). The
---proactive spell-drop path captures a physical GUID via
---Bridge.capture_spell_drop and the on_spell_resolved listener consumes
---it. Reactive swifts don't go through a drag-and-drop — the responder
---clicks a HUD button — so the engine fires on_card_discarded with
---source="reactive_swift" and the Bridge looks up the physical card in
---the responder's hand zone by name, with a retry (Bridge.discard_hand_card_with_retry; S193 B17).
---@param data table on_card_discarded payload: {player_key, card_name, source}
function Bridge._on_card_discarded_reactive_swift(data)
    if not data or data.source ~= "reactive_swift" then
        return
    end
    -- S193 (B17): through the retry. The responder may have just dropped the
    -- card back on its hand (or the engine sent it there), so it is still
    -- flying when this runs: the zone reads "not_found", and a single try left
    -- the physical card in the hand bar while State had it in the discard.
    -- The retry re-reads the zone on later ticks and, spent, says so and raises
    -- an attention (Bridge.discard_hand_card_with_retry).
    if Bridge.discard_hand_card_with_retry then
        Bridge.discard_hand_card_with_retry(data.player_key, data.card_name, "Swift")
    end
end

---Re-attach Bridge's persistent Events listeners. Idempotent: each
---registration uses a unique source_id so re-running is safe even when
---Events.reset() hasn't been called. Called once at module load and
---available to test fixtures that run Events.reset() in before_each.
function Bridge.register_event_handlers()
    Events.on("on_spell_resolved", Bridge._on_spell_resolved_move_card, {
        source_id = "bridge_spell_card_to_discard",
        priority = 5,
    })
    Events.on("on_card_discarded", Bridge._on_card_discarded_reactive_swift, {
        source_id = "bridge_reactive_swift_to_discard",
        priority = 5,
    })
    -- S51 CA-36: the physical Initiative token follows the holder.
    Events.on("on_initiative_changed", Bridge._on_initiative_changed, {
        source_id = "bridge_initiative_token",
        priority = 5,
    })
    -- S193 (6.7): the husk tray cue follows the placement stage.
    Events.on("on_placement_stage_change", Bridge._on_placement_stage_husk_cue, {
        source_id = "bridge_husk_tray_cue",
        priority = 5,
    })
    Events.on("on_placement_complete", function()
        Bridge.hide_husk_tray_cue()
    end, {
        source_id = "bridge_husk_tray_cue_done",
        priority = 5,
    })
end

Bridge.register_event_handlers()

---Move a physical card to the player's discard slot. Stacks atop any cards
---already there using a small Y offset based on State.players[pk].discard
---length (the engine list is updated by callers immediately before/after).
---No-op if the card object can't be resolved.
---
---The placement itself is `_place_card_obj_in_discard` -- unlock, lift out of
---the hand zone if that is where the card is, then the smooth move. S41 split
---it out so the deck take core can reach the same destination with an object it
---already holds; the unlock is still load-bearing here for its original reason
---(_park_deployed_card locks every card in the deployed row, and a defeated
---unit's card is exactly one of those).
---@param player_key string
---@param card_guid string|nil
function Bridge.move_card_to_discard(player_key, card_guid)
    if not card_guid or card_guid == "" then
        return
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return
    end
    _place_card_obj_in_discard(player_key, card_obj)
end

---Move a physical card to the player's banish pile. Stacks atop any cards
---already there (Y offset based on State.players[pk].banish length); the
---engine list is updated by callers immediately before/after. No-op if the
---card object can't be resolved. See Bridge.move_card_to_discard for the
---placement shape; Reaper's Edge banishes a defeated unit's card straight out
---of the locked deployed row, which is why the unlock comes first.
---@param player_key string
---@param card_guid string|nil
function Bridge.move_card_to_banish(player_key, card_guid)
    if not card_guid or card_guid == "" then
        return
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return
    end
    _place_card_obj_in_banish(player_key, card_obj)
end

---Unlock a card and send it face-up to `target`.
---
---The unlock is load-bearing and comes FIRST: attachment cards are
---`setLock(true)` roughly 60 frames after they dock, and a locked card
---ignores `setPositionSmooth` outright. Its own pcall, so a card with no
---setLock (a spec mock, an odd object) still gets moved. Shared by both of
---move_attachment_card_to_discard's paths so they cannot drift apart.
---
---**S42: AND THE HAND LIFT, for the same reason `_place_card_obj_on_pile` and
---`_park_deployed_card`'s `lift_first` branch carry it.** A card the TTS hand
---zone owns is re-laid-out by the zone the instant a plain `setPositionSmooth`
---tries to carry it away -- it snaps back into the hand bar and the move
---silently never happens (measured S40). A SCRIPTED deploy leaves the unit's
---card, and the attachment docked 2.5" behind it, inside the seat's hand zone,
---so an attachment discarded from there never moved. That is Stage 3's bot path
---by construction, and it is why this helper now needs the seat: the zone
---membership test is per-seat (S41 review L1-1, pre-existing).
---@param player_key string the seat whose hand zone might own the card
---@param card_obj userdata
---@param target table {x=,y=,z=}
local function _unlock_and_discard(player_key, card_obj, target)
    -- S193 (online fix 2.1): public on the discard pile.
    if Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end
    pcall(function()
        card_obj.setLock(false)
    end)
    if _card_is_in_seat_hand(player_key, card_obj) then
        pcall(function()
            card_obj.setPosition(target)
        end)
    end
    pcall(function()
        card_obj.setPositionSmooth(target)
    end)
    pcall(function()
        card_obj.setRotation({ x = 0, y = 180, z = 0 })
    end)
end

---Move a physical attachment card from its dock under a (possibly defeated)
---unit card to the player's discard pile. Unlocks before moving (attachments
---are locked at equip time). Returns true if a card was found and moved.
---
---TWO paths, in order:
---  1. `card_guid` (S27 B2) — the card the engine bound to this attachment.
---     Exact, so it skips the scan entirely and does not need an anchor.
---  2. the name-and-position scan — the fallback, and it MUST stay. Every
---     save written before S27 carries attachments with no GUIDs at all,
---     `EffectRegistry.equip_attachment` still accepts two-arg calls, and
---     four spell resolvers re-equip without a GUID by design.
---
---Used by the defeat path (combat.lua) — engine state already pushes the
---attachment name into the owner's discard list, but the physical card
---was previously stranded under the now-removed unit card. Phase 2H-46
---live-TTS report 2026-05-21: equipped items remained on the battlefield
---when their carrier was defeated.
---@param player_key string Discard owner
---@param card_name string Attachment card name (drives the scan fallback)
---@param anchor_pos table|nil {x,y,z} array OR {x=,y=,z=} table — the unit
---       card's pre-move position. Attachments are locked, so even after
---       the unit card has been smooth-moved to discard the attachment
---       still sits at this anchor until we move it. Required by the scan;
---       ignored when `card_guid` resolves.
---@param card_guid string|nil GUID of the bound physical card. When it
---       resolves to a live object, that object is moved and nothing is
---       scanned. Falls through to the scan when absent or dead (the card
---       was destroyed, or the binding predates S27).
---@param exclude table|nil S92 fix round: cards the scan must NOT take, keyed by
---       GUID or by object (a set; a list of GUIDs also works) -- the caller
---       passes every card it already moved, because a card mid smooth-move
---       still reads the anchor position and would be found again.
---@return boolean moved
---@return any key the moved card's GUID, or the object itself when its GUID is
---       unreadable -- the key to add to `exclude` for the next call
function Bridge.move_attachment_card_to_discard(player_key, card_name, anchor_pos, card_guid, exclude)
    if type(card_name) ~= "string" or card_name == "" then
        return false
    end
    local discard_pos = DISCARD_POSITIONS[player_key]
    if not discard_pos then
        return false
    end

    local stack = (State.players[player_key] and #State.players[player_key].discard) or 0
    local target = { x = discard_pos[1], y = discard_pos[2] + stack * 0.15, z = discard_pos[3] }

    -- Path 1: the binding. Strictly better than the scan and the whole point
    -- of S27 B2 — the scan is a heuristic over name plus position, and it is
    -- what discarded a NEIGHBOUR's identically-named copy on a live table.
    -- With a GUID there is nothing left to guess, so no tolerance below can
    -- be wrong. Deliberately does NOT re-check the resolved object's name:
    -- the binding is authoritative, and re-deriving the name would put this
    -- path back on the same guess it exists to replace.
    if type(card_guid) == "string" and card_guid ~= "" and getObjectFromGUID then
        local bound = getObjectFromGUID(card_guid)
        if bound then
            _unlock_and_discard(player_key, bound, target)
            return true, card_guid
        end
    end

    -- Path 2: the scan. Needs the anchor; the GUID path above does not, which
    -- is why this check sits here rather than with the argument guards.
    if not anchor_pos then
        return false
    end

    local ax = anchor_pos[1] or anchor_pos.x or 0
    local az = anchor_pos[3] or anchor_pos.z or 0
    -- SPLIT PER AXIS. It used to be one 3.0 box on both, which is now wrong on
    -- both axes at once:
    --
    -- x, too WIDE — a correctness bug, not a cosmetic one. Every unit card of
    -- a seat is pinned in the deployed row on a DEPLOYED_CARD_OFFSET (2.5in)
    -- pitch, and _compute_attachment_target docks items at
    -- RELIC_ATTACH_Z_OFFSET = 2.5 from their own card. So a NEIGHBOUR's item
    -- sits at dx 2.5, dz 2.5 from this card -- inside a 3.0 box on both axes,
    -- permanently, by construction. The scan returns on the first name match
    -- in getAllObjects order, owning two copies of an item is a normal deck,
    -- and consecutive deploys always take consecutive slots: a live probe with
    -- two identically-named items on slots 0 and 1 discarded the SURVIVOR's
    -- card, stranding the dead unit's and leaving the survivor listing an item
    -- whose physical card is gone. 1.2 is half the row pitch less a margin, so
    -- adjacent slots can never both match -- THE ROW PITCH IS A HARD
    -- CONSTRAINT ON THIS NUMBER. Do not widen it back; if the row pitch ever
    -- changes, this must change with it.
    --
    -- z, too NARROW — the pre-existing bug this also fixes, and it was under-
    -- fixed once already. _compute_attachment_target docks the Nth attachment
    -- at RELIC_ATTACH_Z_OFFSET + stack_index * 1.0, with
    -- stack_index = #unit.attachments - 1 -- and that count includes the
    -- RELIC, so the reachable docks are set by Phases._slot_caps, which gives
    -- a Man-at-Arms bearer 2 items + 1 relic. Three attachments, therefore
    -- three docks: dz = 2.5 (first attachment), 3.5 (second) and 4.5 (third,
    -- the second item on a Man-at-Arms bearer holding a relic). TOL_Z = 5.0
    -- reaches ALL THREE, the furthest with 0.5 to spare.
    --
    -- The history, so nobody re-narrows it: the test was `< 3.0`, which found
    -- only the 2.5 dock -- an item at 3.5 or 4.5 was pushed into the logical
    -- discard while its card stayed on the table. 4.0 fixed the 3.5 dock and
    -- left 4.5 out, i.e. the same defect one loadout further out. Widening z
    -- is safe ONLY because TOL_X above is 1.2: the nearest neighbour is a full
    -- row pitch (2.5) away in x, so no z reach can pull a neighbour's dock in.
    --
    -- S99: the docks now run INWARD (dz = 2.5, 1.5, 0.5: Bridge.dock_offset;
    -- 3.5 and 4.5 are inside the table's rim). The box is |dz| < 5.0, so it
    -- still reaches all three, and cards a save left at the old docks.
    local TOL_X = Bridge.ATTACH_SCAN_TOL_X or 1.2
    local TOL_Z = Bridge.ATTACH_SCAN_TOL_Z or 5.0
    local skip = Bridge._exclude_set(exclude)

    local all_objs = getAllObjects() or {}
    for _, obj in ipairs(all_objs) do
        local ok_tag, tag = pcall(function()
            return obj.tag
        end)
        if ok_tag and tag == "Card" then
            local ok_pos, pos = pcall(function()
                return obj.getPosition()
            end)
            if ok_pos and pos and math.abs(pos.x - ax) < TOL_X and math.abs(pos.z - az) < TOL_Z then
                local name = _resolve_card_obj_name(obj)
                if name == card_name then
                    local ok_g, g = pcall(function()
                        return obj.getGUID()
                    end)
                    g = (ok_g and type(g) == "string" and g ~= "") and g or nil
                    if not (skip[obj] or (g and skip[g])) then
                        _unlock_and_discard(player_key, obj, target)
                        return true, g or obj
                    end
                end
            end
        end
    end
    return false
end

---S92 fix round: an exclusion argument as a set. Accepts a set keyed by GUID or
---by object, or a list of GUIDs. Never throws.
---@param exclude table|nil
---@return table set
function Bridge._exclude_set(exclude)
    local skip = {}
    for k, v in pairs(type(exclude) == "table" and exclude or {}) do
        if type(v) == "string" then
            skip[v] = true
        elseif v and type(k) ~= "number" then
            skip[k] = true
        end
    end
    return skip
end

---S92 (RP-10): the dock-scan box of `move_attachment_card_to_discard`, shared
---with `move_attachment_card_to_hand` so the two can never drift. The reasons
---for both numbers (x = half the deployed-row pitch less a margin, so a
---NEIGHBOUR's dock can never match; z = reaches all three docks) are written
---at the discard function's scan.
Bridge.ATTACH_SCAN_TOL_X = 1.2
Bridge.ATTACH_SCAN_TOL_Z = 5.0

---The first loose Card named `card_name` inside the dock box around
---`anchor_pos`, skipping every GUID in `exclude` (a set or a list). Never
---throws.
---@param card_name string
---@param anchor_pos table {x,y,z} array or {x=,y=,z=}
---@param exclude table|nil
---@return any obj, string|nil guid
function Bridge._scan_attachment_card(card_name, anchor_pos, exclude)
    if type(anchor_pos) ~= "table" or type(card_name) ~= "string" then
        return nil, nil
    end
    local skip = Bridge._exclude_set(exclude)
    local ax = anchor_pos[1] or anchor_pos.x or 0
    local az = anchor_pos[3] or anchor_pos.z or 0
    local ok_all, all_objs = pcall(function()
        return getAllObjects and getAllObjects() or {}
    end)
    for _, obj in ipairs((ok_all and type(all_objs) == "table") and all_objs or {}) do
        local ok_tag, tag = pcall(function()
            return obj.tag
        end)
        if ok_tag and tag == "Card" then
            local ok_pos, pos = pcall(function()
                return obj.getPosition()
            end)
            if
                ok_pos
                and type(pos) == "table"
                and math.abs((pos.x or 0) - ax) < Bridge.ATTACH_SCAN_TOL_X
                and math.abs((pos.z or 0) - az) < Bridge.ATTACH_SCAN_TOL_Z
                and _resolve_card_obj_name(obj) == card_name
            then
                local ok_g, g = pcall(function()
                    return obj.getGUID()
                end)
                g = (ok_g and type(g) == "string" and g ~= "") and g or nil
                if not (skip[obj] or (g and skip[g])) then
                    return obj, g
                end
            end
        end
    end
    return nil, nil
end

---S92 (RP-10, class a'): move an attachment's card from its dock into the
---seat's HAND -- the by-name sibling of `move_attachment_card_to_discard`, for
---a kit returned to hand (Decree of Valcaris' refused items, Demanifest).
---
---TWO paths, in order, like the discard sibling:
---  1. `card_guid` -- the bound card, through `Bridge.move_card_to_hand`.
---  2. the name scan at `anchor_pos` (same box, `Bridge.ATTACH_SCAN_TOL_X/Z`),
---     placing through `Bridge._place_card_obj_in_hand`. This is what an
---     UNBOUND item (every Barter / Call to Arms equip is deck-sourced, so it
---     has no GUID) never had: until S92 its card simply stayed on the dock.
---
---🔴 `exclude_guids` IS NOT OPTIONAL IN SPIRIT. Decree's replacement re-equips
---the received kit AT THE SAME ANCHOR (it deploys into the departed ally's
---slot), so a same-name item the replacement KEPT sits in the very box this
---scans: that is the S27 neighbour-copy bug in a new place. The caller passes
---every GUID bound to the replacement (its card and its attachments), and
---every GUID this loop already moved (a moved card is still at the anchor for
---the length of its smooth move).
---@param player_key string the seat whose hand receives the card
---@param card_name string
---@param anchor_pos table|nil the unit card's position, captured BEFORE it flew
---@param card_guid string|nil
---@param exclude_guids table|nil GUIDs (list or set) the scan must never take
---@return boolean moved
---@return any key the card moved: its GUID, or the OBJECT when the GUID is
---  unreadable (S92 fix round) -- add it to `exclude_guids` for the next call
function Bridge.move_attachment_card_to_hand(player_key, card_name, anchor_pos, card_guid, exclude_guids)
    if type(card_name) ~= "string" or card_name == "" then
        return false, nil
    end
    if type(card_guid) == "string" and card_guid ~= "" and Bridge.move_card_to_hand then
        local ok, moved = pcall(Bridge.move_card_to_hand, player_key, card_guid)
        if ok and moved then
            return true, card_guid
        end
    end
    if not anchor_pos then
        return false, nil
    end
    local obj, guid = Bridge._scan_attachment_card(card_name, anchor_pos, exclude_guids)
    if not obj then
        return false, nil
    end
    local ok_place, placed = pcall(Bridge._place_card_obj_in_hand, player_key, obj, guid)
    if ok_place and placed then
        return true, guid or obj
    end
    return false, nil
end
---S98 round 9 / S99: a unit card that RESTS ON THE MAT is lifted over its docks.
---Measured live: a parked unit card settles at y = 0.964 before its lock, and a
---dock target 0.05 under it is under the mat. An item then came to rest in the
---unit card's own plane (0.963: the overlap flickered, the owner: "as if part of
---the bow card went above the unit card"), and a relic on top of it (0.9806,
---tilted 0.6 degrees, covering the unit card's text). The unit card goes up by
---the dock offset and is locked there; the dock is then the mat itself.
---Once: a lifted card reads at the needed height. Shared by all three dock
---paths (move_card_to_attachment_slot, _compute_attachment_target,
---attach_relic_to_unit) -- until S99 only the first had it.
---
---S99: ONE STEP PER ATTACHMENT. The unit card stands `n` steps over the mat for
---`n` attachments; see Bridge.dock_offset for where each dock is under it.
---@param unit table the unit (its attachments give the number of docks)
---@param unit_card userdata|table the unit's physical card
---@param ax number
---@param ay number the card's current height
---@param az number
---@return number ay the height the docks hang from
local function _lift_resting_unit_card(unit, unit_card, ax, ay, az)
    if not unit_card or type(ay) ~= "number" then
        return ay
    end
    local n = math.max(1, (type(unit.attachments) == "table" and #unit.attachments) or 1)
    local need = Bridge.DOCK_FLOOR_Y + n * Bridge.RELIC_ATTACH_Y_OFFSET
    if ay >= need - Bridge.DOCK_LIFT_EPSILON then
        return ay
    end
    pcall(function()
        unit_card.setLock(false)
        unit_card.setPosition({ x = ax, y = need, z = az })
        unit_card.setLock(true)
    end)
    return need
end

---S99: where dock `index` of `count` lies against the unit card: how far BELOW
---it, and how far toward the owner's table edge.
---
---Until S99 every dock was one step under the unit card and each later dock an
---inch further OUT (2.5, 3.5, 4.5). Measured live, neither holds:
---  * the board ends 3.75" behind the card row (ray casts: Board to |z| = 23.5,
---    the table's raised rim from 24.0; the row is at 19.5). A card is 3.5 long,
---    so only the first dock (2.5: its edge at 4.25 = the rim) fits. A relic
---    sent to 3.5 was pushed into the rim and locked at y = 0.779, tilted 7.6
---    degrees, out of sight;
---  * two docked cards overlap, so they cannot share a height: a relic sent to
---    the second dock at mat height came to rest propped on the item, tilted 18
---    degrees at y = 1.26.
---So the docks are a staircase going INWARD and UP: the first attachment lies on
---the mat at 2.5, each later one an inch nearer the unit card and one step
---higher, under the unit card, which stands `count` steps over the mat. Every
---card shows a strip, and a docked card never has to move when another arrives:
---dock 1 of 1 and dock 1 of 3 are the same point.
---@param count integer attachments on the unit
---@param index integer 1-based position of this card in unit.attachments
---@return number drop distance below the unit card
---@return number slide distance toward the owner's edge
function Bridge.dock_offset(count, index)
    count = math.max(1, count or 1)
    index = math.max(1, math.min(index or count, count))
    return (count - index + 1) * Bridge.RELIC_ATTACH_Y_OFFSET,
        Bridge.RELIC_ATTACH_Z_OFFSET - (index - 1) * Bridge.DOCK_PITCH
end

---Move a physical attachment card under the equipped unit's CARD, exactly
---mirroring the relic-attach placement (see Bridge.attach_relic_to_unit):
---slide it along the owner's table edge (-z for player1, +z for player2)
---so a strip of the attachment peeks out from under the unit card. Y sits
---just below the unit card surface (RELIC_ATTACH_Y_OFFSET) so the unit
---card visually overlaps. Rotation matches the unit card's facing so the
---attachment reads as paired. A second item (Man-at-Arms) stacks further
---along the same slide direction.
---
---Resolution path:
---  1. unit.card_guid → physical unit-card position (preferred)
---  2. unit.position → standee on battlefield (legacy fallback)
---No-op when the unit, the attachment card, or the GUID is missing — and
---also, since S28 W1, when the card is ALREADY at the computed target within
---`Bridge.ATTACH_DOCK_EPSILON` on all three axes. That last no-op is a safety
---guard, not an optimisation: see the block comment at the early return.
---@param unit_id string Target unit
---@param card_guid string|nil Physical attachment card GUID
---@param slot_index integer|nil 1-based dock to send the card to, i.e. the
---       card's own position in `unit.attachments`. Omitted, the dock is
---       derived from `#unit.attachments` — which is correct ONLY when this is
---       called exactly once per equip, immediately after that equip, so the
---       count and the new entry's position are the same number. The deploy
---       SWAP satisfies neither condition (both equips land, THEN both moves
---       dispatch), so it names the index explicitly; see S27 C1 in
---       spec/bridge_spec.lua for what the count-derived value does there.
function Bridge.move_card_to_attachment_slot(unit_id, card_guid, slot_index)
    if not card_guid or card_guid == "" then
        return
    end
    local unit = State.units[unit_id]
    if not unit then
        return
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return
    end
    -- S193 (online fix 2.1): an equipped attachment is public on its bearer
    -- (an item dropped out of the hand in an activation, or the deploy equip).
    if Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end

    -- Resolve the dock anchor — prefer the unit card; fall back to the
    -- battlefield standee so legacy / mid-migration state still works.
    local anchor_pos, anchor_rot
    local unit_card = nil
    if unit.card_guid and unit.card_guid ~= "" then
        unit_card = getObjectFromGUID(unit.card_guid)
        if unit_card then
            local ok_p, p = pcall(function()
                return unit_card.getPosition()
            end)
            if ok_p and p then
                anchor_pos = p
            end
            local ok_r, r = pcall(function()
                return unit_card.getRotation()
            end)
            if ok_r and r then
                anchor_rot = r
            end
        end
    end
    if not anchor_pos then
        anchor_pos = unit.position
    end
    if not anchor_pos then
        return
    end

    local ax = anchor_pos[1] or anchor_pos.x or 0
    local ay = anchor_pos[2] or anchor_pos.y or 1.05
    local az = anchor_pos[3] or anchor_pos.z or 0

    -- S98 round 9: a unit card that rests on the mat is lifted over its item
    -- (_lift_resting_unit_card). The target computed from a lifted card is
    -- where the item already lies (the guard below).
    if unit_card and anchor_rot then
        ay = _lift_resting_unit_card(unit, unit_card, ax, ay, az)
    end

    -- player1 sits on -z; their cards face 180 and the slide direction
    -- (toward the table edge) is -z. player2 is the mirror.
    local z_dir = (unit.owner == "player2") and 1 or -1

    -- Pre-equip attachments dictate the stack offset for this new card.
    -- engine state is updated BEFORE this fires (see _deploy_equip_execute),
    -- so the current attachment is already counted — subtract 1 so the
    -- first equipped item sits at the relic-style offset (count_index = 0).
    --
    -- 🔴 That derivation reads the count AT CALL TIME, so it only answers "the
    -- entry this call is about" while the call is the single move that follows a
    -- single equip. A caller that equips twice and then moves twice sees the
    -- same count on both calls and docks both cards on top of each other — and
    -- since the move below unlocks the card for 60 frames, two coincident
    -- UNLOCKED Cards are what TTS auto-groups into a Deck, which loses BOTH
    -- GUID bindings. `slot_index` lets such a caller name the landing position
    -- it already knows.
    local count = (unit.attachments and #unit.attachments) or 1
    local stack_index = math.max(0, count - 1)
    if type(slot_index) == "number" and slot_index >= 1 then
        stack_index = slot_index - 1
    end
    local drop, slide = Bridge.dock_offset(math.max(count, stack_index + 1), stack_index + 1)

    local target = {
        x = ax,
        y = ay - drop,
        z = az + z_dir * slide,
    }

    -- Rotation: match the unit card's facing (player1 = 180, player2 = 0).
    -- If we couldn't read the rotation (legacy fallback), default to
    -- player1's facing.
    local target_rot = { 0, 180, 0 }
    if anchor_rot then
        target_rot = { 0, anchor_rot.y or anchor_rot[2] or 180, 0 }
    elseif unit.owner == "player2" then
        target_rot = { 0, 0, 0 }
    end

    -- 🔴 ALREADY THERE? THEN DO NOTHING — and the "nothing" is the whole point.
    --
    -- Every exit below unlocks the card and only re-locks it 60 frames later,
    -- and two coincident UNLOCKED Cards are what TTS auto-groups into a Deck,
    -- after which getObjectFromGUID answers nil for BOTH bindings and neither
    -- card can be found again. That is not hypothetical here:
    -- `Bridge.attach_relic_to_unit` builds its target as
    -- `{ap.x, ap.y - RELIC_ATTACH_Y_OFFSET, ap.z + z_dir * RELIC_ATTACH_Z_OFFSET}`
    -- with NO index term, and at slot_index 1 (stack_index 0, so the `* 1.0`
    -- term vanishes) the target computed above is byte-identical to it on all
    -- three axes. `EffectRegistry.reflow_attachment_cards` dispatches over
    -- EVERY bound index unconditionally, so a reflow that runs while a relic
    -- is being docked opens both unlock windows on the same point in the same
    -- frame.
    --
    -- So this is a safety guard first and an efficiency one second: it also
    -- removes the pointless 60-frame unlock window on every survivor of a
    -- reflow whose dock did not actually change, which is most of them.
    --
    -- The rotation is skipped with the move deliberately. A card sitting on
    -- this exact point was put there by this function or by
    -- attach_relic_to_unit, both of which take their facing from the same
    -- anchor card — so its rotation is already right, and re-setting it would
    -- cost the unlock this guard exists to avoid.
    --
    -- Returns exactly what the success path returns (nothing), so no caller
    -- can tell "moved" from "was already there".
    --
    -- A card still SMOOTH-MOVING reads its interpolated position here, so a
    -- second dispatch that arrives mid-flight re-issues the move — the safe
    -- direction. And a card skipped while it happens to be passing through
    -- the target is not left unlocked: the dispatch that launched it already
    -- scheduled its own re-lock.
    local ok_cur, cur = pcall(function()
        return card_obj.getPosition()
    end)
    if ok_cur and type(cur) == "table" then
        local cx = cur.x or cur[1]
        local cy = cur.y or cur[2]
        local cz = cur.z or cur[3]
        local eps = Bridge.ATTACH_DOCK_EPSILON
        if
            type(cx) == "number"
            and type(cy) == "number"
            and type(cz) == "number"
            and math.abs(cx - target.x) <= eps
            and math.abs(cy - target.y) <= eps
            and math.abs(cz - target.z) <= eps
        then
            -- 🔴 STILL STRAIGHTEN IT. The guard exists to avoid the UNLOCK, not
            -- the rotation, and skipping both was a real behavioural narrowing
            -- (found by the S28 Wave 1 independent verifier): a docked card a
            -- player has physically picked up and turned would never be
            -- squared again, because every later reflow would take this
            -- early return.
            --
            -- MEASURED IN THE LIVE VM, 2026-08-15, rather than assumed:
            -- `setLock(true)` then `setRotation` on a real Card moved it from
            -- y = 90.0 to y = 180.0. **TTS applies setRotation to a LOCKED
            -- object**, so the straightening costs no unlock, no
            -- setPositionSmooth and no 60-frame re-lock window — i.e. none of
            -- the auto-group-into-a-Deck hazard this guard was added to remove.
            pcall(function()
                card_obj.setRotation(target_rot)
            end)
            return
        end
    end

    pcall(function()
        card_obj.setLock(false)
    end)
    -- S40: a card still OWNED by the seat's hand zone -- a scripted
    -- deploy-equip, the bot's path; a dragged card has already left -- is
    -- re-laid out in the hand the moment a smooth move is issued, and the
    -- 60-frame relock below then locks it THERE. Lift it out instantly first,
    -- the same workaround _park_deployed_card carries. Measured live
    -- 2026-09-14: the scripted equip's card rested at (4.38, 4.10, -28.00)
    -- inside the hand zone while the dock was (-14.00, 0.91, -22.00).
    if _card_is_in_seat_hand(unit.owner, card_obj) then
        pcall(function()
            card_obj.setPosition(target)
        end)
    end
    pcall(function()
        card_obj.setPositionSmooth(target)
    end)
    pcall(function()
        card_obj.setRotation(target_rot)
    end)
    -- Re-lock after the move settles, matching the relic flow so the card
    -- doesn't drift if the unit's card is bumped later.
    if Wait and Wait.frames then
        Bridge._lock_after_frames(card_obj, 60)
    end
end

---Compute the attachment-slot target position + rotation for a unit,
---mirroring the placement used by Bridge.move_card_to_attachment_slot.
---Factored out so move_card_from_discard_to_attachment_slot can also
---compute the takeObject target inline (saves a second hop through
---move_card_to_attachment_slot's getObjectFromGUID lookup for a card
---that doesn't exist as a free object yet — it's still in a Deck).
---@param unit_id string
---@return table|nil {target = {x,y,z}, rotation = {x,y,z}}
function Bridge._compute_attachment_target(unit_id)
    local unit = State.units[unit_id]
    if not unit then
        return nil
    end

    local anchor_pos, anchor_rot
    local unit_card = nil
    if unit.card_guid and unit.card_guid ~= "" then
        unit_card = getObjectFromGUID(unit.card_guid)
        if unit_card then
            local ok_p, p = pcall(function()
                return unit_card.getPosition()
            end)
            if ok_p and p then
                anchor_pos = p
            end
            local ok_r, r = pcall(function()
                return unit_card.getRotation()
            end)
            if ok_r and r then
                anchor_rot = r
            end
        end
    end
    if not anchor_pos then
        anchor_pos = unit.position
    end
    if not anchor_pos then
        return nil
    end

    local ax = anchor_pos[1] or anchor_pos.x or 0
    local ay = anchor_pos[2] or anchor_pos.y or 1.05
    local az = anchor_pos[3] or anchor_pos.z or 0
    -- S99: NOT a pure read any more. Both callers dock a card at the answer at
    -- once, so the unit card is lifted here, as move_card_to_attachment_slot
    -- lifts it (the card taken from a deck box or the discard came to rest in
    -- the unit card's plane otherwise).
    if unit_card and anchor_rot then
        ay = _lift_resting_unit_card(unit, unit_card, ax, ay, az)
    end
    local z_dir = (unit.owner == "player2") and 1 or -1
    local count = math.max(1, (unit.attachments and #unit.attachments) or 1)
    local drop, slide = Bridge.dock_offset(count, count)

    local target = { x = ax, y = ay - drop, z = az + z_dir * slide }
    local target_rot = { 0, 180, 0 }
    if anchor_rot then
        target_rot = { 0, anchor_rot.y or anchor_rot[2] or 180, 0 }
    elseif unit.owner == "player2" then
        target_rot = { 0, 0, 0 }
    end
    return { target = target, rotation = target_rot }
end

---A live object's GUID, or nil. Individually pcall-wrapped because the
---wrapper may belong to a destroyed object, in which case touching ANY field
---faults — and because a MoonSharp zero-return call is "void", not nil, so
---the result has to be type-checked rather than truth-checked.
---@param obj userdata|table|nil
---@return string|nil
local function _obj_guid(obj)
    if not obj then
        return nil
    end
    local ok, guid = pcall(function()
        return obj.getGUID()
    end)
    if ok and type(guid) == "string" and guid ~= "" then
        return guid
    end
    return nil
end

---Find a card by name in `from_player`'s discard pile and dock it under
---the unit card of `unit_id`, mirroring Bridge.move_card_to_attachment_slot.
---Used by Reforge (Phase 2H-46) — equips an item from discard onto an ally.
---Scan/discovery mirrors move_card_from_discard_to_banish (Card free in
---pile vs. card inside a Deck via ContainedObjects + takeObject). Engine
---state (unit.attachments push, discard remove) must run BEFORE this
---fires so the stack offset uses #attachments post-insert.
---
---S27 B2: hands the docked card's GUID back as the SECOND return value so the
---caller can bind it to the attachment it just equipped. Second, not first,
---because existing callers and specs assert the first is `true`.
---@param from_player string Player key whose discard owns the card
---@param card_name string Attachment card name
---@param unit_id string Unit to equip
---@return boolean moved
---@return string|nil card_guid GUID of the card now docked; nil when not moved
function Bridge.move_card_from_discard_to_attachment_slot(from_player, card_name, unit_id)
    if not from_player or type(card_name) ~= "string" or card_name == "" then
        return false
    end
    local discard_pos = DISCARD_POSITIONS[from_player]
    if not discard_pos then
        return false
    end
    local slot = Bridge._compute_attachment_target(unit_id)
    if not slot then
        return false
    end
    local target = slot.target
    local target_rot = slot.rotation
    local TOL_XZ = 2.0

    local candidates = {}
    local all_objs = getAllObjects() or {}
    for _, obj in ipairs(all_objs) do
        local ok_pos, pos = pcall(function()
            return obj.getPosition()
        end)
        if ok_pos and type(pos) == "table" then
            if math.abs(pos.x - discard_pos[1]) < TOL_XZ and math.abs(pos.z - discard_pos[3]) < TOL_XZ then
                local ok_tag, tag = pcall(function()
                    return obj.tag
                end)
                if ok_tag and (tag == "Card" or tag == "Deck") then
                    table.insert(candidates, { obj = obj, tag = tag })
                end
            end
        end
    end

    for _, cand in ipairs(candidates) do
        if cand.tag == "Card" then
            local name = _resolve_card_obj_name(cand.obj)
            if name == card_name then
                pcall(function()
                    cand.obj.setLock(false)
                end)
                pcall(function()
                    cand.obj.setPositionSmooth(target)
                end)
                pcall(function()
                    cand.obj.setRotation(target_rot)
                end)
                if Wait and Wait.frames then
                    Bridge._lock_after_frames(cand.obj, 60)
                end
                return true, _obj_guid(cand.obj)
            end
        else -- Deck
            local ok_data, data = pcall(function()
                return cand.obj.getData()
            end)
            if ok_data and type(data) == "table" and type(data.ContainedObjects) == "table" then
                for _, info in ipairs(data.ContainedObjects) do
                    local name = ""
                    if info.CardID then
                        name = Config.map_card_id(info.CardID, info.CustomDeck) or ""
                    end
                    if name == "" and type(info.Nickname) == "string" then
                        name = info.Nickname
                    end
                    if name == card_name and info.GUID then
                        local taken
                        pcall(function()
                            taken = cand.obj.takeObject({
                                guid = info.GUID,
                                position = target,
                                rotation = target_rot,
                                smooth = true,
                            })
                        end)
                        if taken and Wait and Wait.frames then
                            Bridge._lock_after_frames(taken, 60)
                        end
                        -- takeObject is pcall-wrapped and its result is not
                        -- guaranteed, so fall back to the GUID we asked for.
                        -- TTS preserves a contained object's GUID through
                        -- takeObject, so live the two always agree.
                        local moved_guid = _obj_guid(taken)
                        if not moved_guid and type(info.GUID) == "string" and info.GUID ~= "" then
                            moved_guid = info.GUID
                        end
                        return true, moved_guid
                    end
                end
            end
        end
    end
    return false
end

---How long to wait for TTS to invoke the dock take's callback before giving up
---on it. Same value and same reasoning as Phases' own backstop: long enough
---that a merely slow frame never trips it, short enough that a player does not
---sit in front of a frozen prompt wondering.
local DOCK_TAKE_BACKSTOP_SECONDS = 5

---Pull a named card straight out of a player's DECK BOX and dock it under
---`unit_id`'s unit card. The deck-sourced twin of
---Bridge.move_card_from_discard_to_attachment_slot, and the direction CA-41
---says did not exist.
---
---🔴 WHY THIS COULD NOT JUST BE THE THIRD ARGUMENT TO equip_attachment. The
---ordering is circular: Bridge._compute_attachment_target derives the dock
---offset from `#unit.attachments`, so the EQUIP has to land first, and the card
---is only identified by the move that follows it. Reforge (phases.lua) is
---exactly that shape -- two-arg equip, dock, then
---EffectRegistry.bind_attachment_guid behind a tail-name check. This is Reforge
---with the source pile changed from discard to deck, so ENGINE STATE MUST BE
---UPDATED BEFORE THIS FIRES, the same convention the discard twin states.
---
---🔴 THE GUID IS READ OFF ContainedObjects BEFORE THE TAKE, and handed back
---SYNCHRONOUSLY, which is the rule the discard twin already rests on: TTS
---preserves a contained object's GUID through takeObject, so the row's GUID and
---the spawned card's always agree. The caller needs it in the same frame it
---equips, and `_obj_guid(taken)` refines it when TTS does answer.
---
---🔴 takeObject RETURNING nil IS A FAILURE, never a silent success -- S37's
---blocker class: pcall REPORTS A THROW, NOT A DECLINE, so a primitive that only
---pcall-wraps the take reports success on a no-op.
---
---🔴 **A DECK OF ONE CARD IS NOT A DECK, AND THAT IS WHY THIS HAS THREE
---COLLAPSE ARMS** (S42; before that it had only the third, and a tutored equip
---off the last card of a deck therefore docked nothing). The three shapes were
---live-measured on a real 2-card deck for S41 -- `_take_deck_card`'s own doc
---block carries the measurements and the file reference, and this function
---deliberately mirrors its rules rather than inventing new ones:
---
--- * **(i) `_resolve_deck` answers nil** -- a later frame. The Deck's GUID is
---   dead and the last card rests at the home; fall to the lone-Card scan
---   rather than reporting "no deck object", because that card IS the deck.
--- * **(ii) `_resolve_deck` answers a Deck with ZERO rows** -- the DYING
---   wrapper, in the same frame as the take that emptied it. 🔴 A `takeObject`
---   on it throws a CLR NullReferenceException that BYPASSES pcall, so the
---   empty row list must fall to the lone-Card scan and nothing may ever take
---   from it.
--- * **(iii) `_resolve_deck` answers something that is not a Deck** -- the
---   pre-existing arm, kept.
---
---All three share ONE move step, and on every one the deck-object cache
---(`Bridge._deck_guids`/`_deck_objects`) is cleared ONLY after the move
---succeeded -- otherwise Bridge._resolve_deck keeps treating a card now docked
---on a unit as this player's deck, and a cleared cache after a move that never
---happened says "this deck no longer exists" about a deck that still does.
---
---The LOCATION of the lone card is `_locate_lone_deck_card`, shared with the
---take core: the home radius, the staged/in-flight/gliding filters and the
---corroboration against the engine's own deck list all live there, once.
---
---`on_done(success)` fires EXACTLY ONCE on every path, from takeObject's own
---callback_function on the success path, so a caller can shuffle once the deck
---box has actually changed. A `Wait.time` backstop covers the callback never
---arriving at all -- G2: pcall catches throws, not silence.
---Never throws.
---@param player_key string
---@param card_name string
---@param unit_id string the unit whose dock the card lands on
---@param on_done? fun(success: boolean) fired once, after TTS confirms the take
---@return boolean moved the take was ISSUED and a GUID is known
---@return string|nil card_guid GUID of the card now docked; nil when not moved
---@return string|nil reason nil on success
function Bridge.take_deck_card_to_attachment_slot(player_key, card_name, unit_id, on_done)
    ---One-shot: takeObject's callback_function, the synchronous refusals and
    ---the backstop can each decide the outcome. `on_done` still fires once.
    local reported = false
    local function finish(success)
        if reported then
            return
        end
        reported = true
        if on_done then
            pcall(on_done, success)
        end
    end

    if type(card_name) ~= "string" or card_name == "" then
        finish(false)
        return false, nil, "no card_name given"
    end

    local slot = Bridge._compute_attachment_target(unit_id)
    if not slot then
        finish(false)
        return false, nil, "no attachment dock for " .. tostring(unit_id)
    end
    local target = slot.target
    local target_rot = slot.rotation

    ---The MOVE the three collapse arms share: a bare Card that IS the deck,
    ---carried straight onto the dock. S42 factored it out of the shape-(iii)
    ---arm below, which was the only one that had it.
    ---
    ---🔴 THE MOVE'S OUTCOME IS CHECKED, and the review round is why. This used
    ---to issue three pcall-wrapped, return-unchecked calls and then report
    ---success UNCONDITIONALLY -- while the sibling Bridge.take_deck_card_to_hand
    ---checks its move's return on exactly the same branch. Reporting success
    ---here binds a GUID to a card that never left the deck position, and the
    ---caller has by then already taken it out of the engine's deck list.
    ---
    ---⚠️ WHAT THIS CANNOT SEE, stated rather than implied: a pcall catches a
    ---THROW, not a DECLINE. TTS refuses transform calls on an object a player is
    ---physically holding and does not raise -- that case still reads as success
    ---here, exactly as it does for every other transform in this file. What is
    ---closed is the asymmetry with the sibling.
    ---@param card_obj userdata the lone Card
    ---@param lone_guid string its GUID, already read
    ---@return boolean moved
    ---@return string|nil guid
    ---@return string|nil reason
    local function dock_lone_card(card_obj, lone_guid)
        pcall(function()
            card_obj.setLock(false)
        end)
        local ok_move = pcall(function()
            card_obj.setPositionSmooth(target)
        end)
        if not ok_move then
            pcall(function()
                card_obj.setLock(true)
            end)
            finish(false)
            return false, nil, "could not move the degenerate deck card onto the dock"
        end
        pcall(function()
            card_obj.setRotation(target_rot)
        end)
        if Wait and Wait.frames then
            Bridge._lock_after_frames(card_obj, 60)
        end
        -- The deck is now empty -- the same invalidation
        -- Bridge.take_deck_card_to_hand makes for the same reason, and ONLY
        -- after the move actually happened.
        Bridge._deck_guids[player_key] = nil
        Bridge._deck_objects[player_key] = nil
        finish(true)
        return true, lone_guid
    end

    local ok_resolve, deck_obj = pcall(Bridge._resolve_deck, player_key)
    if not ok_resolve then
        deck_obj = nil
    end
    if not deck_obj then
        -- Shape (i): a later frame. The box's GUID is dead and the last card is
        -- lying at the home. `Bridge.NO_DECK_REASON .. " for " .. pk` is the
        -- pre-S42 text of this refusal verbatim, now spelled with the constant
        -- the take core uses so the two cannot drift apart.
        local lone, lone_guid, reason =
            _locate_lone_deck_card(player_key, card_name, Bridge.NO_DECK_REASON .. " for " .. tostring(player_key))
        if not lone then
            finish(false)
            return false, nil, reason
        end
        return dock_lone_card(lone, lone_guid)
    end

    local ok_type, deck_type = pcall(function()
        return deck_obj.type
    end)
    if not (ok_type and deck_type == "Deck") then
        -- Shape (iii): a degenerate single-card deck (or an unreadable/stale
        -- wrapper) that the resolve answered directly.
        -- _resolve_card_obj_name is pcall-guarded internally, so this stays
        -- safe even on a genuinely faulted wrapper.
        if _resolve_card_obj_name(deck_obj) ~= card_name then
            finish(false)
            return false, nil, "'" .. card_name .. "' not found in deck"
        end
        local lone_guid = _obj_guid(deck_obj)
        if not lone_guid then
            finish(false)
            return false, nil, "could not read GUID of degenerate deck card"
        end
        return dock_lone_card(deck_obj, lone_guid)
    end

    local ok_data, deck_data = pcall(function()
        return deck_obj.getData()
    end)
    if not ok_data or type(deck_data) ~= "table" or type(deck_data.ContainedObjects) ~= "table" then
        finish(false)
        return false, nil, "could not read deck contents for " .. tostring(player_key)
    end

    local rows = deck_data.ContainedObjects
    local match_guid
    for _, info in ipairs(rows) do
        if _deck_row_name(info) == card_name and type(info.GUID) == "string" and info.GUID ~= "" then
            match_guid = info.GUID
            break
        end
    end
    if not match_guid then
        if #rows == 0 then
            -- Shape (ii). The wrapper is dying; the card it held is already a
            -- loose Card at the home. NOTHING may takeObject from here.
            local lone, lone_guid, reason =
                _locate_lone_deck_card(player_key, card_name, "'" .. card_name .. "' not found in deck")
            if not lone then
                finish(false)
                return false, nil, reason
            end
            return dock_lone_card(lone, lone_guid)
        end
        finish(false)
        return false, nil, "'" .. card_name .. "' not found in deck"
    end

    -- 🔴 TWO ROTATIONS, AND THE SPAWN ONE IS NOT THE DOCK ONE. A deck lies
    -- FACE-DOWN (z = 180), and takeObject needs rotation.y = 90 -- not 180 -- to
    -- spawn a card face-up; y = 180 lands a card showing only its back. This is
    -- the same quirk Bridge.take_deck_card_to_hand and Bridge.draw_relic_to_unit
    -- both record, and the discard-sourced Deck branch of this file spells out
    -- the other side of it ("the discard lies face-UP ... so the card spawns at
    -- its final rotation -- the face-down-deck y = 90 quirk does not apply
    -- here"). It applies HERE, and passing the dock rotation as the spawn
    -- rotation docked every tutored attachment face-down. Caught by the review
    -- round.
    --
    -- The final facing is applied afterwards, which is `_take_container_card`'s
    -- established shape (spawn with the quirk value, then park at `rot`). Safe
    -- next to the 60-frame re-lock: setRotation applies to a LOCKED object --
    -- measured in the live VM 2026-08-15, bridge.lua's already-at-target guard.
    local ok_take, taken = pcall(function()
        return deck_obj.takeObject({
            guid = match_guid,
            position = target,
            rotation = { 0, 90, 0 },
            smooth = true,
            callback_function = function(card)
                finish(card and true or false)
            end,
        })
    end)
    if not ok_take then
        finish(false)
        return false, nil, "takeObject failed: " .. tostring(taken)
    end
    if not taken then
        finish(false)
        return false, nil, "takeObject returned nil for '" .. card_name .. "'"
    end

    -- Square it to the dock's own facing, now that it has spawned face-up.
    pcall(function()
        taken.setRotation(target_rot)
    end)

    -- Re-lock after the move settles, exactly as the discard twin does, so the
    -- card doesn't drift if the unit's card is bumped later.
    if Wait and Wait.frames then
        Bridge._lock_after_frames(taken, 60)
    end

    -- 🔴 SCHEDULED AFTER the take on purpose, so it cannot pre-empt a callback
    -- that lands in-frame: `reported` is already true in that case and this is
    -- a no-op. The latch makes a late real answer and this one mutually
    -- exclusive either way round.
    if not reported and Wait and Wait.time then
        pcall(Wait.time, function()
            if reported then
                return
            end
            if printToAll then
                printToAll(
                    "[Bridge] the dock take for "
                        .. tostring(player_key)
                        .. " never came back from TTS -- treating it as failed so play can continue.",
                    { 1, 0.5, 0.5 }
                )
            end
            finish(false)
        end, DOCK_TAKE_BACKSTOP_SECONDS)
    end

    return true, (_obj_guid(taken) or match_guid)
end

---Put a DOCKED attachment card back into its owner's deck box -- the other
---direction CA-41 needed, and the one Bridge._reinsert_taken_card_into_deck
---could not serve: that helper takes a live card OBJECT that takeObject staged
---above the deck this frame, not the GUID of a card locked onto a unit's dock.
---
---Composed from three separately live-verified halves and introducing no new
---one:
--- * the UNLOCK COMES FIRST and is load-bearing -- attachment cards are
---   setLock(true) roughly 60 frames after they dock, and a locked card ignores
---   setPositionSmooth (and setPosition) outright. Same idiom as
---   `_unlock_and_discard`.
--- * `setPosition` directly ABOVE the deck is the exact configuration
---   putObject's TOP-insert was live-verified in (the 2026-08-04 probe recorded
---   on Bridge._reinsert_taken_card_into_deck).
--- * that helper is then delegated to unchanged, because it already carries the
---   deck unlock/put/relock, the degenerate-`Card` `group()` fallback and the
---   never-strand parking. Its two existing callers ride the same path, so
---   nothing here may change its behaviour.
---
---🔴 VERIFIED BY GUID, NEVER BY COUNT (`_deck_contains_guid`'s own doctrine, and
---the reason this can be the abort trigger). A locked deck swallows putObject
---SILENTLY -- no throw, no false return -- so a count taken a frame apart is
---answering a different question and any other operation in flight corrupts it.
---The caller's ruling is abort-and-keep-the-decks-in-agreement, which only works
---if "it did not land" is reported as failure rather than assumed away.
---
---⚠️ THE UNREADABLE ARM IS REPORTED AS FAILURE, and it is genuinely ambiguous:
---the card may have landed. Reporting success on an unverified move is the
---worse half of the trade -- that is how a later resync deletes a card -- so
---this reports false with its own reason and lets the caller undo the logical
---half. Stated rather than papered over.
---
---🔴 `false` MEANS NOTHING MOVED, and it has to, because that is what every
---caller's rollback acts on. The early refusals return before the card is
---touched at all; the late ones return only after `put_card_back` has restored
---the position and lock it started with. Before the review round they did not,
---so a refused unequip re-equipped the item logically while its physical card
---lay loose over the deck box.
---
---⚠️ THERE IS NO ARM WHERE A `false` LEAVES THE CARD MOVED, and an earlier S44
---draft had one. Once `group()` has answered a Deck the card is INSIDE it and
---both sources are destroyed, so a `false` there would describe nothing that
---exists -- while Barter's `restore_returned` reads it as "nothing moved" and
---re-equips the item onto the ally whose card is now a row in the box: one card
---counted twice, and silent (ruling R-S44-5, review round L1-d18-1). That arm
---now reports SUCCESS and beacons instead. `false` still means NOTHING MOVED,
---on every arm.
---
---🔴 S44 (D-18): A COLLAPSED BOX IS NOW REGROUPED, NOT REFUSED, and this
---reverses the S42 review round's deliberate refusal. That refusal rested on a
---premise -- "group() consumes both objects and leaves nothing to verify
---against" -- which was MEASURED FALSE in the S43 live drive
---(`docs/dev/driving_the_game.md` §4.0.aa): `group({card_a, card_b})` RETURNS
---the new Deck in the SAME frame, type "Deck", quantity 2, with a fresh GUID
---that is neither source's, and both sources resolve to nil from that frame on.
---The return value IS the thing to verify against, so:
--- * `_lone_deck_card_at_home` locates the lone Card NAME-AGNOSTICALLY and
---   applies its own corroboration (the engine listing 2+ cards means that loose
---   card is not the deck, and the refusal stands);
--- * the docked card is unlocked and lifted just above it, exactly as it is
---   lifted above a real box;
--- * `group({card, lone})` is read for its RETURN -- not for the absence of a
---   throw (`_regroup_or_park_taken_card`'s doctrine);
--- * `Bridge.set_deck_object` re-registers the formed deck, because the seat's
---   cached GUID now names a destroyed object and NOTHING else in the engine
---   refreshes it after a regroup;
--- * the verify is the same GUID lookup as always, now against the formed deck
---   -- but it is a BEACON, not a return value (see above), with
---   `formed_deck.getQuantity() >= 2` as the second reading and one amber line
---   when neither can see it. MEASURED on the real table (S44 drive): in the
---   frame of the swap `getQuantity()` answered 0 and both source cards still
---   resolved, because the tutored take re-collapses the formed deck in that
---   same frame; a frame later the returned card was the lone Card at the deck
---   home. The unconfirmed arm is the NORMAL live outcome.
---This is all SYNCHRONOUS (session ruling R-S44-1), so the `(moved, reason)`
---contract is unchanged and neither `Phases.mirror_deck_unequip` nor Barter's
---swap branch needed an edit.
---Never throws.
---@param player_key string deck box that should receive the card
---@param card_guid string GUID of the docked card
---@return boolean moved
---@return string|nil reason nil on success
function Bridge.move_attachment_card_to_deck(player_key, card_guid)
    if type(card_guid) ~= "string" or card_guid == "" then
        return false, "no card GUID given"
    end

    -- Resolved BEFORE anything touches the card: with nothing to receive it --
    -- no box AND no lone card at the home -- unlocking and flinging it at the
    -- origin is strictly worse than leaving it docked.
    local ok_resolve, resolved_deck = pcall(Bridge._resolve_deck, player_key)
    local deck_obj = (ok_resolve and resolved_deck) or nil
    local deck_is_box = false
    if deck_obj then
        local ok_type, deck_type = pcall(function()
            return deck_obj.type
        end)
        deck_is_box = ok_type and deck_type == "Deck"
    end

    -- 🔴 THE COLLAPSE PATH (S44, D-18). Two shapes reach here and both are the
    -- same situation: TTS collapses a one-card remainder into a bare `Card`, so
    -- either the box is GONE (`_resolve_deck` answers nil -- its zone-scan
    -- fallback is Deck-only) or the seat's cached GUID now names that Card.
    -- `_lone_deck_card_at_home` carries the shared rules for treating it AS the
    -- deck, corroboration included, so neither shape gets its own copy.
    local lone
    if not deck_is_box then
        local found, locator_reason = _lone_deck_card_at_home(player_key)
        if not found then
            -- The locator's own wording wins whenever it had one: "there were
            -- candidates and none was usable" and "the engine still lists N
            -- cards" are divergences the caller must report, not the headless
            -- answer. With no wording it had no candidate at all, and the two
            -- original refusal strings are kept for their own shapes.
            if locator_reason then
                return false, locator_reason
            end
            if deck_obj then
                return false, "the deck box has collapsed to a single card, so the move cannot be confirmed"
            end
            return false, Bridge.NO_DECK_REASON .. " for " .. tostring(player_key)
        end
        -- Refused BEFORE the card is touched, because it can never work:
        -- headless busted and any TTS-less host has no `group` at all, and
        -- staging the card over the deck home first would break "false means
        -- nothing moved" for the one situation that is certain to fail.
        if not group then
            return false,
                "there is no group() here, so the lone card at "
                    .. tostring(player_key)
                    .. "'s deck home"
                    .. " cannot be regrouped"
        end
        lone = found
    end

    local card_obj
    local ok_get, resolved = pcall(function()
        return getObjectFromGUID(card_guid)
    end)
    if ok_get then
        card_obj = resolved
    end
    if not card_obj then
        return false, "card " .. tostring(card_guid) .. " is not on the table"
    end
    -- 🔴 NEVER GROUP AN OBJECT WITH ITSELF. `group({c, c})` has no defined
    -- answer, and this is reachable: an attachment whose physical card has been
    -- dragged onto the deck home resolves to the very object the locator picks.
    -- `_regroup_or_park_taken_card` carries the same `lone ~= card_obj` test for
    -- the same reason.
    if lone and card_obj == lone then
        return false,
            "card "
                .. tostring(card_guid)
                .. " IS the lone card at "
                .. tostring(player_key)
                .. "'s deck home, so there is nothing to merge it with"
    end

    -- 🔴 REMEMBER WHERE THE CARD WAS, so a refusal can put it back. Everything
    -- below this line TOUCHES the card, and the two failure arms at the bottom
    -- return AFTER it has been unlocked, staged above the deck and offered to
    -- `putObject`. The caller's rollback reads a `false` here as "nothing
    -- moved" and re-equips the item on that basis -- so without this restore
    -- the item came back onto the unit logically while its physical card lay
    -- loose over the deck box, unlocked and never re-docked. Caught by the
    -- review round; `false` now means what the rollback assumes it means.
    local home_pos
    local ok_home, home = pcall(function()
        return card_obj.getPosition()
    end)
    if ok_home and type(home) == "table" then
        home_pos = { x = home.x or home[1], y = home.y or home[2], z = home.z or home[3] }
    end
    local ok_lock0, home_locked = pcall(function()
        return card_obj.getLock()
    end)
    home_locked = ok_lock0 and home_locked == true

    ---Undo the physical half of this call. Best effort by construction: if the
    ---card has genuinely been consumed into a deck we cannot see, these are
    ---no-ops on a stale wrapper and the pcalls absorb them.
    local function put_card_back()
        if home_pos then
            pcall(function()
                card_obj.setPosition(home_pos)
            end)
        end
        if home_locked then
            pcall(function()
                card_obj.setLock(true)
            end)
        end
    end

    pcall(function()
        card_obj.setLock(false)
    end)

    -- Directly above whatever is going to receive it: the real box, or the lone
    -- Card that IS the box now. Same staging either way -- putObject's TOP-insert
    -- was live-verified in this configuration, and `group` wants the two objects
    -- overlapping.
    local anchor = lone or deck_obj
    local ok_pos, anchor_pos = pcall(function()
        return anchor.getPosition()
    end)
    local stage
    if ok_pos and anchor_pos then
        stage = {
            x = anchor_pos.x or anchor_pos[1] or 0,
            y = (anchor_pos.y or anchor_pos[2] or 1) + 3,
            z = anchor_pos.z or anchor_pos[3] or 0,
        }
    else
        stage = { x = 0, y = 5, z = 0 }
    end
    pcall(function()
        card_obj.setPosition(stage)
    end)

    if lone then
        -- 🔴 THE RETURN IS THE EVIDENCE, NOT THE ABSENCE OF A THROW. `group`
        -- answers the object(s) it created; a call that formed no deck -- the
        -- objects gone, the group refused -- has handled nothing, and reading
        -- `ok_group` alone would report a card into a deck that does not exist.
        local ok_group, formed = pcall(function()
            return group({ card_obj, lone })
        end)
        local formed_deck, detail
        if not ok_group then
            detail = "group() faulted"
        elseif type(formed) ~= "table" or formed[1] == nil then
            detail = "group() formed nothing"
        else
            local ok_ftype, ftype = pcall(function()
                return formed[1].type
            end)
            if ok_ftype and ftype == "Deck" then
                formed_deck = formed[1]
            else
                detail = "group() answered a " .. tostring(ok_ftype and ftype or "?") .. ", not a Deck"
            end
        end
        if not formed_deck then
            put_card_back()
            return false, "regrouping with the lone card failed: " .. tostring(detail)
        end

        -- 🔴 RE-REGISTER BEFORE VERIFYING. The formed deck has a FRESH GUID
        -- (measured: neither source's) and both sources are destroyed, so the
        -- seat's cached deck GUID now names nothing. `_deck_contains_guid`
        -- re-resolves through `Bridge._resolve_deck`, and nothing else in the
        -- engine refreshes the cache after a regroup.
        Bridge.set_deck_object(player_key, formed_deck)

        -- 🔴 PAST THIS LINE THE ANSWER IS `true`, BY CONSTRUCTION (ruling
        -- R-S44-5). `group()` has answered a Deck, so the docked card IS inside
        -- it: the two source objects no longer exist and there is nothing left
        -- that a `false` could describe. Reporting `false` here would be read by
        -- the one production caller chain -- `Phases.mirror_deck_unequip` ->
        -- Barter's `restore_returned` -- as "nothing moved", and it would
        -- re-equip the item onto the ally while its card sits as a row inside
        -- the regrouped box: ONE CARD COUNTED TWICE, the mirror image of CA-41's
        -- deletion, and silent. The verify below is therefore a BEACON, never a
        -- return value.
        --
        -- ⚠️ AND THE UNCONFIRMED ARM IS THE NORMAL LIVE OUTCOME, not an edge.
        -- Measured on the real table in the S44 drive: in the frame of the swap
        -- `formed_deck.getQuantity()` answered 0 and BOTH source cards still
        -- resolved, because the tutored take re-collapses the formed deck in
        -- that same frame; a frame later the returned card was lying at the deck
        -- home as the new lone Card. So "I cannot confirm it in this frame" says
        -- nothing about whether the merge worked, and must not be reported as
        -- failure.
        local confirmed = _deck_contains_guid(player_key, card_guid) == true
        if not confirmed then
            -- Not `present == nil` -- an EMPTY `ContainedObjects` table is
            -- returned as-is by `_deck_contained`, so `_deck_contains_guid`
            -- answers `false` rather than nil for rows TTS has not serialized
            -- yet. That is exactly the shape this fallback exists for, and
            -- gating it on nil skipped it precisely when it was needed (review
            -- round L1-d18-2). A deck formed one statement ago out of two named
            -- objects cannot honestly hold zero rows.
            local ok_qty, qty = pcall(function()
                return formed_deck.getQuantity()
            end)
            confirmed = ok_qty and type(qty) == "number" and qty >= 2
        end
        if not confirmed and printToAll then
            -- ONE line, and it is the only trace this arm leaves. Not an error:
            -- the move is reported as done and the seat is told only that the
            -- engine could not see it land this frame.
            printToAll(
                "[Bridge] merged a card back into "
                    .. tostring(player_key)
                    .. "'s deck by regrouping the last card, but could not confirm it in this frame.",
                { 1, 0.85, 0.4 }
            )
        end
        return true
    end

    Bridge._reinsert_taken_card_into_deck(player_key, card_obj)

    local present = _deck_contains_guid(player_key, card_guid)
    if present == true then
        return true
    end
    put_card_back()
    if present == nil then
        return false, "the deck box could not be read, so the move could not be confirmed"
    end
    return false, "the card did not land in " .. tostring(player_key) .. "'s deck box"
end

---Find a card by name in `from_player`'s discard pile and move it to that
---player's banish slot. Scans all TTS objects near DISCARD_POSITIONS for
---Card/Deck objects; for a Card, matches by resolved name (CardID via
---CARD_ID_MAP, then Nickname); for a Deck, scans ContainedObjects for the
---matching CardID/Nickname and pulls it out via takeObject. Engine state
---lists are expected to be updated by the caller before this fires (so
---the banish y-offset uses #banish post-insert, matching
---Bridge.move_card_to_banish's convention). Returns true on success,
---false if no matching physical card was found.
---@param from_player string Player key whose discard owns the card
---@param card_name string Name of the spell card to move
---@return boolean moved
function Bridge.move_card_from_discard_to_banish(from_player, card_name)
    if not from_player or type(card_name) ~= "string" or card_name == "" then
        return false
    end
    local discard_pos = DISCARD_POSITIONS[from_player]
    local banish_pos = BANISH_POSITIONS[from_player]
    if not discard_pos or not banish_pos then
        return false
    end
    local stack = (State.players[from_player] and #State.players[from_player].banish) or 0
    local target = { x = banish_pos[1], y = banish_pos[2] + stack * 0.15, z = banish_pos[3] }
    local TOL_XZ = 2.0

    -- Collect candidate objects near the discard slot.
    local candidates = {}
    local all_objs = getAllObjects() or {}
    for _, obj in ipairs(all_objs) do
        local ok_pos, pos = pcall(function()
            return obj.getPosition()
        end)
        if ok_pos and type(pos) == "table" then
            if math.abs(pos.x - discard_pos[1]) < TOL_XZ and math.abs(pos.z - discard_pos[3]) < TOL_XZ then
                local ok_tag, tag = pcall(function()
                    return obj.tag
                end)
                if ok_tag and (tag == "Card" or tag == "Deck") then
                    table.insert(candidates, { obj = obj, tag = tag })
                end
            end
        end
    end

    for _, cand in ipairs(candidates) do
        if cand.tag == "Card" then
            local name = _resolve_card_obj_name(cand.obj)
            if name == card_name then
                pcall(function()
                    cand.obj.setPositionSmooth(target)
                    cand.obj.setRotation({ x = 0, y = 0, z = 0 })
                end)
                return true
            end
        else -- Deck
            local ok_data, data = pcall(function()
                return cand.obj.getData()
            end)
            if ok_data and type(data) == "table" and type(data.ContainedObjects) == "table" then
                for _, info in ipairs(data.ContainedObjects) do
                    local name = ""
                    if info.CardID then
                        name = Config.map_card_id(info.CardID, info.CustomDeck) or ""
                    end
                    if name == "" and type(info.Nickname) == "string" then
                        name = info.Nickname
                    end
                    if name == card_name and info.GUID then
                        pcall(function()
                            cand.obj.takeObject({
                                guid = info.GUID,
                                position = target,
                                rotation = { 0, 0, 0 },
                                smooth = true,
                            })
                        end)
                        return true
                    end
                end
            end
        end
    end
    return false
end

---S78 F1 (F-4): move a card named `card_name` from `player_key`'s PHYSICAL
---discard pile into that seat's hand zone -- the discard -> hand mover Salvage
---needs (Reversion and the return_defeated swift move only the logical lists).
---Moved here from effects/pack_spells_b.lua, which had re-implemented this
---file's `_resolve_card_obj_name` / `_deck_row_name` and the pile search of
---`Bridge.move_card_from_discard_to_banish`.
---
---The pile is read through THE pile finder (`Bridge.card_objects_at_anchor`
---on `Bridge.pile_anchor(player_key, "discard")`). A loose Card is named by
---`_resolve_card_obj_name` (CardID first -- relics have empty nicknames --
---then the name) and placed by `Bridge._place_card_obj_in_hand` (the object
---is already in hand here, so `Bridge.move_card_to_hand`'s GUID re-resolve
---would add nothing). A merged pile (a Deck) is searched row by row through
---`_deck_row_name`, the matching row taken by ITS GUID and the taken object
---placed in the take's callback. `guid`, when given, narrows the match to that
---one physical copy. Never throws.
---@param player_key string
---@param card_name string
---@param guid? string one specific copy
---@return boolean|nil moved true moved / dispatched; false a pile exists but no
---  such card is on it; nil nothing to mirror (an empty pile -- a headless
---  fixture: the logical move is the whole move)
function Bridge.move_card_from_discard_to_hand(player_key, card_name, guid)
    if type(player_key) ~= "string" or type(card_name) ~= "string" or card_name == "" then
        return false
    end
    local want = (type(guid) == "string" and guid ~= "") and guid or nil
    local ok, moved = pcall(function()
        local hits = Bridge.card_objects_at_anchor(Bridge.pile_anchor(player_key, "discard"))
        if #hits == 0 then
            return nil
        end
        for _, hit in ipairs(hits) do
            if hit.type == "Card" and _resolve_card_obj_name(hit.obj) == card_name then
                local ok_g, g = pcall(function()
                    return hit.obj.getGUID()
                end)
                g = ok_g and g or nil
                if not want or g == want then
                    return Bridge._place_card_obj_in_hand(player_key, hit.obj, g) == true
                end
            end
        end
        for _, hit in ipairs(hits) do
            if hit.type == "Deck" then
                local ok_data, data = pcall(function()
                    return hit.obj.getData()
                end)
                local rows = ok_data and type(data) == "table" and data.ContainedObjects or nil
                for _, row in ipairs(type(rows) == "table" and rows or {}) do
                    if
                        type(row) == "table"
                        and row.GUID
                        and (not want or row.GUID == want)
                        and _deck_row_name(row) == card_name
                    then
                        local ok_pos, pos = pcall(function()
                            return hit.obj.getPosition()
                        end)
                        local at = (ok_pos and type(pos) == "table") and { x = pos.x, y = (pos.y or 1) + 3, z = pos.z }
                            or { x = 0, y = 3, z = 0 }
                        local row_guid = row.GUID
                        return pcall(function()
                            hit.obj.takeObject({
                                guid = row_guid,
                                position = at,
                                smooth = false,
                                callback_function = function(o)
                                    pcall(Bridge._place_card_obj_in_hand, player_key, o, row_guid)
                                end,
                            })
                        end)
                    end
                end
            end
        end
        return false
    end)
    if not ok then
        return false
    end
    return moved
end

---Return a defeated seeker's card to the player's seeker zone slot. Single
---home slot (a player has exactly one seeker), so no length-based stacking.
---No-op if the card object can't be resolved.
---@param player_key string
---@param card_guid string|nil
function Bridge.move_card_to_seeker_zone(player_key, card_guid)
    if not card_guid or card_guid == "" then
        return
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return
    end
    local base = SEEKER_ZONE_POSITIONS[player_key] or { 0, 0.96, 0 }
    local rot = SEEKER_ZONE_ROTATIONS[player_key] or { 0, 0, 0 }
    -- S193 (online fix 2.1): a seeker in its zone slot is public.
    if Bridge.reveal_card then
        pcall(Bridge.reveal_card, card_obj)
    end
    -- Unlock first — see Bridge.move_card_to_discard. Bridge.place_unit parks
    -- (and now locks) SEEKER cards in the row too; this is the return half of
    -- that round trip.
    pcall(function()
        card_obj.setLock(false)
    end)
    pcall(function()
        card_obj.setPositionSmooth({ x = base[1], y = base[2], z = base[3] })
        card_obj.setRotation({ x = rot[1], y = rot[2], z = rot[3] })
    end)
end

---Position an ALREADY-RESOLVED card object into the player's hand zone and
---record ownership. Split out from Bridge.move_card_to_hand so a caller that
---already holds a live object reference (e.g. the object handed directly to
---a takeObject `callback_function`) can place it without a redundant
---getObjectFromGUID re-resolve -- a freshly spawned object is not
---guaranteed resolvable by GUID in the same synchronous frame it was taken
---(Phase C Task 2 round-1 review finding 1). No-op (returns false) if the
---hand zone can't be resolved or the position/rotation calls fault.
---@param player_key string
---@param card_obj userdata
---@param card_guid string|nil GUID for Bridge._card_owners; skipped (not a failure) when nil/empty.
---@return boolean success
function Bridge._place_card_obj_in_hand(player_key, card_obj, card_guid)
    if not card_obj then
        return false
    end
    -- S193 (online fix 2.1): a card back in a hand needs no engine hide (the
    -- hand bar already shows it to its owner only). Before the zone lookup,
    -- so a missing zone cannot leave the hide on. Every engine return to a
    -- hand lands here (move_card_to_hand, the deck takes).
    -- S193 review R-H1: the hide now stays on for the flight and is lifted
    -- once the card has landed (Bridge._reveal_on_hand_arrival); a card bound
    -- for another seat's hand is revealed at once.
    if Bridge._reveal_on_hand_arrival then
        pcall(Bridge._reveal_on_hand_arrival, player_key, card_obj)
    end
    local hz_guid = Bridge._hand_zone_guids[player_key]
    local hand_zone = hz_guid and getObjectFromGUID(hz_guid) or nil
    if not hand_zone then
        return false
    end
    local ok_pos, hz_pos = pcall(function()
        return hand_zone.getPosition()
    end)
    if not ok_pos or not hz_pos then
        return false
    end
    local rot = HAND_ZONE_ROTATIONS[player_key] or { 0, 0, 0 }
    -- Unlock first — see Bridge.move_card_to_discard. This is the fourth exit
    -- from the (locked) deployed row: Everlasting Heart calls
    -- Bridge.move_card_to_hand on a live unit's card, which lands here.
    pcall(function()
        card_obj.setLock(false)
    end)
    -- 🔴 THE MOVE AND THE ROTATION GET SEPARATE pcalls, AND ONLY THE MOVE DECIDES
    -- THE RETURN -- the same rule, and the same hazard, as
    -- `_place_card_obj_on_pile` (S41 fix round 1, M-8): this return value is what
    -- the shared take core reads, and a card that reached the hand zone and then
    -- faulted on a cosmetic setRotation would read as "the placement failed",
    -- sending `Bridge._reinsert_taken_card_into_deck` after a card already in
    -- flight to the hand. A card facing the wrong way is a nuisance; a card in
    -- two places is a desync.
    local ok_move = pcall(function()
        card_obj.setPositionSmooth({ x = hz_pos.x, y = hz_pos.y + 2, z = hz_pos.z })
    end)
    pcall(function()
        card_obj.setRotation({ x = rot[1], y = rot[2], z = rot[3] })
    end)
    if not ok_move then
        return false
    end
    if type(card_guid) == "string" and card_guid ~= "" then
        Bridge._card_owners[card_guid] = player_key
        -- S92 fix round: the arrival stamp a hand-discard retry reads.
        Bridge._hand_arrival_counter = (Bridge._hand_arrival_counter or 0) + 1
        if type(Bridge._hand_arrival_seq) ~= "table" then
            Bridge._hand_arrival_seq = {}
        end
        Bridge._hand_arrival_seq[card_guid] = Bridge._hand_arrival_counter
    end
    return true
end

---Return a card object to the player's hand zone. Drops the card on the
---zone position face-up; TTS auto-picks it up as a hand card and renders it
---in the owner's hand bar (Hands=true on these zones). Records ownership in
---`Bridge._card_owners` so downstream lookups (discovery, zone events) see
---the new owner. No-op (returns false) if the card or hand zone can't be
---resolved. GUID-based: only safe for a card object already settled/
---registered in the scene (see Bridge._place_card_obj_in_hand for a
---freshly-spawned object handed in directly).
---@param player_key string
---@param card_guid string|nil
---@return boolean success
function Bridge.move_card_to_hand(player_key, card_guid)
    if not card_guid or card_guid == "" then
        return false
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return false
    end
    return Bridge._place_card_obj_in_hand(player_key, card_obj, card_guid)
end

---Move a unit to a new position: update State + smooth-move TTS object.
---@param uid string
---@param dest table {x, y, z} or {[1], [2], [3]}
---@param path table|nil S80 (CP-i): the move's witness path -- the standee
---  follows its waypoints (Bridge.move_standee_along); nil = straight
function Bridge.move_unit(uid, dest, path)
    local unit = State.units[uid]
    if not unit then
        return
    end
    unit.position = dest

    local pos = { x = dest[1] or dest.x or 0, y = dest[2] or dest.y or 1, z = dest[3] or dest.z or 0 }
    Bridge.move_standee_along(unit.guid, pos, path)

    -- If this unit is the activated one, the movement-range circle should
    -- follow the move so the remaining-AP move budget is shown around the
    -- unit's NEW position instead of staying anchored to the start point.
    if Bridge._movement_range and Bridge._movement_range.unit_id == uid then
        Bridge._render_overlays()
    end
end

--- S98 (owner, after the trailer: "It should execute over span of 1.5s always",
--- "every move"): how long a move's glide takes, in seconds of motion after the
--- start pause, whatever the route's length -- speed is length / duration. It
--- replaced S97's 8"/s pace (PATH_GLIDE_INCHES_PER_S) and its 2.5 s ceiling
--- (PATH_GLIDE_MAX_S), which made a short move flash past.
Bridge.PATH_GLIDE_DURATION_S = 1.5
--- S98: a move shorter than this (inches) is not glided at all.
Bridge.PATH_GLIDE_MIN_INCHES = 0.01
--- S97 (owner): how long the standee holds on the origin before it moves, so a
--- released standee does not leap straight into motion.
Bridge.PATH_GLIDE_START_PAUSE_S = 0.35
--- S97: one glide step (seconds): the REDRAW cadence. S98 fix round (review
--- m4, measured live: a Wait.time(0.03) step takes ~36 ms, more under load):
--- a glide's and a claim flight's PROGRESS is the game clock's (Time.time,
--- Bridge._motion_elapsed), so the motion takes its duration in real time at
--- any frame rate; ticks x this is only the fallback where there is no clock
--- that runs (busted's mock, the headless harness).
Bridge.PATH_GLIDE_TICK_S = 0.03
--- S97 review MINOR-5 / verifier N2: the band a glide's height and its final
--- write are clamped into. A human-moved unit's engine position is read at
--- RELEASE (main.lua onObjectDrop), while the standee is still lifted, and a
--- locked standee cannot fall -- so the top of the band caps the lift height to
--- a short drop that gravity settles once the glide unlocks. The bottom is the
--- claim height (where the engine sets a standee down on the mat); a y in
--- between (a standee on a terrain top, measured 1.150) is kept exactly, so a
--- standee is never written inside a terrain piece. x and z are never touched.
Bridge.PATH_GLIDE_TABLE_Y = Bridge.STANDEE_CLAIM_DEFAULT_Y or 1.1
Bridge.PATH_GLIDE_MAX_Y = 1.6
--- S97 review MINOR-2: a hard ceiling on a glide's ticks whatever the tunables
--- say; the glide then ends on `final`, unlocked.
Bridge.PATH_GLIDE_MAX_TICKS = 1000
--- S98 round 2 (owner, on the fluid preview: "I can see individual movement
--- frames"): a glide's and a claim flight's next write is the next RENDERED
--- frame (Wait.frames(fn, 1)). Measured live: TTS drew a frame every 15.6 ms
--- (64 fps) while Wait.time(0.03) fired every 31-38 ms, so the standee moved on
--- every 2nd or 3rd frame, unevenly. False (or no Wait.frames): Wait.time(tick).
Bridge.MOTION_PER_FRAME = true
--- S98 round 2: the frame rate the tick backstop allows for when the motion is
--- written every frame (a 240 Hz monitor stays well inside it).
Bridge.MOTION_MAX_FPS = 300
--- S98 round 2: the smoothed clock goes back to Time.time when it has drifted
--- this far (seconds) from it.
Bridge.SMOOTH_CLOCK_RESYNC_S = 0.03
--- S98 round 3 (owner: "it also freeze-jumps a lot of times"): a frame longer
--- than this (seconds), or than MOTION_HITCH_FACTOR times the recent frame, is
--- a STALL -- the motion clock moves one ordinary frame across it, so a motion
--- holds and continues instead of jumping to catch up. Measured live with a
--- game loaded: TTS stalls ~60 ms every ~6 s and ~150 ms every ~10 s.
Bridge.MOTION_HITCH_S = 0.05
Bridge.MOTION_HITCH_FACTOR = 2.5

---A positive finite number, or `default`.
function Bridge._glide_positive(v, default)
    if type(v) == "number" and v > 0 and v < math.huge then
        return v
    end
    return default
end

--- S98 round 2: the smoothed clock's state (Bridge._clock_now).
Bridge._smooth_clock = Bridge._smooth_clock or {}

---S98 fix round: TTS's game clock (Time.time, seconds; verified live: it
---exists, advances per frame, not within one), or nil. Never throws.
---S98 round 2: SMOOTHED. Time.time is a 32-bit float, so after hours of play
---it is coarse -- measured at 42437 s: frames read 15.6 / 19.5 ms apart while
---Time.delta_time read 16.7 ms each, and a per-frame glide stepped 0.016" to
---0.14" a frame. A reading one frame after the last one advances by
---Time.delta_time instead; a gap of several frames, or drift past
---SMOOTH_CLOCK_RESYNC_S, takes Time.time as it is.
---S98 round 3: a MOTION clock. A stalled frame (past MOTION_HITCH_S and
---MOTION_HITCH_FACTOR x the recent frame) advances it by one recent frame, and
---from then on it runs at Time.time's pace that much behind it (`off`). Every
---reader measures from its own reading of this clock, never against Time.time.
---@return number|nil
function Bridge._clock_now()
    local t, dt = nil, nil
    pcall(function()
        t = Time.time
    end)
    if not (type(t) == "number" and t == t and t > -math.huge and t < math.huge) then
        return nil
    end
    pcall(function()
        dt = Time.delta_time
    end)
    local sc = Bridge._smooth_clock
    if type(dt) ~= "number" or not (dt > 0 and dt < 1) or type(sc.raw) ~= "number" or t < sc.raw then
        sc.raw, sc.t, sc.off, sc.avg = t, t, 0, nil
        return t
    end
    if t ~= sc.raw then
        local gap = t - sc.raw
        local avg = sc.avg or math.min(dt, Bridge._glide_positive(Bridge.MOTION_HITCH_S, 0.05))
        local limit =
            math.max(Bridge._glide_positive(Bridge.MOTION_HITCH_S, 0.05), (Bridge.MOTION_HITCH_FACTOR or 2.5) * avg)
        if gap > limit then
            sc.t = sc.t + avg
            sc.off = t - sc.t
        else
            local target = t - (sc.off or 0)
            local smooth = sc.t + dt
            if gap < 1.5 * dt + 0.008 and math.abs(smooth - target) < Bridge.SMOOTH_CLOCK_RESYNC_S then
                sc.t = smooth
            else
                sc.t = target
            end
            sc.avg = avg * 0.9 + dt * 0.1
        end
        sc.raw = t
    end
    return sc.t
end

---S98 fix round: seconds of motion since `t0` (a Bridge._clock_now reading)
---by the game clock when it has run on since then; otherwise `by_ticks` (no
---clock, or one that does not run -- busted's mock pins Time.time at 0).
---@param t0 number|nil
---@param by_ticks number
---@return number
function Bridge._motion_elapsed(t0, by_ticks)
    if t0 then
        local now = Bridge._clock_now()
        if now and now > t0 then
            return now - t0
        end
    end
    return by_ticks
end

---S98 fix round: the tick-count backstop for one motion of `duration`. With
---the clock driving, a tick lasts at least `tick_s` (S98 round 2: a frame,
---at least 1 / MOTION_MAX_FPS, when the motion is written every frame), so a
---motion needs at most duration / tick + 1 ticks; twice that leaves room for
---a clock that runs slower than the scheduler, and PATH_GLIDE_MAX_TICKS stays
---the hard ceiling.
---@param duration number
---@param tick_s number
---@return number
function Bridge._glide_max_ticks(duration, tick_s)
    local tick = tick_s
    if Bridge._motion_per_frame() then
        tick = math.min(tick_s, 1 / Bridge._glide_positive(Bridge.MOTION_MAX_FPS, 300))
    end
    return math.min(2 * math.ceil(duration / tick) + 2, Bridge._glide_positive(Bridge.PATH_GLIDE_MAX_TICKS, 1000))
end

---S98 round 2: true when a motion's writes may go out every frame. (No
---`type(Wait) == "table"` test: in TTS `Wait` is USERDATA, and that test kept
---every live motion on the 30 ms tick -- measured, 43 of 84 frames moved.)
---@return boolean
function Bridge._motion_per_frame()
    return Bridge.MOTION_PER_FRAME ~= false and Wait ~= nil and Wait.frames ~= nil
end

---S98 round 2: run `fn` at a motion's next write. The next FRAME once the
---game clock has run on since the motion began (`t0`, a Bridge._clock_now
---reading) -- the clock is what times a write-every-frame motion; else after
---`tick_s`, the tick that both schedules and times it where no clock runs
---(busted's mock, the headless harness).
---@param fn function
---@param tick_s number
---@param t0 number|nil
function Bridge._motion_next(fn, tick_s, t0)
    local now = t0 and Bridge._clock_now()
    if now and now > t0 and Bridge._motion_per_frame() then
        Wait.frames(fn, 1)
    else
        Wait.time(fn, tick_s)
    end
end

---S80 verifier (V-1) kept as a counter: one bump per move_standee_along call.
Bridge._path_walk_gen = Bridge._path_walk_gen or {}
---`y` clamped into [PATH_GLIDE_TABLE_Y, PATH_GLIDE_MAX_Y] (nil -> the bottom).
---@param y number|nil
---@return number
function Bridge._glide_y(y)
    local lo = Bridge._glide_positive(Bridge.PATH_GLIDE_TABLE_Y, 1.1)
    local hi = Bridge._glide_positive(Bridge.PATH_GLIDE_MAX_Y, 1.6)
    if hi < lo then
        hi = lo
    end
    if type(y) ~= "number" or y ~= y then
        return lo
    end
    return math.max(lo, math.min(hi, y))
end

---S97: guid -> the standee's walker while a walk is animating or waiting:
---{ busy = true, queue = { {final, path}... }, expect = the latest accepted
---walk's `final` }. A walk that arrives while one is animating is QUEUED and
---starts where the running one ends (review item 3); `expect` is how a queued
---walk's own State write is told apart from State being moved by other means.
---Cleared by Bridge.reset_session_caches (a running chain then stops).
Bridge._standee_walks = Bridge._standee_walks or {}

---S97 review MAJOR-1: true while a walk is animating (or queued) for this
---standee, i.e. while its PHYSICAL position is not the engine's. A reader that
---wants where the unit IS (a death position) uses unit.position instead.
---S98: a claimed standee's flight to its deploy point counts too.
---@param guid string|nil
---@return boolean
function Bridge.standee_in_motion(guid)
    if not guid then
        return false
    end
    local w = Bridge._standee_walks[guid]
    if w ~= nil and w.busy == true then
        return true
    end
    local flights = Bridge._standee_flights
    return (flights ~= nil and flights[guid] ~= nil) or false
end

---S98 fix round (for the bot, which paces its next action on it): true while
---ANY standee is gliding (or has a walk queued) or flying to a claim point.
---@return boolean
function Bridge.any_standee_in_motion()
    for _, w in pairs(Bridge._standee_walks or {}) do
        if w and w.busy == true then
            return true
        end
    end
    return next(Bridge._standee_flights or {}) ~= nil
end

---S98 fix round (review_bridge M1): a player picked this standee up
---(main.lua onObjectPickUp) -- end its glide or claim flight NOW: walker and
---queue dropped, flight dropped, unlocked, and no further write (the pending
---ticks find their entry gone and stop). The engine's State already holds
---the unit's destination; the hand has the model. Never throws.
---@param guid string|nil
---@return boolean stopped true when a walk or a flight was running
function Bridge.stop_standee_motion(guid)
    if not guid then
        return false
    end
    local stopped = false
    if Bridge._standee_walks and Bridge._standee_walks[guid] ~= nil then
        Bridge._standee_walks[guid] = nil
        stopped = true
    end
    if Bridge._standee_flights and Bridge._standee_flights[guid] ~= nil then
        Bridge._standee_flights[guid] = nil
        stopped = true
    end
    if stopped then
        pcall(function()
            Bridge._walk_unlock(Bridge._walk_fetch(guid))
        end)
    end
    return stopped
end

---S97 review MAJOR-2: unit standees are never locked by convention (every
---engine standee mover unlocks first: return_standee_to_origin, the claim and
---release). A glide locks one for its duration, and a save / rewind / script
---reload taken mid-glide would bring it back locked for good. Unlock every
---standee bound to a unit in State. Never throws.
function Bridge.unlock_unit_standees()
    if not getObjectFromGUID then
        return
    end
    for _, u in pairs(State.units or {}) do
        if u.guid then
            pcall(function()
                local o = getObjectFromGUID(u.guid)
                if o and o.setLock then
                    o.setLock(false)
                end
            end)
        end
    end
end

---A unit's engine position as {x, y, z}, read raw (no Movement call, so it
---cannot throw where Movement is stubbed), plus whether State has the unit.
---@param guid string
---@return table|nil pos
---@return boolean present
function Bridge._walk_unit_pos(guid)
    for _, u in pairs(State.units or {}) do
        if u.guid == guid then
            local p = u.position
            if type(p) ~= "table" then
                return nil, true
            end
            local x, y, z = p.x or p[1], p.y or p[2], p.z or p[3]
            if type(x) ~= "number" or type(z) ~= "number" then
                return nil, true
            end
            return { x = x, y = y, z = z }, true
        end
    end
    return nil, false
end

---Drop the standee's walker and leave it, unlocked, where the engine has its
---unit (one smooth move). A unit no longer in State is not moved at all (its
---standee is on its way home). Never throws.
---@param guid string
function Bridge._walk_settle_on_state(guid)
    Bridge._standee_walks[guid] = nil
    pcall(function()
        local obj = Bridge._walk_fetch(guid)
        if not obj then
            return
        end
        Bridge._walk_unlock(obj)
        local pos = Bridge._walk_unit_pos(guid)
        if pos then
            obj.setPositionSmooth({ x = pos.x, y = Bridge._glide_y(pos.y), z = pos.z })
        end
    end)
end

---S97 verifier N3: the hand-over to manual play keeps the table as it is, so a
---walk animating at the click would leave its standee mid-route (and drop its
---queue). Settle every live walker now: unlocked, AT the engine's position
---(setPosition -- the table is about to be the players'), queue dropped. NOT
---called by reset_session_caches: on the new-game path the teardown has
---already sent the standees home, and this would pull them back out.
function Bridge.settle_standee_walks()
    -- S98: a claimed standee still flying lands on its target now, unlocked.
    local flying = {}
    for g, f in pairs(Bridge._standee_flights or {}) do
        flying[#flying + 1] = { guid = g, to = f.to }
    end
    for _, f in ipairs(flying) do
        Bridge._standee_flights[f.guid] = nil
        pcall(function()
            local obj = Bridge._walk_fetch(f.guid)
            if obj then
                Bridge._walk_unlock(obj)
                obj.setPosition({ x = f.to.x, y = f.to.y, z = f.to.z })
            end
        end)
    end
    local guids = {}
    for g in pairs(Bridge._standee_walks or {}) do
        guids[#guids + 1] = g
    end
    for _, g in ipairs(guids) do
        Bridge._standee_walks[g] = nil
        pcall(function()
            local obj = Bridge._walk_fetch(g)
            if not obj then
                return
            end
            Bridge._walk_unlock(obj)
            local pos = Bridge._walk_unit_pos(g)
            if pos then
                obj.setPosition({ x = pos.x, y = Bridge._glide_y(pos.y), z = pos.z })
            end
        end)
    end
end

---How far (x / z, table units) a standee may sit from a position and still
---count as THERE: the onLoad sweep below puts back a standee further off than
---this, and the action-phase drop doors (main.lua) tell a click -- TTS fires a
---pickup and a drop for a plain left-click, which lifts the model but leaves x
---and z -- from a drag by it (review round 3b, 2026-12-08).
Bridge.STANDEE_AT_TOLERANCE = 0.1

---Is `obj` further than Bridge.STANDEE_AT_TOLERANCE from `pos` in x / z?
---nil when either position cannot be read. Never throws.
---@param obj userdata|table
---@param pos table|nil {x, y, z} or { x =, y =, z = }
---@return boolean|nil
function Bridge.standee_off(obj, pos)
    local ok, at = pcall(function()
        return obj.getPosition()
    end)
    if not ok or type(at) ~= "table" or type(pos) ~= "table" then
        return nil
    end
    local ax, az = at.x or at[1], at.z or at[3]
    local px, pz = pos.x or pos[1], pos.z or pos[3]
    if type(ax) ~= "number" or type(az) ~= "number" or type(px) ~= "number" or type(pz) ~= "number" then
        return nil
    end
    local dx, dz = ax - px, az - pz
    local tol = Bridge.STANDEE_AT_TOLERANCE
    return dx * dx + dz * dz > tol * tol
end

---S97 verifier N3: the onLoad sweep. Unlock every bound unit standee (MAJOR-2)
---and, when it is more than 0.1 inch from its unit's engine position (a save
---taken mid-glide brings it back mid-route, State at the end), put it there.
---A standee a walk is animating (a reload shim that kept the VM) is left to its
---walk. Never throws.
function Bridge.reconcile_unit_standees()
    if not getObjectFromGUID then
        return
    end
    for _, u in pairs(State.units or {}) do
        local g = u.guid
        if g and not Bridge.standee_in_motion(g) then
            pcall(function()
                local o = getObjectFromGUID(g)
                if not o then
                    return
                end
                if o.setLock then
                    o.setLock(false)
                end
                local pos = Bridge._walk_unit_pos(g)
                local at = o.getPosition and o.getPosition()
                if not (pos and type(at) == "table") then
                    return
                end
                local ax, az = at.x or at[1], at.z or at[3]
                if type(ax) ~= "number" or type(az) ~= "number" then
                    return
                end
                local dx, dz = ax - pos.x, az - pos.z
                local tol = Bridge.STANDEE_AT_TOLERANCE
                if dx * dx + dz * dz > tol * tol then
                    o.setPosition({ x = pos.x, y = Bridge._glide_y(pos.y), z = pos.z })
                end
            end)
        end
    end
end

--- S185 (F): a standee leaning further than this (degrees off upright, about
--- x or z) when a walk settles has been knocked over.
Bridge.STANDEE_TIP_DEGREES = 8

---Degrees an Euler angle is off 0, in [0, 180].
local function _tilt_of(a)
    if type(a) ~= "number" or a ~= a then
        return 0
    end
    a = a % 360
    if a > 180 then
        a = 360 - a
    end
    return a
end

---S185 (F, owner: "movement of a unit made a standee of another unit fall on
---its side"): stand every deployed unit's standee that is not held, not in a
---walk or a claim flight, and tilted more than STANDEE_TIP_DEGREES about x or
---z back upright (its yaw kept) at its unit's engine position. Never throws.
---@return number fixed how many standees were stood up
function Bridge.upright_tipped_standees()
    if not getObjectFromGUID then
        return 0
    end
    local limit = Bridge.STANDEE_TIP_DEGREES or 8
    local fixed = 0
    for _, u in pairs(State.units or {}) do
        local g = u.guid
        if g and not Bridge.standee_in_motion(g) then
            pcall(function()
                local o = Bridge._walk_fetch(g)
                if not (o and o.getRotation) then
                    return
                end
                local held = o.held_by_color
                if held ~= nil and held ~= "" then
                    return
                end
                local r = o.getRotation()
                if type(r) ~= "table" then
                    return
                end
                local rx, ry, rz = r.x or r[1], r.y or r[2] or 0, r.z or r[3]
                if _tilt_of(rx) <= limit and _tilt_of(rz) <= limit then
                    return
                end
                if o.setRotation then
                    o.setRotation({ x = 0, y = ry, z = 0 })
                end
                local pos = Bridge._walk_unit_pos(g)
                if pos and o.setPosition then
                    o.setPosition({ x = pos.x, y = Bridge._glide_y(pos.y), z = pos.z })
                end
                fixed = fixed + 1
            end)
        end
    end
    return fixed
end

---S185 (F): the check, when a walk settles and no other walk is still
---animating (a neighbour a glide pushed has had the glide's 1.5 s to fall;
---one still falling is caught at the next settle). Run inline, not through
---Wait: the glide's own timing (s97 / s98) owns the scheduler. Never throws.
function Bridge.schedule_upright_check()
    pcall(function()
        if not Bridge.any_standee_in_motion() then
            Bridge.upright_tipped_standees()
        end
    end)
end

---S188 (owner: "Sigrith standee fell when being pushed away"): a push or a
---pull slides the standee with TTS's own unlocked setPositionSmooth
---(Movement._commit_forced_move), which can topple it, and no walk settles
---afterwards. One settle check FORCED_SETTLE_S after the slide began. Never
---throws; without Wait (the harness) nothing is scheduled.
Bridge.FORCED_SETTLE_S = 1.5
function Bridge.upright_after_forced_move()
    pcall(function()
        if not (Wait and Wait.time) then
            return
        end
        Wait.time(function()
            Bridge.schedule_upright_check()
        end, Bridge._glide_positive(Bridge.FORCED_SETTLE_S, 1.5))
    end)
end

---S80 (CA-15, ruling CP-i): animate a standee along a move's witness path
---(Movement.validate_move's `path`) instead of straight through what it went
---round.
---
---S98 (owner: "1.5s always", "every move"): EVERY move is ONE continuous glide
---taking PATH_GLIDE_DURATION_S of motion, whatever its length. The route is
---the path's points (2 points = the straight line); a nil or 1-point path is
---the chord from where the standee physically IS to `final` (when that cannot
---be read: the old single unlock + setPositionSmooth(final)). A move shorter
---than PATH_GLIDE_MIN_INCHES is not glided (unlock + setPositionSmooth).
---
---The glide (S97): the standee is marked in motion (Bridge.standee_in_motion),
---locked, put on path[1] at once (a chord starts where it stands), holds there
---PATH_GLIDE_START_PAUSE_S, then is setPosition'd every PATH_GLIDE_TICK_S to
---the point `length * elapsed / duration` along the polyline at the start
---height -- `elapsed` by the game clock (Bridge._motion_elapsed, S98 fix
---round), so the motion takes `duration` of real time at any frame rate. It
---ends by UNLOCKING, then writing `final` (y clamped by Bridge._glide_y). A
---claim flight still in the air is cancelled first: the move owns the
---standee from here.
---
---A walk for the same standee that arrives while one is animating (a bot's
---next move, any move inside the window) is QUEUED: it starts when the running
---one has ended, from its end, with no pause and no jump.
---
---Safety (S80 verifier V-1): before every write the engine is asked where the
---unit is. Where the latest accepted walk ends -> carry on. Anywhere else (an
---Undo, a push, a defeat: any mover that writes the position without coming
---through here) -> unlock, one smooth move to the engine's position, drop the
---queue, stop. Unit gone -> unlock, stop. The standee itself found away from
---where the walk last put it (a hand; S98 fix round) -> unlock, drop the
---queue, stop, no write; a player's PICKUP ends it the same way at once
---(Bridge.stop_standee_motion from main.lua onObjectPickUp). A destroyed or missing standee stops
---silently. The object is re-fetched by GUID every tick; a throw anywhere in
---a tick ends the walk on `final`, unlocked.
---@param guid string the standee's GUID
---@param final table the destination as the caller would have passed it to setPositionSmooth
---@param path table|nil {x, y, z} waypoints from the start to the destination
function Bridge.move_standee_along(guid, final, path)
    Bridge._path_walk_gen[guid] = (Bridge._path_walk_gen[guid] or 0) + 1
    Bridge.cancel_standee_flight(guid)
    local w = Bridge._standee_walks[guid]
    if w and w.busy then
        table.insert(w.queue, { final = final, path = path })
        w.expect = final
        return
    end
    Bridge._standee_walks[guid] = nil
    Bridge._run_standee_walk(guid, final, path, nil)
end

function Bridge._walk_fetch(guid)
    local obj = getObjectFromGUID and getObjectFromGUID(guid)
    if not obj or (obj.isDestroyed and obj.isDestroyed()) then
        return nil
    end
    return obj
end

function Bridge._walk_unlock(obj)
    if obj and obj.setLock then
        pcall(obj.setLock, false)
    end
end

---Where a standee physically is, as x, y, z (nil when it cannot be read).
---@param obj userdata|nil
---@return number|nil, number|nil, number|nil
function Bridge._walk_live_xyz(obj)
    if not obj then
        return nil
    end
    local x, y, z = nil, nil, nil
    pcall(function()
        x, y, z = Movement.xyz(obj.getPosition())
    end)
    if type(x) ~= "number" or type(z) ~= "number" or x ~= x or z ~= z then
        return nil
    end
    return x, y, z
end

--- S249 (owner: "this movement shouldnt nudge the other unit, its almost
--- falling on side"): a glide may pass another base with no gap (a charge's
--- route round a blocker does), and standees are loose physics objects, so
--- the passing one pushed its neighbour. While a glide runs, every other
--- unit's standee whose base comes within this many inches of the route is
--- held LOCKED, and released when the glide ends.
Bridge.GLIDE_HOLD_MARGIN = 0.3
--- Seconds after a glide's planned end at which its holds are released
--- whatever happened to the glide (the backstop for every early exit).
Bridge.GLIDE_HOLD_TAIL_S = 1.0
---mover guid -> { neighbour guid, ... } this glide locked.
Bridge._glide_holds = Bridge._glide_holds or {}

---Unlock what the glide of `guid` locked (not a standee that is itself in a
---walk or a flight now: that motion owns its lock). Never throws.
---@param guid string
---@param held table|nil release only when this is still the glide's hold list
function Bridge.release_glide_holds(guid, held)
    local list = Bridge._glide_holds[guid]
    if not list or (held ~= nil and list ~= held) then
        return
    end
    Bridge._glide_holds[guid] = nil
    for _, g in ipairs(list) do
        if not Bridge.standee_in_motion(g) then
            pcall(function()
                Bridge._walk_unlock(Bridge._walk_fetch(g))
            end)
        end
    end
end

---Lock the standees beside the route `pts` ({ {x, z}, ... }) of the glide of
---`guid`. Skips a standee that is locked already, held by a player or in
---motion itself. Never throws.
---@param guid string
---@param pts table
---@return table held the list of guids locked (also in Bridge._glide_holds)
function Bridge.hold_glide_neighbours(guid, pts)
    Bridge.release_glide_holds(guid)
    local held = {}
    pcall(function()
        local mover = nil
        for _, u in pairs(State.units or {}) do
            if u.guid == guid then
                mover = u
            end
        end
        if not mover or #pts < 1 then
            return
        end
        local margin = Bridge._glide_positive(Bridge.GLIDE_HOLD_MARGIN, 0.3)
        local mr = Movement.base_radius_of(mover)
        for _, u in pairs(State.units or {}) do
            local g = u.guid
            local ux, uz = Movement.xz(u.position)
            if g and g ~= guid and ux ~= nil and not Bridge.standee_in_motion(g) then
                local reach = mr + Movement.base_radius_of(u) + margin
                local near = false
                for i = 1, math.max(1, #pts - 1) do
                    local a, b = pts[i], pts[i + 1] or pts[i]
                    local dx, dz = b[1] - a[1], b[2] - a[2]
                    local len2 = dx * dx + dz * dz
                    local t = (len2 > 0) and (((ux - a[1]) * dx + (uz - a[2]) * dz) / len2) or 0
                    t = math.max(0, math.min(1, t))
                    local px, pz = a[1] + dx * t - ux, a[2] + dz * t - uz
                    if px * px + pz * pz <= reach * reach then
                        near = true
                        break
                    end
                end
                if near then
                    local o = Bridge._walk_fetch(g)
                    local hand = o and o.held_by_color
                    if o and o.setLock and o.getLock and not o.getLock() and (hand == nil or hand == "") then
                        o.setLock(true)
                        held[#held + 1] = g
                    end
                end
            end
        end
    end)
    Bridge._glide_holds[guid] = held
    return held
end

---One walk. `w` is the walker when this walk came off a queue (nil = fresh).
---@param guid string
---@param final table
---@param path table|nil
---@param w table|nil
function Bridge._run_standee_walk(guid, final, path, w)
    local n = (type(path) == "table") and #path or 0
    local function fetch()
        local ok, obj = pcall(Bridge._walk_fetch, guid)
        return ok and obj or nil
    end
    -- The next queued walk, or the end of the walker.
    local function next_walk()
        if not w or Bridge._standee_walks[guid] ~= w then
            return
        end
        -- S188: read the head before removing it. MoonSharp's table.remove(t, 1)
        -- THROWS on an empty table ("position out of bounds"; Lua 5.2 returns
        -- nil), so every walk with nothing queued ended in the tick's error
        -- path in TTS and the settle check below never ran (measured live:
        -- 11 walks, 0 checks).
        local nxt = w.queue[1]
        if nxt == nil then
            Bridge._standee_walks[guid] = nil
            return
        end
        table.remove(w.queue, 1)
        Bridge._run_standee_walk(guid, nxt.final, nxt.path, w)
    end
    local queued = w ~= nil
    -- The polyline: points and cumulative arc length. A queued walk starts
    -- where the walk before it ended; a fresh one on path[1], or -- a nil /
    -- 1-point path -- where the standee stands (the chord).
    local pts, cum = {}, { 0 }
    local function add(x, z)
        local last = pts[#pts]
        if last and math.abs(last[1] - x) <= 0.01 and math.abs(last[2] - z) <= 0.01 then
            return
        end
        pts[#pts + 1] = { x, z }
        if #pts > 1 then
            local a = pts[#pts - 1]
            local dx, dz = x - a[1], z - a[2]
            cum[#pts] = cum[#pts - 1] + math.sqrt(dx * dx + dz * dz)
        end
    end
    local y0 = nil
    -- Where this walk last put the standee ({x, y, z}; nil = unknown, no
    -- check): a standee found elsewhere was moved by someone else.
    local last = nil
    if queued then
        if w.from then
            add(w.from[1], w.from[2])
        end
        y0 = w.from_y
        last = w.last
    elseif n < 2 then
        local lx, ly, lz = Bridge._walk_live_xyz(fetch())
        if lx == nil then
            -- No start to glide from: the old single smooth move.
            local obj = fetch()
            if obj then
                Bridge._walk_unlock(obj)
                pcall(obj.setPositionSmooth, final)
            end
            return
        end
        add(lx, lz)
        y0 = ly
        last = { lx, ly, lz }
    end
    for i = 1, n do
        local x, _, z = Movement.xyz(path[i])
        if x == nil or z == nil then
            break
        end
        add(x, z)
    end
    local fx, fy, fz = Movement.xyz(final)
    if fx ~= nil and fz ~= nil then
        add(fx, fz)
    end
    if n >= 2 then
        local _, py = Movement.xyz(path[1])
        y0 = py
    end
    y0 = Bridge._glide_y(y0)
    local total = cum[#pts] or 0
    local min_len = Bridge._glide_positive(Bridge.PATH_GLIDE_MIN_INCHES, 0.01)
    if not queued and total < min_len then
        -- Nothing to glide: unlock and settle it where it is going.
        local obj = fetch()
        if obj then
            Bridge._walk_unlock(obj)
            pcall(obj.setPositionSmooth, final)
        end
        return
    end
    if not w then
        w = { busy = true, queue = {}, expect = final }
        Bridge._standee_walks[guid] = w
    end
    local function owned()
        return Bridge._standee_walks[guid] == w
    end
    -- true = carry on; false = stop; a table = stop, after one smooth move to
    -- where the engine now has the unit.
    local function current()
        local ex, ez = Movement.xz(w.expect)
        for _, u in pairs(State.units or {}) do
            if u.guid == guid then
                local ux, uz = Movement.xz(u.position)
                if ux ~= nil and ex ~= nil and math.abs(ux - ex) <= 0.01 and math.abs(uz - ez) <= 0.01 then
                    return true
                end
                return u.position or false
            end
        end
        return false
    end
    local final_at = { x = fx or 0, y = Bridge._glide_y(fy), z = fz or 0 }
    local duration = Bridge._glide_positive(Bridge.PATH_GLIDE_DURATION_S, 1.5)
    local tick_s = Bridge._glide_positive(Bridge.PATH_GLIDE_TICK_S, 0.03)
    local max_ticks = Bridge._glide_max_ticks(duration, tick_s)
    local tol = Bridge._glide_positive(Bridge.STANDEE_CLAIM_FLIGHT_TOLERANCE, 0.05)
    -- The game clock when the motion began (tick 1), for Bridge._motion_elapsed.
    local t0 = nil
    -- `last` came from a write of ours (only a write's read-back arms `taken`).
    local last_written = queued and last ~= nil
    -- One position write; `last` follows only a write that took.
    local function put(obj, p)
        if pcall(obj.setPosition, p) then
            last = { p.x, p.y, p.z }
            last_written = true
        end
    end
    local function point_at(d)
        local seg = 2
        while seg < #pts and cum[seg] < d do
            seg = seg + 1
        end
        local a, b = pts[seg - 1], pts[seg]
        local len = cum[seg] - cum[seg - 1]
        local t = (len > 0) and ((d - cum[seg - 1]) / len) or 1
        return { x = a[1] + (b[1] - a[1]) * t, y = y0, z = a[2] + (b[2] - a[2]) * t }
    end
    -- The walk is over: unlock FIRST (S97 review MAJOR-3 insurance), write
    -- final, start whatever is queued from here.
    local function finish(obj)
        Bridge._walk_unlock(obj)
        Bridge.release_glide_holds(guid)
        last = nil
        put(obj, final_at)
        w.from = { final_at.x, final_at.z }
        w.from_y = final_at.y
        w.last = last
        next_walk()
        -- S185 (F): a neighbour the glide knocked over is stood up again
        Bridge.schedule_upright_check()
    end
    -- Moved by someone else since this walk last wrote it (S98 fix round,
    -- review_bridge M1 backstop: a hand the pickup hook did not see). ARMED
    -- only once the standee has been read back where a write of ours put it:
    -- a model whose position read does not follow our writes (a stale
    -- wrapper, a fixed-position mock) cannot be judged, and is left to the
    -- engine checks as before.
    -- (a queued walk re-arms on its first tick: `last` is the previous end's write)
    local armed = false
    local function taken(obj)
        if not last then
            return false
        end
        local x, y, z = Bridge._walk_live_xyz(obj)
        if x == nil then
            return false
        end
        local off = math.abs(x - last[1]) > tol
            or math.abs(z - last[3]) > tol
            or (type(y) == "number" and type(last[2]) == "number" and math.abs(y - last[2]) > tol)
        if not armed then
            armed = last_written and not off
            return false
        end
        return off
    end
    -- Stopped by the engine: unlock, sync to State (when it has the unit), drop
    -- the queue.
    local function abandon(obj, now)
        Bridge._standee_walks[guid] = nil
        Bridge._walk_unlock(obj)
        Bridge.release_glide_holds(guid)
        if type(now) == "table" then
            local x, y, z = Movement.xyz(now)
            if x ~= nil and z ~= nil then
                pcall(obj.setPositionSmooth, { x = x, y = y or 1, z = z })
            end
        end
        Bridge.schedule_upright_check()
    end
    local step
    -- Tick k is written (k - 1) ticks into the motion, so the standee is on
    -- `final` exactly `duration` after the pause.
    local function tick(k)
        local obj = fetch()
        if not obj then
            if owned() then
                Bridge._standee_walks[guid] = nil
            end
            return
        end
        if not owned() then
            -- A session reset or a pickup dropped the walker. Unlocked, unless
            -- a newer walk or a claim flight owns the standee now.
            if not Bridge.standee_in_motion(guid) then
                Bridge._walk_unlock(obj)
            end
            return
        end
        local now = current()
        if now ~= true then
            abandon(obj, now)
            return
        end
        if taken(obj) then
            -- Someone else has it: leave it to them -- unlocked, queue
            -- dropped, nothing written. State already has the destination.
            Bridge._standee_walks[guid] = nil
            Bridge._walk_unlock(obj)
            return
        end
        if k == 1 then
            t0 = Bridge._clock_now()
        end
        local elapsed = Bridge._motion_elapsed(t0, (k - 1) * tick_s)
        if #pts < 2 or total < min_len or elapsed >= duration - 1e-9 or k >= max_ticks then
            finish(obj)
            return
        end
        -- Tick 1 (elapsed 0) is where the standee already stands: the origin
        -- snap, the chord's start, or the last walk's end. No write.
        if k > 1 then
            put(obj, point_at(total * elapsed / duration))
        end
        Bridge._motion_next(function()
            step(k + 1)
        end, tick_s, t0)
    end
    -- MINOR-3: any throw inside a tick ends the walk, unlocked, where the
    -- engine has the unit (S98: a throw starting a QUEUED walk -- the S97
    -- item-4 case, once behind a straight move's Wait.condition -- lands here
    -- too, so State's spot rather than this walk's final), else on final.
    step = function(k)
        local ok = pcall(tick, k)
        if not ok then
            if owned() then
                Bridge._standee_walks[guid] = nil
            end
            local obj = fetch()
            if obj then
                Bridge._walk_unlock(obj)
                -- (unit gone: its standee is on its way home -- no write)
                local ok_pos, pos, present = pcall(Bridge._walk_unit_pos, guid)
                if ok_pos and pos then
                    pcall(obj.setPosition, { x = pos.x, y = Bridge._glide_y(pos.y), z = pos.z })
                elseif not ok_pos or present then
                    pcall(obj.setPosition, final_at)
                end
            end
        end
    end
    local obj = fetch()
    if not obj then
        Bridge._standee_walks[guid] = nil
        return
    end
    if obj.setLock then
        pcall(obj.setLock, true)
    end
    -- S249: the standees beside the route stay put while this one passes.
    local held = Bridge.hold_glide_neighbours(guid, pts)
    if #held > 0 and Wait and Wait.time then
        local pause = queued and 0 or Bridge._glide_positive(Bridge.PATH_GLIDE_START_PAUSE_S, 0)
        Wait.time(function()
            Bridge.release_glide_holds(guid, held)
        end, pause + duration + Bridge._glide_positive(Bridge.GLIDE_HOLD_TAIL_S, 1.0))
    end
    if queued then
        step(1) -- no pause: it carries on from where the last walk ended
        return
    end
    if n >= 2 and pts[1] then
        put(obj, { x = pts[1][1], y = y0, z = pts[1][2] })
    end
    Wait.time(function()
        step(1)
    end, Bridge._glide_positive(Bridge.PATH_GLIDE_START_PAUSE_S, 0))
end

---S99 F2: the seat that reads (and clicks) what is on the table right now:
---the prompt's seat (a roll prompt names it in context.roll_for), else the
---active seat; the human when that seat is a bot.
---@return string "player1" | "player2"
function Bridge.viewer_seat()
    local d = State.pending_decision
    local pk = (d and ((d.context and d.context.roll_for) or d.player_key)) or State.active_player
    if pk ~= "player1" and pk ~= "player2" then
        pk = "player1"
    end
    if State.is_bot and State.is_bot(pk) then
        local other = (pk == "player1") and "player2" or "player1"
        if not State.is_bot(other) then
            pk = other
        end
    end
    return pk
end

---S99 F2: the `rotation` of a button on `obj` whose text reads upright for
---`viewer_pk`. A TTS object button is drawn in the object's frame, and Red's
---standees stand at yaw 0, Blue's at 180: with no rotation the text faced one
---fixed way per standee (live: Activate upside down on Red's own units).
---Measured: yaw 180 + rotation 0 is upright from the south (Red's) side, so
---the text is upright when yaw + rotation = 180 (player1) or 0 (player2).
---A handle that cannot be read gets the old unrotated button.
---@param obj userdata|nil
---@param viewer_pk string|nil defaults to Bridge.viewer_seat()
---@return table {0, yaw, 0}
function Bridge.button_facing(obj, viewer_pk)
    local yaw = nil
    pcall(function()
        local r = obj.getRotation()
        yaw = tonumber(r.y or r[2])
    end)
    if not yaw then
        return { 0, 0, 0 }
    end
    local want = ((viewer_pk or Bridge.viewer_seat()) == "player2") and 0 or 180
    -- whole degrees: a standee at rest reads 359.98 or 180.02
    local turn = math.floor(((want - yaw) % 360) + 0.5) % 360
    return { 0, turn, 0 }
end

-- =========================================================
-- S193 (online fix 6.11): crowded unit buttons
-- =========================================================
--
-- Every unit button sits over its standee's centre and is 800 x 300 (1.6 x 0.6
-- table units: a button `width` w spans w / 500, measured live in S139), so two
-- standees closer than that showed overlapping Activate / Target buttons whose
-- clicks landed on whichever was drawn on top. A button that would overlap one
-- already painted in the same set is moved toward or away from the viewer by
-- one button height, alternating, up to two steps; past that it stays centred.

---Footprint of one unit button on the table, in table units.
Bridge.UNIT_BUTTON_SPAN_X = 1.6
Bridge.UNIT_BUTTON_SPAN_Z = 0.6
---One spread step (a button height plus a sliver).
Bridge.UNIT_BUTTON_STEP_Z = 0.65

---The local z (in `obj`'s frame) for a button on `obj` that clears every
---footprint in `placed` (a list of {x=, z=} world centres), and records the
---chosen footprint in `placed`. 0 when nothing overlaps, when the standee's
---pose cannot be read, or when it stands side-on (no step along the table's z).
---Never throws.
---@param obj userdata|table
---@param placed table[]
---@return number z
function Bridge._spread_button_z(obj, placed)
    local ok, pos, yaw, scale = pcall(function()
        local p = obj.getPosition()
        local r = obj.getRotation and obj.getRotation() or nil
        local sc = obj.getScale and obj.getScale() or nil
        return p, r and tonumber(r.y or r[2]) or 0, sc and tonumber(sc.z or sc[3]) or 1
    end)
    if not ok or type(pos) ~= "table" then
        return 0
    end
    local px, pz = tonumber(pos.x or pos[1]), tonumber(pos.z or pos[3])
    if not px or not pz then
        return 0
    end
    local c = math.cos(math.rad(yaw or 0)) * ((scale and scale > 0) and scale or 1)
    local step = Bridge.UNIT_BUTTON_STEP_Z
    for _, dz in ipairs({ 0, step, -step, 2 * step, -2 * step }) do
        local clash = false
        for _, q in ipairs(placed) do
            if
                math.abs(q.x - px) < Bridge.UNIT_BUTTON_SPAN_X
                and math.abs(q.z - (pz + dz)) < Bridge.UNIT_BUTTON_SPAN_Z
            then
                clash = true
                break
            end
        end
        if not clash then
            if dz ~= 0 and math.abs(c) < 0.5 then
                break -- side-on: a local z step would move it along x
            end
            table.insert(placed, { x = px, z = pz + dz })
            return dz ~= 0 and (dz / c) or 0
        end
    end
    table.insert(placed, { x = px, z = pz })
    return 0
end

-- =========================================================
-- Owner fix 2026-12-08: the activation marker gives way to a click button
-- =========================================================
--
-- HudCompat's marker ("ACTIVATING" / "ACTIVATED", a do-nothing click) floats
-- at y = 2.9 over the same x and z as these unit buttons (y = 2), so from a
-- top-down camera it covered them: a click on the middle of a Target hit the
-- marker. Every unit-button painter below holds the marker off each standee it
-- puts a button on (HudCompat.hide_label), and Bridge.clear_unit_buttons gives
-- it back (HudCompat.show_label). A painter's own clear defers that give-back
-- to the end of its paint, so a standee that keeps a button through a repaint
-- is never touched.

---Set by Bridge._clear_for_repaint around a painter's own clear: the standees
---that clear took buttons off, to be given their marker back afterwards.
Bridge._marker_repaint = nil

---Hold the activation marker off a standee that now carries a click button.
---@param obj userdata|table
function Bridge._hold_marker(obj)
    if HudCompat and HudCompat.hide_label then
        HudCompat.hide_label(obj)
    end
end

---Give the marker back to each released standee ({ guid, obj }) that is not
---in `keep` (a set of guids that still carry a button). Never raises.
---@param released table[]
---@param keep table<string, boolean>|nil
function Bridge._release_markers(released, keep)
    if not (HudCompat and HudCompat.show_label) then
        return
    end
    for _, r in ipairs(released or {}) do
        if not (keep and keep[r.guid]) then
            if r.obj then
                HudCompat.show_label(r.obj)
            elseif HudCompat.forget_label then
                HudCompat.forget_label(r.guid)
            end
        end
    end
end

---A painter's clear: Bridge.clear_unit_buttons (still THE clear -- stubs of
---it keep working), with the marker give-back deferred to the caller's
---Bridge._end_repaint.
---@return table[] released
function Bridge._clear_for_repaint()
    Bridge._marker_repaint = {}
    local ok, err = pcall(Bridge.clear_unit_buttons)
    local released = Bridge._marker_repaint or {}
    Bridge._marker_repaint = nil
    if not ok then
        error(err, 0)
    end
    return released
end

---The end of a painter: the standees its clear released that carry no button
---now get their marker back. Review round 3b (2026-12-08): every painter runs
---its loop under pcall and calls this whatever the loop did, so a fault
---partway (a createButton on a stale standee) cannot leave the released
---standees without their marker; the fault is then re-raised to the caller,
---as Bridge._clear_for_repaint re-raises its clear's.
---@param released table[]
function Bridge._end_repaint(released)
    local keep = {}
    for _, e in ipairs(Bridge._unit_buttons) do
        if e.guid then
            keep[e.guid] = true
        end
    end
    Bridge._release_markers(released, keep)
end

---Show "Activate" buttons on each activatable unit's TTS model.
---@param pk string Player key
---@param list table[] Array of {unit_id, card_name, guid}
function Bridge.show_activate_buttons(_pk, list)
    local released = Bridge._clear_for_repaint()
    local ok_paint, paint_err = pcall(function()
        local placed = {}
        for _, entry in ipairs(list) do
            local obj = getObjectFromGUID(entry.guid)
            if obj then
                obj.createButton({
                    click_function = "onUnitActivateClick",
                    function_owner = Global,
                    label = "Activate",
                    position = { 0, 2, Bridge._spread_button_z(obj, placed) },
                    rotation = Bridge.button_facing(obj, nil),
                    width = 800,
                    height = 300,
                    font_size = 150,
                    color = { 0.2, 0.6, 0.2, 0.9 },
                    font_color = { 1, 1, 1 },
                    tooltip = "Activate " .. (entry.card_name or entry.unit_id),
                })
                table.insert(
                    Bridge._unit_buttons,
                    { guid = entry.guid, unit_id = entry.unit_id, btn_type = "activate" }
                )
                Bridge._hold_marker(obj)
            end
        end
    end)
    Bridge._end_repaint(released)
    if not ok_paint then
        error(paint_err, 0)
    end
end

---Half the gap between the centres of a split button's two halves (S139).
Bridge.SPLIT_BUTTON_X = 0.42
---How far toward the viewer the halves sit, clear of the standee's own portrait (S139).
Bridge.SPLIT_BUTTON_Z = 0.8

---Show "Target" buttons (red) on enemy units for attack targeting. An entry marked
---`also_ranged` gets two buttons, "Melee" and "Ranged" (S139).
---S242: an entry with attack_type "equip_why" (Bridge.equip_why_entries) is
---a bearer picker's hover area, painted after every real button through
---Bridge._paint_why -- never on a unit that got a real button here.
---@param list table[] Array of {unit_id, card_name, attack_type, label?, button_color?, tooltip?}
---@param btn_type string "attack", "charge" (S237 round 2: the charge aid's buttons), "charge_pick", a skill name ...
function Bridge.show_attack_target_buttons(list, btn_type)
    local released = Bridge._clear_for_repaint()
    local ok_paint, paint_err = pcall(function()
        local placed = {}
        local buttoned = {}
        local areas = {}
        for _, entry in ipairs(list) do
            local unit = State.units[entry.unit_id]
            if entry.attack_type == "equip_why" then
                areas[#areas + 1] = entry
            elseif unit then
                local obj = getObjectFromGUID(unit.guid)
                if obj then
                    local facing = Bridge.button_facing(obj, nil)
                    local name = entry.card_name or entry.unit_id
                    local function paint(label, fn, x, width, font, tip, color, z, scale)
                        local params = {
                            click_function = fn,
                            function_owner = Global,
                            label = label,
                            position = { x, 2, z or 0 },
                            rotation = facing,
                            width = width,
                            height = 300,
                            font_size = font,
                            color = color or { 0.7, 0.1, 0.1, 0.9 },
                            font_color = { 1, 1, 1 },
                            tooltip = tip,
                        }
                        -- S237 round 4: only the Charge buttons carry a scale;
                        -- the rest scale with the standee, as ever.
                        -- 🔴 LIVE 2026-12-13: `scale = scale` with a nil `scale`
                        -- inside the constructor reached TTS as a ZERO scale
                        -- (MoonSharp passes the key), so every Target button
                        -- was created invisible. Busted cannot see this: in
                        -- plain Lua a nil field is simply absent. Set the key
                        -- only when there is a value.
                        if scale ~= nil then
                            params.scale = scale
                        end
                        obj.createButton(params)
                    end
                    if entry.also_ranged then
                        -- S139 (owner, 2026-11-16): "the button split in two
                        -- halves, melee and ranged". Together the halves fill the
                        -- single button's footprint (a button `width` w spans
                        -- w / 500 of the standee's own units; measured live).
                        -- Melee sits on the viewer's left: a button's position is
                        -- in the standee's frame, so the side follows the label's
                        -- turn (button_facing). Ranged is amber, to tell them apart.
                        local side = (math.cos(math.rad(facing[2] or 0)) < 0) and 1 or -1
                        local x = Bridge.SPLIT_BUTTON_X
                        local z = -side * Bridge.SPLIT_BUTTON_Z
                        paint("Melee", "onUnitTargetClick", side * x, 400, 95, "Melee attack " .. name, nil, z)
                        paint(
                            "Ranged",
                            "onUnitTargetRangedClick",
                            -side * x,
                            400,
                            95,
                            "Ranged attack " .. name,
                            { 0.75, 0.4, 0.05, 0.9 },
                            z
                        )
                        -- 6.11: the pair is not moved; it still blocks its spot.
                        pcall(function()
                            local p = obj.getPosition()
                            table.insert(placed, { x = p.x, z = p.z })
                        end)
                    else
                        -- S237 round 2: an entry may carry its own label, colour
                        -- and tooltip (the charge aid's "Charge" buttons).
                        paint(
                            entry.label or "Target",
                            "onUnitTargetClick",
                            0,
                            800,
                            150,
                            entry.tooltip or ((btn_type or "Attack") .. " " .. name),
                            entry.button_color,
                            Bridge._spread_button_z(obj, placed),
                            entry.button_scale and { entry.button_scale, 1, entry.button_scale } or nil
                        )
                    end
                    table.insert(Bridge._unit_buttons, {
                        guid = unit.guid,
                        unit_id = entry.unit_id,
                        attack_type = entry.attack_type,
                        also_ranged = entry.also_ranged or nil,
                        btn_type = btn_type or "attack",
                    })
                    buttoned[entry.unit_id] = true
                    Bridge._hold_marker(obj)
                end
            end
        end
        for _, entry in ipairs(areas) do
            Bridge._paint_why(entry, nil, buttoned)
        end
    end)
    Bridge._end_repaint(released)
    if not ok_paint then
        error(paint_err, 0)
    end
end

---Show "Target" buttons (purple) on units for spell targeting.
---
---🔴 RETURNS THE NUMBER ACTUALLY PAINTED, and the count is load-bearing (S31).
---A unit with no live object -- a logical-only test unit, a standee that has
---not been bound, a GUID that went stale across a re-push -- is SKIPPED here
---silently and BY DESIGN, without throwing. That is fine for an ordinary
---prompt, whose Cancel button is still on screen. It is a FREEZE for a
---`mandatory` slot, where the Cancel is deliberately suppressed and these
---buttons are the only answer surface: zero painted means a prompt with no
---live control at all. `Phases._prompt_spell_target` reads this count and
---un-compels itself when it is 0, so a pcall success flag is NOT enough to
---conclude the picker is answerable.
---@param list table[] Array of {unit_id, card_name}
---@param why table[]|nil S241: Bridge.equip_why_entries for a bearer slot's
---  refused units (Barter / Call to Arms): S242 hover areas, painted after the
---  Target buttons (never on a Target unit); never counted in `painted`
---  (they answer nothing).
---@return integer painted How many Target buttons were actually created
function Bridge.show_spell_target_buttons(list, why)
    local released = Bridge._clear_for_repaint()
    local painted = 0
    local ok_paint, paint_err = pcall(function()
        local placed = {}
        local buttoned = {}
        for _, entry in ipairs(list) do
            local unit = State.units[entry.unit_id]
            if unit then
                local obj = getObjectFromGUID(unit.guid)
                if obj then
                    painted = painted + 1
                    buttoned[entry.unit_id] = true
                    obj.createButton({
                        click_function = "onSpellTargetClick",
                        function_owner = Global,
                        label = "Target",
                        position = { 0, 2, Bridge._spread_button_z(obj, placed) },
                        rotation = Bridge.button_facing(obj, nil),
                        width = 800,
                        height = 300,
                        font_size = 150,
                        color = { 0.5, 0.1, 0.6, 0.9 },
                        font_color = { 1, 1, 1 },
                        tooltip = "Target " .. (entry.card_name or entry.unit_id),
                    })
                    table.insert(Bridge._unit_buttons, {
                        guid = unit.guid,
                        unit_id = entry.unit_id,
                        btn_type = "spell_target",
                    })
                    Bridge._hold_marker(obj)
                end
            end
        end
        for _, entry in ipairs(why or {}) do
            Bridge._paint_why(entry, nil, buttoned)
        end
    end)
    Bridge._end_repaint(released)
    if not ok_paint then
        error(paint_err, 0)
    end
    return painted
end

---Show gold "Claim" buttons on units eligible for relic claiming.
---Deduplicates by unit_id (a unit may be near multiple husks).
---@param pk string Player key
---@param claimable table[] Array of {unit_id, husk_id}
---@param why table[]|nil S241: Bridge.equip_why_entries for the units near a
---  husk that cannot claim: S242 hover areas, painted after the Claim buttons
---  (never on a Claim unit), taking no spot from them
function Bridge.show_claim_buttons(pk, claimable, why)
    local released = Bridge._clear_for_repaint()
    local ok_paint, paint_err = pcall(function()
        -- Deduplicate by unit_id
        local seen = {}
        local placed = {}
        local buttoned = {}
        for _, entry in ipairs(claimable) do
            if not seen[entry.unit_id] then
                seen[entry.unit_id] = true
                local unit = State.units[entry.unit_id]
                if unit and unit.owner == pk then
                    local obj = getObjectFromGUID(unit.guid)
                    if obj then
                        obj.createButton({
                            click_function = "onClaimUnitClick",
                            function_owner = Global,
                            label = "Claim",
                            position = { 0, 2, Bridge._spread_button_z(obj, placed) },
                            rotation = Bridge.button_facing(obj, pk),
                            width = 800,
                            height = 300,
                            font_size = 150,
                            color = { 0.8, 0.6, 0.1, 0.9 },
                            font_color = { 1, 1, 1 },
                            tooltip = "Claim relic with " .. (unit.card_name or entry.unit_id),
                        })
                        table.insert(Bridge._unit_buttons, {
                            guid = unit.guid,
                            unit_id = entry.unit_id,
                            btn_type = "claim",
                        })
                        buttoned[entry.unit_id] = true
                        Bridge._hold_marker(obj)
                    end
                end
            end
        end
        for _, entry in ipairs(why or {}) do
            local unit = State.units[entry.unit_id]
            if unit and unit.owner == pk then
                Bridge._paint_why(entry, pk, buttoned)
            end
        end
    end)
    Bridge._end_repaint(released)
    if not ok_paint then
        error(paint_err, 0)
    end
end

---Show gold "Select" buttons on physical relic display cards.
---Prefers `State.relic_display_guids[name]` (captured at setup by
---Bridge.discover_relic_display) so we never rely on name matching
---across face-up/face-down state or nickname/canonical-name divergence.
---Falls back to a getAllObjects name scan when the GUID map is empty
---(legacy saves predating Phase 2H-31, or discovery-failed sessions);
---that scan resolves by CardID first (S45 / CA-57 — relic cards carry no
---Nickname, so a getName comparison matched nothing).
---@param relic_names string[] Names of relics currently in display
function Bridge.show_relic_display_buttons(relic_names)
    Bridge.clear_unit_buttons()
    -- Always re-discover before showing buttons. GUIDs captured at setup
    -- can go stale when TTS rebuilds object wrappers (locked-card cycles,
    -- physics settles, etc.) — repeating discovery is cheap and means we
    -- never paint a button on a wrapper whose API has been invalidated.
    --
    -- NO ARGUMENT, DELIBERATELY: refresh the GUID and slot bindings, do NOT let
    -- the table rewrite State.relic_display / State.relic_deck. This runs on every
    -- relic prompt render, and a claim's two animations (the claimed card leaving,
    -- the refill arriving) make the board a worse authority than the engine for as
    -- long as they last. See Bridge.discover_relic_display's docstring.
    if Bridge.discover_relic_display then
        Bridge.discover_relic_display()
    end
    local guids = State.relic_display_guids or {}
    local all_objects = nil -- lazy-fetched only if we hit fallback
    for _, relic_name in ipairs(relic_names) do
        local target_obj
        local guid = guids[relic_name]
        if guid then
            local ok, obj = pcall(getObjectFromGUID, guid)
            if ok and obj then
                target_obj = obj
            end
        end
        if not target_obj then
            -- Fallback: scan by name. One-time fetch shared across remaining
            -- relics to avoid quadratic getAllObjects calls. Every accessor
            -- is guarded — a stale userdata returned by getAllObjects can
            -- throw a CLR NRE that bypasses Lua pcall when accessed
            -- directly. `_resolve_card_obj_name` pcalls its own getData /
            -- getName / getNickname reads, so the guard is kept by using it.
            --
            -- CA-57: it also has to resolve by CardID first. Relic cards in
            -- the mod have empty Nicknames, so a bare getName comparison
            -- matched nothing and this fallback painted no buttons at all.
            --
            -- The `.type` gate is not a filter on what may match — every
            -- object is still compared by name below, exactly as before. It
            -- only decides which objects are worth a `getData()` read, because
            -- this loop is O(objects x relics) over the WHOLE scene and
            -- getData on a Deck or a Bag serializes its contents. Same gate, same
            -- accessor, same accepted pair as its own sibling twenty lines down --
            -- `Bridge.discover_relic_display` (bridge.lua:~9520), which carries the
            -- "accept both, `tag` may differ" note. (NOT the discard scan at
            -- ~:4561: that one reads `obj.tag` and accepts `"Card"` only.)
            if not all_objects then
                all_objects = getAllObjects() or {}
            end
            for _, obj in ipairs(all_objects) do
                local ok_type, otype = pcall(function()
                    return obj.type
                end)
                local resolved
                if ok_type and (otype == "Card" or otype == "CardCustom") then
                    resolved = _resolve_card_obj_name(obj)
                else
                    local ok_n, nick = pcall(function()
                        return obj.getName()
                    end)
                    resolved = ok_n and nick or nil
                end
                if resolved == relic_name then
                    target_obj = obj
                    break
                end
            end
        end
        if target_obj then
            -- Confirm the object actually has the API we need before
            -- calling — `getObjectFromGUID` can return a stale wrapper
            -- (object was destroyed or the GUID points at something that
            -- isn't a real GameObject) where method fields are nil even
            -- though the wrapper itself is truthy.
            local ok_btn, err_btn = pcall(function()
                target_obj.createButton({
                    click_function = "onRelicDisplayClick",
                    function_owner = Global,
                    label = "Select",
                    position = { 0, 2, 0 },
                    width = 800,
                    height = 300,
                    font_size = 150,
                    color = { 0.8, 0.6, 0.1, 0.9 },
                    font_color = { 1, 1, 1 },
                    tooltip = "Select " .. relic_name,
                })
            end)
            if not ok_btn then
                if printToAll then
                    printToAll(
                        "[Bridge] Could not place Select button on "
                            .. tostring(relic_name)
                            .. " ("
                            .. tostring(err_btn)
                            .. ")",
                        { 1, 0.7, 0.3 }
                    )
                end
            else
                local ok_g, btn_guid = pcall(function()
                    return target_obj.getGUID()
                end)
                table.insert(Bridge._unit_buttons, {
                    guid = (ok_g and btn_guid) or guid or "",
                    btn_type = "relic_display",
                    relic_name = relic_name,
                })
            end
        end
    end
end

-- =========================================================
-- Relic physical lifecycle (Phase 2H-31)
-- =========================================================

-- Relic card sits "under" the unit card per §12. TTS auto-stacks two
-- cards on physical contact into a deck (and the smaller card vanishes
-- into the deck object visually), so the offset has to be larger than
-- the deployed card's half-extent to keep the two cards visually
-- distinct. Standard TTS card is ~3.5" tall; 3.0" centers them clear of
-- each other while still reading as a paired pair near the unit. Tunable.
Bridge.RELIC_ATTACH_Z_OFFSET = 2.5
Bridge.RELIC_ATTACH_Y_OFFSET = 0.05
-- S99: the height a card lying on the mat reads (measured live: 0.9639 to
-- 0.9641). The last dock is here; a unit card with n attachments stands n
-- RELIC_ATTACH_Y_OFFSET steps over it (_lift_resting_unit_card).
Bridge.DOCK_FLOOR_Y = 0.964
Bridge.DOCK_LIFT_EPSILON = 0.005
-- S99: how much nearer the unit card each later dock lies (Bridge.dock_offset).
Bridge.DOCK_PITCH = 1.0

-- Per-axis slack for "this card is already exactly where I am about to send
-- it" (Bridge.move_card_to_attachment_slot's early return). It is NOT a
-- "roughly the right area" test: it exists only because setPositionSmooth
-- settles to within float noise of the position it was asked for, so an
-- exact-equality check would never fire on a real table. The nearest DISTINCT
-- dock is a full 1.0 away along the slide axis, so there is a 20x margin
-- between "already there" and "one slot out of place" — do not widen this
-- toward that gap.
Bridge.ATTACH_DOCK_EPSILON = 0.05

-- Asymmetric scan bounds around the relic deck used to spot the four
-- face-up display cards at setup. Setup places cards at deck_x with
-- z = deck_z + {3, 6, 9, 12} — they sit in a column on the deck's +z
-- side, aligned in x. A symmetric box wide enough to reach the 4th card
-- (±15) is also wide enough to swallow nearby deployed unit cards or
-- hand-zone cards that happen to sit on the same axis. Tight per-axis
-- bounds keep discovery to its actual placement footprint.
---True while TTS is moving the object along a smooth path (a claim's
---setPositionSmooth, a refill's smooth takeObject). False for a dead handle.
---@param obj any
---@return boolean
local function _relic_obj_in_flight(obj)
    local ok, moving = pcall(function()
        return obj.isSmoothMoving and obj.isSmoothMoving()
    end)
    return ok and moving == true
end

Bridge.RELIC_DISPLAY_SCAN_X_HALF = 3
Bridge.RELIC_DISPLAY_SCAN_Z_MIN = 1
Bridge.RELIC_DISPLAY_SCAN_Z_MAX = 14

---Scan the table for the relic deck's four face-up display cards. For each
---one, record `name → guid` in `State.relic_display_guids` and capture the
---card's table position into `State.relic_display_slots[i]` so a later
---claim can refill that exact slot. No-op outside TTS (no getAllObjects).
---
---🔴 `sync_logical` IS THE DIFFERENCE BETWEEN A REFRESH AND A REWRITE (S45 fix
---round, lens 4 F1 BLOCKER). Only the two SETUP callers pass `true`
---(`Endgame.init_relic_deck` and `Setup.start_standard`'s 30-frame settle
---callback); at that moment the four cards are the only relics on the table and
---the physical layout genuinely IS the authority. `show_relic_display_buttons`
---re-discovers on EVERY render, and it must refresh GUIDs and slots (stale TTS
---wrappers are exactly why it does) while touching neither `State.relic_display`
---nor `State.relic_deck`.
---
---Measured, in a probe that drove `discover -> claim_relic -> discover` against
---the real functions: before CA-57 this whole arm was dead (every relic Nickname
---is empty, so `#found` was 0 in every game and the `== RELIC_DISPLAY_SIZE` gate
---never opened). CA-57 made it live, and a render-time re-sync then reads a board
---MID-ANIMATION — the claimed card is still in the footprint for the rest of the
---frame (`setPositionSmooth`) and the refilled card is in flight at `rel_z = 0`,
---BELOW `RELIC_DISPLAY_SCAN_Z_MIN`, with its row already gone from the deck. So
---one honest claim plus one re-discovery put the claimed relic BACK into
---`State.relic_display` (while the claiming unit still wore it) and deleted the
---refilled one from BOTH the display and the deck — a relic out of engine state
---entirely, including out of `State.snapshot()`. The window is one human click
---wide in play (the unit-button sub-step paints first), and a Stage 3 bot
---resolving prompts programmatically lands in it every time.
---@param sync_logical boolean|nil true ONLY from setup: also rewrite State.relic_display / State.relic_deck
---@return integer found how many display cards the scan resolved
function Bridge.discover_relic_display(sync_logical)
    if not getAllObjects or not getObjectFromGUID then
        return 0
    end
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    if not deck_guid then
        return 0
    end
    local deck_obj = getObjectFromGUID(deck_guid)
    if not deck_obj then
        return 0
    end
    local ok_pos, deck_pos = pcall(function()
        return deck_obj.getPosition()
    end)
    if not ok_pos or not deck_pos then
        return 0
    end
    local dx = deck_pos.x or deck_pos[1] or 0
    local dz = deck_pos.z or deck_pos[3] or 0
    local x_half = Bridge.RELIC_DISPLAY_SCAN_X_HALF
    local z_min = Bridge.RELIC_DISPLAY_SCAN_Z_MIN
    local z_max = Bridge.RELIC_DISPLAY_SCAN_Z_MAX
    -- 🔴 BUILT INTO LOCALS, COMMITTED AT THE END (S45 fix round, lens 5 J3).
    -- These used to be reset to `{}` here and written during the scan, i.e.
    -- OUTSIDE the count gate below — so a scan that found the wrong number of
    -- cards still replaced both maps with whatever it had seen, unconditionally.
    -- Pre-CA-57 that was harmless because the scan always found zero; now that
    -- names resolve, game 2 of a session USED TO find EIGHT (CA-7: nothing
    -- destroyed game 1's relic deck clone or its four display cards -- CLOSED in
    -- S46 by `Setup.teardown_previous_game`, whose relic sweep destroys the whole
    -- relic family by CardID before game 2 clones a new deck; this stays as
    -- defence in depth for a leftover the sweep cannot see). `relic_display_guids` is
    -- keyed by name, so duplicates collide and the surviving GUID depends on
    -- getAllObjects order, and `relic_display_slots` would gain entries 5..8
    -- pointing at game-1 coordinates for `refill_relic_display_slot` to fire a
    -- fresh card at. Locals make the commit ONE decision at the bottom instead of
    -- a side effect of the loop — see it for which way that decision goes, which
    -- is not simply "no".
    local found_guids = {}
    local found = {}
    local moving = 0
    for _, obj in ipairs(getAllObjects()) do
        local ok_type, otype = pcall(function()
            return obj.type
        end)
        -- Accept both "Card" and "CardCustom" — TTS reports the Lua-API
        -- type field as "Card" for both, but `tag` may differ. Belt-and-
        -- braces here means we don't accidentally exclude custom cards.
        if ok_type and (otype == "Card" or otype == "CardCustom") then
            local ok_op, op = pcall(function()
                return obj.getPosition()
            end)
            if ok_op and op then
                local ox = op.x or op[1] or 0
                local oz = op.z or op[3] or 0
                local rel_z = oz - dz
                if math.abs(ox - dx) <= x_half and rel_z >= z_min and rel_z <= z_max then
                    local ok_g, guid = pcall(function()
                        return obj.getGUID()
                    end)
                    local nick = _resolve_card_obj_name(obj)
                    if ok_g and type(nick) == "string" and nick ~= "" and _relic_obj_in_flight(obj) then
                        moving = moving + 1
                    end
                    if ok_g and type(nick) == "string" and nick ~= "" then
                        -- 🔴 NAMED BY CardID, NOT BY NICKNAME (S45 / CA-57).
                        -- Measured live 2026-09-26 on a fresh game driven
                        -- through the mod's own startup chain: EVERY relic
                        -- card in the mod carries an EMPTY Nickname. Its
                        -- name exists only as `getData().CardID`, which
                        -- `_resolve_card_obj_name` maps through
                        -- `Config.map_card_id` (CARD_ID_MAP) before falling
                        -- back to getName / getNickname.
                        --
                        -- This used to read `obj.getName()` and require it
                        -- non-empty, so it found ZERO display cards: the
                        -- RELIC_DISPLAY_SIZE gate below never opened,
                        -- State.relic_display kept init_relic_deck's logical
                        -- shuffle (unrelated to the table), and both
                        -- relic_display_guids and relic_display_slots stayed
                        -- empty — which is why a display claim could not find
                        -- its card and attach_relic_to_unit never ran.
                        --
                        -- There is still NO CARD_DB filter here, for the
                        -- original reason: a face-up Card next to the relic
                        -- deck whose name resolves at all is part of the
                        -- display, and requiring a perfect CARD_DB key match
                        -- left the map empty and forced the fragile
                        -- getAllObjects-by-name fallback in
                        -- show_relic_display_buttons.
                        found_guids[nick] = guid
                        table.insert(found, {
                            guid = guid,
                            name = nick,
                            pos = { x = ox, y = op.y or 1.05, z = oz },
                        })
                    end
                end
            end
        end
    end
    -- Sort by x then z so slot indices are deterministic across reloads.
    table.sort(found, function(a, b)
        if a.pos.x ~= b.pos.x then
            return a.pos.x < b.pos.x
        end
        return a.pos.z < b.pos.z
    end)
    local found_slots = {}
    for i, e in ipairs(found) do
        found_slots[i] = { e.pos.x, e.pos.y, e.pos.z }
    end
    -- COMMIT THE BINDINGS. `<=`, NOT `==`: a display legitimately shrinks when the
    -- relic deck runs dry (15 relics, 4 slots, every claim refills until it
    -- cannot), and a three-card display still has to be clickable.
    --
    -- More than SIZE is evidence of TWO GAMES' cards (audit CA-7), and then it
    -- depends on whether we already hold bindings.
    --
    -- ✅ CA-7 IS CLOSED BY THE S46 TEARDOWN: `Setup.reset_for_new_game` now opens
    -- with `Setup.teardown_previous_game()`, whose relic sweep destroys every
    -- relic Card / Deck on the table (by CardID, via `Bridge.is_relic_object`)
    -- before game 2's start chain clones a fresh relic deck -- so on the normal
    -- game-2 path neither `Endgame.init_relic_deck`'s scan nor the settle hop sees
    -- a game-1 card any more. NO KNOWN PATH reaches this over-count arm after
    -- S46. It STAYS, as defence in depth, for the one shape left: a relic card
    -- IN the scan band that sweep 1 found but refused to destroy (its GUID is in
    -- the teardown's refusal set). (The two shapes an earlier draft of this
    -- comment named cannot reach it: a card at |x| >= 100 is outside the scan
    -- band, and an unmapped relic CardID resolves to no name, so neither is
    -- counted.) The amber beacon is what names it. The history of the arm, as
    -- written while CA-7 was open:
    --
    --   * bindings in hand -- keep them. They name this game's four cards; half of
    --     two games' would be a coin flip per name.
    --   * NO bindings -- commit anyway (S45 fix round 2, NB-2). ⚠️ On the LIVE
    --     game-2 path this arm is NOT reached (re-review 2): `Endgame.init_relic_deck`'s
    --     scan runs while only game 1's four cards are out, finds exactly four
    --     and binds THEM, so the over-count scan that follows takes the arm
    --     above and keeps game 1's bindings. It is kept as the defensive arm
    --     for a game whose earlier scans all missed (spec-covered). This is the case
    --     CA-7 actually produces and the old comment here got it backwards:
    --     `State.init()` (state.lua:171-172) wipes both maps, and
    --     `Setup.reset_for_new_game` runs it at the top of `Setup.start_standard`,
    --     so in game 2 there is nothing to preserve. Keeping `{}` meant every
    --     display claim in game 2 took the unbound arm and no relic card ever
    --     moved. Half of two games' bindings is better than none. It IS only half:
    --     `found_guids` is keyed by NAME, so a relic present in both games binds
    --     whichever copy `getAllObjects` returned last, and the slot map is capped
    --     at the first SIZE of the x-then-z sort so `refill_relic_display_slot`
    --     cannot fire a fresh card at game-1 coordinates. Both halves are
    --     best-effort, which is why the beacon stays amber -- and since S46 an
    --     over-count here means the teardown MISSED something, not that it is
    --     missing.
    local display_size = Config and Config.RELIC_DISPLAY_SIZE
    local over_count = display_size and #found > display_size
    local have_bindings = next(State.relic_display_guids or {}) ~= nil
    if over_count and have_bindings then
        if printToAll then
            printToAll(
                "[Bridge] Relic display scan found "
                    .. tostring(#found)
                    .. " cards where a display holds "
                    .. tostring(display_size)
                    .. " — leaving the existing display bindings alone. A previous game's relic cards are "
                    .. "probably still on the table (audit CA-7); clear them before claiming.",
                { 1, 0.7, 0.3 }
            )
        end
    else
        if over_count then
            -- Cap the slots: entries SIZE+1.. are a previous game's coordinates.
            local capped = {}
            for i = 1, display_size do
                capped[i] = found_slots[i]
            end
            found_slots = capped
            if printToAll then
                printToAll(
                    "[Bridge] Relic display scan found "
                        .. tostring(#found)
                        .. " cards where a display holds "
                        .. tostring(display_size)
                        .. " — binding them anyway, because this game holds no display bindings at all and none "
                        .. "is worse. Names that appear twice COLLIDE in the map, so which copy is bound depends "
                        .. "on object order. A previous game's relic cards are probably still on the table "
                        .. "(audit CA-7); clear them before claiming.",
                    { 1, 0.7, 0.3 }
                )
            end
        end
        -- A SHORT SCAN IS NOT A SHORT DISPLAY (live game on the Workshop release,
        -- 2026-12-03). A render-time scan can run after a claimed card has left
        -- the footprint and before its refill has landed: it finds one card fewer
        -- than the engine's display lists. Committing those positions as the slot
        -- list put `State.relic_display[i]` and `State.relic_display_slots[i]` one
        -- apart, so the next claim's refill was fired at a slot that still held a
        -- card. TTS stacked the two into a Deck, which this scan does not count:
        -- two relics with no button and an empty slot beside them. While a listed
        -- relic is missing from the table and the slot list in hand covers the
        -- display, the slots stand and only the bindings of the cards seen are
        -- refreshed. A display the deck ran dry on lists no missing relic, so it
        -- still commits its shorter list. Spec: s45_ca57 "keeps the slot list
        -- while a refill is in flight".
        local listed = State.relic_display or {}
        local missing = 0
        for _, relic_name in ipairs(listed) do
            if found_guids[relic_name] == nil then
                missing = missing + 1
            end
        end
        local held_slots = State.relic_display_slots or {}
        -- A CARD IN FLIGHT IS NOT AT A SLOT (owner's game on the Mac, 2026-12-10).
        -- A scan can also find the full count while a card is still sliding:
        -- the claimed card on its way out, or the refill on its way in, both
        -- inside the footprint. Its position is a point on its path, and it can
        -- sort into another index. Committing it put a slot where no card rests
        -- and sent a later refill onto a card. While any card found is moving
        -- and a slot list is in hand, the slots stand.
        local short_scan = missing > 0 and #held_slots >= #listed and #held_slots > #found_slots
        local in_flight = moving > 0 and #held_slots > 0
        if not sync_logical and (short_scan or in_flight) then
            State.relic_display_guids = State.relic_display_guids or {}
            for relic_name, guid in pairs(found_guids) do
                State.relic_display_guids[relic_name] = guid
            end
        else
            State.relic_display_guids = found_guids
            State.relic_display_slots = found_slots
        end
    end
    -- Sync logical state from physical: when a full display is found,
    -- physical layout becomes the source of truth for State.relic_display
    -- and State.relic_deck. Endgame.init_relic_deck still seeds these
    -- with a logical shuffle for headless tests; in TTS that shuffle is
    -- thrown away here and replaced with what's actually on the table.
    -- Without this, init_relic_deck and Setup's takeObject loop produce
    -- two independent random orderings — show_relic_display_buttons
    -- iterates State.relic_display and tries to look up GUIDs that
    -- belong to relics still inside the deck, which fail.
    --
    -- SETUP ONLY, via `sync_logical`. See the docstring: at any later moment the
    -- table is a worse authority than the engine, because a claim in progress has
    -- one card in flight and one card not yet moved.
    if sync_logical and display_size and #found == display_size then
        State.relic_display = {}
        for _, e in ipairs(found) do
            table.insert(State.relic_display, e.name)
        end
        State.relic_deck = {}
        local active = getObjectFromGUID(deck_guid)
        if active then
            local ok_d, data = pcall(function()
                return active.getData()
            end)
            if ok_d and data and data.ContainedObjects then
                for _, c in ipairs(data.ContainedObjects) do
                    -- Same CA-57 measurement, one container in: the deck's
                    -- rows carry a CardID and an EMPTY Nickname, so
                    -- `c.Nickname` named nothing and State.relic_deck came
                    -- back empty even when the gate above did open.
                    local row_name = _deck_row_name(c)
                    if row_name ~= "" then
                        table.insert(State.relic_deck, row_name)
                    end
                end
            end
        end
    end
    if printToAll then
        local names = {}
        for _, e in ipairs(found) do
            table.insert(names, e.name)
        end
        printToAll(
            "[Bridge] Relic display discovered: "
                .. tostring(#found)
                .. " card(s)"
                .. (#names > 0 and (" — " .. table.concat(names, ", ")) or ""),
            { 0.6, 0.8, 1 }
        )
    end
    return #found
end

---Which entry of `unit.attachments` is the relic, or nil if none is.
---
---By CARD_DB type, never by position: EffectRegistry.equip_attachment caps a
---unit at one relic, so a type scan has exactly one answer, while "the last
---one" is only right when the equip that produced this call was the most
---recent write to the list. Scanned backwards so a hand-seeded double still
---names the most recently equipped copy.
---@param unit table
---@return number|nil index 1-based index into unit.attachments
local function _relic_attachment_index(unit)
    local names = unit and unit.attachments
    if type(names) ~= "table" then
        return nil
    end
    for i = #names, 1, -1 do
        local card = CARD_DB and CARD_DB[names[i]]
        if card and card.card_type == "relic" then
            return i
        end
    end
    return nil
end

---Bind a physical card GUID to `unit.attachments[index]`, keeping
---`unit.attachment_guids` DENSE and parallel.
---
---Mirrors EffectRegistry's `_guid_list` rather than reaching for it (that one
---is file-local to registry.lua): rebuild `1..#attachments`, "" for unbound,
---then write the one slot. **Never leave a hole.** onSave is
---`JSON.encode(State.serialize())`, and a hole encodes to an array containing
---`null` which, once decoded, makes `#` and `ipairs` STOP at the hole — so a
---unit carrying two items whose first is unbound reads back as carrying one,
---with no error, and `endgame.lua` counts relics by `ipairs(unit.attachments)`.
---
---Only creates the field when there is something real to record, matching
---equip_attachment: a unit that never had a GUID list must not grow one here.
---@param unit table
---@param index number 1-based index into unit.attachments
---@param card_guid string
local function _bind_attachment_guid(unit, index, card_guid)
    local names = unit and unit.attachments
    if type(names) ~= "table" or type(index) ~= "number" then
        return
    end
    if index < 1 or index > #names then
        return
    end
    if type(card_guid) ~= "string" or card_guid == "" then
        return
    end
    local src = unit.attachment_guids or {}
    local out = {}
    for i = 1, #names do
        local g = src[i]
        out[i] = (type(g) == "string") and g or ""
    end
    out[index] = card_guid
    unit.attachment_guids = out
end

---Record the relic's physical card against its position in
---`unit.attachments`, so the deploy swap and the defeat path can move the
---right card without a name-and-position scan.
---
---attach_relic_to_unit is the ONLY place this can happen. Every other equip
---can pass its GUID to `EffectRegistry.equip_attachment`'s third argument,
---but a relic's GUID is discovered AFTER the equip — the deck-draw path
---learns it inside a `takeObject` callback — so the equip has already run
---two-arg by the time anyone knows the card.
---
---Refuses in two cases rather than guessing, because a wrong binding is
---worse than none: it would send the RELIC to the discard when the carrier
---dies (combat.lua walks non-relic attachments) and strand the item.
---@param unit table
---@param relic_card_guid string
local function _bind_relic_card(unit, relic_card_guid)
    local names = unit and unit.attachments
    if type(names) ~= "table" or #names == 0 then
        return
    end
    local index = _relic_attachment_index(unit)
    if not index then
        -- CARD_DB does not classify anything here as a relic. Relic names come
        -- off the physical table (S45 / CA-57: via CardID through CARD_ID_MAP,
        -- since relic cards have empty Nicknames), so a name CARD_DB does not
        -- know is reachable — and equip_attachment then counted it as an ITEM, which
        -- is how the rest of the engine (including combat.lua's defeat loop)
        -- treats it too. The last slot is the one equip just appended.
        index = #names
        local last = CARD_DB and CARD_DB[names[index]]
        if last then
            -- Classified, and not a relic: this is a real item, which means
            -- the equip was REFUSED ("relic slot full" — endgame.lua ignores
            -- the return value). Nothing here belongs to this relic.
            return
        end
        local existing = unit.attachment_guids and unit.attachment_guids[index]
        if type(existing) == "string" and existing ~= "" then
            -- Already carrying a card. Same refusal, seen from the other side.
            return
        end
    end
    _bind_attachment_guid(unit, index, relic_card_guid)
end

---Slide a relic card under a unit card, locking it into place. Resolves
---the unit's TTS card via `State.units[uid].card_guid` — refuses to
---attach when no card is bound (falling back to the standee would land
---the relic on the battlefield, possibly inside the bid zone). Stores
---the relic's GUID on the unit — both as `unit.relic_card_guid` and as the
---parallel `unit.attachment_guids` entry — so later effects (deploy-phase
---swap, defeat) can find the card without re-discovery.
---
---**This is the single point that stamps both.** Its callers --
---`Endgame.claim_relic` (endgame.lua), the Everkeep Reliquary swap
---(phases.lua) and Back for More (effects/spells_swift.lua) -- each run
---`EffectRegistry.equip_attachment` BEFORE reaching here, verified and
---load-bearing: the positional binding needs the name already in
---`unit.attachments`. Back for More additionally waits for the summoned
---unit's card bind (S51 / CA-45, `Spells._bind_summoned_card`'s `on_bound`):
---the physical dock anchors on `unit.card_guid`, which a merged discard pile
---writes a frame late -- and on a FAILED bind it arrives with no
---`unit.card_guid` at all, so only the bookkeeping half below runs and the
---no-card guard prints its amber line. The deck-draw path arrives later still,
---via `Bridge.draw_relic_to_unit`'s takeObject callback (itself reached only
---from `Endgame.claim_relic`).
---@param relic_card_guid string
---@param unit_id string
---@return boolean docked S92 fix round: true only when the card was sent under
---  the unit; every silent exit (no unit, a dead or stacked relic card, no unit
---  card) answers false, which Endgame.claim_relic's retry reads
function Bridge.attach_relic_to_unit(relic_card_guid, unit_id)
    if not relic_card_guid or relic_card_guid == "" then
        return false
    end
    local unit = State.units[unit_id]
    if not unit then
        return false
    end
    -- Engine-side bookkeeping is independent of physical-move success.
    -- Set the GUID first so a stale wrapper or a later getObjectFromGUID
    -- failure doesn't strand the unit without a relic_card_guid — without
    -- this, return_relic_to_deck on carrier defeat sees a nil GUID and
    -- silently skips, leaving the relic orphaned on the table.
    unit.relic_card_guid = relic_card_guid
    -- Same reasoning, same place: the positional binding is bookkeeping, not a
    -- record of a successful move. Below this line every exit is a physical
    -- one (no getObjectFromGUID, dead wrapper, no unit card), and a relic that
    -- the player then drags into place by hand still needs its card bound.
    _bind_relic_card(unit, relic_card_guid)
    if not getObjectFromGUID then
        return false
    end
    local relic_obj = getObjectFromGUID(relic_card_guid)
    if not relic_obj then
        return false
    end
    if not unit.card_guid or unit.card_guid == "" then
        if printToAll then
            printToAll(
                "[Bridge] No card bound for unit "
                    .. tostring(unit_id)
                    .. "; relic stays at its current position. Move it manually if needed.",
                { 1, 0.7, 0.3 }
            )
        end
        -- S92 (RP-10): raise only, class "desync" -- nothing retries this
        -- exit (S92 fix round). The unit has no card to dock under, from ANY
        -- of the three callers: Back for More after a FAILED summon bind
        -- (`dock_when_bound`), an Endgame.claim_relic display claim, and the
        -- deck claim's `Bridge.draw_relic_to_unit` callback. Returns false, so
        -- the display claim's retry keeps trying and then says so itself.
        if State.note_attention then
            State.note_attention({
                source = "Relic dock",
                card = _resolve_card_obj_name(relic_obj) or relic_card_guid,
                seat = unit.owner,
                class = "desync",
                believed = "equipped to " .. tostring(unit_id) .. "; its card is not under the unit",
            })
        end
        return false
    end
    local anchor_obj = getObjectFromGUID(unit.card_guid)
    if not anchor_obj then
        return false
    end
    local ok_pos, ap = pcall(function()
        return anchor_obj.getPosition()
    end)
    if not ok_pos or not ap then
        return false
    end
    -- "Under the unit's card" = toward the owner's table edge. player1
    -- sits on -z (their deployed row is at z = -19.5 and its cards face
    -- north), so the relic belongs at smaller z -- z = -22.0 at
    -- RELIC_ATTACH_Z_OFFSET = 2.5; player2 sits on +z, so larger z. The
    -- arithmetic reads the live anchor, so it stayed correct when the row
    -- moved; only the number in this sentence was stale. Defaults to -z if
    -- owner unknown (matches player1 layout).
    local z_dir = (unit.owner == "player2") and 1 or -1
    local ax, ay, az = (ap.x or ap[1] or 0), (ap.y or ap[2] or 1.05), (ap.z or ap[3] or 0)
    -- S99: a unit card on the mat is lifted first. Measured live without it:
    -- the relic locked at y = 0.9806 ON TOP of the unit card (0.9640).
    ay = _lift_resting_unit_card(unit, anchor_obj, ax, ay, az)
    -- S99: the relic goes to the dock of its OWN slot in unit.attachments, the
    -- rule every other dock path and EffectRegistry.reflow_attachment_cards
    -- follow. It used to go to the first dock whatever it held, so a relic
    -- claimed by a unit carrying an item was sent onto the item's card. A relic
    -- whose slot was not bound (the refusals in _bind_relic_card) keeps the
    -- first dock.
    local stack_index = 0
    for i, g in ipairs(unit.attachment_guids or {}) do
        if g == relic_card_guid then
            stack_index = i - 1
            break
        end
    end
    local count = (type(unit.attachments) == "table" and #unit.attachments) or 1
    local drop, slide = Bridge.dock_offset(math.max(count, stack_index + 1), stack_index + 1)
    local target = { x = ax, y = ay - drop, z = az + z_dir * slide }
    -- Match the unit card's facing so the relic reads as paired (player1
    -- cards face 180; player2 cards face 0). Pulled from the anchor
    -- card's current rotation when available, falling back to the player1
    -- default (180) so legacy cards don't render upside-down.
    local target_rot = { 0, 180, 0 }
    local ok_rot, ar = pcall(function()
        return anchor_obj.getRotation()
    end)
    if ok_rot and ar then
        target_rot = { 0, ar.y or 180, 0 }
    end
    pcall(function()
        relic_obj.setLock(false)
    end)
    pcall(function()
        relic_obj.setPositionSmooth(target)
    end)
    pcall(function()
        relic_obj.setRotation(target_rot)
    end)
    if Wait and Wait.frames then
        Bridge._lock_after_frames(relic_obj, 60)
    else
        pcall(function()
            relic_obj.setLock(true)
        end)
    end
    return true
end

---🔴 UNUSED -- nothing in `lua/`, `spec/` or `scripts/` calls this, and that has
---been true since it was written (kept for a future "place a known card at a known
---slot" need). It is NOT part of the Everkeep Reliquary swap, whatever the comment
---here used to claim: `Phases._prompt_relic_swap` sends the Everkeep card to the
---deck BOTTOM via `Bridge.return_relic_to_deck` and refills the vacated slot from
---the deck with `Bridge.refill_relic_display_slot`. CA-57 has just made that swap
---reachable for the first time, so the next session debugging it will read this
---comment; it must not send them here.
---@param card_guid string Physical Card GUID
---@param slot_index integer 1..RELIC_DISPLAY_SIZE
function Bridge.move_relic_to_display_slot(card_guid, slot_index)
    if not card_guid or card_guid == "" then
        return
    end
    if not getObjectFromGUID then
        return
    end
    local slot = State.relic_display_slots and State.relic_display_slots[slot_index]
    if not slot then
        return
    end
    local card_obj = getObjectFromGUID(card_guid)
    if not card_obj then
        return
    end
    pcall(function()
        card_obj.setLock(false)
    end)
    pcall(function()
        card_obj.setPositionSmooth({ slot[1], slot[2], slot[3] })
    end)
    pcall(function()
        card_obj.setRotation({ 0, 90, 0 })
    end)
    if Wait and Wait.frames then
        Bridge._lock_after_frames(card_obj, 60)
    else
        pcall(function()
            card_obj.setLock(true)
        end)
    end
end

---How close (inches, x/z) a resting card must be to a display spot to hold it.
Bridge.RELIC_SLOT_CLEAR_RADIUS = 1.0
---How long (seconds) a refill keeps its spot reserved if its card never reports landing.
Bridge.RELIC_REFILL_RESERVE_TIMEOUT = 5

---Setup.start_standard deals display card i to the deck's z + i * 3 (its
---`offset_z`); keep the two in step.
Bridge.RELIC_DISPLAY_HOME_STEP = 3
---Extra places past the display's last one that a refill may use when every place holds a card.
Bridge.RELIC_DISPLAY_OVERFLOW = 2

---Spots a refill card is flying to right now: `{ x, z, guid = <the card, once known> }` each. Not saved: a
---reload has no card in flight.
Bridge._relic_refill_reserved = {}

---Where a display relic card lies now, read before it is moved away, so the
---refill can be sent to the exact spot the claim vacates.
---@param guid string|nil
---@return table|nil spot { x, y, z, guid }
function Bridge.relic_card_spot(guid)
    if type(guid) ~= "string" or guid == "" or not getObjectFromGUID then
        return nil
    end
    local obj = getObjectFromGUID(guid)
    if not obj then
        return nil
    end
    local ok, p = pcall(function()
        return obj.getPosition()
    end)
    if not ok or not p then
        return nil
    end
    return { x = p.x or p[1] or 0, y = p.y or p[2] or 1.05, z = p.z or p[3] or 0, guid = guid }
end

---True when no resting card or stack lies on the spot and no refill is flying
---to it. A card in flight is not counted: the claimed card leaves the spot in
---the same frame, and a refill on its way is covered by its reservation.
---@param x number
---@param z number
---@param exclude_guid string|nil the card that is leaving this spot
---@return boolean
function Bridge._relic_spot_is_free(x, z, exclude_guid)
    local r = Bridge.RELIC_SLOT_CLEAR_RADIUS
    for _, spot in ipairs(Bridge._relic_refill_reserved) do
        local leaving = exclude_guid ~= nil and spot.guid == exclude_guid
        if not leaving and math.abs(spot[1] - x) <= r and math.abs(spot[2] - z) <= r then
            return false
        end
    end
    if not getAllObjects then
        return true
    end
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    for _, obj in ipairs(getAllObjects()) do
        local ok_type, otype = pcall(function()
            return obj.type
        end)
        if ok_type and (otype == "Card" or otype == "CardCustom" or otype == "Deck") then
            local ok_g, guid = pcall(function()
                return obj.getGUID()
            end)
            local ok_p, p = pcall(function()
                return obj.getPosition()
            end)
            if ok_g and guid ~= exclude_guid and guid ~= deck_guid and ok_p and p then
                local ox = p.x or p[1] or 0
                local oz = p.z or p[3] or 0
                if math.abs(ox - x) <= r and math.abs(oz - z) <= r and not _relic_obj_in_flight(obj) then
                    return false
                end
            end
        end
    end
    return true
end

---Pick where a refill card goes. In order: the spot the claimed card vacates,
---the slot asked for, any other free slot, a free place of the display as
---Setup dealt it, and last the slot asked for even
---though something lies on it (the behaviour before this check existed).
---@param slot_index number
---@param vacated table|nil from Bridge.relic_card_spot
---@return table|nil spot { x, y, z }
function Bridge._relic_refill_spot(slot_index, vacated)
    local slots = State.relic_display_slots or {}
    local asked = slots[slot_index]
    -- A card claimed while still flying in (a bot claims within frames of the
    -- refill) lies at a point on its path. The spot it vacates is the one it
    -- was flying to.
    if type(vacated) == "table" then
        for _, spot in ipairs(Bridge._relic_refill_reserved) do
            if spot.guid ~= nil and spot.guid == vacated.guid then
                vacated = { x = spot[1], y = vacated.y, z = spot[2], guid = vacated.guid }
                break
            end
        end
    end
    if type(vacated) == "table" and Bridge._relic_spot_is_free(vacated.x, vacated.z, vacated.guid) then
        return { vacated.x, (asked and asked[2]) or vacated.y, vacated.z }
    end
    local exclude = type(vacated) == "table" and vacated.guid or nil
    if asked and Bridge._relic_spot_is_free(asked[1], asked[3], exclude) then
        return asked
    end
    for _, slot in ipairs(slots) do
        if Bridge._relic_spot_is_free(slot[1], slot[3], exclude) then
            return slot
        end
    end
    -- The slot list can be wrong or short. The places Setup dealt the display
    -- to are known from the deck itself, so try those before stacking.
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    local deck_obj = deck_guid and getObjectFromGUID and getObjectFromGUID(deck_guid) or nil
    local ok_pos, dp = pcall(function()
        return deck_obj.getPosition()
    end)
    if deck_obj and ok_pos and dp then
        local dx, dz = dp.x or dp[1] or 0, dp.z or dp[3] or 0
        local y = (asked and asked[2]) or (slots[1] and slots[1][2]) or 1.05
        -- Two places past the display too: a claimed card that could not be
        -- moved still lies in its place, so the display holds one card more
        -- than it has places. Beside the row is better than on a card.
        for i = 1, (Config.RELIC_DISPLAY_SIZE or 4) + Bridge.RELIC_DISPLAY_OVERFLOW do
            local hz = dz + i * Bridge.RELIC_DISPLAY_HOME_STEP
            if Bridge._relic_spot_is_free(dx, hz, exclude) then
                return { dx, y, hz }
            end
        end
    end
    return asked
end

---Refill a single empty display slot by drawing the top card of the relic deck
---into the captured slot position. Updates `State.relic_display_guids` with the
---drawn card's GUID once the takeObject callback fires.
---
---(This doc block used to sit above `move_relic_to_display_slot`'s, so LuaLS
---attributed it to that function and this one had none at all.)
---
---The card goes to a FREE spot (owner's game on the Mac, 2026-12-10: refills
---landed on relics already in the display and stacked). `slot_index` is the
---display index the claim vacated; `vacated` is where the claimed card lay.
---See `Bridge._relic_refill_spot` for the order of choice.
---@param slot_index number Index into State.relic_display_slots
---@param vacated table|nil from Bridge.relic_card_spot, read before the claimed card moved
function Bridge.refill_relic_display_slot(slot_index, vacated)
    if not getObjectFromGUID then
        return
    end
    local slot = Bridge._relic_refill_spot(slot_index, vacated)
    if not slot then
        return
    end
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    if not deck_guid then
        return
    end
    local deck_obj = getObjectFromGUID(deck_guid)
    if not deck_obj or not deck_obj.takeObject then
        return
    end
    local reserved = { slot[1], slot[3] }
    table.insert(Bridge._relic_refill_reserved, reserved)
    local function release()
        for i, spot in ipairs(Bridge._relic_refill_reserved) do
            if spot == reserved then
                table.remove(Bridge._relic_refill_reserved, i)
                return
            end
        end
    end
    local landed = false
    local ok_take, taken = pcall(function()
        return deck_obj.takeObject({
            top = true,
            position = { x = slot[1], y = slot[2], z = slot[3] },
            rotation = { 0, 90, 0 },
            smooth = true,
            callback_function = function(card)
                landed = true
                if not card then
                    release()
                    return
                end
                -- CA-57: by CardID. A relic taken off the deck has an empty
                -- Nickname, so `card.getName()` bound nothing here and the
                -- refilled slot's card stayed unknown to the engine — the
                -- next claim on it then found no GUID.
                local nick = _resolve_card_obj_name(card)
                local ok_g, guid = pcall(function()
                    return card.getGUID()
                end)
                if ok_g and type(nick) == "string" and nick ~= "" then
                    State.relic_display_guids[nick] = guid
                end
                if ok_g then
                    reserved.guid = guid
                end
                -- The spot stays reserved until the card rests on it: from then
                -- on the card itself marks the spot as taken.
                if Wait and Wait.condition then
                    Wait.condition(release, function()
                        return not _relic_obj_in_flight(card)
                    end, Bridge.RELIC_REFILL_RESERVE_TIMEOUT, release)
                else
                    release()
                end
            end,
        })
    end)
    -- The card is known from the take itself; the callback comes only when it
    -- has landed (measured live 2026-12-11: 24 frames on, no callback yet).
    if ok_take and taken ~= nil and reserved.guid == nil then
        local ok_g, guid = pcall(function()
            return taken.getGUID()
        end)
        if ok_g then
            reserved.guid = guid
        end
    end
    if not ok_take or (taken == nil and not landed) then
        release()
    elseif not landed and Wait and Wait.time then
        -- A callback that never fires must not hold the spot for the whole game.
        Wait.time(release, Bridge.RELIC_REFILL_RESERVE_TIMEOUT * 2)
    elseif not landed then
        release()
    end
end

---Return a relic Card to the bottom of the relic deck and unlock it
---first so putObject can stack it. Used by carrier-defeat to clear the
---now-orphaned relic from under the dead unit's card slot. Engine-side
---`spawn_husk` already inserts the relic name at the bottom of
---`State.relic_deck`; this is the physical mirror.
---@param relic_card_guid string
function Bridge.return_relic_to_deck(relic_card_guid)
    if not relic_card_guid or relic_card_guid == "" then
        return
    end
    if not getObjectFromGUID then
        return
    end
    local relic_obj = getObjectFromGUID(relic_card_guid)
    if not relic_obj then
        if printToAll then
            printToAll(
                "[Bridge] return_relic_to_deck: GUID "
                    .. tostring(relic_card_guid)
                    .. " resolved to nil; relic stays orphaned.",
                { 1, 0.7, 0.3 }
            )
        end
        -- S92 (RP-10): an implicit desync beacon -- the logical relic deck
        -- already lists the relic (Endgame.spawn_husk's tail).
        if State.note_attention then
            State.note_attention({
                source = "Relic return",
                card = relic_card_guid,
                class = "desync",
                believed = "in the relic deck; its card could not be found",
            })
        end
        return
    end
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    local deck_obj = deck_guid and getObjectFromGUID(deck_guid) or nil
    -- Unlock so the merge can stack; the relic was setLock(true) at
    -- attach time. Without unlocking, it stays in place even if the
    -- merge call reports success.
    pcall(function()
        relic_obj.setLock(false)
    end)
    if deck_obj and spawnObjectData then
        -- Bottom-of-deck placement via getData() / spawnObjectData() rebuild.
        -- group() / putObject() / flip-based approaches all failed live to
        -- place the relic at the BOTTOM (kept landing on top or stranded
        -- the card mid-flight). This path is deterministic: read the deck's
        -- ContainedObjects, append the relic's card data (TTS convention:
        -- ContainedObjects[1] = top, last index = bottom), destroy both
        -- the deck object and the relic card, then respawn a fresh deck
        -- containing all originals + the appended relic at the bottom.
        --
        -- Consequence: the deck object's GUID changes. We must update
        -- Config.GUIDS.relic_deck_active in the spawn callback so later
        -- lookups (discover_relic_display, refill_relic_display_slot,
        -- carrier-defeat) find the new deck.
        local ok_type, deck_type = pcall(function()
            return deck_obj.type
        end)
        local ok_data, deck_data = pcall(function()
            return deck_obj.getData()
        end)
        local ok_pos, deck_pos = pcall(function()
            return deck_obj.getPosition()
        end)
        local ok_rot, deck_rot = pcall(function()
            return deck_obj.getRotation()
        end)
        local ok_card, relic_data = pcall(function()
            return relic_obj.getData()
        end)
        local is_deck = ok_type and deck_type == "Deck"
        if not is_deck and group then
            -- The "deck" is actually a single Card (TTS collapses 1-card
            -- decks into Card objects). The getData/spawnObjectData rebuild
            -- only works for Decks. Fall back to group() — the resulting
            -- 2-card stack is a real Deck, into which next iteration's
            -- rebuild path will land correctly.
            pcall(function()
                return group({ relic_obj, deck_obj })
            end)
            return
        end
        if ok_data and deck_data and ok_pos and deck_pos and ok_card and relic_data then
            deck_data.ContainedObjects = deck_data.ContainedObjects or {}
            table.insert(deck_data.ContainedObjects, relic_data)

            pcall(function()
                destroyObject(relic_obj)
            end)
            pcall(function()
                destroyObject(deck_obj)
            end)

            local spawn_pos = {
                x = deck_pos.x or deck_pos[1] or 0,
                y = deck_pos.y or deck_pos[2] or 1.05,
                z = deck_pos.z or deck_pos[3] or 0,
            }
            local spawn_rot = (ok_rot and deck_rot)
                    and {
                        x = deck_rot.x or deck_rot[1] or 0,
                        y = deck_rot.y or deck_rot[2] or 90,
                        z = deck_rot.z or deck_rot[3] or 0,
                    }
                or { x = 0, y = 90, z = 0 }

            local ok_spawn, err_spawn = pcall(function()
                spawnObjectData({
                    data = deck_data,
                    position = spawn_pos,
                    rotation = spawn_rot,
                    callback_function = function(new_deck)
                        if not new_deck then
                            return
                        end
                        local ok_g, new_guid = pcall(function()
                            return new_deck.getGUID()
                        end)
                        if ok_g and new_guid and Config and Config.GUIDS then
                            Config.GUIDS.relic_deck_active = new_guid
                        end
                    end,
                })
            end)
            if not ok_spawn and printToAll then
                printToAll(
                    "[Bridge] return_relic_to_deck: spawnObjectData FAILED (" .. tostring(err_spawn) .. ").",
                    { 1, 0.7, 0.3 }
                )
            end
        end
    else
        -- No deck (e.g. last card was drawn earlier); park the relic at
        -- the deck's last known slot or destroy as a fallback.
        if deck_obj and deck_obj.getPosition then
            local ok_p, dp = pcall(function()
                return deck_obj.getPosition()
            end)
            if ok_p and dp then
                pcall(function()
                    relic_obj.setPositionSmooth({
                        x = dp.x or dp[1] or 0,
                        y = (dp.y or dp[2] or 1) + 1,
                        z = dp.z or dp[3] or 0,
                    })
                end)
            end
        else
            pcall(function()
                destroyObject(relic_obj)
            end)
        end
    end
end

---Draw the top card of the relic deck and attach it directly to a unit.
---Used by `Endgame.claim_relic` when the player chose "From Deck" — the
---card never visits the display, so we route the takeObject callback into
---attach_relic_to_unit once the new Card object's GUID is known.
---@param unit_id string
function Bridge.draw_relic_to_unit(unit_id)
    if not getObjectFromGUID then
        return
    end
    local deck_guid = Config.GUIDS and Config.GUIDS.relic_deck_active
    if not deck_guid then
        return
    end
    local deck_obj = getObjectFromGUID(deck_guid)
    if not deck_obj or not deck_obj.takeObject then
        return
    end
    -- Stage the card just above the deck; attach_relic_to_unit re-positions
    -- it under the unit card once the callback resolves.
    local stage_pos
    local ok_pos, dp = pcall(function()
        return deck_obj.getPosition()
    end)
    if ok_pos and dp then
        stage_pos = { x = dp.x or dp[1] or 0, y = (dp.y or dp[2] or 1) + 2, z = dp.z or dp[3] or 0 }
    else
        stage_pos = { x = 0, y = 3, z = 0 }
    end
    pcall(function()
        deck_obj.takeObject({
            top = true,
            position = stage_pos,
            -- Match Setup.start_standard and refill_relic_display_slot:
            -- takeObject from a face-down deck (z=180) needs y=90 (not
            -- y=180) to actually spawn face-up. y=180 with the deck's
            -- own z=180 lands the card face-down so attach_relic_to_unit
            -- positions a card showing only its back (dark/blank) under
            -- the unit — the relic exists but the artwork is hidden.
            rotation = { 0, 90, 0 },
            smooth = true,
            callback_function = function(card)
                if not card then
                    return
                end
                local ok_g, guid = pcall(function()
                    return card.getGUID()
                end)
                if ok_g and type(guid) == "string" and guid ~= "" then
                    Bridge.attach_relic_to_unit(guid, unit_id)
                end
            end,
        })
    end)
end

---Remove all engine-created unit buttons.
function Bridge.clear_unit_buttons()
    -- Owner fix 2026-12-08: the standees this clear takes buttons off get
    -- their activation marker back (now, or at the end of a painter's paint).
    local released = {}
    for _, entry in ipairs(Bridge._unit_buttons) do
        local obj = getObjectFromGUID(entry.guid)
        if entry.guid then
            table.insert(released, { guid = entry.guid, obj = obj or nil })
        end
        -- S46 F3: `getButtons` pcall'd. The new-game reset now runs this BEFORE
        -- the teardown (so buttons come off LIVE standees), but a later call can
        -- still meet an object the teardown bagged this frame (m4: still
        -- resolvable and readable mid-flight). Not a known NRE path -- defence.
        local buttons = nil
        if obj then
            local ok_b, b = pcall(function()
                return obj.getButtons()
            end)
            buttons = ok_b and b or nil
        end
        if buttons then
            -- Remove buttons by matching click_function names
            for i = #buttons, 1, -1 do
                local b = buttons[i]
                local cf = b.click_function
                if
                    cf == "onUnitActivateClick"
                    or cf == "onUnitTargetClick"
                    or cf == "onUnitTargetRangedClick"
                    or cf == "onSpellTargetClick"
                    or cf == "onClaimUnitClick"
                    or cf == "onRelicDisplayClick"
                then
                    obj.removeButton(b.index)
                end
            end
        end
    end
    Bridge._unit_buttons = {}
    if Bridge._marker_repaint then
        for _, r in ipairs(released) do
            table.insert(Bridge._marker_repaint, r)
        end
    else
        Bridge._release_markers(released, nil)
    end
end

---Drop every per-GAME cache this module accumulates, so a second game started
---in the same VM inherits none of the first one's bookkeeping.
---
---Lives HERE, not in setup.lua, because two of the six are file-local upvalues
---(`_deploy_counter`, `_die_guid_cache`) that nothing outside this file can
---reach -- `Setup.reset_for_new_game` calls this rather than duplicating the
---list, which is what would drift.
---
---WHAT IS DELIBERATELY *NOT* CLEARED, and why. This list is EXHAUSTIVE for the
---module-level tables this file owns; anything not named here is cleared below.
---  * `Bridge._bid_zone_guids` -- the bid ScriptingTrigger is a PHYSICAL fixture
---    that outlives a game, and `spawn_bid_zones` is idempotent only because it
---    finds the cached GUID still resolving (bridge.lua:3305). Clear it and the
---    next `commit_start_game` spawns a SECOND trigger on top of the first.
---  * `Bridge._pile_label_guids` -- the same argument one fixture over:
---    `spawn_pile_labels` re-uses a cached label whose GUID still resolves and
---    spawns a duplicate when it does not. `confirm_seeker_selection` calls it
---    on every game start.
---  * `Bridge._hand_zone_guids` -- static, from Config.
---  * `Bridge._healed_dice` -- the dice `get_player_die` healed onto the table
---    are PHYSICAL and outlive the game; the next game's first die scan reads
---    the ledger to destroy a stale stand-in (S96 F2). This reset also runs on
---    `Setup.handover_to_manual`, which must touch no game piece.
---  * `Bridge.STANDEE_POOL_GRID` / `Bridge.DEPLOYED_CARD_POSITIONS` and the
---    other geometry constants -- configuration, not per-game bookkeeping.
---
---Safe at `Setup.start_standard` specifically because the decks are unpacked
---LATER in the chain, by `Setup.confirm_seeker_selection`: clearing
---`_deck_objects` / `_deck_guids` any later would throw away the decks that had
---just been loaded.
function Bridge.reset_session_caches()
    -- S249: a reset mid-glide releases what the glide held
    for g in pairs(Bridge._glide_holds or {}) do
        Bridge.release_glide_holds(g)
    end
    -- S180 fix round (Q-A): no glide of the last game is still "returning".
    Bridge.reset_returning()
    -- Physical overlays the previous game left drawn. Each of these re-renders
    -- the shared vector-line set, so the lines go with the flag.
    --
    -- 🔴 ALL THREE, not two. Bridge._render_overlays draws six layers and these
    -- calls REPAINT that shared channel, so leaving the reinforcement-anchor
    -- list populated makes the reset itself put game 1's green rings back onto
    -- game 2's empty board. Measured: one ring painted from inside the reset,
    -- for a unit the same reset had already deleted. It self-heals only at game
    -- 2's first Phases._prompt_deploy_place, so the rings sit through terrain
    -- placement, husk placement, both mulligans and the setup bid -- the stretch
    -- where the vector overlay IS the instruction.
    Bridge.hide_movement_range()
    Bridge.show_deployment_zones(false)
    Bridge.hide_reinforcement_anchors()

    -- Engine-created buttons on the previous game's standees. Removed for real,
    -- not just forgotten -- dropping the list alone would strand every ACTIVATE
    -- / target button on a model the new game no longer knows about.
    Bridge.clear_unit_buttons()

    Bridge._deck_objects = {}
    Bridge._deck_guids = { player1 = nil, player2 = nil }
    Bridge._bid_card_objects = { player1 = nil, player2 = nil }
    Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
    Bridge._card_owners = {}
    Bridge._base_radius_cache = {}
    Bridge._pending_spell_drop = nil
    -- S97: the standee walkers. A glide still running finds its walker gone at
    -- its next tick and stops, unlocked.
    Bridge._standee_walks = {}
    -- S98: the claim flights, the same way (a flight in the air stops, unlocked).
    Bridge._standee_flights = {}

    -- The three PHYSICAL SLOT ledgers. Two of them leak a permanently reserved
    -- slot per abandoned game: `_deployed_card_target` self-prunes STRING
    -- holders against live State.units (so a wiped State.units frees those),
    -- but a `holder == true` -- an in-flight take -- is spoken for until the VM
    -- dies. `_pool_pending_slots` has the identical shape one tray over. The
    -- "bounded leak, accepted... self-limiting because takes are rare" note on
    -- _pool_pending_slots was written when the cost was once per SESSION; a
    -- reset makes it once per GAME, against a deployed-card row capped at
    -- DEPLOYED_CARD_MAX_SLOTS after which `_deployed_card_target` answers "row
    -- full" and cards strand. `_claimed_standee_return` is not a leak (it is
    -- keyed by model GUID and overwritten on re-claim) but it holds the
    -- PREVIOUS game's home positions, which is the wrong answer for a model
    -- claimed again in this one.
    Bridge._claimed_standee_return = {}
    -- `Bridge._pool_taken` is deliberately NOT cleared here (S46 fix round 2,
    -- N2): the teardown prunes it entry by entry as it bags. Wiping it would
    -- make the SECOND reset of a PLAY AGAIN chain destroy a pool model the
    -- first one could not bag.
    Bridge._pool_pending_slots = {}
    Bridge._deployed_card_slots = {}
    -- S179: a spell prompt's ring belongs to the game that drew it.
    Bridge._reinforcement_ring = nil

    -- The resolved-d20 cache. Routed through the existing named clear rather
    -- than assigning the upvalue again here: `reset_die_cache` was written for
    -- "after reload when objects may have been respawned", and a new game is
    -- that case -- `Setup.start_standard` clones a fresh pair of dice, so the
    -- cached GUIDs name the PREVIOUS game's clones.
    Bridge.reset_die_cache()

    -- S193: the hides the last game made (a new game, the manual hand-over):
    -- lifted and forgotten, so no card of game 1 stays hidden from anyone.
    Bridge.reveal_all_hidden_cards()

    _deploy_counter = 0
end
