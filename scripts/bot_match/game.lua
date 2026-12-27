-- Stage 3 M4 (S87): one headless bot-vs-bot game, start to finish.
--
-- Plays a whole Clash game with BOTH seats on the bot roster, under
-- spec/tts_mock.lua plus scripts/bot_match/world.lua, by looping Bot.tick()
-- the way Bot._on_timer would in TTS -- with Bot.PACE_TICKS = 0, because
-- nobody is watching.
--
-- 🔴 DECLARED HEADLESS SEED (ruling M4-ctl-3). The live chain is
-- game mode -> seekers -> confirm -> setup_ready -> Setup.commit_start_game ->
-- populate_decks_from_table -> Phases.start_game. Headless there are no
-- physical Deck objects, so populate_decks_from_table would WIPE the decks
-- (it resets both up front, setup.lua:2043). This worker therefore seeds each
-- seat exactly as Setup.unpack_deck_box + _record_asset_card leave it (deck
-- names, seeker_card, legacy_card + register_legacy + its echo_cost) and calls
-- Phases.start_game() DIRECTLY. That is a harness-only shortcut; live driving
-- never does it (CLAUDE.md Step 0).
--
-- Used three ways:
--   * the worker CLI (scripts/bot_match.py runs it, one JSON line per game):
--       lua scripts/bot_match/game.lua seed=7 p1=sigrith:normal p2=auric:normal
--   * required by spec/s87_bot_match_smoke_spec.lua inside busted;
--   * dofile'd by hand for a probe.
--
-- Not replayable (plan_harness.md): Lua's string-hash seed changes pairs()
-- order between processes, and spells.lua builds uids from os.clock. The seed
-- fixes the dice and the shuffles' distribution, not the exact game.

-- luacheck: globals _tts_mock onLoad

local Game = {}

-- The engine, in the TTS build's own order (lua/_build_order.txt), as modules.
Game.MODULES = {
    "config",
    "card_id_map",
    "card_id_map_overrides",
    "cards",
    "state",
    "events",
    "game_log",
    "effects.registry",
    "effects.stat_mods",
    "phases",
    "bidding",
    "bridge",
    "movement",
    "geometry",
    "engagement",
    "combat",
    "effects.templates",
    "effects.resolution",
    "actions",
    "endgame",
    "effects.spells",
    "effects.spells_swift",
    "effects.pack_spells_a",
    "effects.pack_spells_b",
    "effects.nartak_spells",
    "effects.jonru_spells",
    "effects.legacies",
    "effects.skills",
    "effects.mystic_reverberation",
    "effects.necrophage",
    "effects.soul_mimicry",
    "effects.convoke",
    "effects.active_relics",
    "terrain",
    "placement",
    "data.card_spawn_db",
    "debug_spawn",
    "debug_overlay",
    "hud_compat",
    "ui",
    "setup",
    "setup_compat",
    "test_harness",
    "mod_integrity",
    "flow",
    -- S192: the setup evaluator (SetupEval), before its reader, the bot (lua/_build_order.txt has it there too)
    "setup_eval",
    "bot",
    "main",
}

Game.DEFAULTS = {
    max_rounds = 25,
    max_ticks = 20000,
    stuck_ticks = 3,
    idle_ticks = 5,
    no_act_ticks = 200,
    max_errors = 3,
    deadline_s = 60,
}

local function here()
    local src = debug.getinfo(1, "S").source
    src = src:gsub("^@", ""):gsub("\\", "/")
    return src:match("^(.*)/[^/]*$") or "."
end

---Load the mock (when busted has not already) and every engine module.
---@param root string|nil repo root (default: two levels above this file)
function Game.load_engine(root)
    if Game._loaded then
        return
    end
    root = root or (here() .. "/../..")
    local lua_dir = root .. "/lua/"
    if not package.path:find(lua_dir, 1, true) then
        package.path = lua_dir .. "?.lua;" .. lua_dir .. "?/init.lua;" .. package.path
    end
    if not rawget(_G, "_tts_mock") then
        dofile(root .. "/spec/tts_mock.lua")
        if not rawget(_G, "CARD_ID_MAP") then
            dofile(lua_dir .. "card_id_map.lua")
        end
    end
    for _, m in ipairs(Game.MODULES) do
        require(m)
    end
    Game.World = dofile(root .. "/scripts/bot_match/world.lua")
    -- S192: the setup probe (res.setup: terrain, husks, the setup bid, the corners).
    Game.SetupProbe = dofile(root .. "/scripts/bot_match/setup_probe.lua")
    Game.DECKS = dofile(root .. "/scripts/bot_match/seeker_decks.lua")
    Game.TERRAIN = dofile(root .. "/scripts/bot_match/terrain_fixture.lua")
    -- S104: the scripted punisher seat (a level word "punisher").
    Game.Punisher = dofile(root .. "/scripts/bot_match/punisher.lua")
    -- Learned policy stage 0: the decision record (opt-in, o.record).
    Game.Recorder = dofile(root .. "/scripts/bot_match/recorder.lua")
    -- Learned policy stage 1: the scorer evaluator (o.policy, a seat per model).
    Game.Policy = dofile(root .. "/scripts/bot_match/policy.lua")
    -- The look-ahead seat: try-and-roll-back (branch.lua; loaded early by Game.main when the dice must be the
    -- table-held generator) and the position value (value.lua).
    Game.Branch = Game.Branch or dofile(root .. "/scripts/bot_match/branch.lua")
    Game.Value = dofile(root .. "/scripts/bot_match/value.lua")
    -- The intent seat: the model's inputs and the executor (intent.lua), the effect tags it reads.
    Game.Intent = dofile(root .. "/scripts/bot_match/intent.lua")
    -- Nar'Tak stage 15: per-game use counters (res.usage: spells played, skills used, prompts answered ...).
    Game.Usage = dofile(root .. "/scripts/bot_match/usage.lua")
    Game.Usage.install()
    Game._root = root
    -- S185: count Hazardous damage per seat into the running game's result (Combat.apply_damage with
    -- source "terrain" is the Hazardous tick's call, terrain.lua). Outside a game nothing is counted.
    do
        local apply = Combat.apply_damage
        Combat.apply_damage = function(uid, amount, opts, ...)
            local res = Game._s185_res
            local u = res and State.units and State.units[uid]
            if u and type(opts) == "table" and opts.source == "terrain" and type(amount) == "number" then
                local hd = res.hazard_dmg
                if hd and hd[u.owner] then
                    hd[u.owner] = hd[u.owner] + amount
                    local split = (Game._s185_how == "start") and res.hazard_dmg_start or res.hazard_dmg_move
                    if split and split[u.owner] then
                        split[u.owner] = split[u.owner] + amount
                    end
                    -- the finer split: how (cross / enter / start) x what (a charge or anything else)
                    local tb = debug and debug.traceback and debug.traceback() or ""
                    local what = tb:find("charge", 1, true) and "charge" or "other"
                    local key = tostring(Game._s185_how) .. "_" .. what
                    res.hazard_kinds = res.hazard_kinds or { player1 = {}, player2 = {} }
                    local kk = res.hazard_kinds[u.owner]
                    if kk then
                        kk[key] = (kk[key] or 0) + amount
                    end
                end
            end
            return apply(uid, amount, opts, ...)
        end
    end
    -- S100: a measurement tweak. BOT_MATCH_TWEAK names a Lua file run once on
    -- the loaded engine (flip an ablation key, change a tunable); when it
    -- returns a function, that runs at the start of every game as well. The
    -- path is written into every result, so a tweaked run cannot pass for a
    -- plain one.
    local tweak = os.getenv("BOT_MATCH_TWEAK")
    if tweak and tweak ~= "" then
        Game.tweak_path = tweak
        local per_game = dofile(tweak)
        if type(per_game) == "function" then
            Game.tweak_fn = per_game
        end
    end
    Game._loaded = true
end

---Learned policy stage 0: a deterministic game. Two clock reads make a
---headless game depend on timing: spells.lua builds summoned units' ids from
---os.clock (and pairs over those ids then follows the clock), and the bot's
---terrain search slices by Bot._clock milliseconds. On: os.clock answers
---spells.lua with a per-game counter (reset by play_one) and Bot._clock is
---nil (the count caps alone, as live in TTS, where there is no os). Every
---other os.clock caller -- the deadline, cpu_s, the recorder's timing -- reads
---the real clock. Off (the default) restores both.
---@param on boolean
function Game.set_deterministic(on)
    Game.deterministic = on and true or false
    if not Game._real_clock then
        local real = os.clock
        Game._real_clock = real
        Game._det_n = 0
        os.clock = function() -- luacheck: ignore 122 (the harness owns this process)
            if Game.deterministic then
                local info = debug.getinfo(2, "S")
                local src = info and info.source or ""
                if src:match("[/\\]spells%.lua$") then
                    Game._det_n = Game._det_n + 1
                    return Game._det_n + 0.5
                end
            end
            return real()
        end
    end
    if rawget(_G, "Bot") then
        if on then
            if Game._bot_clock == nil then
                Game._bot_clock = Bot._clock or false
            end
            Bot._clock = nil
        elseif Game._bot_clock ~= nil then
            Bot._clock = Game._bot_clock or nil
            Game._bot_clock = nil
        end
    end
end

---A seeker whose terrain has not been captured live yet plays with another box's captured pieces, when its Terrain
---bag holds the same tokens (same texture URL and scale per token, measured in the mod JSON): `{ <key> = <lender> }`.
---Add a row for a new deck until `scripts/capture_terrain_fixture.py --seekers <key>` and
---`scripts/gen_terrain_fixture.py ... --keep-existing` have written that seeker into terrain_fixture.lua, then
---remove it. Nar'Tak borrowed Auric's until his capture (2026-12-08). Mad Jonru stage 13 (2026-12-09): the Mad
---Jonru box's Terrain bag holds Vorendal's five Deathshroud Mire tokens (texture URL and scaleX equal, token for token,
---in the mod JSON), so it borrowed Vorendal's capture until its own (2026-12-09). Empty today.
Game.TERRAIN_STAND_INS = {}

---A seeker box's five terrain pieces: its live capture, else its stand-in's.
---@param key string a SEEKER_LIST key
---@return table|nil
function Game.terrain_of(key)
    local terrain = Game.TERRAIN or {}
    if terrain[key] then
        return terrain[key]
    end
    local stand_in = Game.TERRAIN_STAND_INS[key]
    return stand_in and terrain[stand_in] or nil
end

---The 30-card deck, seeker and legacy of a seeker box, resolved the way
---Setup.unpack_deck_box / classify_seeker_deck_card do (CARD_ID_MAP + CARD_DB).
---@param key string a SEEKER_LIST key
---@return table { deck = {names}, seeker = name, legacy = name, unmapped = {ids} }
function Game.resolve_deck(key)
    local box = Game.DECKS[key]
    assert(box, "unknown seeker key: " .. tostring(key))
    local out = { deck = {}, seeker = nil, legacy = nil, unmapped = {} }
    for _, cid in ipairs(box.card_ids) do
        local name = Config.map_card_id(cid)
        local db = name and CARD_DB[name]
        if not name or name == "" then
            table.insert(out.unmapped, cid)
        elseif db and db.card_type == "seeker" then
            out.seeker = name
        elseif db and db.card_type == "legacy" then
            out.legacy = name
        else
            table.insert(out.deck, name)
        end
    end
    return out
end

---Standee base radius per unit card, from the seeker boxes' Models bags
---(every shipped standee shares one mesh: radius = scaleX * BASE_PER_SCALE,
---measured live 0.591" at 1.2 and 0.886" at 1.8 -- docs/dev/driving_the_game.md).
Game.BASE_PER_SCALE = 0.4925
---Model nickname <-> card name mismatches in the shipped boxes.
Game.MODEL_ALIASES = { ["Disciple of Anush-Vah"] = "Anush-Vah Disciple" }
---S322 (review: list units with no box model played on the world's 0.75" fallback base): the standee
---Transform.scaleX of the unit cards of the community deck lists (scripts/agent_bridge/community_decks.json) that no
---seeker box ships, from the mod's "Miniature Pool" bag and the reinforcement packs (the same mesh as the boxes'
---standees; Mods/Workshop/3408533548.json, measured 2026-12-27).
Game.EXTRA_BASE_SCALES = {
    ["Athan, Prime Decimator"] = 1.8,
    ["Behemoth Khuyakine"] = 2.4,
    ["Irynia and Aratan"] = 1.8,
    ["Liastrum Accumulator"] = 1.2,
    ["Masarin Deathsinger"] = 1.2,
    ["Mashr"] = 1.2,
    ["Siro, Hand of Law"] = 1.8,
    ["Thaumite Mercenary"] = 1.2,
}

local function base_scale_index()
    if Game._scales then
        return Game._scales
    end
    local idx = {}
    for _, box in pairs(Game.DECKS) do
        for name, sc in pairs(box.base_scales or {}) do
            idx[name] = math.max(idx[name] or 0, sc)
        end
    end
    for name, sc in pairs(Game.EXTRA_BASE_SCALES) do
        idx[name] = idx[name] or sc
    end
    Game._scales = idx
    return idx
end

---A unit card's live base radius in inches, or nil when no box ships a model.
---@param card_name string|nil
---@return number|nil
function Game.base_radius_of(card_name)
    if not card_name then
        return nil
    end
    local idx = base_scale_index()
    local sc = idx[card_name] or idx[Game.MODEL_ALIASES[card_name] or ""]
    return sc and (sc * Game.BASE_PER_SCALE) or nil
end

---S103 (H1): the physical models a seeker box's Models bag holds, one model
---NICKNAME per model (the name the live model carries -- "Anush-Vah Disciple"
---for the card "Disciple of Anush-Vah"; the claim's own alias table matches
---it): each unit card's copies in the deck, the Seeker, and one of any other
---model the box ships (a summon such as Kar-Mamok). Measured against the
---shipped Models bags (Mods/Workshop/3408533548.json, 2026-11-15): these
---per-name counts equal the bags' for all ten boxes.
---S302: with a community deck list (`list`, Game.check_deck_list's shape) the list's unit copies and the Seeker,
---plus one of each model the box ships that is no unit card of its own box deck (a summon such as Kar-Mamok); a box
---unit the list does not hold has no model in the tray.
---@param key string a SEEKER_LIST key
---@param list table|nil a deck list { name, cards = { [card] = copies } }; nil: the box deck
---@return string[] names, sorted (the tray order is then the seed's alone)
function Game.models_of(key, list)
    local box_deck = Game.resolve_deck(key)
    local d = list and Game.custom_deck(key, list) or box_deck
    local box = Game.DECKS[key]
    local count = {}
    local function add(card_name)
        local model = Game.MODEL_ALIASES[card_name] or card_name
        count[model] = (count[model] or 0) + 1
    end
    for _, name in ipairs(d.deck) do
        local cd = CARD_DB[name]
        if cd and cd.card_type == "unit" then
            add(name)
        end
    end
    if d.seeker then
        add(d.seeker)
    end
    local box_units = {}
    if list then
        for _, name in ipairs(box_deck.deck) do
            box_units[Game.MODEL_ALIASES[name] or name] = true
        end
    end
    for model in pairs(box.base_scales or {}) do
        if not count[model] and not box_units[model] then
            count[model] = 1
        end
    end
    local names = {}
    for name in pairs(count) do
        table.insert(names, name)
    end
    table.sort(names)
    local out = {}
    for _, name in ipairs(names) do
        for _ = 1, count[name] do
            table.insert(out, name)
        end
    end
    return out
end

-- ---------------------------------------------------------------------------------------------------------------
-- S302 (community content step 3): a seat may play a deck list given as card names and counts (a community list,
-- scripts/agent_bridge/community_decks.json) instead of its Seeker's box deck; the Seeker and the Legacy stay the
-- box's. A list is { name = <its name>, cards = { [card name] = copies } }; sideboards are not loaded. Deck building
-- (docs/reference/game_rules.md 2.6 and 18): 30-50 cards, units / spells / items only (no relic, Seeker, Legacy or
-- terrain), copies by rank (basic 3, elite 2, unique 1). The faction rule is not checked: the card data records one
-- faction per card and none of a Seeker's second sigil.
-- ---------------------------------------------------------------------------------------------------------------
Game.DECK_SIZE_MIN, Game.DECK_SIZE_MAX = 30, 50
Game.DECK_COPY_LIMIT = { basic = 3, elite = 2, unique = 1 }
Game.DECK_CARD_TYPES = { unit = true, channel = true, swift = true, attachment = true }
-- the lists the next game seeds ({ player1 = list|nil, player2 = list|nil }; Game.set_seat_decks); nil: box decks
Game.SEAT_DECKS = nil
-- the seats whose list the opponent's view must not take for the box's (Game.hide_custom_lists)
Game._custom_seats = {}

local function sorted_keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out, function(a, b)
        return tostring(a) < tostring(b)
    end)
    return out
end

---Is `list` a legal deck list by the card data (CARD_DB, generated from data/card_database.json)? Every problem is
---named, joined by "; ".
---@param list table|nil { name, cards = { [card] = copies } }
---@return boolean ok
---@return string|nil why
function Game.check_deck_list(list)
    if type(list) ~= "table" or type(list.cards) ~= "table" then
        return false, "a deck list needs its cards: { name, cards = { [card name] = copies } }"
    end
    local bad, total = {}, 0
    for _, name in ipairs(sorted_keys(list.cards)) do
        local n = list.cards[name]
        local cd = type(name) == "string" and CARD_DB[name] or nil
        if type(n) ~= "number" or n < 1 or n % 1 ~= 0 then
            bad[#bad + 1] = tostring(name) .. ": copies must be a whole number of 1 or more, not " .. tostring(n)
        elseif not cd then
            bad[#bad + 1] = "unknown card " .. string.format("%q", tostring(name)) .. " (not in the card data)"
        elseif not Game.DECK_CARD_TYPES[cd.card_type] then
            bad[#bad + 1] = name .. " is a " .. tostring(cd.card_type) .. " card, not a deck card"
        else
            local cap = Game.DECK_COPY_LIMIT[cd.rank]
            if not cap then
                bad[#bad + 1] = name .. " has no rank the copy limits know (" .. tostring(cd.rank) .. ")"
            elseif n > cap then
                bad[#bad + 1] = name .. ": " .. n .. " copies, a " .. cd.rank .. " card allows " .. cap
            end
        end
        if type(n) == "number" then
            total = total + n
        end
    end
    if total < Game.DECK_SIZE_MIN or total > Game.DECK_SIZE_MAX then
        bad[#bad + 1] = "the list holds "
            .. total
            .. " cards; a deck holds "
            .. Game.DECK_SIZE_MIN
            .. " to "
            .. Game.DECK_SIZE_MAX
    end
    if #bad > 0 then
        return false, table.concat(bad, "; ")
    end
    return true, nil
end

---A seat's deck from a deck list, in Game.resolve_deck's shape: the list's cards (copies expanded, by name: the
---seed alone then decides the shuffle), the box's own Seeker and Legacy.
---@param key string a SEEKER_LIST key
---@param list table a checked deck list
---@return table { deck = {names}, seeker = name, legacy = name, unmapped = {}, list = name }
function Game.custom_deck(key, list)
    local box = Game.resolve_deck(key)
    local out = { deck = {}, seeker = box.seeker, legacy = box.legacy, unmapped = {}, list = list.name }
    for _, name in ipairs(sorted_keys(list.cards)) do
        for _ = 1, list.cards[name] do
            out.deck[#out.deck + 1] = name
        end
    end
    return out
end

---Store the lists the next game seeds (the play console's door: the two-seat host calls it before the game's first
---request, scripts/agent_bridge/two_seats.py). Each list is checked first; nothing is stored when one fails, or
---when a game has already been seeded in this process.
---@param decks table { player1 = list|nil, player2 = list|nil }
---@return table { ok = true, seats = { [pk] = { name, cards } } } or { error = text }
function Game.set_seat_decks(decks)
    if Game._decks_seeded then
        return { error = "a game is already seeded in this process: deck lists are set before its first request" }
    end
    if type(decks) ~= "table" then
        return { error = "deck lists: { player1 = list, player2 = list }" }
    end
    local out = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        local l = decks[pk]
        if l ~= nil then
            local ok, why = Game.check_deck_list(l)
            if not ok then
                return { error = "deck list for " .. pk .. " (" .. tostring(l.name) .. "): " .. tostring(why) }
            end
            local n = 0
            for _, k in pairs(l.cards) do
                n = n + k
            end
            out[pk] = { name = l.name, cards = n }
        end
    end
    Game.SEAT_DECKS = { player1 = decks.player1, player2 = decks.player2 }
    return { ok = true, seats = out }
end

---Game.set_seat_decks from a JSON file ({ "player1": list|null, "player2": list|null }); the reply as one JSON line.
---@param path string
---@return string
function Game.set_seat_decks_file(path)
    local f = io.open(path, "r")
    if not f then
        return Game.json({ error = "no deck file" })
    end
    local text = f:read("a")
    f:close()
    local ok, t = pcall(Game.Intent.json_decode, text)
    if not ok or type(t) ~= "table" then
        return Game.json({ error = "the deck file is not JSON: " .. tostring(t) })
    end
    return Game.json(Game.set_seat_decks(t))
end

---Ruling 24 (delegated; scripts/cache/bridge_games/RULINGS_LOG.md): a standard Seeker deck's printed list is
---public, a custom deck's never. The play console's AB.standard_deck (scripts/agent_bridge/bridge.lua) finds a seat's
---list by its Seeker card alone, so a seat on a community list would be reported as playing its box list: for the
---seats in `custom` it answers "hidden" instead; every other seat as before. Installed once (a later call only
---changes the seats); nothing is installed while no seat plays a list.
---@param custom table { [pk] = true }
function Game.hide_custom_lists(custom)
    Game._custom_seats = custom or {}
    local ab = rawget(_G, "AB")
    if type(ab) ~= "table" or type(ab.standard_deck) ~= "function" or ab.standard_deck == Game._std_wrap then
        return
    end
    if next(Game._custom_seats) == nil then
        return
    end
    local base = ab.standard_deck
    Game._std_wrap = function(pk, ...)
        if Game._custom_seats[pk] then
            return nil, "the enemy plays a custom deck list (not its Seeker's box deck): its list is hidden"
        end
        return base(pk, ...)
    end
    ab.standard_deck = Game._std_wrap
end

---Seed one seat as unpack_deck_box + _record_asset_card leave it (S302: with `list`, its cards instead of the box
---deck's).
local function seed_seat(pk, key, list)
    local d = list and Game.custom_deck(key, list) or Game.resolve_deck(key)
    local p = State.players[pk]
    p.deck = d.deck
    p.seeker_card = d.seeker
    p.legacy_card = d.legacy
    if d.legacy then
        EffectRegistry.register_legacy(pk, d.legacy)
        local db = CARD_DB[d.legacy]
        if db and db.echo_cost then
            p.echo = db.echo_cost
        end
    end
    -- unpack_deck_box shuffles the physical deck; the scan reads it in that order.
    for i = #p.deck, 2, -1 do
        local j = math.random(1, i)
        p.deck[i], p.deck[j] = p.deck[j], p.deck[i]
    end
    return d
end
Game.seed_seat = seed_seat

local function summary_of_decision(d)
    if not d then
        return nil
    end
    return { type = d.type, player_key = d.player_key, unit_id = d.unit_id }
end

---Install the CPU deadline, keeping whatever hook was there (a coverage tool,
---a profiler) to put back afterwards. The hook raises on EVERY count after the
---deadline (engine pcalls swallow the first), so it escapes to the loop's own
---pcall within a few hundred thousand instructions; `flag.hit` tells the loop.
local function arm_deadline(seconds, flag, excluded)
    local prev = { debug.gethook() }
    local t0 = os.clock()
    debug.sethook(function()
        -- Learned policy stage 0 (M2): the recorder's own time (excluded())
        -- never counts, so a recorded game times out only where a plain one would.
        if os.clock() - t0 - (excluded and excluded() or 0) > seconds then
            flag.hit = true
            error("__bot_match_deadline__", 0)
        end
    end, "", 100000)
    return prev
end

local function disarm_deadline(prev)
    if prev and prev[1] then
        debug.sethook(prev[1], prev[2], prev[3])
    else
        debug.sethook()
    end
end

---Every Wait registration still parked (condition + deferred time).
local function wait_parked()
    local n = 0
    pcall(function()
        n = _tts_mock.wait_pending() + (_tts_mock.wait_time_pending and _tts_mock.wait_time_pending() or 0)
    end)
    return n
end

local function copy_hits(t)
    local out = {}
    for pk, tags in pairs(type(t) == "table" and t or {}) do
        local c = {}
        local total = 0
        for tag, n in pairs(type(tags) == "table" and tags or {}) do
            c[tostring(tag)] = n
            total = total + (tonumber(n) or 0)
        end
        out[pk] = { total = total, tags = c }
    end
    return out
end

---The terrain the game ended with: pieces per seat, pieces carrying regions.
local function terrain_summary()
    local out = { placed = 0, with_regions = 0, regions = 0, by_seat = { player1 = 0, player2 = 0 } }
    for _, e in pairs(State.terrain_pieces or {}) do
        out.placed = out.placed + 1
        -- Tray entries carry no owner (capture_terrain_tray never sets one);
        -- the world's GUIDs do: tr<n> = Red's bag, tb<n> = Blue's.
        local g = tostring(e.guid)
        local owner = (g:sub(1, 2) == "tr" and "player1") or (g:sub(1, 2) == "tb" and "player2") or e.owner
        if out.by_seat[owner] then
            out.by_seat[owner] = out.by_seat[owner] + 1
        end
        local n = type(e.regions) == "table" and #e.regions or 0
        out.regions = out.regions + n
        if n > 0 then
            out.with_regions = out.with_regions + 1
        end
    end
    return out
end

-- ---------------------------------------------------------------------------
-- S100: per-seat probe counters (phase_3h.md §3.4 "probe counters in the
-- result"). Read off the engine's own events by wrapping the four fire
-- functions for the length of one game -- nothing is registered as a
-- listener, so no handler order changes and Events.reset cannot drop it.
-- The wrappers call the original first-class and pass every return through.
-- ---------------------------------------------------------------------------

local PROBE_FIRES = { "fire", "fire_ordered", "fire_async", "fire_pipeline" }

local function new_probe_seat()
    return {
        deployed = 0,
        deployed_cost = 0,
        lost = 0,
        lost_cost = 0,
        seeker_lost = 0,
        carrier_lost = 0,
        kills = 0,
        relics = 0,
        first_relic_round = 0,
        spells = 0,
        skills = 0,
        items = 0,
        attacks = 0,
        act_strikes = 0,
        act_away = 0,
        damage_dealt = 0,
        damage_taken = 0,
        by_round = {},
        -- S104: the positional counters (definitions at install_probe).
        activations = 0,
        lone_commits = 0,
        lone_commits_strict = 0,
        carrier_lone = 0,
        seeker_lone = 0,
        units_lost = 0,
        carriers_lost = 0,
        seekers_lost = 0,
        fed = 0,
        kills_on_lone = 0,
        first_blood_round = 0,
        charges = 0,
        ranged_charges = 0,
        ranged_shots = 0,
        shots_from_contact = 0,
        idle_activations = 0,
        moves = 0,
        short_moves = 0,
        wasted_reach = 0,
        wasted_samples = {},
        backtrack = 0,
        still_rounds = 0,
        still_rounds_free = 0,
        reinforcements = 0,
        home_deploys = 0,
        stationary_home = 0,
        bids_made = 0,
        bids_passed = 0,
        bid_cost = 0,
        spells_action = 0,
        echo_unspent_end = 0,
        hand_end = 0,
        claims_by_round = {},
    }
end

-- ---------------------------------------------------------------------------
-- S104: geometry for the positional counters. Rim to rim in inches, every
-- base read through Movement.base_radius_of (the engine's one base read; the
-- harness world gives each unit its box standee's base). Read-only: nothing
-- here writes engine state (no Engagement.update -- contact is computed).
-- ---------------------------------------------------------------------------

local K = {}
Game.K = K
K.CONTACT = 1.0 -- engagement range (Config.ENGAGEMENT_RANGE), + 0.05 tolerance
-- The STRICT lone predicate (S104 first cut; lone_commits_strict):
K.LONE_NEAR = 3.0 -- lone: enemies within this rim distance
K.LONE_NEAR_N = 2
K.LONE_REACH_N = 3 -- lone: unactivated enemies whose SPD covers the unit
K.LONE_ALLY = 6.0 -- lone: no own unit within this rim distance
-- The lone predicate (S104 follow-up, re-derived from the hand games; lone_commits):
K.LONE2_ALLY = 5.0 -- no other own unit within this rim distance
K.LONE2_NOW_N = 2 -- >= this many enemies that can still act this round reach it ...
K.LONE2_ALL_N = 3 -- ... or >= this many enemies in all (acted or not) reach it
K.COMMIT_MIN = 0.5 -- an activation "commits" when the unit moved at least this far
K.SHORT_SHARE = 0.7
K.BACKTRACK = 1.5
K.WASTE_GAP = 1.5 -- S124 wasted_reach: rim inches short of the goal
K.HOME_FORWARD = 6.0
K.RANGED_RNG = 8

local function k_inches(a, b)
    local ax, az = Movement.xz(a)
    local bx, bz = Movement.xz(b)
    if not (ax and bx) then
        return math.huge
    end
    return Movement.to_inches(math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2))
end
K.inches = k_inches

local function k_radius(u)
    local ok, r = pcall(Movement.base_radius_of, u)
    return (ok and type(r) == "number") and r or 0.75
end

local function k_placed(u)
    return u ~= nil and u.position ~= nil and (u.health == nil or u.health > 0)
end

---Rim distance from a base of radius `r` at `pos` to unit `uid`.
local function k_rim(pos, r, uid)
    local u = State.units[uid]
    if not k_placed(u) then
        return math.huge
    end
    return math.max(0, k_inches(pos, u.position) - r - k_radius(u))
end

local function k_stat(uid, key)
    local u = State.units[uid]
    local base = u and u.stats and u.stats[key]
    if type(base) ~= "number" then
        return nil
    end
    local ok, v = pcall(Combat.effective_stat, uid, key)
    return (ok and type(v) == "number") and v or base
end

local function k_is_seeker(u)
    local cd = u and CARD_DB[u.card_name]
    return cd ~= nil and cd.card_type == "seeker"
end

---Placed living units: own = true -> of `pk`, false -> of the other seat.
local function k_units(pk, own)
    local out = {}
    for uid, u in pairs(State.units or {}) do
        if k_placed(u) and u.owner and ((u.owner == pk) == own) then
            table.insert(out, uid)
        end
    end
    return out
end

---Enemies of `pk` in contact (rim <= 1") with a base of radius `r` at `pos`.
local function k_contacts(pos, r, pk)
    local n = 0
    for _, eid in ipairs(k_units(pk, false)) do
        if k_rim(pos, r, eid) <= K.CONTACT + 0.05 then
            n = n + 1
        end
    end
    return n
end

---Is a base of radius `r` at `pos` within `reach` (rim; 1" default) of an
---active husk (Placement.HUSK_BASE_RADIUS: the headless husk has no standee)?
local function k_husk_within(pos, r, reach)
    local hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
    local ok, list = pcall(Endgame.get_active_husks)
    for _, hid in ipairs((ok and list) or {}) do
        local h = State.husks and State.husks[hid]
        if h and h.position and k_inches(pos, h.position) - r - hr <= (reach or K.CONTACT) + 0.05 then
            return true
        end
    end
    return false
end

---A ranged unit: effective RNG >= 8, or the card's "Ranged Only".
local function k_ranged(uid)
    if (k_stat(uid, "rng") or 0) >= K.RANGED_RNG then
        return true
    end
    local u = State.units[uid]
    local cd = u and CARD_DB[u.card_name]
    for _, s in ipairs((cd and cd.skills) or {}) do
        if type(s) == "table" and s.name == "Ranged Only" then
            return true
        end
    end
    return false
end

---The STRICT lone predicate (lone_commits_strict, the S104 first cut).
---Unit `uid` standing at `pos` (default: where it stands) is LONE when no
---OTHER own placed unit is within 6" (rim) of it, AND either >= 2 enemy units
---are within 3" (rim) of it, or >= 3 unactivated (not exhausted) enemy units
---with a SPD have it within their SPD (rim) -- their charge reach,
---approximated as SPD (no path, no terrain).
---@return boolean lone, table detail { near, reach, ally }
function K.lone_at_strict(uid, pos)
    local u = State.units[uid]
    if not (u and u.owner) then
        return false, {}
    end
    pos = pos or u.position
    local r = k_radius(u)
    local near, reach = 0, 0
    for _, eid in ipairs(k_units(u.owner, false)) do
        local rim = k_rim(pos, r, eid)
        if rim <= K.LONE_NEAR then
            near = near + 1
        end
        local e = State.units[eid]
        local spd = k_stat(eid, "spd")
        if not e.exhausted and spd and rim <= spd then
            reach = reach + 1
        end
    end
    local ally = math.huge
    for _, oid in ipairs(k_units(u.owner, true)) do
        if oid ~= uid then
            ally = math.min(ally, k_rim(pos, r, oid))
        end
    end
    local lone = ally > K.LONE_ALLY and (near >= K.LONE_NEAR_N or reach >= K.LONE_REACH_N)
    return lone, { near = near, reach = reach, ally = ally }
end

---The attack reach of enemy `eid` in inches, rim to rim: the largest of its
---charge (2 x effective SPD), move + melee (SPD + 1, or + 3 with Reach),
---melee in contact, and move + shot (SPD + effective RNG) / standing shot --
---Bot._PP.reach, the engine's own bounds (Dash and Boosting included,
---Ranged Only has no melee reach, a stationary unit only its RNG / contact).
---Without Bot._PP: max(2 x SPD, SPD + max(RNG, 1)), stationary max(RNG, 1).
---Straight line: no pathing, no terrain, no LoS (the PP.reach caveats).
function K.reach_of(eid)
    local PP = Bot and Bot._PP
    if PP and PP.reach then
        local ok, r = pcall(PP.reach, eid)
        if ok and type(r) == "table" then
            return math.max(r.melee_charge or 0, r.melee_walk or 0, r.melee or 0, r.shot or 0, r.stand_shot or 0)
        end
    end
    local spd = k_stat(eid, "spd")
    local rng = math.max(k_stat(eid, "rng") or 0, 1)
    if not spd then
        return rng
    end
    return math.max(2 * spd, spd + rng)
end

---THE lone predicate (lone_commits; re-derived from the eleven hand-played
---games of phase_3l_games.md). Unit `uid` standing at `pos` (default: where it
---stands) is LONE when NO other own placed unit is within 5" (rim) of it, AND
---it is inside the attack reach (K.reach_of, rim to rim) of >= 2 enemy units
---that can still act this round (not exhausted) or of >= 3 enemy units in all.
---@return boolean lone, table detail { now, all, ally }
function K.lone_at(uid, pos)
    local u = State.units[uid]
    if not (u and u.owner) then
        return false, {}
    end
    pos = pos or u.position
    local r = k_radius(u)
    local now, all = 0, 0
    for _, eid in ipairs(k_units(u.owner, false)) do
        if k_rim(pos, r, eid) <= K.reach_of(eid) + 0.001 then
            all = all + 1
            if not State.units[eid].exhausted then
                now = now + 1
            end
        end
    end
    local ally = math.huge
    for _, oid in ipairs(k_units(u.owner, true)) do
        if oid ~= uid then
            ally = math.min(ally, k_rim(pos, r, oid))
        end
    end
    local lone = ally > K.LONE2_ALLY and (now >= K.LONE2_NOW_N or all >= K.LONE2_ALL_N)
    return lone, { now = now, all = all, ally = ally }
end

local function k_path_len(a)
    local path = a.path
    if type(path) == "table" and #path >= 2 then
        local len = 0
        for i = 2, #path do
            len = len + k_inches(path[i - 1], path[i])
        end
        return len
    end
    return k_inches(a.origin, a.destination)
end

local function k_home(pk)
    local ok, zone = pcall(function()
        return Bridge._zone_id_for(pk)
    end)
    zone = ok and zone or nil
    local corner = zone and Config.DEPLOYMENT_CORNERS and Config.DEPLOYMENT_CORNERS[zone]
    return zone, corner
end

local function unit_has_relic(unit)
    for _, att in ipairs((unit and unit.attachments) or {}) do
        local cd = CARD_DB and CARD_DB[att]
        if cd and cd.card_type == "relic" then
            return true
        end
    end
    return false
end

---@param res table the game's result; gains res.probe = { player1 = {...}, player2 = {...} }
---@return function restore puts the engine's own fire functions back
local function install_probe(res)
    local P = { player1 = new_probe_seat(), player2 = new_probe_seat() }
    res.probe = P
    local last_attacker_owner = nil

    local function owner_of(unit_id)
        local u = State.units and State.units[unit_id]
        return u and u.owner
    end

    local function tap(name, a, b)
        if name == "on_unit_deployed" and type(a) == "table" then
            local s = P[a.owner]
            if s then
                local cd = CARD_DB[a.card_name]
                s.deployed = s.deployed + 1
                s.deployed_cost = s.deployed_cost + ((cd and cd.echo_cost) or 0)
            end
        elseif name == "on_unit_defeated" and type(a) == "table" then
            local s = P[a.owner]
            if s then
                local cd = CARD_DB[a.card_name]
                s.lost = s.lost + 1
                s.lost_cost = s.lost_cost + ((cd and cd.echo_cost) or 0)
                if cd and cd.card_type == "seeker" then
                    s.seeker_lost = s.seeker_lost + 1
                end
                if unit_has_relic(State.units[a.unit_id]) then
                    s.carrier_lost = s.carrier_lost + 1
                end
            end
            local k = P[a.killer_owner]
            if k and a.killer_owner ~= a.owner then
                k.kills = k.kills + 1
            end
        elseif name == "on_relic_claimed" and type(a) == "table" then
            local s = P[a.owner]
            if s then
                s.relics = s.relics + 1
                if s.first_relic_round == 0 then
                    s.first_relic_round = State.round or 0
                end
            end
        elseif name == "on_spell_played" and type(a) == "table" then
            local s = P[a.player_key]
            if s then
                s.spells = s.spells + 1
            end
        elseif name == "on_skill_used" and type(a) == "table" then
            local s = P[owner_of(a.unit_id)]
            if s then
                s.skills = s.skills + 1
            end
        elseif name == "on_item_equipped" and type(a) == "table" then
            local s = P[a.owner]
            if s then
                s.items = s.items + 1
            end
        elseif name == "on_attack_result" and type(a) == "table" then
            last_attacker_owner = owner_of(a.attacker_id)
            local s = P[last_attacker_owner]
            if s then
                s.attacks = s.attacks + 1
            end
        elseif name == "on_damage_dealt" and type(a) == "table" then
            local victim = owner_of(a.target_id)
            local s = P[victim]
            if s then
                s.damage_taken = s.damage_taken + (tonumber(a.amount) or 0)
                local other = P[victim == "player1" and "player2" or "player1"]
                other.damage_dealt = other.damage_dealt + (tonumber(a.amount) or 0)
            end
        elseif name == "on_phase_change" and b == "end_phase" then
            -- One row per round, read as the action phase closes: what each
            -- seat holds going into the claim and the win check.
            for _, pk in ipairs({ "player1", "player2" }) do
                local pl = State.players[pk]
                local alive, unspent = 0, 0
                for _, u in pairs(State.units) do
                    if u.owner == pk then
                        alive = alive + 1
                        if not u.exhausted then
                            unspent = unspent + 1
                        end
                    end
                end
                table.insert(P[pk].by_round, {
                    round = State.round or 0,
                    mastery = pl.mastery or 0,
                    echo = pl.echo or 0,
                    hand = #(pl.hand or {}),
                    units = alive,
                    idle_units = unspent,
                })
            end
        end
    end

    -- -----------------------------------------------------------------------
    -- S104: the positional counters, per seat, from the same event taps.
    -- Every one is an integer. Definitions (K holds the numbers):
    --
    --   activations        activations that began (on_activation_start).
    --   lone_commits       activations in which the unit COMMITTED (moved or
    --                      charged >= 0.5" in total: path length) and then, at
    --                      a charge's landing (on_move_resolved charge=true) or
    --                      at the activation's end (on_activation_end, or its
    --                      own defeat inside the activation), was LONE by
    --                      K.lone_at: NO other own unit within 5" rim, AND it
    --                      stands inside the attack reach (K.reach_of: the
    --                      largest of charge 2 x SPD, move + melee SPD + 1/3,
    --                      move + shot SPD + RNG, rim to rim, straight line --
    --                      Bot._PP.reach) of >= 2 enemy units that can still
    --                      act this round (not exhausted) OR of >= 3 enemy
    --                      units in all. One per activation. Re-derived from
    --                      the hand games (phase_3l_games.md): the Berserker
    --                      run to (1.1,7.1), the Crossbowman's charge to
    --                      (-8.5,0.5), Kar-Mamok at (9.7,1.8), Tarok Beast 4's
    --                      and the Uncaged Experiment's charges, Thundersteps
    --                      to (-0.5,1.9), the Prowler to (-12.5,2.9), the
    --                      Artillerist to (-4.4,5.3) -- each counts; a grouped
    --                      advance (an ally within 5") never does
    --                      (spec/s104_harness_punisher_spec.lua).
    --   lone_commits_strict the S104 first cut, same commit test, K.lone_at_strict:
    --                      no other own unit within 6" rim, and >= 2 enemies
    --                      within 3" rim or >= 3 unactivated enemies with it
    --                      inside their SPD (rim; charge reach approximated as
    --                      SPD, no path).
    --   carrier_lone       lone_commits by a unit wearing a relic (at the test).
    --   seeker_lone        lone_commits by the seat's Seeker.
    --   units_lost /       units defeated (on_unit_defeated) / of them wearing
    --   carriers_lost /    a relic at the defeat / the Seeker (= the older
    --   seekers_lost       lost / carrier_lost / seeker_lost fields).
    --   fed                units defeated in the SAME round in which they made
    --                      a lone commit (lone_commits' definition).
    --   kills_on_lone      for the KILLER's seat: enemy units it defeated
    --                      (on_unit_defeated killer_owner = this seat) in the
    --                      same round in which they made a lone commit --
    --                      punishment actually delivered.
    --   first_blood_round  the round of this seat's first kill of an enemy
    --                      unit (killer_owner = this seat); 0 = no kill.
    --   charges            charges resolved (on_move_resolved charge=true) by
    --                      the seat's ACTIVE unit.
    --   ranged_charges     of those, by a ranged unit: effective RNG >= 8, or
    --                      the card's "Ranged Only" (RNG 4/6 support is not).
    --   ranged_shots       ranged attacks (on_attack_result attack_type=ranged).
    --   shots_from_contact of those, made with an enemy in contact (rim <= 1").
    --   idle_activations   activations with no move, charge, shift, attack,
    --                      skill, spell or claim by the active unit / seat, by
    --                      a unit then NOT within 1" rim of an active husk.
    --   moves              ordinary moves of the active unit (no charge, shift
    --                      or granted move).
    --   short_moves        of those, path length < 70% of the unit's effective
    --                      SPD, ending neither within 1" of an active husk nor
    --                      in contact with an enemy. (A shooter's short step
    --                      into range counts: the brief's definition.)
    --   wasted_reach       S124: activations with >= 1 ordinary move and no
    --                      attack, skill or claim, ending more than
    --                      K.WASTE_GAP (1.5") rim short of the goal the unit
    --                      was walking to (Bot._PP.last_goal at its last move)
    --                      with movement left (an AP for a move, or >= 2" of
    --                      the last move's SPD unspent), where
    --                      Movement.validate_move accepts a cell >= 2" closer
    --                      on the line to the goal (<= 2 probes, node-capped).
    --   backtrack          activations with >= 2 ordinary moves that ended
    --                      < 1.5" (centre) from where the activation started.
    --   still_rounds       rounds that ended with the seat holding >= 1 placed
    --                      unit with SPD > 0 while none of its units made a
    --                      move, charge or shift over 0.5" (granted moves not
    --                      counted) in that round.
    --   still_rounds_free  of those, with >= 1 such unit not in contact with
    --                      an enemy at the end phase.
    --   reinforcements     units deployed in round >= 2.
    --   home_deploys       of those, placed inside the seat's own deployment
    --                      zone while another own placed unit, not in contact,
    --                      stood >= 6" farther from the zone's corner.
    --   stationary_home    units with no SPD deployed in round 1 inside the
    --                      home zone that never had an enemy or an active husk
    --                      within max(RNG, 1)" rim, checked at deploy, at every
    --                      activation end and at every end phase.
    --   bids_made /        initiative bid decisions (initiative_bid_challenger
    --   bids_passed /      / _holder) the seat answered, by the LAST answer
    --   bid_cost           delivered to each decision table: a card name = a
    --                      bid (its echo_cost summed), anything else = a pass.
    --   spells_action      spells played (on_spell_played) during the action
    --                      phase.
    --   echo_unspent_end   the seat's echo at game end if its hand is not
    --                      empty, else 0; hand_end = the hand's size then.
    --   claims_by_round    relics claimed per round, index = round, dense.
    -- -----------------------------------------------------------------------
    local rec = nil -- the activation being watched
    local lone_round = {} -- [uid] = round of its last lone commit
    local stat_home = {} -- [uid] = { pk, reached }
    local moved_round = {} -- [pk] = true once a unit of the seat moved this round
    local bids, bid_idx = {}, {}
    local walk_goal = nil -- S124: { uid, goal } of the last delivered move answer
    res.probe_faults = 0

    local function seat(pk)
        return P[pk]
    end

    local function book_lone(r, pos)
        if not r.committed then
            return
        end
        local u = State.units[r.uid]
        if not u then
            return
        end
        if not r.lone_strict and K.lone_at_strict(r.uid, pos) then
            r.lone_strict = true
            local s = seat(r.pk)
            s.lone_commits_strict = s.lone_commits_strict + 1
        end
        if not r.lone and K.lone_at(r.uid, pos) then
            r.lone = true
            local s = seat(r.pk)
            s.lone_commits = s.lone_commits + 1
            if unit_has_relic(u) then
                s.carrier_lone = s.carrier_lone + 1
            end
            if k_is_seeker(u) then
                s.seeker_lone = s.seeker_lone + 1
            end
            lone_round[r.uid] = State.round or 0
        end
    end

    local function check_stationary()
        for uid, st in pairs(stat_home) do
            local u = State.units[uid]
            if not st.reached and k_placed(u) then
                local r = k_radius(u)
                local reach = math.max(k_stat(uid, "rng") or 0, 1)
                if k_husk_within(u.position, r, reach) then
                    st.reached = true
                else
                    for _, eid in ipairs(k_units(u.owner, false)) do
                        if k_rim(u.position, r, eid) <= reach + 0.05 then
                            st.reached = true
                            break
                        end
                    end
                end
            end
        end
    end

    local s187_nearest = nil
    local function finish_rec(r)
        if not r or r.done then
            return
        end
        r.done = true
        local s = seat(r.pk)
        local u = State.units[r.uid]
        local pos = (u and u.position) or r.last or r.start
        -- S187 (measurement): an activation that struck; one that ended over
        -- 0.5" farther from the nearest enemy (centre to centre) than it began.
        if r.struck then
            s.act_strikes = s.act_strikes + 1
        end
        if u and u.position and r.d0 then
            local d1 = s187_nearest(u)
            if d1 and d1 > r.d0 + 0.5 then
                s.act_away = s.act_away + 1
            end
        end
        if not r.acted and not (u and k_husk_within(pos, k_radius(u))) then
            s.idle_activations = s.idle_activations + 1
        end
        if r.moves >= 2 and r.start and k_inches(pos, r.start) < K.BACKTRACK then
            s.backtrack = s.backtrack + 1
        end
        -- S124: wasted_reach (definition above).
        if r.moves >= 1 and r.goal and not r.struck and u and pos then
            local ur = k_radius(u)
            local gap = k_inches(pos, r.goal.pos) - (r.goal.exact and 0 or (ur + r.goal.r))
            local spd = k_stat(r.uid, "spd") or 0
            local avail = ((r.ap_left or 0) >= (Config.AP_COST_MOVE or 1)) and spd or (spd - (r.last_len or spd))
            if gap > K.WASTE_GAP and avail >= 2 then
                local px, py, pz = pos[1] or pos.x, pos[2] or pos.y or 1, pos[3] or pos.z
                local gx, gz = r.goal.pos[1] or r.goal.pos.x, r.goal.pos[3] or r.goal.pos.z
                local dx, dz = gx - px, gz - pz
                local l = math.sqrt(dx * dx + dz * dz)
                if l > 1e-6 then
                    local wasted = false
                    for _, d in ipairs({ math.min(avail, gap - 0.5), 2 }) do
                        if not wasted and d >= 2 then
                            local s2 = Movement.to_tts(d) / l
                            local okv, v = pcall(
                                Movement.validate_move,
                                r.uid,
                                { px + dx * s2, py, pz + dz * s2 },
                                { node_cap = 200 }
                            )
                            wasted = okv and type(v) == "table" and v.valid == true
                        end
                    end
                    if wasted then
                        s.wasted_reach = s.wasted_reach + 1
                        if #s.wasted_samples < 8 then
                            table.insert(s.wasted_samples, {
                                round = r.round,
                                unit = u.card_name,
                                gap = math.floor(gap * 10 + 0.5) / 10,
                                ap_left = r.ap_left or 0,
                                moves = r.moves,
                                goal = r.goal.kind,
                                last_len = math.floor((r.last_len or 0) * 10 + 0.5) / 10,
                                pick = r.pick,
                            })
                        end
                    end
                end
            end
        end
    end

    local function s187_nearest_impl(u)
        local best = nil
        for _, e in pairs(State.units) do
            if e.owner ~= u.owner and e.position and (e.health == nil or e.health > 0) then
                local d = k_inches(u.position, e.position)
                if best == nil or d < best then
                    best = d
                end
            end
        end
        return best
    end
    s187_nearest = s187_nearest_impl

    local function ktap(name, a, b)
        if type(a) ~= "table" and name ~= "on_phase_change" then
            return
        end
        if name == "on_activation_start" then
            finish_rec(rec)
            rec = nil
            local u = State.units[a.unit_id]
            if u and seat(u.owner) then
                rec = {
                    uid = a.unit_id,
                    pk = u.owner,
                    round = State.round or 0,
                    start = u.position and Movement.copy_xyz(u.position) or nil,
                    moves = 0,
                    moved = 0,
                    d0 = u.position and s187_nearest(u) or nil,
                }
                local s = seat(u.owner)
                s.activations = s.activations + 1
            end
        elseif name == "on_move_resolved" then
            local mu = State.units[a.unit_id]
            if mu and seat(mu.owner) and not a.granted and k_path_len(a) > 0.5 then
                moved_round[mu.owner] = true
            end
            if not (rec and not rec.done and a.unit_id == rec.uid and not a.granted) then
                return
            end
            local s = seat(rec.pk)
            local u = State.units[rec.uid]
            local len = k_path_len(a)
            rec.acted = true
            rec.moved = rec.moved + len
            rec.last = a.destination
            if rec.moved >= K.COMMIT_MIN then
                rec.committed = true
            end
            if a.charge then
                s.charges = s.charges + 1
                if k_ranged(rec.uid) then
                    s.ranged_charges = s.ranged_charges + 1
                end
                rec.committed = true
                book_lone(rec, a.destination)
            elseif not a.shift then
                rec.moves = rec.moves + 1
                s.moves = s.moves + 1
                -- S124 (wasted_reach): the goal the bot's menu walked toward.
                rec.last_len = len
                -- (the menu's own record of the delivered answer: Bot.move_goal
                -- would bump the level canaries the harness reads)
                local wg = (walk_goal and walk_goal.uid == rec.uid) and walk_goal or nil
                local g = wg and wg.goal or nil
                walk_goal = nil
                local act_m = State.current_activation
                if act_m and act_m.unit_id == rec.uid then
                    rec.ap_after = tonumber(act_m.ap) or 0
                end
                if wg then
                    rec.pick = { prog = wg.prog, best = wg.best, offered = wg.offered, least_bad = wg.least_bad }
                end
                if type(g) == "table" and type(g.position) == "table" then
                    rec.goal = {
                        pos = Movement.copy_xyz(g.position),
                        r = tonumber(g.radius) or 0,
                        exact = g.exact and true or false,
                        kind = tostring(g.kind),
                    }
                end
                local spd = k_stat(rec.uid, "spd")
                local r = k_radius(u)
                if
                    spd
                    and len < K.SHORT_SHARE * spd
                    and not k_husk_within(a.destination, r)
                    and k_contacts(a.destination, r, rec.pk) == 0
                then
                    s.short_moves = s.short_moves + 1
                end
            end
        elseif name == "on_activation_end" then
            if rec and not rec.done and a.unit_id == rec.uid then
                local act = State.current_activation
                rec.ap_left = (act and act.unit_id == rec.uid and tonumber(act.ap)) or rec.ap_after or 0
                book_lone(rec)
                finish_rec(rec)
            end
            check_stationary()
        elseif name == "on_attack_result" then
            local u = State.units[a.attacker_id]
            local s = u and seat(u.owner)
            if s and a.attack_type == "ranged" then
                s.ranged_shots = s.ranged_shots + 1
                if k_contacts(u.position, k_radius(u), u.owner) > 0 then
                    s.shots_from_contact = s.shots_from_contact + 1
                end
            end
            if rec and a.attacker_id == rec.uid then
                rec.acted = true
                rec.struck = true
            end
        elseif name == "on_skill_used" then
            if rec and a.unit_id == rec.uid then
                rec.acted = true
                rec.struck = true
            end
        elseif name == "on_spell_played" then
            local s = seat(a.player_key)
            if s and State.current_phase == "action" then
                s.spells_action = s.spells_action + 1
            end
            if rec and rec.pk == a.player_key then
                rec.acted = true
            end
        elseif name == "on_relic_claimed" then
            local s = seat(a.owner)
            local rd = State.round or 0
            if s and rd >= 1 then
                s.claims_by_round[rd] = (s.claims_by_round[rd] or 0) + 1
            end
            if rec and a.unit_id == rec.uid then
                rec.acted = true
                rec.struck = true
            end
        elseif name == "on_unit_defeated" then
            local s = seat(a.owner)
            if s then
                s.units_lost = s.units_lost + 1
                local u = State.units[a.unit_id]
                if unit_has_relic(u) then
                    s.carriers_lost = s.carriers_lost + 1
                end
                local cd = CARD_DB[a.card_name]
                if cd and cd.card_type == "seeker" then
                    s.seekers_lost = s.seekers_lost + 1
                end
                if rec and not rec.done and rec.uid == a.unit_id then
                    book_lone(rec)
                    finish_rec(rec)
                end
                local rd = State.round or 0
                local killer = a.killer_owner ~= a.owner and seat(a.killer_owner) or nil
                if lone_round[a.unit_id] ~= nil and lone_round[a.unit_id] == rd then
                    s.fed = s.fed + 1
                    if killer then
                        killer.kills_on_lone = killer.kills_on_lone + 1
                    end
                end
                if killer and killer.first_blood_round == 0 then
                    killer.first_blood_round = rd
                end
            end
        elseif name == "on_unit_deployed" then
            local s = seat(a.owner)
            local u = State.units[a.unit_id]
            if not (s and u) then
                return
            end
            local pos = a.position or u.position
            local rd = State.round or 0
            local zone, corner = k_home(a.owner)
            local home = zone ~= nil and pos ~= nil and Movement.is_in_deployment_zone(pos, zone)
            if rd >= 2 then
                s.reinforcements = s.reinforcements + 1
                if home and corner then
                    local mine = k_inches(pos, corner)
                    for _, oid in ipairs(k_units(a.owner, true)) do
                        local o = State.units[oid]
                        if
                            oid ~= a.unit_id
                            and k_contacts(o.position, k_radius(o), a.owner) == 0
                            and k_inches(o.position, corner) >= mine + K.HOME_FORWARD
                        then
                            s.home_deploys = s.home_deploys + 1
                            break
                        end
                    end
                end
            elseif home and type(u.stats and u.stats.spd) ~= "number" then
                stat_home[a.unit_id] = { pk = a.owner, reached = false }
                check_stationary()
            end
        elseif name == "on_phase_change" and b == "end_phase" then
            finish_rec(rec)
            check_stationary()
            for pk, s in pairs(P) do
                local mobile, free = 0, 0
                for _, uid in ipairs(k_units(pk, true)) do
                    local u = State.units[uid]
                    if (k_stat(uid, "spd") or 0) > 0 then
                        mobile = mobile + 1
                        if k_contacts(u.position, k_radius(u), pk) == 0 then
                            free = free + 1
                        end
                    end
                end
                if mobile > 0 and not moved_round[pk] then
                    s.still_rounds = s.still_rounds + 1
                    if free > 0 then
                        s.still_rounds_free = s.still_rounds_free + 1
                    end
                end
                moved_round[pk] = nil
            end
        end
    end
    res._probe_tap = ktap

    ---Bids, read off the answers each seat DELIVERED (Bot._act).
    local orig_act = Bot._act
    if type(orig_act) == "function" then
        Bot._act = function(item, ans, ...)
            pcall(function()
                local d = item and item.decision
                local ty = d and d.type
                if (ty == "initiative_bid_challenger" or ty == "initiative_bid_holder") and seat(item.pk) then
                    local card = type(ans) == "table"
                        and type(ans.value) == "string"
                        and CARD_DB[ans.value]
                        and ans.value
                    local e = bid_idx[d]
                    if not e then
                        e = { pk = item.pk }
                        bid_idx[d] = e
                        table.insert(bids, e)
                    end
                    e.card = card or nil
                end
                -- S124 (wasted_reach): the goal of a delivered move answer.
                local v = type(ans) == "table" and ans.value or nil
                local act = State.current_activation
                if type(v) == "table" and v.action == "move" and act and act.unit_id then
                    local w = Bot._walk_goals and Bot._walk_goals[v.destination] or nil
                    walk_goal = {
                        uid = act.unit_id,
                        goal = w and w.goal,
                        prog = w and w.entry and tonumber(w.entry.progress),
                        best = w and w.best_prog,
                        offered = w and w.offered,
                        least_bad = w and w.entry and w.entry.least_bad or nil,
                    }
                end
            end)
            return orig_act(item, ans, ...)
        end
    end

    local function finish()
        finish_rec(rec)
        rec = nil
        check_stationary()
        for _, e in ipairs(bids) do
            local s = seat(e.pk)
            if e.card then
                s.bids_made = s.bids_made + 1
                local cd = CARD_DB[e.card]
                s.bid_cost = s.bid_cost + ((cd and tonumber(cd.echo_cost)) or 0)
            else
                s.bids_passed = s.bids_passed + 1
            end
        end
        for _, st in pairs(stat_home) do
            if not st.reached then
                local s = seat(st.pk)
                s.stationary_home = s.stationary_home + 1
            end
        end
        local top = State.round or 0
        for pk, s in pairs(P) do
            local pl = State.players and State.players[pk] or {}
            s.hand_end = #(pl.hand or {})
            s.echo_unspent_end = (s.hand_end > 0) and (tonumber(pl.echo) or 0) or 0
            local dense = {}
            local n = top
            for rd in pairs(s.claims_by_round) do
                n = math.max(n, rd)
            end
            for rd = 1, n do
                dense[rd] = s.claims_by_round[rd] or 0
            end
            s.claims_by_round = dense
        end
    end

    local saved = {}
    for _, fname in ipairs(PROBE_FIRES) do
        local orig = Events[fname]
        saved[fname] = orig
        if type(orig) == "function" then
            Events[fname] = function(name, a, b, ...)
                pcall(tap, name, a, b)
                local okk = pcall(ktap, name, a, b)
                if not okk then
                    res.probe_faults = res.probe_faults + 1
                end
                return orig(name, a, b, ...)
            end
        end
    end
    local function restore()
        for fname, orig in pairs(saved) do
            Events[fname] = orig
        end
        if orig_act ~= nil then
            Bot._act = orig_act
        end
    end
    return restore, finish
end
Game.install_probe = install_probe

---Play one game. Never throws.
---@param o table { seed, p1 = {seeker, level}, p2 = {seeker, level}, max_rounds, max_ticks,
---  deadline_s, terrain (default true), freeze (test hook: fn(tick) -> true to stop answering) }
---@return table result
-- ---------------------------------------------------------------------------
-- S152 (stage 2 S-B): a REMOTE seat in the harness, and a scripted seat.
-- ---------------------------------------------------------------------------

---The bot chooser hooks the engine could ask for a seat, as { module name,
---field }: each is wrapped so a call naming the remote seat is a violation.
local REMOTE_HOOKS = {
    { "SpellsSwift", "bot_reaction_chooser" },
    { "SpellsSwift", "bot_proactive_chooser" },
    { "SpellsSwift", "bot_enforce_discard" },
    { "Legacies", "bot_essence_target" },
    { "Events", "bot_trigger_order" },
    { "Necrophage", "bot_would_pick" },
    { "ConvokeFallen", "bot_would_pick" },
}

---Arm `seat` as a remote seat answered by a scripted sink: the options are
---the bot's own list (the agent side's enumerator stand-in; S-C replaces it
---with agent_view.lua), and the sink answers each packet with the bot's first
---answer -- after a refusal the next one, a repeatable answer (a decline, a
---pass) again up to Bot.REPEAT_CAP, as the BOT-e watchdog does. The answers
---are given after each tick (pump), as an agent's arrive between ticks.
---Every way the bot could decide for the seat is spied: the chooser hooks,
---Bot.answers outside the enumerator, Bot._act outside the remote delivery.
---Returns restore, pump.
---@param res table the game's row; res.remote is filled in
---@param seat string
---@param mode string "bot_first"
local function install_remote(res, seat, mode)
    local st = {
        seat = seat,
        mode = mode,
        packets = 0,
        answered = 0,
        refusals_told = 0,
        refused_answers = 0,
        no_answer = 0,
        finals = 0,
        physical = 0,
        ownerless = 0,
        violations = 0,
        violation_log = {},
        by_type = {},
    }
    res.remote = st
    local function violation(tag)
        st.violations = st.violations + 1
        if #st.violation_log < 20 then
            table.insert(st.violation_log, tag)
        end
    end
    local saved_seats = Bot.REMOTE_SEATS
    Bot.REMOTE_SEATS = { [seat] = true }
    local queue = {}
    local enumerating = false
    Bot.set_remote_options(function(item)
        enumerating = true
        local ok, list = pcall(Bot.answers, item)
        enumerating = false
        if not ok then
            error(list)
        end
        return list
    end)
    Bot.set_remote_sink(function(p)
        table.insert(queue, p)
    end)
    local real_answers = Bot.answers
    Bot.answers = function(item)
        if type(item) == "table" and item.pk == seat and not enumerating and Bot.remote_owes(item) then
            violation("Bot.answers " .. tostring(item.decision and item.decision.type or item.kind))
        end
        return real_answers(item)
    end
    local real_act = Bot._act
    Bot._act = function(item, ans)
        -- an owner-less prompt the policy answers while a remote seat plays
        -- (Bot.all_seats_bots): counted and reported, not a violation
        if type(item) == "table" and item.pk == nil then
            st.ownerless = st.ownerless + 1
        end
        if type(item) == "table" and item.pk == seat then
            if Bot.remote_physical(item) then
                st.physical = st.physical + 1
            elseif not Bot._remote.delivering then
                violation("Bot._act " .. tostring(item.decision and item.decision.type or item.kind))
            end
        end
        return real_act(item, ans)
    end
    local wrapped = {}
    local function wrap_hooks()
        for _, h in ipairs(REMOTE_HOOKS) do
            local mod = rawget(_G, h[1])
            local cur = mod and mod[h[2]]
            local key = h[1] .. "." .. h[2]
            if type(cur) == "function" and (wrapped[key] == nil or wrapped[key].fn ~= cur) then
                local inner = cur
                local fn
                fn = function(pk, ...)
                    if pk == seat then
                        violation(key)
                    end
                    return inner(pk, ...)
                end
                wrapped[key] = { fn = fn, inner = inner, mod = mod, field = h[2] }
                mod[h[2]] = fn
            end
        end
    end
    wrap_hooks()
    local ok_arm, why = Bot.set_remote(seat, true)
    if not ok_arm then
        error("remote seat refused: " .. tostring(why))
    end
    -- what the sink answered last: { id, idx, repeats }
    local last = nil
    local function answer(p)
        st.packets = st.packets + 1
        st.by_type[tostring(p.type)] = (st.by_type[tostring(p.type)] or 0) + 1
        if p.refused then
            st.refusals_told = st.refusals_told + 1
        end
        if p.final then
            st.finals = st.finals + 1
            return
        end
        local cur = Bot._remote.cur
        if not cur or cur.id ~= p.id then
            return
        end
        local opts = cur.options or {}
        local idx, repeats = 1, 0
        if p.refused and last then
            local prev = opts[last.idx]
            local cap = (p.reason == "unchanged") and Bot.DIE_REROLL_CAP or Bot.REPEAT_CAP
            if prev and prev.repeatable and last.repeats < cap then
                idx, repeats = last.idx, last.repeats + 1
            else
                idx = last.idx + 1
            end
        end
        if idx > #opts then
            st.no_answer = st.no_answer + 1
            return
        end
        last = { id = p.id, idx = idx, repeats = repeats }
        local ok = Bot.remote_answer(p.id, p.gen, { code = tostring(idx) })
        if ok then
            st.answered = st.answered + 1
        else
            st.refused_answers = st.refused_answers + 1
        end
    end
    local function pump()
        wrap_hooks()
        local n, done = 0, 0
        while #queue > 0 and n < 50 do
            n = n + 1
            local before = st.answered
            answer(table.remove(queue, 1))
            if st.answered > before then
                done = done + 1
            end
        end
        return done
    end
    local function restore()
        Bot.set_remote(seat, false)
        Bot.set_remote_sink(nil)
        Bot.set_remote_options(nil)
        Bot.REMOTE_SEATS = saved_seats
        Bot.answers = real_answers
        Bot._act = real_act
        for _, w in pairs(wrapped) do
            if w.mod[w.field] == w.fn then
                w.mod[w.field] = w.inner
            end
        end
        st.status = Bot.remote_status()
    end
    return restore, pump
end

---A scripted seat: the bot's own answer list, reordered by a seeded
---generator of its own (never math.random: the dice stream stays the game's)
----- one of the first three answers is moved to the front. The watchdog's
---fallbacks stay behind it, so a refused pick still moves on.
---@param seat string
---@param seed number
---@return function restore
local function install_scripted(seat, seed)
    local x = (tonumber(seed) or 1) % 2147483647
    if x <= 0 then
        x = 1
    end
    local function rnd(n)
        x = (x * 48271) % 2147483647
        return (x % n) + 1
    end
    local real = Bot.answers
    Bot.answers = function(item)
        local list = real(item)
        if type(item) ~= "table" or item.pk ~= seat or type(list) ~= "table" or #list < 2 then
            return list
        end
        local out = {}
        for i, a in ipairs(list) do
            out[i] = a
        end
        local k = rnd(math.min(3, #out))
        local pick = table.remove(out, k)
        table.insert(out, 1, pick)
        return out
    end
    return function()
        Bot.answers = real
    end
end

---S153: a game result's harness outcome. A draw (both decks short at the same
---Refresh on equal mastery, State.game_result.winner == "draw") is outcome
---"draw" with NO winner, so no tally counts it as either seat's win (the
---play console's result_of already reads a nil winner as "draw").
---@param gr table|nil State.game_result
---@return string|nil outcome "win"|"draw" (nil: no result)
---@return string|nil winner "player1"|"player2"|nil
function Game.outcome_of(gr)
    if not gr then
        return nil, nil
    end
    if gr.winner == "draw" then
        return "draw", nil
    end
    return "win", gr.winner
end

local FLAG_TRUE = { ["1"] = true, ["true"] = true, ["on"] = true, ["yes"] = true, ["y"] = true }
local FLAG_FALSE = { ["0"] = true, ["false"] = true, ["off"] = true, ["no"] = true, ["n"] = true, ["none"] = true }
---Flags the bot reads as a switch (bot_match.py BOOL_FLAGS): only a true / false word is accepted.
local BOOL_FLAGS = { setup_v2 = true }

---S192: "key=value,key=value" -> { key = value }: 1/true/on/yes/y -> true, 0/false/off/no/n/none -> false, a
---number -> the number, anything else the string; a BOOL_FLAGS key with any other value is an error. nil / "" ->
---nil.
---@param s string|nil
---@return table|nil
function Game.parse_flags(s)
    if type(s) ~= "string" or s == "" then
        return nil
    end
    local out = {}
    for item in s:gmatch("[^,]+") do
        local k, v = item:match("^%s*([%a_][%w_]*)%s*=%s*(.-)%s*$")
        if not k then
            error("bad seat flag (want key=value): " .. item)
        end
        local low = v:lower()
        if BOOL_FLAGS[k] and not FLAG_TRUE[low] and not FLAG_FALSE[low] then
            error("bad seat flag (" .. k .. " is a switch: 1/true/on/yes/y or 0/false/off/no/n/none): " .. item)
        end
        if FLAG_TRUE[low] then
            out[k] = true
        elseif FLAG_FALSE[low] then
            out[k] = false
        else
            out[k] = tonumber(v) or v
        end
    end
    return out
end

---S192: o.flags ({ player1 = {..}, player2 = {..} }) -> the Bot.seat_flags table the bot reads: the seat keys,
---and [1] / [2] aliasing the same tables. nil when neither seat has a flag.
---@param flags table|nil
---@return table|nil
function Game.seat_flags_table(flags)
    if type(flags) ~= "table" or (flags.player1 == nil and flags.player2 == nil) then
        return nil
    end
    local t = {}
    for i, pk in ipairs({ "player1", "player2" }) do
        if type(flags[pk]) == "table" then
            t[pk] = flags[pk]
            t[i] = flags[pk]
        end
    end
    return t
end

function Game.play_one(o)
    o = o or {}
    local res = {
        seed = tonumber(o.seed) or 1,
        outcome = nil,
        winner = nil,
        reason = nil,
        round = 0,
        mastery = {},
        ticks = 0,
        cpu_s = 0,
        levels_applied = false,
        stuck_info = nil,
        red_lines = {},
        trace_tail = {},
        tick_errors = 0,
        attention = 0,
        attention_log = {},
    }
    local ok_load, err_load = pcall(Game.load_engine, o.root)
    if not ok_load then
        res.outcome = "error"
        res.reason = "load: " .. tostring(err_load)
        return res
    end
    local cfg = {}
    for k, v in pairs(Game.DEFAULTS) do
        cfg[k] = o[k] or v
    end
    local seed = res.seed
    local p1 = o.p1 or { seeker = "sigrith", level = "normal" }
    local p2 = o.p2 or { seeker = "auric", level = "normal" }
    -- S104: the level word "punisher" (or `policy = "punisher"`) plays that
    -- seat with scripts/bot_match/punisher.lua on top of a NORMAL bot seat:
    -- res.pN.level is the bot level the seat really runs ("normal"), and
    -- res.pN.policy names the punisher, so the level gates read it right.
    local punisher_seats = {}
    for pk, p in pairs({ player1 = p1, player2 = p2 }) do
        if p.level == "punisher" or p.policy == "punisher" then
            punisher_seats[pk] = true
        end
    end
    res.p1 = {
        seeker = p1.seeker,
        level = punisher_seats.player1 and "normal" or (p1.level or "normal"),
        policy = punisher_seats.player1 and "punisher" or nil,
    }
    res.p2 = {
        seeker = p2.seeker,
        level = punisher_seats.player2 and "normal" or (p2.level or "normal"),
        policy = punisher_seats.player2 and "punisher" or nil,
    }
    -- S302: the seats' deck lists (o.decks, else the lists Game.set_seat_decks stored), each checked before anything
    -- of the game happens; a seat without one plays its box deck and its result carries no deck_list key
    local decks = o.decks
    if decks == nil then
        decks = Game.SEAT_DECKS
    end
    decks = type(decks) == "table" and decks or {}
    local custom = {}
    for pk, r in pairs({ player1 = res.p1, player2 = res.p2 }) do
        local l = decks[pk]
        if l ~= nil then
            local ok, why = Game.check_deck_list(l)
            if not ok then
                res.outcome = "error"
                res.reason = "deck list for " .. pk .. " (" .. tostring(l and l.name) .. "): " .. tostring(why)
                return res
            end
            local n = 0
            for _, k in pairs(l.cards) do
                n = n + k
            end
            r.deck_list = { name = l.name, cards = n }
            custom[pk] = true
        end
    end
    local with_terrain = o.terrain ~= false
    res.terrain_on = with_terrain
    local t0 = os.clock()
    local world
    local flag = { hit = false }

    -- Anything a PREVIOUS game in this process left parked must never fire
    -- into this one.
    res.wait_leftover_before = wait_parked()
    pcall(_tts_mock.wait_reset)

    -- S92 (RP-10): count every attention by source through the push hook
    -- (State._attention_log is bounded; this is not). The hook is a session
    -- property State.init leaves installed, so set it per game and drop it at
    -- the end.
    res.attention_by_source = {}
    State.on_attention = function(info)
        local key = tostring(info and info.source)
        res.attention_by_source[key] = (res.attention_by_source[key] or 0) + 1
    end

    local ok_all, err_all = pcall(function()
        math.randomseed(seed)
        -- A seeded game must not depend on the games played before it in this
        -- process. Unit ids end in Bridge's deploy counter, which only a new
        -- game's reset restarts (`Bridge.reset_session_caches`); the harness
        -- never ran it, so a later game got ids like `..._98`, string order
        -- between ids changed ("_6" against "_16"), and with it the bots'
        -- choices: the same seed gave a different board depending on which
        -- specs had run first. Found by a shuffled CI run (seed 692819111,
        -- agent_bridge_view_spec "a charge the menu offers is named").
        if Bridge and Bridge.reset_session_caches then
            pcall(Bridge.reset_session_caches)
        end
        -- Learned policy stage 0: a deterministic game (Game.set_deterministic)
        -- restarts the spells.lua id counter here, as math.randomseed restarts the dice.
        Game._det_n = 0
        local trays = nil
        if with_terrain then
            trays = {
                player1 = Game.terrain_of(p1.seeker),
                player2 = Game.terrain_of(p2.seeker),
            }
        end
        local bag_positions = nil
        if Setup and Setup._asset_positions then
            local ap = Setup._asset_positions()
            bag_positions = {
                player1 = ap.Red and ap.Red.terrain_bag and ap.Red.terrain_bag.position,
                player2 = ap.Blue and ap.Blue.terrain_bag and ap.Blue.terrain_bag.position,
            }
        end
        local wopts =
            { husks = true, terrain = trays, bag_positions = bag_positions, base_radius_of = Game.base_radius_of }
        -- S178 round 5: a harness may ask for the TTS-like world (world.lua raw_probe / model_scale)
        for k, v in pairs(type(Game.world_opts) == "table" and Game.world_opts or {}) do
            wopts[k] = v
        end
        -- A fresh engine, the way TTS gets one. The FIRST game in a process
        -- runs onLoad("") (mod load). Every later game runs
        -- Setup.reset_for_new_game() -- the engine's own PLAY AGAIN reset,
        -- which restores the pristine event listeners onLoad captured and
        -- resets every module -- on the PREVIOUS game's world (its teardown
        -- sweeps those pieces), then gets a fresh world. Calling onLoad again
        -- instead would stack listeners game after game in a batch worker.
        -- (Inside busted, _tts_mock.restore() drops Setup._pristine_events
        -- between tests, so each test boots with onLoad again.)
        if Game._booted and Setup._pristine_events ~= nil then
            State.bot_players = { player1 = true, player2 = true }
            Setup.reset_for_new_game()
            world = Game.World.install(wopts)
        else
            world = Game.World.install(wopts)
            onLoad("")
            Game._booted = true
        end
        Bot.stop()
        Bot._watch = nil
        Bot._cooldown = 0
        Bot._carrying = nil
        Bot._rolling = nil
        Bot._placement_plan = nil
        Bot._last_terrain_search = nil
        Bot._terrain_search = nil
        Bot.PACE_TICKS = 0
        State.bot_players = { player1 = true, player2 = true }

        -- Levels: set BEFORE Bot.start() (the policy contract: stored on Bot,
        -- not reset by start), read back now and again at game end.
        if type(Bot.set_level) == "function" and type(Bot.level) == "function" then
            Bot.set_level("player1", res.p1.level)
            Bot.set_level("player2", res.p2.level)
            res.levels_start = { player1 = Bot.level("player1"), player2 = Bot.level("player2") }
        end
        -- S100: tuning keys a seat plays without. Always written (an empty
        -- table per seat), so one game's keys never leak into the next.
        if type(Bot.TUNE_OFF) == "table" then
            Bot.TUNE_OFF.player1 = p1.off or {}
            Bot.TUNE_OFF.player2 = p2.off or {}
            res.tune_off = { player1 = p1.off or {}, player2 = p2.off or {} }
        elseif p1.off or p2.off then
            error("tuning keys asked for, but this bot has no Bot.TUNE_OFF")
        end
        -- S192: per-seat bot flags (bot_match.py --a-flags / --b-flags), e.g. { setup_v2 = true }. Keyed by the
        -- engine's seat keys "player1" / "player2", with [1] / [2] as aliases of the same tables. Always written:
        -- nil when no seat has flags (the bot's defaults), so one game's flags never leak into the next.
        Bot.seat_flags = Game.seat_flags_table(o.flags)
        res.seat_flags = {
            player1 = (o.flags and o.flags.player1) or {},
            player2 = (o.flags and o.flags.player2) or {},
        }
        -- S185: the off key "s185_route" is the OLD ENGINE for that seat's units: their legal chords across
        -- Hazardous terrain are walked as chords (Movement.HAZARD_ROUTE_SEATS names the seats that route).
        -- Always written, so one game's choice never leaks into the next.
        if Movement and Movement.HAZARD_ROUTE ~= nil then
            local r1 = not (p1.off and p1.off.s185_route)
            local r2 = not (p2.off and p2.off.s185_route)
            Movement.HAZARD_ROUTE_SEATS = (r1 and r2) and nil or { player1 = r1 or nil, player2 = r2 or nil }
        end
        -- S185: Hazardous damage taken per seat (every tick: crossing, entering, starting an activation on it)
        res.hazard_dmg = { player1 = 0, player2 = 0 }
        -- split: a move's tick ("crosses" / "enters") or an activation start's ("starts its activation on"),
        -- read off the tick's own chat line (terrain.lua hazard_line prints it just before the damage)
        res.hazard_dmg_move = { player1 = 0, player2 = 0 }
        res.hazard_dmg_start = { player1 = 0, player2 = 0 }
        -- (wrapped once per world: world.lua installs a fresh printToAll per game; a game on the same one, or a
        -- replay, finds the wrapper already there and does not stack another -- review m5)
        if _G.printToAll ~= Game._s185_print then
            local say = _G.printToAll
            Game._s185_print = function(msg, color)
                if type(msg) == "string" and msg:find("Hazardous", 1, true) then
                    Game._s185_how = (msg:find("starts its activation on", 1, true) and "start")
                        or (msg:find(" crosses ", 1, true) and "cross")
                        or "enter"
                end
                return say(msg, color)
            end
            _G.printToAll = Game._s185_print -- luacheck: ignore 122 (the harness owns this process)
        end
        Game._s185_res = res
        -- Nar'Tak stage 15: what each seat played and used this game (scripts/bot_match/usage.lua)
        -- (written {} for a seat that counted nothing; install() again here: a module a spec re-loaded since the
        -- last game is wrapped afresh, and the wrappers count into this Game's Usage)
        res.usage = { player1 = Game.json_object({}), player2 = Game.json_object({}) }
        if Game.Usage then
            Game.Usage.install()
            Game.Usage.res = res.usage
        end
        -- The level-effect canary (agreed with the policy stage): Bot._level_hits
        -- = { [pk] = { [tag] = count } }, bumped whenever the policy branches on
        -- a non-normal level. Cleared IN PLACE per game (the policy may hold it).
        res.level_canary = type(Bot._level_hits) == "table"
        if res.level_canary then
            for k in pairs(Bot._level_hits) do
                Bot._level_hits[k] = nil
            end
        end
        -- S92 (Stage 3a): position casts / point skills the bot answered (sent)
        -- and that then resolved, { [pk] = { [name] = n } }, cleared in place
        -- per game.
        for _, t in ipairs({ Bot._position_uses, Bot._position_resolved }) do
            if type(t) == "table" then
                for k in pairs(t) do
                    t[k] = nil
                end
            end
        end
        -- S92 (M5 stage 3b): the new answers the bot DELIVERED this game
        -- (Bot._answer_counts, { [tag] = n }). Cleared in place per game.
        if type(Bot._answer_counts) == "table" then
            for k in pairs(Bot._answer_counts) do
                Bot._answer_counts[k] = nil
            end
        end

        -- The relic deck + display, as Setup.start_standard seeds them
        -- (setup.lua:1248). start_standard itself cannot run headless (it
        -- clones and shuffles physical objects). Without this every relic
        -- claim is refused and both bots park on husks for the whole game --
        -- measured: 12 rounds, zero damage, a deck-out "win" every game.
        -- Names sorted so the seed alone decides the shuffle.
        local relic_names = {}
        for name, card in pairs(CARD_DB) do
            if card.card_type == "relic" then
                table.insert(relic_names, name)
            end
        end
        table.sort(relic_names)
        Endgame.init_relic_deck(relic_names)
        res.relics = #State.relic_deck + #State.relic_display

        seed_seat("player1", p1.seeker, decks.player1)
        seed_seat("player2", p2.seeker, decks.player2)
        Game._decks_seeded = true
        -- S302: the opponent's view never takes a seat's community list for its box list (ruling 24)
        Game.hide_custom_lists(custom)
        -- S103 (H1): each box's standee models in its seat's tray, as
        -- Setup.unpack_deck_box -> place_models leaves them live.
        res.models = {}
        if world.place_models then
            for pk, key in pairs({ player1 = p1.seeker, player2 = p2.seeker }) do
                res.models[pk] = world.place_models(pk, Game.models_of(key, decks[pk]))
            end
        end
        -- The terrain bags, as unpack_deck_box's terrain branch hands them on.
        for _, pk in ipairs({ "player1", "player2" }) do
            local bag = world.bags[pk]
            if bag then
                Placement.capture_terrain_tray(bag, pk)
            end
        end
        res.tray_pieces = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            local n = 0
            for _ in pairs((State.terrain_trays or {})[pk] or {}) do
                n = n + 1
            end
            res.tray_pieces[pk] = n
        end
        res.tweak = Game.tweak_path
        if Game.tweak_fn then
            Game.tweak_fn(res)
        end
        Bot.start()
        if next(punisher_seats) then
            res.punisher = { faults = 0, reordered = 0 }
            res._punisher_restore = Game.Punisher.install(punisher_seats, res.punisher)
        end
        res._probe_restore, res._probe_finish = install_probe(res)
        res._setup_restore = Game.SetupProbe.install(res)
        -- S152: o.scripted = { [pk] = true } (a scripted seat, above), then
        -- o.remote = { [pk] = "bot_first" } (a remote seat with a scripted sink).
        for pk, on in pairs(o.scripted or {}) do
            if on then
                res.scripted = res.scripted or {}
                res.scripted[pk] = true
                res._scripted_restores = res._scripted_restores or {}
                table.insert(res._scripted_restores, install_scripted(pk, seed * 7 + (pk == "player1" and 1 or 2)))
            end
        end
        for pk, mode in pairs(o.remote or {}) do
            res._remote_restore, res._remote_pump = install_remote(res, pk, mode)
        end
        -- Learned policy stage 0 (opt-in): o.record = { sink = fn(row) } or
        -- { dir = path, run = name, game = id }; o.explore = P (default 0).
        -- Learned policy stage 1: o.policy = { [pk] = model.lua path, a
        -- composite model directory (policy.lua P.load) or a prepared model }
        -- plays that seat's recorded decisions by the model, as o.policy_mode
        -- says (full / kind / spot)
        -- (scripts/bot_match/recorder.lua apply_policy); it needs the
        -- recorder's pass, so a policy seat installs the recorder even
        -- without o.record (its rows then go nowhere).
        local models = nil
        if type(o.policy) == "table" and next(o.policy) then
            models = {}
            for pk, m in pairs(o.policy) do
                if type(m) == "string" then
                    Game._models = Game._models or {}
                    Game._models[m] = Game._models[m] or Game.Policy.load(m)
                    m = Game._models[m]
                end
                models[pk] = m
            end
            res.policy_seats = {}
            for pk in pairs(models) do
                res.policy_seats[pk] = true
            end
        end
        -- The look-ahead seat (o.lookahead = { [pk] = { dir = value model dir, K, N, leak, debug } }):
        -- recorder.lua apply_lookahead; it needs the table-held dice (Game.main installs them first).
        local looks = nil
        if type(o.lookahead) == "table" and next(o.lookahead) then
            assert(Game.Branch and Game.Branch.installed, "a look-ahead seat needs rng=lua before the engine loads")
            looks = {}
            Game._values = Game._values or {}
            for pk, la in pairs(o.lookahead) do
                Game._values[la.dir] = Game._values[la.dir] or Game.Value.load(Game.Policy, la.dir)
                looks[pk] = {
                    value = Game._values[la.dir],
                    K = la.K or 1,
                    N = la.N or 3,
                    leak = la.leak or "full",
                    debug = la.debug,
                    depth = la.depth or 1,
                    M = la.M or 3,
                    true_dice = la.true_dice,
                }
            end
            res.lookahead_seats = {}
            for pk in pairs(looks) do
                res.lookahead_seats[pk] = true
            end
        end
        -- The intent seat (o.intent = { [pk] = { dir = model dir, mode = plan|replan, allow = { intent, .. },
        -- min_p } }): recorder.lua apply_intent.
        local intents = nil
        if type(o.intent) == "table" and next(o.intent) then
            intents = {}
            Game._intent_tags = Game._intent_tags or Game.Intent.load_tags(Game._root or ".")
            Game._intents = Game._intents or {}
            for pk, it in pairs(o.intent) do
                Game._intents[it.dir] = Game._intents[it.dir]
                    or Game.Intent.load(it.dir, Game.Policy, Game.Value, Game._intent_tags)
                local mode = it.mode or "plan"
                assert(Game.Intent.MODES[mode], "intent mode must be plan or replan: " .. tostring(mode))
                local allow = nil
                if type(it.allow) == "table" and #it.allow > 0 then
                    allow = {}
                    for _, x in ipairs(it.allow) do
                        assert(Game.Intent.INTENT_SET[x], "intent allow: unknown intent " .. tostring(x))
                        allow[x] = true
                    end
                end
                intents[pk] = {
                    model = Game._intents[it.dir],
                    mode = mode,
                    allow = allow,
                    min_p = tonumber(it.min_p) or 0,
                    tags = Game._intent_tags,
                    debug = it.debug,
                }
            end
            res.intent_seats = {}
            for pk in pairs(intents) do
                res.intent_seats[pk] = true
            end
        end
        if o.record or models or looks or intents then
            local rc = o.record or { sink = function() end, game = seed }
            local emit = rc.sink
            if not emit then
                local path = rc.dir .. "/game_" .. tostring(rc.game or seed) .. ".jsonl"
                res._rec_fh = assert(io.open(path, "w"))
                local fh = res._rec_fh
                emit = function(row)
                    fh:write(Game.Recorder.json(row), "\n")
                end
            end
            res._rec = Game.Recorder.install({
                emit = emit,
                ids = {
                    run = rc.run,
                    game = rc.game,
                    seed = seed,
                    p1 = p1.seeker .. ":" .. res.p1.level .. (res.p1.policy and ("/" .. res.p1.policy) or ""),
                    p2 = p2.seeker .. ":" .. res.p2.level .. (res.p2.policy and ("/" .. res.p2.policy) or ""),
                    -- the play console: who piloted which seat (scripts/play_console)
                    pilot = rc.pilot,
                    pilot_seat = rc.pilot_seat,
                },
                pilots = rc.pilots,
                explore = o.record and o.explore or 0,
                -- format 3's activation trail only when the record is kept (a policy / look-ahead seat without
                -- o.record needs the menus alone)
                -- (rc.full_trail = false / rc.loe_count = false: the format-2 record, for a cost measurement)
                full_trail = o.record ~= nil and rc.full_trail ~= false,
                loe_count = rc.loe_count,
                explore_mode = o.explore_mode,
                policy = models,
                policy_lib = Game.Policy, -- also the look-ahead's tree evaluator (value.lua)
                policy_margin = o.policy_margin,
                policy_mode = o.policy_mode,
                lookahead = looks,
                intent = intents,
                intent_lib = intents and Game.Intent or nil,
                intent_value_lib = intents and Game.Value or nil,
                branch_lib = looks and Game.Branch or nil,
                value_lib = looks and Game.Value or nil,
                seekers = { player1 = p1.seeker, player2 = p2.seeker },
                root_table = Game,
                policy_kind_allow = o.policy_kind_allow,
                explore_seed = (seed * 31 + (tonumber(rc.game) or 0) * 7919 + 17) % 2147483646 + 1,
                world = world,
            })
            if type(rc.on_record) == "function" then
                rc.on_record(res._rec)
            end
        end
        Phases.start_game()
    end)
    if not ok_all then
        res.outcome = "error"
        res.reason = "setup: " .. tostring(err_all)
    end

    local streak_stuck, streak_idle, since_act, errors = 0, 0, 0, 0
    local last = nil
    local prev_hook = arm_deadline(cfg.deadline_s, flag, function()
        local rc = res._rec
        return rc and rc.excluded and rc.excluded() or 0
    end)

    ---One loop iteration. Returns nothing; sets res.outcome when the game ends.
    local function step()
        if State.game_result then
            res.outcome = Game.outcome_of(State.game_result)
            return
        end
        if (State.round or 0) > cfg.max_rounds then
            res.outcome = "capped"
            res.reason = "round cap " .. cfg.max_rounds
            return
        end
        if res.ticks >= cfg.max_ticks then
            res.outcome = "capped"
            res.reason = "tick cap " .. cfg.max_ticks
            return
        end
        res.ticks = res.ticks + 1
        local word
        if o.freeze and o.freeze(res.ticks) then
            word = "idle"
        else
            local ok, w = pcall(Bot.tick)
            if flag.hit then
                return
            end
            if not ok then
                errors = errors + 1
                res.tick_errors = errors
                table.insert(res.red_lines, "tick error: " .. tostring(w))
                if errors >= cfg.max_errors then
                    res.outcome = "error"
                    res.reason = "tick errors: " .. tostring(w)
                    return
                end
                w = "error"
            end
            word = w
            -- S152: the remote seat's sink answers between ticks, as an
            -- agent's answer arrives; an answer delivered is the seat acting.
            if res._remote_pump then
                local okp, n = pcall(res._remote_pump)
                if not okp then
                    errors = errors + 1
                    res.tick_errors = errors
                    table.insert(res.red_lines, "remote pump: " .. tostring(n))
                elseif (tonumber(n) or 0) > 0 then
                    word = "acted"
                end
            end
        end
        last = word
        -- A tick that ENDED the game is a win, whatever word it returned.
        if State.game_result then
            res.outcome = Game.outcome_of(State.game_result)
            return
        end
        if word == "acted" then
            since_act = 0
        else
            since_act = since_act + 1
        end
        if word == "stuck" then
            streak_stuck = streak_stuck + 1
        else
            streak_stuck = 0
        end
        if word == "idle" then
            -- Nothing a bot owes: let time pass for anything parked on a
            -- predicate (Wait.condition), then let its windows expire.
            streak_idle = streak_idle + 1
            if _tts_mock.wait_pending() > 0 then
                _tts_mock.wait_settle()
                if streak_idle >= 2 then
                    _tts_mock.wait_timeout()
                end
            end
            if State.game_result then
                res.outcome = Game.outcome_of(State.game_result)
                return
            end
        else
            streak_idle = 0
        end
        local why = nil
        if streak_stuck >= cfg.stuck_ticks then
            why = "bot stuck " .. streak_stuck .. "x"
        elseif streak_idle >= cfg.idle_ticks then
            why = "idle " .. streak_idle .. "x with no result"
        elseif since_act >= cfg.no_act_ticks then
            why = since_act .. " ticks without acting"
        end
        if why then
            res.outcome = "stuck"
            res.reason = why
        end
    end

    while not res.outcome do
        local ok, err = pcall(step)
        if flag.hit then
            res.outcome = "timeout"
            res.reason = "cpu deadline " .. cfg.deadline_s .. " s"
            break
        end
        if not ok then
            -- A fault in the loop body itself (a settle callback, a freeze hook).
            errors = errors + 1
            res.tick_errors = errors
            table.insert(res.red_lines, "loop error: " .. tostring(err))
            if errors >= cfg.max_errors then
                res.outcome = "error"
                res.reason = "loop errors: " .. tostring(err)
            end
        end
    end
    disarm_deadline(prev_hook)
    if res._rec then
        pcall(res._rec.stop)
    end
    if res._probe_finish then
        local okf, errf = pcall(res._probe_finish)
        if not okf then
            res.probe_faults = (res.probe_faults or 0) + 1
            table.insert(res.red_lines, "probe finish: " .. tostring(errf))
        end
        res._probe_finish = nil
    end
    res._probe_tap = nil
    if res._setup_restore then
        pcall(res._setup_restore)
        res._setup_restore = nil
    end
    if res._probe_restore then
        pcall(res._probe_restore)
        res._probe_restore = nil
    end
    if res._punisher_restore then
        pcall(res._punisher_restore)
        res._punisher_restore = nil
    end
    -- S152: the remote seat first (it wrapped Bot.answers last), then the scripted seats.
    if res._remote_restore then
        pcall(res._remote_restore)
        res._remote_restore = nil
    end
    res._remote_pump = nil
    for i = #(res._scripted_restores or {}), 1, -1 do
        pcall(res._scripted_restores[i])
    end
    res._scripted_restores = nil

    res.cpu_s = math.floor((os.clock() - t0) * 1000 + 0.5) / 1000
    pcall(function()
        res.round = State.round or 0
        -- S92 (RP-10): how many times the engine raised the attention signal
        -- (State.note_attention: a table repair it could not make, or a decision
        -- give-up) in this game, and the last few, "class source card".
        -- ⚠️ Headless, a "retry_failed" / "desync" can be the FAKE world's
        -- doing (no hand zones, no piles), not the engine's -- read the log.
        res.attention = State._attention_count or 0
        -- S92 fix round: the hook does not see an attention raised from
        -- INSIDE another's hook/HUD call (State.note_attention's re-entrancy
        -- bound suppresses the push, never the count), so the by-source sum
        -- can trail the count. The difference is reported, not hidden.
        local hooked = 0
        for _, n in pairs(res.attention_by_source or {}) do
            hooked = hooked + n
        end
        res.attention_reentrant = res.attention - hooked
        res.attention_log = {}
        for _, a in ipairs(State._attention_log or {}) do
            table.insert(
                res.attention_log,
                tostring(a.class) .. " " .. tostring(a.source) .. " " .. tostring(a.card or "-")
            )
        end
        for _, pk in ipairs({ "player1", "player2" }) do
            res.mastery[pk] = State.players[pk].mastery or 0
        end
        if State.game_result then
            -- S153: a draw keeps res.winner nil (Game.outcome_of).
            local _, w = Game.outcome_of(State.game_result)
            res.winner = w
            res.draw = State.game_result.winner == "draw" or nil
            res.reason = res.reason or State.game_result.reason
        end
        if type(Bot.level) == "function" and res.levels_start then
            res.levels_end = { player1 = Bot.level("player1"), player2 = Bot.level("player2") }
            res.levels_applied = res.levels_start.player1 == res.p1.level
                and res.levels_start.player2 == res.p2.level
                and res.levels_end.player1 == res.p1.level
                and res.levels_end.player2 == res.p2.level
        end
        if res.level_canary then
            res.level_hits = copy_hits(Bot._level_hits)
        end
        if type(Bot._position_uses) == "table" then
            res.position_uses = copy_hits(Bot._position_uses)
        end
        if type(Bot._position_resolved) == "table" then
            res.position_resolved = copy_hits(Bot._position_resolved)
        end
        if type(Bot._answer_counts) == "table" then
            res.answer_counts = {}
            for k, v in pairs(Bot._answer_counts) do
                res.answer_counts[k] = v
            end
        end
        res.terrain = terrain_summary()
        if res.outcome == "stuck" or res.outcome == "error" or res.outcome == "timeout" then
            local w = Bot._watch
            res.stuck_info = {
                last_word = last,
                phase = State.current_phase,
                pending = summary_of_decision(State.pending_decision),
                placement_stage = State.placement and State.placement.stage,
                active_player = State.active_player,
                watch = w and { key = w.key, idx = w.idx, n = w.answers and #w.answers, stuck = w.stuck } or nil,
                last_action = Bot._last_action,
                wait_pending = _tts_mock.wait_pending(),
            }
        end
    end)
    if res._rec then
        local okr, summary = pcall(res._rec.close, res)
        res.record = okr and summary or { faults = 1, last_fault = "close: " .. tostring(summary) }
        res.policy = res.record.policy
        res.lookahead = res.record.lookahead
        res.intent = res.record.intent
        res._rec = nil
    end
    if res._rec_fh then
        pcall(function()
            res._rec_fh:close()
        end)
        res._rec_fh = nil
    end
    pcall(Bot.stop)
    if Game.Usage then
        Game.Usage.res = nil
    end
    -- S192: the seat flags end with the game (a spec's later cases run on the bot's defaults).
    Bot.seat_flags = nil
    State.on_attention = nil
    -- Drain what this game left parked, and prove the queue is empty.
    res.wait_leftover = wait_parked()
    pcall(_tts_mock.wait_reset)
    res.wait_after_drain = wait_parked()
    if world then
        for _, s in ipairs(world.red) do
            if #res.red_lines < 40 then
                table.insert(res.red_lines, s)
            end
        end
        res.n_red = world.nred
        res.trace_tail = world.tail(40)
        res.counters = world.counters
        local missing = {}
        for name in pairs(world.base_missing) do
            table.insert(missing, name)
        end
        table.sort(missing)
        res.base_missing = missing
    end
    -- S185 fix round (review m5): the old-engine seat switch and the damage tally end with the game, so a
    -- spec's later cases (or anything else in the process) run on the routing engine
    if Movement then
        Movement.HAZARD_ROUTE_SEATS = nil
    end
    Game._s185_res = nil
    return res
end

-- ---------------------------------------------------------------------------
-- A tiny JSON encoder (the worker has no JSON library).
-- ---------------------------------------------------------------------------

local function esc(s)
    return (
        s:gsub('[%c"\\]', function(c)
            local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
            return map[c] or string.format("\\u%04x", c:byte())
        end)
    )
end

local function is_array(t)
    local n = 0
    for _ in pairs(t) do
        n = n + 1
    end
    for i = 1, n do
        if t[i] == nil then
            return false
        end
    end
    return true, n
end

-- A table marked as a JSON object: written {} when empty (an unmarked empty table is written []).
local OBJECT_MT = {}

---Mark `t` as a JSON object (Game.json writes it {} when it is empty).
---@param t table
---@return table t
function Game.json_object(t)
    return setmetatable(t, OBJECT_MT)
end

function Game.json(v, depth)
    depth = (depth or 0) + 1
    local t = type(v)
    if v == nil then
        return "null"
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            return "null"
        end
        local mtype = rawget(math, "type")
        if mtype and mtype(v) == "integer" then
            return tostring(v)
        end
        if v == math.floor(v) and math.abs(v) < 1e15 then
            return string.format("%d", v)
        end
        return string.format("%.6g", v)
    elseif t == "string" then
        return '"' .. esc(v) .. '"'
    elseif t == "table" then
        -- (10 since S192: res.setup.eval.<when> holds SetupEval.snapshot()'s own nesting)
        if depth > 10 then
            return '"<deep>"'
        end
        local arr, n = is_array(v)
        local parts = {}
        if arr and n > 0 then
            for i = 1, n do
                parts[i] = Game.json(v[i], depth)
            end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do
            table.insert(keys, tostring(k))
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local val = v[k]
            if val == nil then
                val = v[tonumber(k)]
            end
            table.insert(parts, '"' .. esc(k) .. '":' .. Game.json(val, depth))
        end
        if #parts == 0 then
            return getmetatable(v) == OBJECT_MT and "{}" or "[]"
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return '"' .. esc(tostring(v)) .. '"'
end

-- ---------------------------------------------------------------------------
-- Worker CLI. Args: seed=N p1=seeker:level p2=seeker:level max_rounds=N
-- max_ticks=N deadline=S, or games=FILE (one "seed p1 p2" per line, many games
-- in one process). Prints one JSON line per game. Learned policy stage 0:
-- record=DIR (each game's decision record to DIR/game_<id>.jsonl), run=NAME,
-- explore=P (default 0; scripts/bot_match/recorder.lua), explore_mode=grouped|uniform,
-- det=1 (Game.set_deterministic).
-- ---------------------------------------------------------------------------

---"seeker:level" or "seeker:level-key,key" (S100: the keys are Bot.TUNE keys that
---seat plays WITHOUT, Bot.TUNE_OFF -- new play against old in one run).
local function parse_seat(s)
    local seeker, level, off = tostring(s):match("^([%w_]+):?([%w_]*)%-?([%w_,]*)$")
    local keys = nil
    if off and off ~= "" then
        keys = {}
        for k in off:gmatch("[^,]+") do
            keys[k] = true
        end
    end
    return { seeker = seeker, level = (level ~= "" and level) or "normal", off = keys }
end

function Game.main(argv)
    local a = {}
    for _, kv in ipairs(argv or {}) do
        local k, v = kv:match("^([%w_]+)=(.*)$")
        if k then
            a[k] = v
        end
    end
    local base = {
        max_rounds = tonumber(a.max_rounds),
        max_ticks = tonumber(a.max_ticks),
        deadline_s = tonumber(a.deadline),
        terrain = a.terrain ~= "0",
    }
    -- Learned policy stage 0: det=1 plays every game deterministically.
    if a.det == "1" then
        Game.set_deterministic(true)
    end
    -- rng=lua: the table-held dice generator (branch.lua), installed BEFORE the engine loads (play_one loads
    -- it). A look-ahead seat implies it; a control run beside a look-ahead run should pass it too, so both
    -- play the same dice stream.
    if a.rng == "lua" or (a.lookahead_a or "") ~= "" or (a.lookahead_b or "") ~= "" then
        Game.Branch = Game.Branch or dofile(here() .. "/branch.lua")
        Game.Branch.install_rng()
    end
    local jobs = {}
    if a.games then
        local f = assert(io.open(a.games, "r"))
        for line in f:lines() do
            local id, seed, s1, s2, rest = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)%s*(%S*)")
            if id then
                table.insert(jobs, {
                    id = id,
                    seed = tonumber(seed),
                    p1 = parse_seat(s1),
                    p2 = parse_seat(s2),
                    a_seat = (rest ~= "" and rest) or nil,
                })
            end
        end
        f:close()
    else
        table.insert(jobs, {
            id = a.id or "0",
            seed = tonumber(a.seed) or 1,
            p1 = parse_seat(a.p1 or "sigrith:normal"),
            p2 = parse_seat(a.p2 or "auric:normal"),
        })
    end
    -- S302: decks=FILE (JSON { "player1": {name, cards}|null, "player2": ... }): those seats play the deck lists in
    -- every job (checked by play_one before each game starts)
    local seat_decks = nil
    if a.decks and a.decks ~= "" then
        Game.load_engine() -- (the JSON reader is the intent seat's; after the dice generator above, as play_one's)
        local f = assert(io.open(a.decks, "r"))
        seat_decks = Game.Intent.json_decode(f:read("a"))
        f:close()
    end
    for _, j in ipairs(jobs) do
        local opts = { seed = j.seed, p1 = j.p1, p2 = j.p2, decks = seat_decks }
        for k, v in pairs(base) do
            opts[k] = v
        end
        -- Learned policy stage 0: record=<dir> run=<name> explore=<P>.
        -- Learned policy stage 1: policy_a=PATH / policy_b=PATH play side A /
        -- B (the job's 5th column names A's seat) by a model.lua.
        opts.policy_margin = tonumber(a.policy_margin)
        -- policy_mode=full|kind|spot (recorder.lua R.POLICY_MODES)
        opts.policy_mode = (a.policy_mode and a.policy_mode ~= "") and a.policy_mode or nil
        -- policy_kind_allow=move>end,end>move (kind mode: the transitions an override may make)
        if a.policy_kind_allow and a.policy_kind_allow ~= "" then
            opts.policy_kind_allow = {}
            for t in a.policy_kind_allow:gmatch("[^,]+") do
                table.insert(opts.policy_kind_allow, (t:gsub("^%s+", ""):gsub("%s+$", "")))
            end
        end
        -- the look-ahead seat: lookahead_a=DIR / lookahead_b=DIR (a value model, study9.py), la_k=K
        -- (seeds per branch that rolled), la_n=N (fan candidates), la_leak=full|own, la_debug=1
        if ((a.lookahead_a or "") ~= "" or (a.lookahead_b or "") ~= "") and j.a_seat then
            local b_seat = (j.a_seat == "player1") and "player2" or "player1"
            local function cfg(dir)
                return {
                    dir = dir,
                    K = tonumber(a.la_k) or 1,
                    N = tonumber(a.la_n) or 3,
                    leak = (a.la_leak and a.la_leak ~= "") and a.la_leak or "full",
                    debug = a.la_debug == "1",
                    depth = tonumber(a.la_depth) or 1,
                    M = tonumber(a.la_m) or 3,
                    true_dice = a.la_true_dice == "1",
                }
            end
            opts.lookahead = {}
            if (a.lookahead_a or "") ~= "" then
                opts.lookahead[j.a_seat] = cfg(a.lookahead_a)
            end
            if (a.lookahead_b or "") ~= "" then
                opts.lookahead[b_seat] = cfg(a.lookahead_b)
            end
        end
        -- the intent seat: intent_a=DIR / intent_b=DIR (model.lua + meta.json), intent_mode=plan|replan,
        -- intent_allow=a,b (only these intents override; default all), intent_min_p=P
        if ((a.intent_a or "") ~= "" or (a.intent_b or "") ~= "") and j.a_seat then
            local b_seat = (j.a_seat == "player1") and "player2" or "player1"
            local allow = {}
            for t in (a.intent_allow or ""):gmatch("[^,]+") do
                allow[#allow + 1] = (t:gsub("^%s+", ""):gsub("%s+$", ""))
            end
            local function cfg(dir)
                return {
                    dir = dir,
                    mode = (a.intent_mode and a.intent_mode ~= "") and a.intent_mode or "plan",
                    allow = allow,
                    min_p = tonumber(a.intent_min_p) or 0,
                    debug = a.intent_debug == "1",
                }
            end
            opts.intent = {}
            if (a.intent_a or "") ~= "" then
                opts.intent[j.a_seat] = cfg(a.intent_a)
            end
            if (a.intent_b or "") ~= "" then
                opts.intent[b_seat] = cfg(a.intent_b)
            end
        end
        if (a.policy_a or a.policy_b) and j.a_seat then
            local b_seat = (j.a_seat == "player1") and "player2" or "player1"
            opts.policy = {}
            if a.policy_a and a.policy_a ~= "" then
                opts.policy[j.a_seat] = a.policy_a
            end
            if a.policy_b and a.policy_b ~= "" then
                opts.policy[b_seat] = a.policy_b
            end
        end
        -- S152: remote_a=bot_first / remote_b=bot_first arm side A's / B's seat
        -- as a remote seat (install_remote); scripted_a=1 / scripted_b=1 play it
        -- as a scripted seat (install_scripted). Side A's seat is the job's 5th
        -- column (player1 when absent).
        do
            local a_seat = j.a_seat or "player1"
            local b_seat = (a_seat == "player1") and "player2" or "player1"
            -- S192: flags_a=key=v,.. / flags_b=.. -> Bot.seat_flags for side A's / B's seat this game.
            for side, pk in pairs({ a = a_seat, b = b_seat }) do
                local fl = Game.parse_flags(a["flags_" .. side])
                if fl then
                    opts.flags = opts.flags or {}
                    opts.flags[pk] = fl
                end
            end
            for side, pk in pairs({ a = a_seat, b = b_seat }) do
                local rm = a["remote_" .. side]
                if rm and rm ~= "" and rm ~= "0" then
                    opts.remote = opts.remote or {}
                    opts.remote[pk] = rm
                end
                if a["scripted_" .. side] == "1" then
                    opts.scripted = opts.scripted or {}
                    opts.scripted[pk] = true
                end
            end
        end
        if a.record and a.record ~= "" then
            opts.record = { dir = a.record, run = a.run, game = j.id }
            opts.explore = tonumber(a.explore) or 0
            opts.explore_mode = a.explore_mode
        end
        local r = Game.play_one(opts)
        r.id = j.id
        io.stdout:write(Game.json(r), "\n")
        io.stdout:flush()
    end
end

if arg and arg[0] and arg[0]:gsub("\\", "/"):match("bot_match/game%.lua$") then
    Game.main(arg)
end

return Game
