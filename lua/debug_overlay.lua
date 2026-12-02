-- Debug overlay: chat-command-driven visualizers for engine state.
-- Currently exposes terrain region visualization (red = tall, yellow = short)
-- so authors can verify that polygons drawn in the Streamlit editor land on
-- the printed obstacle art when the prefab is dropped on the battlefield.

DebugOverlay = {}

DebugOverlay._regions_visible = false

local REGION_Y = 1.7
local REGION_THICKNESS = 0.15
local REGION_COLOR_TALL = { 1.0, 0.25, 0.25 }
local REGION_COLOR_SHORT = { 1.0, 0.85, 0.2 }

---Build a TTS vector-line for a single region polygon (closed loop).
---@param polygon table {{x,z}, ...}
---@param color table {r, g, b}
---@return table|nil line
local function _region_line(polygon, color)
    if not polygon or #polygon < 3 then
        return nil
    end
    local points = {}
    for _, v in ipairs(polygon) do
        table.insert(points, { v[1], REGION_Y, v[2] })
    end
    table.insert(points, { polygon[1][1], REGION_Y, polygon[1][2] })
    return {
        points = points,
        color = color,
        thickness = REGION_THICKNESS,
        rotation = { 0, 0, 0 },
        loop = true,
        square = false,
    }
end

---Active-line contribution pulled by Bridge._render_overlays so terrain
---region overlays compose with deployment-zone arcs, keep-out rings, etc.
---@return table[]
function DebugOverlay._render_active_lines()
    if not DebugOverlay._regions_visible then
        return {}
    end
    local lines = {}
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.regions then
            for _, region in ipairs(entry.regions) do
                local color = (region.kind == "short") and REGION_COLOR_SHORT or REGION_COLOR_TALL
                local ln = _region_line(region.polygon, color)
                if ln then
                    table.insert(lines, ln)
                end
            end
        end
    end
    return lines
end

local function _apply_lines()
    if Bridge and Bridge._render_overlays then
        Bridge._render_overlays()
    elseif Global and Global.setVectorLines then
        Global.setVectorLines(DebugOverlay._render_active_lines())
    end
end

---Show terrain region polygons. No-op outside TTS (test environments).
---Scan the battlefield for terrain prefabs (Custom_Token + Nickname matching
---a terrain card_name) that aren't yet registered in State.terrain_pieces,
---and register them. Used as a recovery path when terrain was placed via a
---route that bypasses Placement.confirm_pending — e.g. Veteran Setup, save
---reload, or direct drag-drop outside the placement state machine.
---@return number registered count
function DebugOverlay.scan_and_register_terrain()
    if not getAllObjects then
        return 0, "no getAllObjects"
    end
    local known = {}
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.guid then
            known[entry.guid] = true
        end
    end
    local diag = {
        total = 0,
        nickname_matched = 0,
        card_db_matched = 0,
        on_battlefield = 0,
        registered = 0,
        skipped_already_known = 0,
    }
    local sample_misses = {}
    for _, obj in ipairs(getAllObjects()) do
        diag.total = diag.total + 1
        local guid = obj.getGUID and obj.getGUID() or nil
        if guid and known[guid] then
            diag.skipped_already_known = diag.skipped_already_known + 1
        elseif guid then
            local nick = (obj.getName and obj.getName()) or ""
            local card_name = (Placement and Placement.NICKNAME_ALIASES and Placement.NICKNAME_ALIASES[nick]) or nick
            if card_name and card_name ~= "" and CARD_DB and CARD_DB[card_name] then
                diag.nickname_matched = diag.nickname_matched + 1
                if CARD_DB[card_name].card_type == "terrain" then
                    diag.card_db_matched = diag.card_db_matched + 1
                    local pos = obj.getPosition and obj.getPosition() or nil
                    if pos then
                        diag.on_battlefield = diag.on_battlefield + 1
                        local texture_url
                        if obj.getCustomObject then
                            local ok, custom = pcall(function()
                                return obj.getCustomObject()
                            end)
                            if ok and custom then
                                texture_url = custom.image or custom.image_url
                            end
                        end
                        local rotation_y = 0
                        if obj.getRotation then
                            local rot = obj.getRotation()
                            if rot then
                                rotation_y = rot.y or 0
                            end
                        end
                        Terrain.register_terrain({
                            guid = guid,
                            card_name = card_name,
                            position = { pos.x, pos.y, pos.z },
                            rotation_y = rotation_y,
                            texture_url = texture_url,
                        })
                        diag.registered = diag.registered + 1
                    end
                end
            end
        end
    end
    if printToAll then
        printToAll(
            string.format(
                "scan: total=%d nick_match=%d terrain_in_db=%d on_bf=%d registered=%d (already_known=%d)",
                diag.total,
                diag.nickname_matched,
                diag.card_db_matched,
                diag.on_battlefield,
                diag.registered,
                diag.skipped_already_known
            ),
            { r = 1, g = 1, b = 0.6 }
        )
        for _, msg in ipairs(sample_misses) do
            printToAll("  " .. msg, { r = 1, g = 1, b = 0.6 })
        end
    end
    return diag.registered
end

function DebugOverlay.show_terrain_regions()
    -- Best-effort: register any unregistered terrain currently on the battlefield
    -- so the overlay reflects the actual table state.
    local newly = DebugOverlay.scan_and_register_terrain()
    if newly > 0 and printToAll then
        printToAll(
            "Auto-registered " .. newly .. " terrain piece(s) found on the battlefield.",
            { r = 1, g = 1, b = 0.6 }
        )
    end
    DebugOverlay._regions_visible = true
    _apply_lines()
    if printToAll then
        local total = 0
        local pieces = State.terrain_pieces or {}
        printToAll(
            "Terrain pieces registered: " .. #pieces .. ". Per-piece breakdown follows:",
            { r = 0.7, g = 0.9, b = 1 }
        )
        for i, entry in ipairs(pieces) do
            local n = entry.regions and #entry.regions or 0
            total = total + n
            local url_tail = entry.texture_url and entry.texture_url:sub(-40) or "<none>"
            printToAll(
                string.format("  #%d card='%s' regions=%d texture=...%s", i, entry.card_name or "", n, url_tail),
                { r = 0.85, g = 0.95, b = 1 }
            )
        end
        printToAll(
            "Total region polygons drawn: " .. total .. ". Type '!hide regions' to clear.",
            { r = 0.7, g = 0.9, b = 1 }
        )
    end
end

---Toggle terrain region visibility. Used by the battlefield button.
function DebugOverlay.toggle_terrain_regions()
    if DebugOverlay._regions_visible then
        DebugOverlay.hide_terrain_regions()
    else
        DebugOverlay.show_terrain_regions()
    end
end

---Hide terrain region polygons.
function DebugOverlay.hide_terrain_regions()
    DebugOverlay._regions_visible = false
    _apply_lines()
end

---Dispatch a chat command. TTS reserves the leading `/` for its built-in
---slash commands and rejects unknowns BEFORE `onChat` fires, so we use a
---`!` prefix instead. Returns true when the command was recognised and
---consumed (caller should not pass it through to other handlers).
---@param message string
---@param player table|nil TTS player object (for commands that target the speaker)
---@return boolean handled
function DebugOverlay.handle_chat(message, player)
    if type(message) ~= "string" then
        return false
    end
    local cmd = message:lower():gsub("^%s+", ""):gsub("%s+$", "")
    -- Accept several common phrasings so the user doesn't have to remember
    -- the exact syntax. All of these toggle the same overlay.
    local SHOW = {
        ["!show terrain regions"] = true,
        ["!show regions"] = true,
        ["!regions"] = true,
        ["!show"] = true,
    }
    local HIDE = {
        ["!hide terrain regions"] = true,
        ["!hide regions"] = true,
        ["!hide"] = true,
    }
    if SHOW[cmd] then
        DebugOverlay.show_terrain_regions()
        return true
    elseif HIDE[cmd] then
        DebugOverlay.hide_terrain_regions()
        return true
    end
    if cmd:sub(1, 6) == "!give " then
        DebugOverlay._handle_give(message, player)
        return true
    end
    return false
end

---Internal: handle the `!give <scope> <name…>` chat command. Scope must
---match the card's CARD_DB.card_type so callers can't accidentally hand
---out the wrong category. Speaker-only — targeting another seat is not
---supported in v1.
---@param message string Raw chat line (preserves casing for the card name)
---@param player table|nil
function DebugOverlay._handle_give(message, player)
    local scope, name = message:match("^!give%s+(%S+)%s+(.+)$")
    if scope then
        name = name:gsub("^%s+", ""):gsub("%s+$", "")
    end
    if not scope or not name or name == "" then
        printToAll("[give] usage: !give <attachment|channel|swift|unit> <name>", { 1, 0.6, 0.6 })
        return
    end
    scope = scope:lower()
    if scope ~= "attachment" and scope ~= "channel" and scope ~= "swift" and scope ~= "unit" then
        printToAll("[give] unknown scope '" .. scope .. "' (use attachment|channel|swift|unit)", { 1, 0.6, 0.6 })
        return
    end
    if not DebugSpawn or not DebugSpawn.find then
        printToAll("[give] DebugSpawn module not loaded", { 1, 0.6, 0.6 })
        return
    end
    local entry, candidates = DebugSpawn.find(name)
    if not entry then
        if candidates and #candidates > 0 then
            local preview = table.concat(candidates, ", ")
            if #preview > 200 then
                preview = preview:sub(1, 200) .. " …"
            end
            printToAll("[give] ambiguous '" .. name .. "': " .. preview, { 1, 0.8, 0.4 })
        else
            printToAll("[give] no card matching '" .. name .. "'", { 1, 0.6, 0.6 })
        end
        return
    end
    local actual_type = CARD_DB and CARD_DB[entry.name] and CARD_DB[entry.name].card_type
    if actual_type ~= scope then
        printToAll("[give] " .. entry.name .. " is " .. tostring(actual_type) .. ", not " .. scope, { 1, 0.6, 0.6 })
        return
    end
    local color = player and player.color or nil
    local player_key
    if color == "Red" then
        player_key = "player1"
    elseif color == "Blue" then
        player_key = "player2"
    else
        printToAll("[give] speaker must be seated as Red or Blue (got " .. tostring(color) .. ")", { 1, 0.6, 0.6 })
        return
    end
    local ok, err = DebugSpawn.give(entry.name, player_key)
    if not ok then
        printToAll("[give] " .. tostring(err), { 1, 0.6, 0.6 })
    end
end
