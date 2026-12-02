-- luacheck: ignore
function map()
    local cells = {}
    local function key(x, z)
        return x .. "," .. z
    end
    if not C.static then
        C.static = {}
        for z = 15, -15, -1 do
            for x = -15, 15 do
                local pos = { x, 1.1, z }
                local ch = "."
                for _, t in ipairs(State.terrain_pieces or {}) do
                    local ok, on = pcall(Terrain.segment_crosses_terrain, pos, { x + 0.01, 1.1, z }, t)
                    if ok and on then
                        local s = t.skills and t.skills[1] and t.skills[1].name or "?"
                        ch = s:sub(1, 1):lower()
                    end
                end
                local okt, tall = pcall(Terrain.circle_overlaps_region, pos, 0.05, { tall = true })
                if okt and tall then
                    ch = "#"
                end
                if ch ~= "#" then
                    local oks, sh = pcall(Terrain.circle_overlaps_region, pos, 0.05, { short = true })
                    if oks and sh then
                        ch = "+"
                    end
                end
                C.static[key(x, z)] = ch
            end
        end
    end
    for k, v in pairs(C.static) do
        cells[k] = v
    end
    local function r(v)
        return math.floor(v + 0.5)
    end
    for _, h in pairs(State.husks or {}) do
        if h.active then
            cells[key(r(h.position.x or h.position[1]), r(h.position.z or h.position[3]))] = "H"
        end
    end
    local legend = {}
    local mine, theirs = "ABCDEFGHIJKLM", "nopqrstuvwxyz"
    local im, it = 0, 0
    local ids = {}
    for uid in pairs(State.units) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local x, z = u.position.x or u.position[1], u.position.z or u.position[3]
        local ch
        if u.owner == C.me then
            im = im + 1
            ch = mine:sub(im, im)
        else
            it = it + 1
            ch = theirs:sub(it, it)
        end
        cells[key(r(x), r(z))] = ch
        legend[#legend + 1] = ch .. "=" .. (uid:gsub("^deployed_", "")) .. (u.exhausted and "*" or "")
    end
    for z = 15, -15, -1 do
        local row = {}
        for x = -15, 15 do
            row[#row + 1] = cells[key(x, z)]
        end
        p(string.format("%3d %s", z, table.concat(row, " ")))
    end
    p("    -15       -10        -5         0         5        10        15   (x)")
    p(table.concat(legend, "  "))
end
