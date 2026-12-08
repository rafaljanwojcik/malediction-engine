-- S213 (Mad Jonru stage 3): the banish seam and Echoing, with Jonru's Collector (docs/dev/jonru_deck_plan.md,
-- row 3).
--
--   Jonru's Collector (Unit, Basic, 3 echo): "Undertaker 2. Echoing 2: During the action phase, whenever this unit is
--   defeated or banished, you gain 2 echo."
--
-- The seam: Spells.note_banished(by, cards, opts) -- every production banish of a card goes through it and fires
-- `on_cards_banished { by, owner, cards, from, source, phase, defeated, settle, unit_id }` (docs/dev/adding_cards.md,
-- "Banishing a card"). Bids are exempt (never in the action phase; Bidding._banish_card keeps its own per-card
-- `on_card_banished`).
--
-- Rulings (the plan's table): 6. Graft's and Necrophage's banishes trigger Echoing. 14. A banish from any zone in the
-- action phase counts, for the card's owner; a defeat that also banishes (Reaper's Edge) gives 2 once.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local COLLECTOR = "Jonru's Collector"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel, basic, 2: an ally recovers 5
local KNIGHT = "Boneclaw Raider"

local said
local real_print

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 5
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

---Every on_cards_banished event, in order.
local function watch()
    local seen = {}
    Events.on("on_cards_banished", function(ev)
        seen[#seen + 1] = ev
    end, { source_id = "s213_watch" })
    return seen
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Defeat `uid` through the async arm (the production shape: continuations drain).
local function defeat(uid, killer)
    State.units[uid].health = 0
    local done = false
    Combat.process_defeat(uid, killer, function()
        done = true
    end)
    assert.is_true(done, "the defeat finished: " .. chat())
end

-- =========================================================================
-- =========================================================================
-- S215 fix round (review B1): the census of banish-pile writers. State.banish_cards (state.lua) is the ONE writer;
-- every other mention of a banish pile must be a read (`#...banish`, `ipairs(...banish)`), and no player record may
-- be indexed by a computed key (`State.players[pk][k]`, or `odata[e.pile]` on a local alias of a record) except at
-- the sites ALLOW names, each with its reason. It is a text scan: it sees a write however it is spelled (insert, `b[#b
-- + 1] =`, an alias of the pile), and it does not care how many note_banished calls share the function.

-- Computed keys on a player record that are not banish writes (file, function, the key's text, why).
local ALLOW = {
    { "lua/phases.lua", "Phases._card_name_pile", "source", "a read: the pile a card is named in" },
    { "lua/phases.lua", "repair", "list_name", "the no-shuffle mirror's repair: REMOVES a card a failed take added" },
    { "lua/effects/legacies.lua", "repair_takes", "take.dest", "the same repair (Runefold's mirror): a removal" },
    { "lua/setup.lua", "_record_asset_card", "field", "legacy_card / seeker_card, never a pile" },
}

-- The two writes BS11 allows to skip the report (`report = false`): the bid (a cost; its own on_card_banished) and
-- Choice of Brutality (reported after the physical take confirms it).
local REPORT_FALSE_SITES = {
    "lua/bidding.lua:Bidding._banish_card",
    "lua/effects/spells.lua:Spells._choice_of_brutality_apply",
}

local function strip_comment(line)
    local i = 1
    local q = nil
    while i <= #line do
        local ch = line:sub(i, i)
        if q then
            if ch == "\\" then
                i = i + 1
            elseif ch == q then
                q = nil
            end
        elseif ch == '"' or ch == "'" then
            q = ch
        elseif line:sub(i, i + 1) == "--" then
            return line:sub(1, i - 1)
        end
        i = i + 1
    end
    return line
end

---S216 (leftover L1): each `State.banish_cards(` call's WHOLE argument text, across lines, with comments stripped and
---strings kept: { line = n, args = { top-level argument texts } }. The census reads `report = false` from it, so the
---key on its own line of a multi-line opts table, or spelled `["report"] = false`, is seen.
local function banish_calls(src)
    local lines, starts = {}, {}
    local n = 0
    for raw in (src .. "\n"):gmatch("([^\n]*)\n") do
        n = n + 1
        lines[n] = strip_comment(raw)
    end
    local text = table.concat(lines, "\n")
    local pos = 1
    for i = 1, n do
        starts[i] = pos
        pos = pos + #lines[i] + 1
    end
    local function line_of(at)
        local lo = 1
        for i = 1, n do
            if starts[i] <= at then
                lo = i
            end
        end
        return lo
    end
    local out = {}
    local at = 1
    while true do
        local s, e = text:find("State%.banish_cards%(", at)
        if not s then
            break
        end
        local depth, q, i = 1, nil, e + 1
        local args, cur = {}, {}
        while i <= #text and depth > 0 do
            local ch = text:sub(i, i)
            if q then
                if ch == "\\" then
                    cur[#cur + 1] = ch
                    i = i + 1
                    ch = text:sub(i, i)
                elseif ch == q then
                    q = nil
                end
                cur[#cur + 1] = ch
            elseif ch == '"' or ch == "'" then
                q = ch
                cur[#cur + 1] = ch
            elseif ch == "(" or ch == "{" or ch == "[" then
                depth = depth + 1
                cur[#cur + 1] = ch
            elseif ch == ")" or ch == "}" or ch == "]" then
                depth = depth - 1
                if depth > 0 then
                    cur[#cur + 1] = ch
                end
            elseif ch == "," and depth == 1 then
                args[#args + 1] = table.concat(cur)
                cur = {}
            else
                cur[#cur + 1] = ch
            end
            i = i + 1
        end
        args[#args + 1] = table.concat(cur)
        for k, a in ipairs(args) do
            args[k] = a:match("^%s*(.-)%s*$")
        end
        out[#out + 1] = { line = line_of(s), args = args }
        at = i
    end
    return out
end

local function banish_census(files)
    local res = { violations = {}, stale_allow = {}, report_false = {}, writer_found = false }
    local used = {}
    local function allowed(path, fn, key)
        for i, a in ipairs(ALLOW) do
            if a[1] == path and (a[2] == nil or a[2] == fn) and (a[3] == nil or a[3] == key) then
                used[i] = true
                return true
            end
        end
        return false
    end
    for _, f in ipairs(files) do
        if f.path ~= "lua/test_harness.lua" then
            local fn, in_writer, aliases = "?", false, {}
            local fn_at = {}
            local n = 0
            for raw in (f.src .. "\n"):gmatch("([^\n]*)\n") do
                n = n + 1
                local named = raw:match("^%s*local%s+function%s+([%w_%.:]+)%s*%(")
                    or raw:match("^%s*function%s+([%w_%.:]+)%s*%(")
                if named then
                    fn, aliases = named, {}
                    in_writer = f.path == "lua/state.lua" and named == "State.banish_cards"
                    if in_writer then
                        res.writer_found = true
                    end
                elseif in_writer and raw:match("^end") then
                    in_writer = false
                end
                local where = f.path .. ":" .. n .. " (" .. fn .. "): " .. raw:match("^%s*(.-)%s*$")
                fn_at[n] = fn
                local line = strip_comment(raw)
                local marked = raw:find("banish-census: not a pile", 1, true) ~= nil
                if not in_writer and not marked then
                    -- R1: a banish pile named anywhere but in a read
                    local pos = 1
                    while true do
                        local s, e = line:find("%.banish%f[^%w_]", pos)
                        if not s then
                            s, e = line:find("%[%s*[\"']banish[\"']%s*%]", pos)
                        end
                        if not s then
                            break
                        end
                        local c = s
                        while c > 1 and line:sub(c - 1, c - 1):match("[%w_%.%[%]\"':]") do
                            c = c - 1
                        end
                        local before = line:sub(1, c - 1)
                        local read = before:match("#%s*$") or before:match("#%(%s*$") or before:match("ipairs%(%s*$")
                        if not read then
                            res.violations[#res.violations + 1] = where
                        end
                        pos = e + 1
                    end
                    -- R2: a record indexed by a computed key
                    -- (an alias: a local whose value IS a record -- `State.players[pk]`, `State.players and
                    -- State.players[pk]`, `... or {}` -- not a field of one)
                    local local_name, rhs = line:match("^%s*local%s+([%a_][%w_]*)%s*=%s*(.*)$")
                    if local_name then
                        local tail = rhs:gsub("%s*or%s*{%s*}%s*$", ""):gsub("[%s%)]*$", "")
                        if tail:find("State%.players%[[^%]]+%]$") then
                            aliases[local_name] = true
                        end
                    end
                    -- a computed key, unless it is read by an ipairs
                    local function scan(pat)
                        local at = 1
                        while true do
                            local s, e, key = line:find(pat, at)
                            if not s then
                                return
                            end
                            key = key:match("^%s*(.-)%s*$")
                            local dynamic = not key:match("^[\"']") and not key:match("^%d+$")
                            local read = line:sub(1, s - 1):match("ipairs%(%s*$")
                            if dynamic and not read and not allowed(f.path, fn, key) then
                                res.violations[#res.violations + 1] = where
                            end
                            at = e + 1
                        end
                    end
                    scan("State%.players%[[^%]]+%]%[([^%]]+)%]")
                    for name in pairs(aliases) do
                        scan("%f[%w_]" .. name .. "%[([^%]]+)%]")
                    end
                end
            end
            -- S216 (L1): `report = false` read from each call's whole argument text (any line of a multi-line
            -- opts table, a `["report"]` key); opts the census cannot read (not a table literal, a key that is
            -- not a literal) are a violation of their own.
            for _, call in ipairs(banish_calls(f.src)) do
                local cfn = fn_at[call.line] or "?"
                local cwhere = f.path .. ":" .. call.line .. " (" .. cfn .. "): State.banish_cards opts "
                local opts = call.args[4]
                local is_def = f.path == "lua/state.lua" and cfn == "State.banish_cards" and call.args[1] == "by"
                if not is_def and opts ~= nil and opts ~= "" and opts ~= "nil" then
                    if opts:sub(1, 1) ~= "{" then
                        res.violations[#res.violations + 1] = cwhere .. "not a table literal: " .. opts
                    else
                        local off = opts:find("%f[%w_]report%s*=%s*false") ~= nil
                        for key, val in opts:gmatch("%[([^%]]-)%]%s*=%s*([%w_]+)") do
                            key = key:match("^%s*(.-)%s*$")
                            local lit = key:match('^"(.*)"$') or key:match("^'(.*)'$")
                            if lit == nil then
                                res.violations[#res.violations + 1] = cwhere .. "a computed key: [" .. key .. "]"
                            elseif lit == "report" and val == "false" then
                                off = true
                            end
                        end
                        if off then
                            res.report_false[#res.report_false + 1] = f.path .. ":" .. cfn
                        end
                    end
                end
            end
        end
    end
    for i, a in ipairs(ALLOW) do
        local matched = false
        for _, f in ipairs(files) do
            if f.path == a[1] then
                matched = true
            end
        end
        if matched and not used[i] then
            res.stale_allow[#res.stale_allow + 1] = a[1] .. " " .. tostring(a[2]) .. " " .. tostring(a[3])
        end
    end
    return res
end

describe("S213 C0 -- the card", function()
    it("C0a. Jonru's Collector is supported with its printed stats and skills; Echoing is in SKILL_DB", function()
        local c = CARD_DB[COLLECTOR]
        assert.truthy(c, "Jonru's Collector is in CARD_DB")
        assert.are.equal("basic", c.rank)
        assert.are.equal(3, c.echo_cost)
        assert.are.same({ { name = "Undertaker", level = 2 }, { name = "Echoing", level = 2 } }, c.skills)
        assert.are.same({ 2, 3, 1, 0, 6, 11, 12 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
        assert.truthy(SKILL_DB["Echoing"], "Echoing is in SKILL_DB")
        assert.are.equal("on_defeat", Templates.DEFINITIONS["Echoing"].type)
    end)
end)

-- =========================================================================
describe("S213 BS -- every banish site reports through the seam, once, with who / what / from", function()
    it("BS1. Reaper's Edge: the killer's seat banishes the victim from the table, flagged as a defeat", function()
        local seen = watch()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        State.units.k.attachments = { "Reaper's Edge" }
        card_unit("v", "player2", { 1.6, 1, 0 }, RAIDER)
        defeat("v", "k")
        assert.are.equal(1, #seen, chat())
        local ev = seen[1]
        assert.are.equal("player1", ev.by)
        assert.are.equal("player2", ev.owner)
        assert.are.same({ RAIDER }, ev.cards)
        assert.are.equal("table", ev.from)
        assert.are.equal("Reaper's Edge", ev.source)
        assert.is_true(ev.defeated)
        assert.are.equal("action", ev.phase)
        assert.are.equal(1, count(State.players.player2.banish, RAIDER))
    end)

    it("BS1b. an ordinary defeat banishes nothing and reports nothing", function()
        local seen = watch()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("v", "player2", { 1.6, 1, 0 }, RAIDER)
        defeat("v", "k")
        assert.are.equal(0, #seen)
    end)

    it("BS2. Necrophage: the Defiler's seat banishes a card from a discard", function()
        local seen = watch()
        State.players.player2.discard = { KNIGHT }
        assert.is_true(Necrophage._banish_from_discard("player2", KNIGHT, "player1"))
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Necrophage", seen[1].source)
    end)

    it("BS2b. Necrophage through a real activation: the Defiler's controller is `by`", function()
        local seen = watch()
        State._decision_auto_resolver = function(d)
            if d.type == "necrophage" then
                return { card_name = Necrophage.key("player2", COLLECTOR) }
            end
            return nil
        end
        State.players.player2.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        activate("d")
        assert.are.equal(1, #seen, chat())
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.same({ COLLECTOR }, seen[1].cards)
    end)

    it("BS3. Consume Carcass: the caster banishes a unit card from a discard", function()
        local seen = watch()
        State.add_test_unit({ unit_id = "ally", owner = "player1", health = 10, max_health = 20 })
        State.players.player2.discard = { KNIGHT }
        Spells._resolvers.consume_carcass(nil, { "player2", KNIGHT, "ally" }, "player1")
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Consume Carcass", seen[1].source)
    end)

    it("BS4. Choice of Brutality: the caster banishes a card from the top of their own deck", function()
        local seen = watch()
        State.players.player1.deck = { "Keep Me", "Ban Me" }
        local finished = false
        Spells._choice_of_brutality_apply("player1", { "Keep Me", "Ban Me" }, "Keep Me", nil, true, function()
            finished = true
        end)
        assert.is_true(finished)
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.same({ "Ban Me" }, seen[1].cards)
        assert.are.equal("deck", seen[1].from)
    end)

    it("BS4b. Choice of Brutality: a banish the mirror could not make reports nothing", function()
        local seen = watch()
        State.players.player1.deck = { "Keep Me", "Ban Me" }
        local real = Phases.mirror_deck_keep_and_banish
        Phases.mirror_deck_keep_and_banish = function(_, _, _, _, on_done)
            on_done({ keep = true, banish = false })
        end
        local ok, err = pcall(
            Spells._choice_of_brutality_apply,
            "player1",
            { "Keep Me", "Ban Me" },
            "Keep Me",
            nil,
            true,
            function() end
        )
        Phases.mirror_deck_keep_and_banish = real
        assert.is_true(ok, tostring(err))
        assert.are.equal(0, #seen)
    end)

    it("BS5. Deadly Bargain: the caster banishes its own ally from the table (no defeat)", function()
        local seen = watch()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "A" }, "player1")
        assert.are.equal(1, #seen, chat())
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.equal("table", seen[1].from)
        assert.is_falsy(seen[1].defeated)
        assert.are.equal("A", seen[1].unit_id)
    end)

    it("BS6. Spell Recall: the recaller banishes the spell into its owner's banish pile", function()
        local seen = watch()
        local stats = Bridge._map_card_stats(CARD_DB[RAIDER])
        State.add_test_unit({
            unit_id = "a",
            owner = "player1",
            card_name = RAIDER,
            position = { 0, 1, 0 },
            stats = stats,
            skills = { { name = "Spell Recall", level = 1 } },
            max_health = stats.hp,
            health = stats.hp,
        })
        EffectRegistry.register_unit_skills("a")
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.discard = { HEAL }
        activate("a")
        APSkills.use_skill("a", "Spell Recall", { HEAL, "player2", { "b" } }, function() end)
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Spell Recall", seen[1].source)
    end)

    it("BS7. Spell Plunder: the plunderer banishes the opponent's spell", function()
        local seen = watch()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.discard = { HEAL }
        activate("a")
        Spells._resolvers["spell_plunder"](
            Spells.DEFINITIONS["Spell Plunder"],
            { HEAL, "b" },
            "player1",
            function() end
        )
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("Spell Plunder", seen[1].source)
    end)

    it("BS8. Runefold Acquisition: the caster banishes its own spell after it resolves", function()
        local seen = watch()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player1.discard = { HEAL }
        activate("a")
        State.current_activation._runefold_available = true
        Legacies.play_runefold_spell("player1", HEAL, { "b" }, function() end)
        assert.are.equal(1, count(State.players.player1.banish, HEAL), chat())
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player1", seen[1].owner)
        assert.are.equal("discard", seen[1].from)
        assert.are.equal("Runefold Acquisition", seen[1].source)
    end)

    it("BS9. a reload settle that banishes reports it, flagged `settle`", function()
        local seen = watch()
        State.players.player1.hand = { HEAL }
        Spells.settle_cast_tails({
            { kind = "nested", player_key = "player1", plunder_card = HEAL, plunder_opponent = "player2", keys = {} },
        })
        assert.are.equal(1, count(State.players.player2.banish, HEAL))
        assert.are.equal(1, #seen)
        assert.is_true(seen[1].settle)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("Spell Plunder", seen[1].source, "S215 B2: a plunder's settle is labelled Spell Plunder")
        -- a recall's card tail (pile = banish)
        Spells.settle_cast_tails({
            { player_key = "player1", card_name = HEAL, from_hand = false, pile = "banish", pile_owner = "player2" },
        })
        assert.are.equal(2, #seen)
        assert.is_true(seen[2].settle)
        assert.are.equal("discard", seen[2].from, "S215 B2: a recall banishes from the discard pile")
        -- Runefold's own banish (banish_own) once its card is in the discard
        State.players.player1.discard = { HEAL }
        -- (settled innermost first: the list's last entry, the nested cast's own card tail, then the door's record)
        Spells.settle_cast_tails({
            { kind = "nested", player_key = "player1", plunder_card = HEAL, banish_own = true, keys = {} },
            { player_key = "player1", card_name = HEAL, from_hand = true, held = true, pile = "discard" },
        })
        assert.are.equal(3, #seen)
        assert.are.equal("player1", seen[3].owner)
        assert.is_true(seen[3].settle, "S215 B2: Runefold's settle is flagged")
        assert.are.equal("Runefold Acquisition", seen[3].source)
        -- S215 B2: a Reclaim's settle (uncast_home) whose card resolved: labelled Reclaim Spell
        State.players.player1.hand = { HEAL }
        State.players.player1.discard = {}
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                plunder_card = HEAL,
                plunder_opponent = "player2",
                uncast_home = true,
                keys = {},
            },
            { player_key = "player1", card_name = HEAL, from_hand = true, held = true, pile = "discard" },
        })
        assert.are.equal(4, #seen, chat())
        assert.are.equal("Reclaim Spell", seen[4].source)
        assert.is_true(seen[4].settle)
        assert.are.equal("player2", seen[4].owner)
    end)

    -- S215 fix round (A8): a settle runs only for a terminal the save caught BEFORE it ran (a terminal that ran
    -- closed its record), so nothing was paid for this banish: the settle pays Echoing like a live banish.
    it("BS9b. a reload settle that banishes a Collector pays its owner's Echoing (nothing paid it before)", function()
        State.current_phase = "action"
        State.players.player1.hand = { COLLECTOR }
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                plunder_card = COLLECTOR,
                plunder_opponent = "player2",
                keys = {},
            },
        })
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR))
        assert.are.equal(7, State.players.player2.echo, chat())
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("BS10. bids do not count: a bid's banish fires no on_cards_banished", function()
        local seen = watch()
        State.current_phase = "refresh"
        State.players.player1.hand = { COLLECTOR }
        assert.is_true(Bidding._banish_card("player1", COLLECTOR))
        assert.are.equal(0, #seen)
        assert.are.equal(5, State.players.player1.echo, "a banished bid gives no Echoing echo")
    end)

    it("BS11. census: no engine file writes a banish pile but the one writer, State.banish_cards", function()
        local files = {}
        local bo = io.open("lua/_build_order.txt", "r")
        for rel in bo:read("*a"):gmatch("[^\r\n]+") do
            rel = rel:match("^%s*(.-)%s*$")
            if rel ~= "" and rel:sub(1, 1) ~= "#" then
                local path = "lua/" .. rel
                local fh = io.open(path, "r")
                files[#files + 1] = { path = path, src = fh and fh:read("*a") or "" }
                if fh then
                    fh:close()
                end
            end
        end
        bo:close()
        assert.is_true(#files >= 40, "the build order lists the engine's files: " .. #files)
        local res = banish_census(files)
        assert.are.same({}, res.violations)
        assert.are.same({}, res.stale_allow, "an allow-list row that matches nothing: drop it")
        assert.are.same(REPORT_FALSE_SITES, res.report_false)
        assert.is_true(res.writer_found, "State.banish_cards is in lua/state.lua")
    end)

    it("BS11b. the census catches the three shapes the review found, and passes a read", function()
        local function src(lines)
            return table.concat(lines, "\n") .. "\n"
        end
        local function hits(lines)
            return #banish_census({ { path = "lua/x.lua", src = src(lines) } }).violations
        end
        -- 1. a write through an alias of the pile, with no table.insert
        assert.is_true(hits({
            "function X.f(pk, c)",
            "    local b = State.players[pk].banish",
            "    b[#b + 1] = c",
            "    Spells.note_banished(pk, c)",
            "end",
        }) >= 1, "an alias write")
        -- 2. a write through a dynamic pile key on a player record (an alias of it, or the record itself)
        assert.is_true(hits({
            "function X.g(e, name)",
            "    local odata = State.players and State.players[e.owner]",
            "    table.insert(odata[e.pile], name)",
            "end",
        }) >= 1, "a dynamic pile key on an alias")
        assert.is_true(
            hits({ "function X.g(pk, k, c)", "    table.insert(State.players[pk][k], c)", "end" }) >= 1,
            "a dynamic pile key on the record"
        )
        -- 3. a raw insert, however many note_banished calls share its function
        assert.is_true(hits({
            "function X.h(pk, c)",
            "    Spells.note_banished(pk, c)",
            "    table.insert(State.players[pk].banish, c)",
            "    Spells.note_banished(pk, c)",
            "end",
        }) >= 1, "a raw insert beside note_banished")
        -- reads pass: the length, an ipairs
        assert.are.equal(0, hits({ "function X.r(pk)", "    return #State.players[pk].banish", "end" }))
        assert.are.equal(0, hits({ "function X.r(pl)", "    return #(pl.banish or {})", "end" }))
        assert.are.equal(0, hits({ "function X.r(p)", "    for _, c in ipairs(p.banish) do", "    end", "end" }))
        -- the one writer's own body is not a violation; the same text anywhere else is
        local writer = {
            "function State.banish_cards(by, owner, cards)",
            "    table.insert(State.players[owner].banish, cards)",
            "end",
        }
        assert.are.equal(0, #banish_census({ { path = "lua/state.lua", src = src(writer) } }).violations)
        assert.are.equal(1, #banish_census({ { path = "lua/combat.lua", src = src(writer) } }).violations)
    end)

    it("BS11c. the census sees `report = false` however the call is spelled (whole argument text)", function()
        local function src(lines)
            return table.concat(lines, "\n") .. "\n"
        end
        local function census(lines)
            return banish_census({ { path = "lua/x.lua", src = src(lines) } })
        end
        -- on its own line inside a multi-line opts table
        assert.are.same(
            { "lua/x.lua:X.a" },
            census({
                "function X.a(pk, c)",
                "    State.banish_cards(pk, pk, c, {",
                '        from = "discard",',
                "        report = false,",
                "    })",
                "end",
            }).report_false
        )
        -- under a computed key
        assert.are.same(
            { "lua/x.lua:X.b" },
            census({
                "function X.b(pk, c)",
                '    State.banish_cards(pk, pk, c, { ["report"] = false })',
                "end",
            }).report_false
        )
        -- a key the census cannot read (a variable), or opts it cannot see (not a table literal): a violation
        assert.is_true(#census({
            "function X.c(pk, c, k)",
            '    State.banish_cards(pk, pk, c, { from = "hand", [k] = false })',
            "end",
        }).violations >= 1, "a computed key it cannot read")
        assert.is_true(#census({
            "function X.d(pk, c, o)",
            "    State.banish_cards(pk, pk, c, o)",
            "end",
        }).violations >= 1, "opts that are not a table literal")
        -- a call with no opts, a report = true, and a comment naming report = false: clean
        local clean = census({
            "function X.e(pk, c)",
            "    State.banish_cards(pk, pk, c)",
            '    State.banish_cards(pk, pk, c, { from = "hand", report = true })',
            "    -- State.banish_cards(pk, pk, c, { report = false })",
            "end",
        })
        assert.are.same({}, clean.report_false)
        assert.are.same({}, clean.violations)
    end)
end)

-- =========================================================================
describe("S213 EC -- Echoing", function()
    it("EC1. a Collector defeated in the action phase: its owner gains 2 echo", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        defeat("c", "k")
        assert.are.equal(7, State.players.player2.echo, chat())
        assert.are.equal(5, State.players.player1.echo)
        assert.truthy(chat():find("Echoing", 1, true), chat())
    end)

    it("EC1b. the sync arm (no completion) pays too", function()
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        State.units.c.health = 0
        Combat.process_defeat("c", nil)
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("EC2. a Collector card banished from a discard: +2 to its owner, whoever banished it", function()
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        assert.are.equal(7, State.players.player2.echo)
        assert.are.equal(5, State.players.player1.echo)
        State.players.player1.discard = { COLLECTOR }
        State.add_test_unit({ unit_id = "ally", owner = "player1", health = 10, max_health = 20 })
        Spells._resolvers.consume_carcass(nil, { "player1", COLLECTOR, "ally" }, "player1")
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("EC2b. Echoing 2 pays its level; a card without Echoing pays nothing", function()
        State.players.player2.discard = { KNIGHT, COLLECTOR }
        Necrophage._banish_from_discard("player2", KNIGHT, "player1")
        assert.are.equal(5, State.players.player2.echo)
        local real = CARD_DB[COLLECTOR].skills
        CARD_DB[COLLECTOR].skills = { { name = "Undertaker", level = 2 }, { name = "Echoing", level = 3 } }
        local ok, err = pcall(Necrophage._banish_from_discard, "player2", COLLECTOR, "player1")
        CARD_DB[COLLECTOR].skills = real
        assert.is_true(ok, tostring(err))
        assert.are.equal(8, State.players.player2.echo)
    end)

    it("EC3. Reaper's Edge defeats and banishes a Collector: +2 once", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER)
        State.units.k.attachments = { "Reaper's Edge" }
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        defeat("c", "k")
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR))
        assert.are.equal(7, State.players.player2.echo, chat())
    end)

    it("EC4. outside the action phase: a defeat and a banish give nothing", function()
        State.current_phase = "refresh"
        card_unit("c", "player2", { 1.6, 1, 0 }, COLLECTOR)
        State.units.c.health = 0
        Combat.process_defeat("c", nil, function() end)
        assert.are.equal(5, State.players.player2.echo)
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("EC5. Deadly Bargain banishes the seat's own Collector from the table: +2 (a banish, not a defeat)", function()
        card_unit("A", "player1", { 0, 1, 0 }, COLLECTOR)
        Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "A" }, "player1")
        assert.are.equal(1, count(State.players.player1.banish, COLLECTOR))
        assert.are.equal(7, State.players.player1.echo, chat())
    end)

    it("EC6. banished from the deck (Choice of Brutality): +2", function()
        State.players.player1.deck = { RAIDER, COLLECTOR }
        Spells._choice_of_brutality_apply("player1", { RAIDER, COLLECTOR }, RAIDER, nil, true, function() end)
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("EC7. a Necrophage copy of Echoing on the Defiler pays when the Defiler is defeated that activation", function()
        State._decision_auto_resolver = function(d)
            if d.type == "necrophage" then
                return { card_name = Necrophage.key("player1", COLLECTOR) }
            end
            return nil
        end
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        activate("d")
        assert.are.equal(7, State.players.player1.echo, "the banish paid: " .. chat())
        defeat("d", nil)
        assert.are.equal(9, State.players.player1.echo, "the copied Echoing paid on the defeat: " .. chat())
    end)
end)

-- =========================================================================
describe("S213 USE -- the harness counts banishes and Echoing", function()
    it(
        "U1. banished:<source> per card for the seat whose effect banished; echoing:<how> for the gaining seat",
        function()
            local U = dofile("scripts/bot_match/usage.lua")
            U.res = { player1 = {}, player2 = {} }
            U.install()
            local ok, err = pcall(function()
                State.players.player2.discard = { COLLECTOR }
                Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
                card_unit("c", "player1", { 1.6, 1, 0 }, COLLECTOR)
                defeat("c", nil)
            end)
            U.uninstall()
            local res = U.res
            U.res = nil
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, res.player1["banished:Necrophage"])
            assert.are.equal(1, res.player2["echoing:banished"])
            assert.are.equal(1, res.player1["echoing:defeated"])
        end
    )

    it("U2. a reload settle's banish is not counted (S215 B2: the load restores a state, nobody acted)", function()
        local U = dofile("scripts/bot_match/usage.lua")
        U.res = { player1 = {}, player2 = {} }
        U.install()
        local ok, err = pcall(function()
            State.players.player1.hand = { HEAL }
            Spells.settle_cast_tails({
                {
                    kind = "nested",
                    player_key = "player1",
                    plunder_card = HEAL,
                    plunder_opponent = "player2",
                    keys = {},
                },
            })
        end)
        U.uninstall()
        local res = U.res
        U.res = nil
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, count(State.players.player2.banish, HEAL), "PRECONDITION: the settle banished")
        assert.is_nil(res.player1["banished:Spell Plunder"])
    end)
end)

-- =========================================================================
describe("S213 BOT -- the bot's tables and its Necrophage pick", function()
    it("B1. Echoing has a PP.SKILL_TAGS row", function()
        assert.is_not_nil(Bot._PP.SKILL_TAGS["Echoing"])
    end)

    it("B2. Necrophage: the bot banishes its own Collector (2 echo) rather than leave the pick", function()
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "d", entries = Necrophage.entries("player1") },
        }
        local list = Bot.SPECIFIC.necrophage(d)
        assert.is_true(#list >= 1)
        assert.are.same({ card_name = Necrophage.key("player1", COLLECTOR) }, list[1].value or list[1][1] or list[1])
    end)

    it("B3. Necrophage: never the opponent's Collector when another card is worth as much", function()
        State.players.player2.discard = { COLLECTOR }
        State.players.player1.discard = { COLLECTOR }
        card_unit("d", "player1", { 0, 1, 0 }, "Barrow Defiler")
        local d = {
            type = "necrophage",
            player_key = "player1",
            context = { unit_id = "d", entries = Necrophage.entries("player1") },
        }
        local list = Bot.SPECIFIC.necrophage(d)
        local first = list[1].value or list[1][1] or list[1]
        assert.are.equal(Necrophage.key("player1", COLLECTOR), first.card_name)
    end)
end)

-- =========================================================================
-- S215 fix round (review A6): the game log and the agent view name each banish (the banish pile is face up) and
-- Echoing's echo; a reload's settle and a defeat that banishes make no banish line; a bid is named once.
describe("S215 LOG -- the banish and Echoing lines", function()
    local function log_lines_with(needle)
        local out = {}
        for _, l in ipairs(GameLog.lines()) do
            if l:find(needle, 1, true) then
                out[#out + 1] = l
            end
        end
        return out
    end

    it("L1. a banish is one game-log line (who, card, whose pile, effect); Echoing's echo is the next", function()
        GameLog.reset()
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        local want = "Necrophage: "
            .. GameLog.seat("player1")
            .. " banishes "
            .. COLLECTOR
            .. " from "
            .. GameLog.seat("player2")
            .. "'s discard pile"
        local got = log_lines_with(" banishes ")
        assert.are.equal(1, #got, GameLog.text())
        assert.truthy(got[1]:find(want, 1, true), got[1])
        local echo = log_lines_with("Echoing: ")
        assert.are.equal(1, #echo, GameLog.text())
        assert.truthy(
            echo[1]:find(COLLECTOR .. " was banished -- " .. GameLog.seat("player2") .. " gains 2 Echo", 1, true),
            echo[1]
        )
        local text = GameLog.text()
        assert.is_true(text:find(want, 1, true) < text:find("Echoing: ", 1, true), "the banish, then its echo")
    end)

    it("L2. a reload settle's banish makes no banish line (its Echoing echo is still told)", function()
        GameLog.reset()
        State.players.player1.hand = { COLLECTOR }
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                plunder_card = COLLECTOR,
                plunder_opponent = "player2",
                keys = {},
            },
        })
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR), "PRECONDITION: the settle banished")
        assert.are.equal(0, #log_lines_with(" banishes "), GameLog.text())
        assert.are.equal(1, #log_lines_with("Echoing: "), GameLog.text())
    end)

    it("L3. a defeat that banishes makes no second line; a bid is named once (its own reveal line)", function()
        GameLog.reset()
        State.banish_cards("player1", "player2", RAIDER, { from = "table", source = "Reaper's Edge", defeated = true })
        assert.are.equal(1, count(State.players.player2.banish, RAIDER))
        assert.are.equal(0, #log_lines_with(" banishes "), GameLog.text())
        State.current_phase = "refresh"
        State.players.player1.hand = { HEAL }
        assert.is_true(Bidding._banish_card("player1", HEAL))
        assert.are.equal(1, #log_lines_with(HEAL), GameLog.text())
    end)

    it("L4. the agent view: the console line and the journal line, not for a settle", function()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.log = {}
        AV.install_claim_log()
        AV.journal_reset()
        AV.journal_register()
        State.players.player2.discard = { COLLECTOR }
        Necrophage._banish_from_discard("player2", COLLECTOR, "player1")
        local want = "[banished] Necrophage: "
            .. Bridge.seat_word("player1")
            .. " banishes "
            .. COLLECTOR
            .. " from "
            .. Bridge.seat_word("player2")
            .. "'s discard pile"
        local hits = 0
        for _, l in ipairs(AV.C.log) do
            if l == want then
                hits = hits + 1
            end
        end
        assert.are.equal(1, hits, table.concat(AV.C.log, " | "))
        local j = AV.J.lines[#AV.J.lines]
        assert.truthy(j and j.text == want, AV.json(AV.J.lines))
        assert.are.equal("player1", j.actor)
        -- a settle: neither
        local n_log, n_j = #AV.C.log, #AV.J.lines
        State.players.player1.hand = { HEAL }
        Spells.settle_cast_tails({
            { kind = "nested", player_key = "player1", plunder_card = HEAL, plunder_opponent = "player2", keys = {} },
        })
        assert.are.equal(1, count(State.players.player2.banish, HEAL), "PRECONDITION: the settle banished")
        for k = n_log + 1, #AV.C.log do
            assert.is_nil(AV.C.log[k]:find("[banished]", 1, true), AV.C.log[k])
        end
        for k = n_j + 1, #AV.J.lines do
            assert.is_nil(AV.J.lines[k].text:find("[banished]", 1, true), AV.J.lines[k].text)
        end
    end)
end)

-- =========================================================================
describe("S216 L3 -- a banish to an unknown owner loses no card", function()
    it("L3a. State.banish_cards refuses an unknown owner: nothing written, false returned", function()
        local seen = watch()
        assert.are.equal(false, State.banish_cards("player1", "nobody", HEAL, { from = "discard", source = "x" }))
        assert.are.equal(0, #seen)
        assert.are.equal(0, #State.players.player1.banish)
        assert.are.equal(0, #State.players.player2.banish)
    end)

    it(
        "L3b. Spell Plunder's banish to an unknown owner leaves the card where it was (validated before removal)",
        function()
            State.players.player1.hand = { HEAL }
            assert.is_false(Spells._banish_plundered("player1", "nobody", HEAL, "hand"))
            assert.are.same({ HEAL }, State.players.player1.hand)
            assert.are.equal(0, #State.players.player1.banish)
        end
    )

    it("L3c. control: a known owner takes the card into its banish pile", function()
        State.players.player1.hand = { HEAL }
        assert.is_true(Spells._banish_plundered("player1", "player2", HEAL, "hand"))
        assert.are.same({}, State.players.player1.hand)
        assert.are.same({ HEAL }, State.players.player2.banish)
    end)
end)
