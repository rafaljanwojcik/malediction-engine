-- Debug-only helper: spawn a physical TTS card into a player's hand zone
-- for any card in CARD_SPAWN_DB (scope = attachment + channel + swift).
--
-- Driven from chat via `!give <scope> <name>` (see debug_overlay.lua).
-- Reusable across content-verification sweeps where the precon hand
-- can't naturally reach the cards under test.

DebugSpawn = {}

---Case-insensitive substring match against CARD_SPAWN_DB keys.
---On unique match, returns the entry table augmented with `.name`.
---On zero match, returns nil and an empty candidate list.
---On multiple matches, returns nil and the matched names (sorted).
---@param query string
---@return table|nil entry
---@return table|nil candidates
function DebugSpawn.find(query)
    if type(query) ~= "string" or query == "" then
        return nil, {}
    end
    if type(CARD_SPAWN_DB) ~= "table" then
        return nil, {}
    end
    local lower_q = query:lower()
    -- Exact-name fast path (case-sensitive — matches the canonical key).
    local exact = CARD_SPAWN_DB[query]
    if exact then
        local entry = {}
        for k, v in pairs(exact) do
            entry[k] = v
        end
        entry.name = query
        return entry
    end
    local matches = {}
    for name, _ in pairs(CARD_SPAWN_DB) do
        if name:lower():find(lower_q, 1, true) then
            table.insert(matches, name)
        end
    end
    if #matches == 0 then
        return nil, {}
    end
    table.sort(matches)
    if #matches == 1 then
        local name = matches[1]
        local entry = {}
        for k, v in pairs(CARD_SPAWN_DB[name]) do
            entry[k] = v
        end
        entry.name = name
        return entry
    end
    return nil, matches
end

---Spawn a physical face-up card above the player's hand zone, then resync
---State.players[player_key].hand from the physical hand once the spawn
---callback fires.
---@param card_name string Canonical name (must be a key in CARD_SPAWN_DB)
---@param player_key string "player1" or "player2"
---@return boolean ok
---@return string|nil err
function DebugSpawn.give(card_name, player_key)
    if type(CARD_SPAWN_DB) ~= "table" or not CARD_SPAWN_DB[card_name] then
        return false, "unknown card: " .. tostring(card_name)
    end
    local entry = CARD_SPAWN_DB[card_name]
    local zone_guid = Bridge._hand_zone_guids and Bridge._hand_zone_guids[player_key]
    if not zone_guid or zone_guid == "" then
        return false, "no hand zone GUID for " .. tostring(player_key)
    end
    local zone = getObjectFromGUID(zone_guid)
    if not zone then
        return false, "could not resolve hand zone " .. tostring(zone_guid)
    end

    local zpos = { x = 0, y = 2, z = 0 }
    local ok_pos, pos = pcall(function()
        return zone.getPosition()
    end)
    if ok_pos and type(pos) == "table" then
        zpos.x = pos.x or pos[1] or 0
        zpos.y = (pos.y or pos[2] or 1) + 2
        zpos.z = pos.z or pos[3] or 0
    end

    local payload = {
        data = {
            Name = "Card",
            CardID = entry.card_id,
            CustomDeck = {
                [entry.sheet_key] = {
                    FaceURL = entry.face_url,
                    BackURL = entry.back_url,
                    NumWidth = entry.num_width,
                    NumHeight = entry.num_height,
                    BackIsHidden = true,
                    UniqueBack = false,
                    Type = 0,
                },
            },
            Transform = {
                posX = zpos.x,
                posY = zpos.y,
                posZ = zpos.z,
                rotX = 0,
                rotY = 180,
                rotZ = 0,
                scaleX = 1,
                scaleY = 1,
                scaleZ = 1,
            },
        },
        position = zpos,
        rotation = { 0, 180, 0 },
        callback_function = function(spawned)
            -- Direct logical-hand append. The old reason given here was that
            -- `Bridge.resync_hand_from_physical` "has a known TTS-only gate bug
            -- ... resync wasn't fixed because it breaks phases.refresh_full".
            -- 🔻 BOTH HALVES ARE NOW WRONG: S28 Stage C repaired the gate (it
            -- was `type(_G.Player) ~= "table"`, impossible in TTS where Player
            -- is userdata), and `phases.refresh_full` was never a function —
            -- it is a test-harness SCENARIO name.
            --
            -- The direct append is still the right call, for a better reason:
            -- we know exactly what we just spawned, so rebuilding the whole
            -- hand from the physical zone would be strictly more work and would
            -- inherit the zone's own timing races. Keep it.
            local player = State and State.players and State.players[player_key]
            if player then
                player.hand = player.hand or {}
                table.insert(player.hand, card_name)
            end
            if spawned and spawned.getGUID and Bridge and Bridge._card_owners then
                local ok_g, guid = pcall(function()
                    return spawned.getGUID()
                end)
                if ok_g and type(guid) == "string" and guid ~= "" then
                    Bridge._card_owners[guid] = player_key
                end
            end
            if printToAll then
                printToAll("[give] " .. card_name .. " -> " .. player_key, { 0.6, 0.9, 0.6 })
            end
        end,
    }

    local ok_spawn, err_spawn = pcall(function()
        spawnObjectData(payload)
    end)
    if not ok_spawn then
        return false, "spawnObjectData failed: " .. tostring(err_spawn)
    end
    return true
end
