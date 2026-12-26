-- Stage 3 M4 (S87): the fake TTS world the headless bot-vs-bot harness plays in.
--
-- spec/tts_mock.lua gives every TTS global a stateless stub. A whole game
-- needs a little more than that, and this file installs exactly that much on
-- top of the mock, nothing else:
--
--   * STATEFUL PIECES -- a position that sticks, a rotation, a lock, `resting`,
--     `isSmoothMoving`, `isDestroyed`, bounds. The pattern is the piece() helper
--     of spec/s85_bot_placement_spec.lua (the bot's carry reads every one of
--     them). Four husks sit at the standard tray points (setup.lua
--     SETUP_OBJECTS husk_1..4), named "Husk" so Placement.discover_husks finds
--     them the way it does live.
--   * getObjectFromGUID -- a registered piece, else the mock's stub object,
--     wrapped so a TTS METHOD the mock never stubbed (clearButtons, ...) is a
--     no-op instead of a "call a nil value" error. Only camelCase keys get the
--     fallback: a plain field read (`resting`, `type`, `tag`) stays nil, so a
--     feature test on a field is never fooled into "present".
--   * getAllObjects -- the registered pieces only (no physical dice, decks or
--     standees: the bot's d20 falls back to its virtual roll, BOT2-a).
--   * printToAll / broadcastToAll / printToColor / broadcastToColor -- captured
--     into a bounded ring of lines, with the red ones (the engine's and the
--     bot's failure colour) kept separately.
--   * TERRAIN (on by default): per seat a fake "Terrain" bag holding the
--     seat's seeker's five pieces from the LIVE capture
--     (scripts/bot_match/terrain_fixture.lua): name, texture URL (so CARD_DB
--     texture_variants regions resolve), scale, bounds. The bot places them
--     itself. Geometry.probe_footprint is wrapped so a fixture piece gets its
--     captured polygons at its current pose (headless cannot raycast).
--   * BASE SIZES: a deployed unit's "guid_<uid>" lookup returns a stub with
--     the bounds of its seeker-box standee (Transform.scaleX x 0.4925",
--     measured live: 0.591" at 1.2, 0.886" at 1.8), so Bridge.get_base_radius
--     is not stuck on its 0.75" fallback.
--   * HAND CARDS (S93): Player[colour].getHandObjects() lists the seat's
--     ATTACHMENT cards in hand as card objects (w.hand_objects) while that
--     seat's equip prompt is up, so the bot equips by dropping the card, as
--     live. Other hand cards, and every other moment, stay object-less.
--   * COUNTERS: base radii served real vs fallback; Obscuring / LoS / move-band
--     terrain predicates called and blocking; Hazardous damage lines.
--
-- Nothing here edits lua/. Everything is undone by the caller's
-- _tts_mock.restore() (inside busted) or by the process exiting (the worker).

local World = {}

local RING = 60
local RED_CAP = 40

---The standard husk tray points (lua/setup.lua SETUP_OBJECTS husk_1..husk_4).
World.HUSK_POINTS = {
    { -20, 1.05, -2.5 },
    { -20, 1.05, 0 },
    { -20, 1.05, 2.5 },
    { -20, 1.05, 5 },
}

---The model-tray grids (lua/setup.lua MODEL_CONFIG, a file-local there):
---Setup.place_models parks a box's Models bag here, row-major.
World.MODEL_GRID = {
    Red = { start = { 16.5, 1.1, -17 }, dx = 2.5, dz = -2.5, columns = 6 },
    Blue = { start = { -16.5, 1.1, 17 }, dx = -2.5, dz = 2.5, columns = 6 },
}

local function v3(p)
    if type(p) ~= "table" then
        return { x = 0, y = 0, z = 0 }
    end
    return { x = p.x or p[1] or 0, y = p.y or p[2] or 0, z = p.z or p[3] or 0 }
end

local function noop() end

---camelCase key -> a TTS method name the mock may not stub.
local function looks_like_method(k)
    return type(k) == "string" and k:find("^%l+%u") ~= nil
end

-- The verdict per key is memoised: the engine probes the same few names on
-- the same stubs thousands of times a game.
local verdict = {}
local FALLBACK_MT = {
    __index = function(_, k)
        local v = verdict[k]
        if v == nil then
            v = looks_like_method(k)
            if type(k) == "string" then
                verdict[k] = v
            end
        end
        if v then
            return noop
        end
        return nil
    end,
}

---Give an object a no-op for every missing TTS method (see the header).
---@param o table|nil
---@return table|nil
function World.with_fallback(o)
    if type(o) == "table" and getmetatable(o) == nil then
        setmetatable(o, FALLBACK_MT)
    end
    return o
end

---Is a print colour the engine's failure red? Accepts {r,g,b} and {1,0.3,0.3}.
local function is_red(c)
    if type(c) ~= "table" then
        return false
    end
    local r = c.r or c[1]
    local g = c.g or c[2]
    local b = c.b or c[3]
    return type(r) == "number" and type(g) == "number" and type(b) == "number" and r >= 0.9 and g <= 0.5 and b <= 0.5
end

---Playtest fix (H): engine lines about the PHYSICAL relic card, which this world does not have (it registers no
---relic display cards, so a display claim binds no card, and the carrier's defeat has no card to return). Live the
---claim binds the card from State.relic_display_guids and neither line is printed. The play console does not show
---them; the agent view drops them too (AB's NOISE list in lua/agent_view.lua).
World.HEADLESS_ONLY = {
    "no card GUID recorded",
    "could not be moved under",
}

---Is `msg` one of the engine's lines about a physical card this world cannot have?
---@param msg any
---@return boolean
function World.headless_only(msg)
    local s = tostring(msg)
    for _, k in ipairs(World.HEADLESS_ONLY) do
        if s:find(k, 1, true) then
            return true
        end
    end
    return false
end

---Install the world over the mock's globals. Returns the world handle.
---@param opts table|nil { husks = true, terrain = { player1 = {records}, player2 = {...} },
---  bag_positions = { pk = {x, y, z} }, base_radius_of = fn(card_name) -> inches|nil }
---@return table world
function World.install(opts)
    opts = opts or {}
    local w = {
        objects = {},
        order = {},
        lines = {},
        nlines = 0,
        red = {},
        nred = 0,
    }

    local function say(msg, color)
        local s = tostring(msg)
        w.nlines = w.nlines + 1
        w.lines[((w.nlines - 1) % RING) + 1] = s
        -- A combat roll's crit line is coloured red too; it is not a fault.
        if w.counters and s:find(" — Hazardous ", 1, true) then
            w.counters.hazard_lines = w.counters.hazard_lines + 1
        end
        if is_red(color) and not s:find("d20=", 1, true) then
            w.nred = w.nred + 1
            if #w.red < RED_CAP then
                table.insert(w.red, s)
            end
        end
    end
    w.say = say

    ---The last `n` captured lines, oldest first.
    function w.tail(n)
        n = math.min(n or RING, RING, w.nlines)
        local out = {}
        for i = w.nlines - n + 1, w.nlines do
            table.insert(out, w.lines[((i - 1) % RING) + 1])
        end
        return out
    end

    ---A stateful stand-in for a TTS piece (husk, terrain tile).
    ---@param guid string
    ---@param name string
    ---@param pos table
    ---@param size table {x, z} footprint (inches)
    ---@param extra table|nil fields merged onto the piece
    function w.piece(guid, name, pos, size, extra)
        local o = { type = "Generic", tag = "Generic", resting = true, locked = true, destroyed = false }
        o.guid = guid
        o.pos = v3(pos)
        o.rot = { x = 0, y = 0, z = 0 }
        size = size or { 1, 1 }
        o.getGUID = function()
            return guid
        end
        o.getName = function()
            return name
        end
        o.getNickname = function()
            return name
        end
        o.getDescription = function()
            return ""
        end
        o.getPosition = function()
            return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
        end
        o.getRotation = function()
            return { x = o.rot.x, y = o.rot.y, z = o.rot.z }
        end
        o.setPosition = function(p)
            o.pos = v3(p)
        end
        o.setPositionSmooth = function(p)
            o.pos = v3(p)
        end
        o.setRotation = function(r)
            o.rot = v3(r)
        end
        o.setRotationSmooth = function(r)
            o.rot = v3(r)
        end
        o.setLock = function(b)
            o.locked = b and true or false
        end
        o.getLock = function()
            return o.locked
        end
        o.lock = function()
            o.locked = true
        end
        o.unlock = function()
            o.locked = false
        end
        o.isDestroyed = function()
            return o.destroyed
        end
        o.isSmoothMoving = function()
            return false
        end
        o.destruct = function()
            o.destroyed = true
        end
        o.getScale = function()
            return { x = 1, y = 1, z = 1 }
        end
        o.getBounds = function()
            return {
                size = { x = size[1], y = 0.5, z = size[2] },
                center = o.getPosition(),
                offset = { x = 0, y = 0, z = 0 },
            }
        end
        o.getBoundsNormalized = o.getBounds
        o.hasTag = function()
            return false
        end
        o.getTags = function()
            return {}
        end
        o.getCustomObject = function()
            return {}
        end
        o.getData = function()
            return { Name = o.type, Nickname = name, GUID = guid }
        end
        o.getButtons = function()
            return {}
        end
        -- A model's per-model HUD script (HudCompat writes through obj.call);
        -- headless it answers nothing, like the mock's stub object.
        o.call = function()
            return nil
        end
        o.gm_notes = ""
        o.getGMNotes = function()
            return o.gm_notes
        end
        o.setGMNotes = function(s)
            o.gm_notes = tostring(s or "")
        end
        o.getVar = function()
            return nil
        end
        o.getAttachments = function()
            return {}
        end
        o.getColorTint = function()
            return { r = 1, g = 1, b = 1, a = 1 }
        end
        o.getObjects = function()
            return {}
        end
        o.UI =
            { setAttribute = noop, getAttribute = noop, setXml = noop, setAttributes = noop, show = noop, hide = noop }
        for k, val in pairs(extra or {}) do
            o[k] = val
        end
        World.with_fallback(o)
        -- S93: a hand card is the seat's, never a table piece (getAllObjects /
        -- getObjectFromGUID do not list it -- see w.hand_objects).
        if not o.unlisted then
            w.objects[guid] = o
            table.insert(w.order, guid)
        end
        return o
    end

    -- S93 (M6 S1): the seat's ATTACHMENT cards in hand, as physical card
    -- objects, so the bot can equip through its door (it drops the card:
    -- onObjectDrop) -- and only while that seat's equip prompt is up (the
    -- Player wrapper below). Only attachments -- every other hand card stays
    -- object-less, as before, so no other path (staging, discards, bids)
    -- sees a hand object it never saw. ONE OBJECT PER PHYSICAL COPY: a
    -- per-(seat, name) pool, and an object whose GUID is bound to an equipped
    -- attachment (unit.attachment_guids) has left the hand -- it is evicted
    -- for good, so the next copy gets its own object (S93 fix round). A pool
    -- larger than the copies held (a copy discarded) is trimmed. Owned in
    -- Bridge._card_owners as the live deal records it.
    w.hand_pool = {}
    local hand_n = 0
    function w.hand_objects(colour)
        local pk = nil
        for _, k in ipairs({ "player1", "player2" }) do
            local p = State and State.players and State.players[k]
            if p and p.color == colour then
                pk = k
            end
        end
        local out = {}
        if not pk then
            return out
        end
        local bound = {}
        for _, u in pairs(State.units or {}) do
            for _, g in ipairs(u.attachment_guids or {}) do
                bound[g] = true
            end
        end
        local copies, order = {}, {}
        for _, name in ipairs(State.players[pk].hand or {}) do
            local cd = CARD_DB and CARD_DB[name]
            if cd and cd.card_type == "attachment" then
                if not copies[name] then
                    table.insert(order, name)
                end
                copies[name] = (copies[name] or 0) + 1
            end
        end
        w.hand_pool[pk] = w.hand_pool[pk] or {}
        for _, name in ipairs(order) do
            local pool = {}
            for _, o in ipairs(w.hand_pool[pk][name] or {}) do
                if not bound[o.guid] and #pool < copies[name] then
                    table.insert(pool, o)
                end
            end
            while #pool < copies[name] do
                hand_n = hand_n + 1
                local guid = string.format("hc%04d", hand_n)
                local o = w.piece(
                    guid,
                    name,
                    { 0, 1, 0 },
                    { 2.5, 3.5 },
                    { type = "Card", tag = "Card", unlisted = true }
                )
                if Bridge and Bridge._card_owners then
                    Bridge._card_owners[guid] = pk
                end
                table.insert(pool, o)
            end
            w.hand_pool[pk][name] = pool
            for _, o in ipairs(pool) do
                table.insert(out, o)
            end
        end
        return out
    end
    if World._mock_player == nil or World._installed_player ~= _G.Player then
        World._mock_player = _G.Player
    end
    local mock_player = World._mock_player
    _G.Player = setmetatable({}, { -- luacheck: ignore 122
        __index = function(_, k)
            local v = mock_player[k]
            if type(v) ~= "table" or rawget(mock_player, k) ~= nil then
                return v
            end
            -- Only while that seat's equip prompt is up: anywhere else the
            -- hand stays unreadable, exactly as before S93 (a readable hand
            -- turns every hand-card discard's "no table" into a desync line).
            local d = State and State.pending_decision
            local seat = d and d.player_key and State.players[d.player_key]
            local equip = d and (d.type == "deploy_equip_select" or d.type == "deploy_equip_target")
            if not (equip and seat and seat.color == k) then
                return v
            end
            v.getHandObjects = function()
                local cw = World._current
                return cw and cw.hand_objects(k) or {}
            end
            return v
        end,
    })
    World._installed_player = _G.Player

    if opts.husks ~= false then
        for i, p in ipairs(World.HUSK_POINTS) do
            w.piece(string.format("husk%02d", i), "Husk", p, { 1.1, 1.1 })
        end
    end

    -- S103 (H1): the seat's standee models, parked in its model tray exactly as
    -- Setup.place_models leaves the box's Models bag live: a "Generic" piece
    -- per model, named for its card, at the seat's grid slot, its slot written
    -- into GMNotes ("origin:x,y,z"). So Bridge.claim_standee_for_card finds a
    -- real model at deploy (and for a summon), and every radius read during
    -- placement -- the deploy door's _placed_standee_radius, the bot's
    -- Movement.base_radius_of({ guid = claimed }) -- sees the model's real base
    -- (its bounds: 2 x opts.base_radius_of(card)) instead of the 0.75" "no
    -- standee" fallback. A model's position is its own (the engine moves it);
    -- a defeated unit's model flies home by its GMNotes origin, as live.
    -- `models` is a list of card names, one entry per physical model.
    w.models = {}
    local model_n = 0
    function w.place_models(pk, models)
        local p = State and State.players and State.players[pk]
        local cfg = World.MODEL_GRID[(p and p.color) or (pk == "player1" and "Red" or "Blue")]
        if not cfg then
            return 0
        end
        local placed = 0
        for _, name in ipairs(models or {}) do
            local r = opts.base_radius_of and opts.base_radius_of(name)
            -- S178 round 5 (the TTS-like world, opts.model_scale): a model whose base is not the card's nominal one,
            -- as live standees are (the deploy door measures the claimed model's own bounds)
            if r and type(opts.model_scale) == "function" then
                r = r * (tonumber(opts.model_scale(name)) or 1)
            end
            if r then
                local i = placed
                local row = math.floor(i / cfg.columns)
                local col = i % cfg.columns
                local pos = { cfg.start[1] + col * cfg.dx, cfg.start[2], cfg.start[3] + row * cfg.dz }
                model_n = model_n + 1
                local guid = string.format("m%s%03d", pk == "player1" and "r" or "b", model_n)
                local o = w.piece(guid, name, pos, { 2 * r, 2 * r }, { locked = false })
                o.setGMNotes(string.format("origin:%.3f,%.3f,%.3f", pos[1], pos[2], pos[3]))
                o.base_radius = r
                local bounds = o.getBounds
                o.getBoundsNormalized = function()
                    w.counters.base_real = w.counters.base_real + 1
                    return bounds()
                end
                table.insert(w.models, o)
                placed = placed + 1
            end
        end
        return placed
    end

    -- Counters a game reports: base-radius lookups served from real standee
    -- scales vs the 0.75" fallback, and the terrain predicates that fired.
    w.counters = {
        base_real = 0,
        base_fallback = 0,
        obscuring_calls = 0,
        obscuring_blocked = 0,
        los_calls = 0,
        los_blocked = 0,
        band_calls = 0,
        band_blocked = 0,
        hazard_lines = 0,
    }
    w.base_missing = {}
    w.terrain_probe = {}
    w.bags = {}

    -- Terrain trays: per seat, a fake "Terrain" bag holding that seeker's
    -- captured pieces in tray-key order. The caller hands each bag to
    -- Placement.capture_terrain_tray, exactly as Setup.unpack_deck_box does.
    for _, pk in ipairs({ "player1", "player2" }) do
        local list = (opts.terrain or {})[pk]
        if list and #list > 0 then
            local tag = pk == "player1" and "r" or "b"
            local bag_pos = (opts.bag_positions or {})[pk]
                or { pk == "player1" and 11 or -11, 0.77, pk == "player1" and -19.5 or 19.5 }
            local contents = {}
            for i, rec in ipairs(list) do
                local guid = string.format("t%s%d", tag, i)
                local sc = rec.scale or { 1, 1, 1 }
                local o = w.piece(guid, rec.name or rec.card_name, { 60, -5, 60 }, rec.bounds, {
                    getScale = function()
                        return { x = sc[1], y = sc[2], z = sc[3] }
                    end,
                    getCustomObject = function()
                        return { image = rec.image }
                    end,
                })
                o.in_bag = true
                w.terrain_probe[guid] = rec
                table.insert(contents, o)
            end
            local bag = w.piece("bag_" .. tag, "Terrain", bag_pos, { 2, 2 }, {
                type = "Bag",
                tag = "Bag",
                getObjects = function()
                    local out = {}
                    for i, o in ipairs(contents) do
                        if o.in_bag then
                            table.insert(
                                out,
                                { index = i - 1, guid = o.guid, name = o.getName(), nickname = o.getName() }
                            )
                        end
                    end
                    return out
                end,
                takeObject = function(params)
                    params = params or {}
                    for _, o in ipairs(contents) do
                        if o.in_bag and (params.guid == nil or params.guid == o.guid) then
                            o.in_bag = false
                            if params.position then
                                o.setPosition(params.position)
                            end
                            if params.callback_function then
                                params.callback_function(o)
                            end
                            return o
                        end
                    end
                    return nil
                end,
            })
            w.bags[pk] = bag
        end
    end

    -- Wrap the MOCK's lookup, never a previous world's (a worker plays many
    -- games in one process; each install must not stack on the last).
    if World._mock_get == nil or World._installed_get ~= _G.getObjectFromGUID then
        World._mock_get = _G.getObjectFromGUID
    end
    local mock_get = World._mock_get
    -- The mock builds a fresh ~50-closure object per lookup; the engine looks
    -- units up thousands of times a game (Bridge.get_base_radius), which made
    -- that allocation 15% of a game's CPU. A stub is stateless, so one per GUID.
    local stubs = {}
    ---A deployed unit headless has guid "guid_<uid>" and no standee. Give it
    ---the bounds its seeker-box standee has live (opts.base_radius_of(card)),
    ---so Bridge.get_base_radius reads a real base, not its 0.75" fallback.
    local function unit_stub(guid)
        local uid = type(guid) == "string" and guid:match("^guid_(.+)$")
        local unit = uid and State and State.units and State.units[uid]
        if not unit then
            return nil
        end
        local r = opts.base_radius_of and opts.base_radius_of(unit.card_name)
        if not r then
            w.counters.base_fallback = w.counters.base_fallback + 1
            w.base_missing[tostring(unit.card_name)] = true
            return nil
        end
        w.counters.base_real = w.counters.base_real + 1
        local s = World.with_fallback(mock_get(guid))
        local d = 2 * r
        -- S103 (artefact 2): the stub stands where its unit stands. The mock's
        -- getPosition is a constant origin, and Combat.lose_relic_on_defeat
        -- PREFERS the standee's position for a carrier's husk -- so every
        -- model-less carrier's husk landed at (0, 0, 0).
        s.getPosition = function()
            local u = State and State.units and State.units[uid]
            local x, y, z = nil, nil, nil
            if u and Movement and Movement.xyz then
                x, y, z = Movement.xyz(u.position)
            end
            if type(x) ~= "number" or type(z) ~= "number" then
                -- No unit (gone) or no position: no reading, so a reader
                -- falls back to its own (`sp.x or sp[1] or fallback`).
                return {}
            end
            return { x = x, y = y or 1.1, z = z }
        end
        s.getBoundsNormalized = function()
            return {
                size = { x = d, y = 1, z = d },
                center = { x = 0, y = 0, z = 0 },
                offset = { x = 0, y = 0, z = 0 },
            }
        end
        return s
    end
    _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
        local o = w.objects[guid]
        if o then
            if o.destroyed then
                return nil
            end
            return o
        end
        local key = guid == nil and "\0nil" or guid
        local s = stubs[key]
        if s == nil then
            s = unit_stub(guid)
            if s ~= nil then
                stubs[key] = s
            else
                s = World.with_fallback(mock_get(guid))
                -- A unit GUID whose record is not in yet is not cached.
                if not (type(guid) == "string" and guid:find("^guid_")) then
                    stubs[key] = s
                end
            end
        end
        return s
    end
    World._installed_get = _G.getObjectFromGUID

    -- Geometry.probe_footprint raycasts (Physics.cast), which a headless world
    -- cannot do. For a fixture terrain piece return the LIVE-captured probe
    -- polygons re-posed onto the piece's current position and yaw; anything
    -- else goes to the engine's own function (nil headless -> OBB fallback).
    World._current = w
    -- S178 round 5 (the TTS-like world, opts.raw_probe): the engine's own Geometry.probe_footprint runs (its cache,
    -- its tilt gate, its signature), and only the raycast under it (probe_footprint_raw) is served from the capture,
    -- as TTS's physics serves it live. The default world keeps the wrapper below (every bot-match result as before).
    if Geometry and opts.raw_probe then
        if World._probe_wrapper and Geometry.probe_footprint == World._probe_wrapper then
            Geometry.probe_footprint = World._orig_probe
        end
        if Geometry.probe_footprint_raw ~= World._raw_wrapper then
            World._orig_raw = Geometry.probe_footprint_raw
            World._raw_wrapper = function(guid, popts)
                local cw = World._current
                local rec = cw and cw.terrain_probe[guid]
                local obj = rec and cw.objects[guid]
                if obj and not obj.destroyed then
                    local polys = {}
                    for _, poly in ipairs(rec.polygons) do
                        local pp = {}
                        for _, v in ipairs(poly) do
                            table.insert(pp, { v[1], v[2] })
                        end
                        table.insert(polys, pp)
                    end
                    local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
                    local pos, rot = obj.getPosition(), obj.getRotation()
                    return Geometry.transform_footprint(base, { pos.x, pos.z }, rot.y or 0)
                end
                return World._orig_raw(guid, popts)
            end
            Geometry.probe_footprint_raw = World._raw_wrapper
        end
    elseif Geometry and World._raw_wrapper and Geometry.probe_footprint_raw == World._raw_wrapper then
        Geometry.probe_footprint_raw = World._orig_raw
    end
    if Geometry and not opts.raw_probe and Geometry.probe_footprint ~= World._probe_wrapper then
        World._orig_probe = Geometry.probe_footprint
        World._probe_wrapper = function(guid, popts)
            local cw = World._current
            local rec = cw and cw.terrain_probe[guid]
            local obj = rec and cw.objects[guid]
            if obj and not obj.destroyed then
                local polys = {}
                for _, poly in ipairs(rec.polygons) do
                    local pp = {}
                    for _, v in ipairs(poly) do
                        table.insert(pp, { v[1], v[2] })
                    end
                    table.insert(polys, pp)
                end
                local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
                local pos, rot = obj.getPosition(), obj.getRotation()
                return Geometry.transform_footprint(base, { pos.x, pos.z }, rot.y or 0)
            end
            return World._orig_probe(guid, popts)
        end
        Geometry.probe_footprint = World._probe_wrapper
    end
    -- Headless decks (S153; the play console's fix, scripts/play_console/console.lua).
    -- Warding Insight and Death's Whisper move the top card to the bottom only
    -- when Bridge.move_deck_top_to_bottom reports the PHYSICAL reorder done (the
    -- engine never desyncs the two decks). This world has no deck object, so
    -- the lookup fails, the call returns false, "deck not found", and the chosen
    -- bottom placement was dropped. Nothing physical to mirror: the reorder
    -- counts as done. Only while a world is current and only when the deck
    -- object is missing; a found deck keeps the engine's own path. Wrapped once
    -- per Bridge table (the wrapper reads World._current).
    if Bridge and Bridge.move_deck_top_to_bottom and Bridge._resolve_deck and not Bridge._bot_match_deck_wrapped then
        local real_move = Bridge.move_deck_top_to_bottom
        Bridge.move_deck_top_to_bottom = function(player_key)
            if World._current then
                local okd, deck_obj = pcall(Bridge._resolve_deck, player_key)
                if okd and deck_obj == nil then
                    return true
                end
            end
            return real_move(player_key)
        end
        Bridge._bot_match_deck_wrapped = true
    end
    -- S295 (g094p2): headless deck-to-hand tutors. Call Spellbound's "reveal it and add it to your hand" (and Call the
    -- Fallen, the same Bridge call) mirrors the take onto the physical deck AFTER the logical move, and on a failed
    -- mirror the engine repairs the desync by taking the card back out of the hand onto the deck bottom. This world
    -- has no deck object, so the take always failed ("no deck object") and every such card silently went to the
    -- bottom of the deck. Nothing physical to mirror: the take counts as done. Only while a world is current and only
    -- when the deck object is missing; a found deck keeps the engine's own path. Wrapped once per Bridge table.
    if Bridge and Bridge.take_deck_card_to_hand and Bridge._resolve_deck and not Bridge._bot_match_take_wrapped then
        local real_take = Bridge.take_deck_card_to_hand
        Bridge.take_deck_card_to_hand = function(player_key, card_name, callback)
            if World._current then
                local okd, deck_obj = pcall(Bridge._resolve_deck, player_key)
                if okd and deck_obj == nil then
                    if callback then
                        callback(true)
                    end
                    return
                end
            end
            return real_take(player_key, card_name, callback)
        end
        Bridge._bot_match_take_wrapped = true
    end
    -- Playtest fix (H): headless discard piles. Necrophage moves a unit card from the discard pile to the banish
    -- pile physically after the logical move; this world has no card objects on the table, so the scan found
    -- nothing, the retries ran out and the engine said "the physical card ... was not found in the discard -- move
    -- it to the banish pile by hand" and raised a table check: a line about a table that does not exist. With no
    -- listed Card or Deck object in the world, nothing physical to mirror: the move counts as done. A world holding
    -- a card object keeps the engine's own path. Wrapped once per Bridge table (the wrapper reads World._current).
    if Bridge and Bridge.move_card_from_discard_to_banish and not Bridge._bot_match_banish_wrapped then
        local real_banish = Bridge.move_card_from_discard_to_banish
        Bridge.move_card_from_discard_to_banish = function(from_player, card_name)
            local cw = World._current
            if cw then
                local any_card = false
                for _, g in ipairs(cw.order) do
                    local o = cw.objects[g]
                    if o and not o.destroyed and (o.tag == "Card" or o.tag == "Deck") then
                        any_card = true
                        break
                    end
                end
                if not any_card then
                    return true
                end
            end
            return real_banish(from_player, card_name)
        end
        Bridge._bot_match_banish_wrapped = true
    end
    -- Observability: count the terrain predicates that fire (LoS centre line,
    -- movement band, Obscuring). Wrapped once per Terrain table; the wrappers
    -- read World._current, so a new world never stacks a second layer.
    if Terrain and not Terrain._bot_match_wrapped then
        local function count(name, calls, blocked)
            local orig = Terrain[name]
            if type(orig) ~= "function" then
                return
            end
            Terrain[name] = function(...)
                local a, b = orig(...)
                local cw = World._current
                if cw then
                    cw.counters[calls] = cw.counters[calls] + 1
                    if a then
                        cw.counters[blocked] = cw.counters[blocked] + 1
                    end
                end
                return a, b
            end
        end
        count("check_obscuring", "obscuring_calls", "obscuring_blocked")
        count("segment_blocked_by_region", "los_calls", "los_blocked")
        count("band_blocked_by_region", "band_calls", "band_blocked")
        Terrain._bot_match_wrapped = true
    end
    _G.getAllObjects = function() -- luacheck: ignore 122
        local out = {}
        for _, g in ipairs(w.order) do
            local o = w.objects[g]
            if o and not o.destroyed then
                table.insert(out, o)
            end
        end
        return out
    end
    _G.destroyObject = function(o) -- luacheck: ignore 122
        if type(o) == "table" and o.destruct then
            pcall(o.destruct)
        end
    end
    _G.printToAll = function(msg, color) -- luacheck: ignore 122
        say(msg, color)
    end
    _G.broadcastToAll = function(msg, color) -- luacheck: ignore 122
        say(msg, color)
    end
    _G.printToColor = function(msg, _who, color) -- luacheck: ignore 122
        say(msg, color)
    end
    _G.broadcastToColor = function(msg, _who, color) -- luacheck: ignore 122
        say(msg, color)
    end
    _G.log = function() end -- luacheck: ignore 122
    return w
end

return World
