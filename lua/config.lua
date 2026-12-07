-- Config: constants, GUID registry, scale factors.
-- Pure data module — no dependencies, no logic beyond ECHO_FORMULA.

Config = {}

---Gate for per-effect diagnostic chat beacons added during live-verification
---rounds (Tempest Scepter's path-attack gates, Bridge's Spelleater discard
---branches, Fang's activation-handoff trace). Each was added with a "remove
---once verified" comment, all three verification rounds are long past, and
---they were still printing to EVERY player's chat on every use — the exact
---noise that makes a real engine beacon easy to miss.
---
---Flipped to a flag rather than deleted: the instrumentation is genuinely
---useful the next time one of those flows needs a live walk, and 23 call
---sites' worth of deletion is more churn than a gate. Set true, rebuild, and
---the traces come back.
Config.DEBUG_BEACONS = false

---Map a CardID to its CARD_ID_MAP name — unless the card is importer-spawned.
---Deck-importer cards get arbitrary TTS-assigned CardIDs that can collide with
---real mapped IDs (measured live 2026-09-05: an imported Warden's Lancer
---carried CardID 17600 = Price of Devotion and the engine ingested the wrong
---card). Importer cards are recognizable by their carde.io face URL; for them
---the CardID is noise and the caller must fall back to the Nickname, which
---the importer tiles always set. Every CARD_ID_MAP lookup that reads card
---data (getData().CardID / ContainedObjects[i].CardID) must go through this
---helper and pass the matching CustomDeck table.
---
---S78 F2 (ruling LD-d): a card's PRINTED echo cost as a NUMBER. CARD_DB prints
---Liastrum Decimation's cost as the string "X" (the only non-numeric cost in
---the database); outside a cast being priced (Spells.get_echo_cost prices the
---chosen X), an "X" -- or a missing cost -- reads 0: zones, bids, comparisons,
---"the cost of a banished / discarded card". Takes a card name or a CARD_DB row.
---Lives here because Config loads first and every module (Bidding included)
---can reach it.
---@param name_or_card string|table|nil
---@return number
function Config.printed_echo_cost(name_or_card)
    local card = name_or_card
    if type(name_or_card) == "string" then
        card = CARD_DB and CARD_DB[name_or_card]
    end
    local v = type(card) == "table" and card.echo_cost or nil
    if type(v) == "number" and v == v then
        return v
    end
    return 0
end

---What marks a Deck Importer card's face URL: the old deck builder's image
---store (carde.io) and, since the builder moved to malediction.gg/play-network
---(2026-12-07), the game site's own uploads. No card of the mod itself has a
---face on either.
Config.IMPORTER_FACE_MARKS = { "cardeio-images", "malediction.gg/wp-content" }

---Lives in Config (not card_id_map.lua) because that file is generated and
---this one loads first; CARD_ID_MAP is read at call time.
---@param card_id number|nil
---@param custom_deck table|nil CustomDeck table from getData()/ContainedObjects entry
---@return string|nil
function Config.map_card_id(card_id, custom_deck)
    if custom_deck then
        for _, sheet in pairs(custom_deck) do
            local face = type(sheet) == "table" and sheet.FaceURL or nil
            if type(face) == "string" then
                for _, mark in ipairs(Config.IMPORTER_FACE_MARKS) do
                    if face:find(mark, 1, true) then
                        return nil
                    end
                end
            end
        end
    end
    if card_id and CARD_ID_MAP then
        return CARD_ID_MAP[card_id]
    end
    return nil
end

-- =========================================================
-- Static object GUIDs (discovered from mod analysis)
-- =========================================================

Config.GUIDS = {
    -- Core
    battlefield = "0476b1",
    main_zone = "fa3e78",
    cleanup_zone = "eeff9e",

    -- Player zones
    red_player_zone = "87675a",
    blue_player_zone = "c475ba",
    red_hand_zone = "73058e",
    blue_hand_zone = "0c1644",

    -- Mastery/echo trackers
    red_tracker_template = "ed55e6",
    blue_tracker_template = "bc4615",
    red_tracker_active = "83b26e",
    blue_tracker_active = "e948b2",

    -- Deck spawners (carde.io integration). v14.2.2 added the "New Importer"
    -- tiles (full-URL import codes); the old tiles remain in the mod but the
    -- author deprecated their panel.
    red_deck_spawner = "ebd5b8",
    blue_deck_spawner = "827dd4",
    red_new_deck_spawner = "e1e9b1",
    blue_new_deck_spawner = "629d05",

    -- Relics
    -- The official mod's 11 November 2026 update replaced the relic deck object
    -- (same fifteen relics); a save made from an older mod still holds the old one.
    relic_deck_template = "5a4326",
    relic_deck_template_old = "05485f",
    relic_deck_active = "d45407",

    -- Tokens
    initiative_token = "bb6351",

    -- Model pool
    miniature_pool = "9cd3b2",

    -- Dice: [1] = player1 (Red), [2] = player2 (Blue).
    -- Use the stable originals at x=145 (see setup.lua VETERAN_EXTRAS).
    -- Battlefield clones spawned during setup get fresh GUIDs per reload
    -- and may not persist; Bridge.get_player_die prefers a battlefield
    -- clone when one exists and falls back to these originals otherwise.
    d20_dice = { "c3961f", "ad829c" },

    -- Deployment
    deployment_flag_template = "8a1873",
}

-- =========================================================
-- Phase definitions
-- =========================================================

---@type string[]
Config.PHASES = { "refresh", "deploy", "action", "end_phase" }

---@type string[]
Config.ALL_PHASES = { "setup", "refresh", "deploy", "action", "end_phase", "game_over" }

-- =========================================================
-- Game constants
-- =========================================================

Config.MAX_ECHO_GAIN = 10
Config.STARTING_AP = 2
Config.STARTING_HAND_SIZE = 7
Config.CARDS_DRAWN_PER_REFRESH = 2
Config.MASTERY_TO_WIN = 40
Config.MAX_MULLIGANS = 5

-- Spatial
---Single source of truth for the placement auto-correct tolerance (inches).
---A drop that is illegal by no more than this is silently projected back to
---the nearest legal spot instead of being refused; beyond it, the piece snaps
---home. It is a deliberate affordance from the 2026-04-25 placement design,
---not a defect -- drag precision in TTS is worse than the rules' precision.
---
---It lives HERE, at build position 1, because three modules need it and none
---of them can read another's table at load time: bridge.lua (11) clamps deploy
---placements, movement.lua (12) clamps moves, placement.lua (26) clamps
---terrain and husks. `Placement.AUTOCORRECT_TOLERANCE` remains as an alias.
Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.5
Config.SCALE_FACTOR = 1.0 -- TTS units per game inch (30 TTS units = 30" board)
Config.BATTLEFIELD_BOUNDS = { min_x = -15, max_x = 15, min_z = -15, max_z = 15 }
Config.DEPLOYMENT_ZONE_RADIUS = 6
Config.REINFORCEMENT_RANGE = 1
Config.ENGAGEMENT_RANGE = 1
Config.MELEE_RANGE = 1
Config.CHARGE_SPEED_MULTIPLIER = 2
Config.REACH_RANGE = 3

-- Combat
Config.AP_PER_ACTIVATION = 2
Config.AP_COST_ATTACK = 1
Config.AP_COST_MOVE = 1
Config.AP_COST_CHARGE = 2
Config.AP_COST_SHIFT = 2
Config.AP_COST_CHANNEL = 0
Config.RELIC_CARRIER_MASTERY_PENALTY = 10
Config.RELIC_CLAIM_MASTERY_BONUS = 10
Config.HUSK_CLAIM_RANGE = 1
Config.RELIC_DISPLAY_SIZE = 4
Config.INITIAL_HUSK_COUNT = 4
Config.CRIT_GRAZE_DAMAGE = 1

-- Card rank ordering for Reforge's "item rank ≤ unit rank" gate
-- (game_rules.md §2.6). Single source of truth — referenced from
-- phases.lua (_get_reforge_targets UI filter) and effects/skills.lua
-- (reforge resolver validation) so the two paths can't drift.
Config.RANK_ORDER = { basic = 1, elite = 2, unique = 3, legendary = 4 }

---Echo gained per refresh phase.
---@param round integer Current round number
---@return integer echo_gain
function Config.ECHO_FORMULA(round)
    return math.min(round * 2, Config.MAX_ECHO_GAIN)
end

-- =========================================================
-- Deployment corners (TTS world coordinates)
--
-- Each entry is the CENTRE of a deployment zone's 6" quarter-circle
-- (DEPLOYMENT_ZONE_RADIUS), i.e. a corner of the battlefield tile. The x/z
-- values are BATTLEFIELD_BOUNDS' corners and must stay in step with them:
-- the mat is a 30x30 square Custom_Tile centred on the world origin, so its
-- corners are (+/-15, +/-15). (A getBounds() read of that object reports
-- 39.88" wide because its bounds swallow the card racks off to +x; the mat's
-- own edges are at +/-15.)
--
-- These were +/-15.7 until 2026-08-08 -- 0.7" diagonally OUTSIDE the corner,
-- copied from the mod's original corner-flag spawn points (the flag models are
-- parked just off the board). Nothing justified it as a zone centre, and it
-- shrank every deployment zone in the game: the arc met each board edge 5.30"
-- from the corner instead of 6.00". The board texture settles it -- the printed
-- quarter-circle was fitted independently in all four corners at 155 px/in and
-- came out radius 6.32" centred exactly on the mat corner, spread +/-0.02"
-- (a 0.7"-offset centre scored 5.2 against 43.3 for corner-centred).
-- game_rules.md:129 agrees: '6" quarter-circle from your corner'.
--
-- y = 0.95 is the standee/flag drop height above the mat, not part of the
-- geometry -- every consumer reads [1] and [3] only.
-- =========================================================

Config.DEPLOYMENT_CORNERS = {
    { 15, 0.95, 15 },
    { -15, 0.95, 15 },
    { 15, 0.95, -15 },
    { -15, 0.95, -15 },
}

-- =========================================================
-- Camera defaults
-- =========================================================

Config.CAMERA = {
    pitch = 55,
    distance = 55,
    yaw_player1 = 0,
    yaw_player2 = 180,
}
