-- S154 (stage 2 S-C): lua/agent_view.lua, the agent seat's view, options and journal shared by the mod and the
-- headless console (docs/progress/phase_4d.md; docs/dev/agent_bridge.md tasks 5 and 6).
--
-- Sections: V the module (one file for both sides, Lua 5.2 / MoonSharp-safe, in the build); P the provider on a
-- real engine game (the engine's codes are the console's codes; the /decision body; no hidden card, no raw
-- context, no function); F the row mapping (each console delivery onto the engine's row fields, the form row and
-- its value in bot.lua's RM, the skill's named target); J the journal (task 6: one line per public thing, the
-- opponent's answers, hidden choices redacted, codes, grouping); H a whole headless game with Blue remote and this
-- module as its provider.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider" -- 12 HP
local WARD = "Ward of Valcaris" -- swift
local BARTER = "Barter" -- channel 1

---A fresh copy of the module (the global AgentView is replaced, as each mod load and each bridge load does).
local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

local saved_resolve = nil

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

local function hidden(cards, what)
    return setmetatable({}, {
        __len = function()
            return #cards
        end,
        __index = function()
            error("the opponent's " .. what .. " was read", 2)
        end,
        __pairs = function()
            error("the opponent's " .. what .. " was walked", 2)
        end,
    })
end

---Every function and every table identical to `needle` anywhere in `v` (depth-bounded).
local function scan(v, needle, depth, found)
    found = found or { fn = 0, same = 0 }
    depth = depth or 0
    if type(v) == "function" then
        found.fn = found.fn + 1
    elseif type(v) == "table" and depth < 12 then
        if v == needle then
            found.same = found.same + 1
        end
        for k, x in pairs(v) do
            scan(k, needle, depth + 1, found)
            scan(x, needle, depth + 1, found)
        end
    end
    return found
end

---Card names the agent seat may see for a reason other than the opponent's hand: its own hand, the board, both
---face-up piles, the played spells, the revealed bids, the relic display, the seekers and legacies.
local function public_names(AV, seat)
    local pub = {}
    for _, c in ipairs(State.players[seat].hand or {}) do
        pub[c] = true
    end
    for _, u in pairs(State.units or {}) do
        pub[u.card_name] = true
        for _, a in ipairs(u.attachments or {}) do
            pub[type(a) == "table" and (a.name or a.card_name) or a] = true
        end
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        local pl = State.players[pk]
        for _, pile in ipairs({ "discard", "banish" }) do
            for _, c in ipairs(pl[pile] or {}) do
                pub[c] = true
            end
        end
        for c in pairs((AV.played or {})[pk] or {}) do
            pub[c] = true
        end
        for _, b in ipairs((AV.bids or {})[pk] or {}) do
            pub[b.card] = true
        end
        for _, k in ipairs({ "seeker_card", "legacy_card", "legacy", "seeker" }) do
            if type(pl[k]) == "string" then
                pub[pl[k]] = true
            end
        end
    end
    for _, r in ipairs(type(State.relic_display) == "table" and State.relic_display or {}) do
        pub[type(r) == "table" and (r.name or r.card_name) or r] = true
    end
    return pub
end

---The opponent's cards the agent seat has no reason to know: its hand, its deck and a face-down bid card (a name
---inside a public name is left out: it could appear as part of that name).
local function secrets(AV, seat, opp)
    local pub = public_names(AV, seat)
    local out = {}
    local pl = State.players[opp]
    local names = {}
    for _, c in ipairs(pl.hand or {}) do
        names[#names + 1] = c
    end
    for _, c in ipairs(pl.deck or {}) do
        names[#names + 1] = type(c) == "table" and (c.name or c.card_name) or c
    end
    local bid = type(pl.bid_card) == "table" and pl.bid_card or nil
    if bid and not bid.banished and type(bid.card_name) == "string" then
        names[#names + 1] = bid.card_name
    end
    for _, c in ipairs(names) do
        local inside = type(c) ~= "string" or pub[c] == true
        for p in pairs(pub) do
            inside = inside or (type(p) == "string" and p ~= c and p:find(c, 1, true) ~= nil)
        end
        if not inside then
            out[c] = true
        end
    end
    return out
end

---Every query op of the agent (AgentView.query), aimed at enemy unit `e` and own unit `m`, and with no unit.
local function every_query(e, m, public_card)
    return {
        { op = "view" },
        { op = "view", active = e },
        { op = "view", full = true },
        { op = "toward", unit = e, target = m },
        { op = "toward", unit = e, target = m, all = true },
        { op = "toward", unit = m, target = e },
        { op = "reach", unit = e },
        { op = "reach", unit = m },
        { op = "reach_point", unit = e, target = m },
        { op = "reach_point", unit = m, target = e },
        { op = "place_near", unit = e },
        { op = "check_move", unit = e, target = { 0, 0 } },
        { op = "check_move", unit = e, target = { 0, 0 }, shift = true },
        { op = "check_place", target = { 0, 0 } },
        { op = "card", name = public_card },
        { op = "odds", unit = e, target = m },
        { op = "odds", unit = m, target = e },
        { op = "threats" },
        { op = "threats", unit = e },
        { op = "threats", unit = m },
        { op = "combos" },
        { op = "combos", unit = e },
        { op = "combos", unit = m },
        { op = "husks" },
        { op = "kill_plan", target = e },
        { op = "kill_plan", target = m },
    }
end

describe("S154 agent view", function()
    before_each(function()
        _tts_mock.snapshot()
        saved_resolve = UI_Decision and UI_Decision.resolve
    end)

    after_each(function()
        if Events and Events.off then
            Events.off("agent_view_journal")
        end
        if UI_Decision and saved_resolve then
            UI_Decision.resolve = saved_resolve
        end
        if Bot then
            pcall(Bot.set_remote, "player2", false)
            Bot.remote_sink = nil
            Bot.remote_options = nil
            Bot.REMOTE_SEATS = { player2 = true }
        end
        if State then
            State.bot_players = {}
            State.remote_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    -- -------------------------------------------------------------------
    -- V: the module
    -- -------------------------------------------------------------------

    it(
        "V1. the console's bridge IS the shared module: one table, the console's plumbing added, fresh per load",
        function()
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", { me = "player1", log = {} })
            local AB = dofile("scripts/agent_bridge/bridge.lua")
            assert.are.equal(AgentView, AB, "bridge.lua returns the module's own table")
            for _, f in ipairs({
                "view",
                "options",
                "events",
                "query",
                "rows",
                "payload",
                "journal_events",
                "decode_value",
            }) do
                assert.is_function(AB[f], f)
            end
            for _, f in ipairs({ "call", "call_file", "fallback", "install_seat_hooks", "install_damage_log" }) do
                assert.is_function(AB[f], "console plumbing " .. f)
            end
            AB.codes.unit.x = "M9"
            local AB2 = dofile("scripts/agent_bridge/bridge.lua")
            assert.are_not.equal(AB, AB2)
            assert.is_nil(AB2.codes.unit.x, "a new load starts with no codes")
            -- the console host reads the console's C when the module reads it
            rawget(_G, "C").me = "player2"
            assert.are.equal("player2", AB2.C.me)
            -- the mod host is a plain table of its own
            local AV = fresh_av()
            assert.is_nil(getmetatable(AV.C))
            assert.is_function(AV.C.offered)
        end
    )

    it(
        "V2. the module runs in TTS: no require / io / os / debug / load, build-ready, adding no main-chunk local",
        function()
            local f = assert(io.open("lua/agent_view.lua", "r"))
            local src = f:read("a")
            f:close()
            local code = {}
            for line in (src .. "\n"):gmatch("(.-)\r?\n") do
                -- comments out (the module's prose names the console's io)
                local s = line:gsub("%-%-.*$", "")
                code[#code + 1] = s
            end
            local text = table.concat(code, "\n")
            local banned = { "require%(", "io%.", "os%.", "debug%.", "dofile", "loadfile", "loadstring", "load%(" }
            for _, bad in ipairs(banned) do
                assert.is_nil(text:find("[^%w_.]" .. bad), "the module calls " .. bad)
            end
            -- in the build (round 11: lua/_build_order.txt lists it after bot.lua; the s63 F1b and s92 F fences
            -- exempt its trial-point probes and noise strings): compiling on its own, and adding no local to the
            -- build's main chunk
            -- (the engine's concatenation is past Lua's 200-local budget already; MoonSharp runs it, so the module
            -- adds none) and no top-level return (it would end the build's chunk)
            local chunk, err = load(src, "=agent_view")
            assert.is_function(chunk, tostring(err))
            local top = {}
            for _, s in ipairs(code) do
                if s:match("^local%s") or s:match("^local$") then
                    top[#top + 1] = s
                end
            end
            assert.are.same({}, top, "a top-level local of the module")
            assert.is_nil(src:find("\nreturn", 1, true), "a top-level return ends the build's chunk")
            local order = {}
            for line in io.lines("lua/_build_order.txt") do
                order[#order + 1] = (line:gsub("%s+$", ""))
            end
            local at, bot_at = nil, nil
            for i, n in ipairs(order) do
                at = (n == "agent_view.lua") and i or at
                bot_at = (n == "bot.lua") and i or bot_at
            end
            assert.is_number(at, "lua/_build_order.txt lists agent_view.lua")
            assert.is_true(at > bot_at, "after bot.lua, the module whose seams it reads")
        end
    )

    -- -------------------------------------------------------------------
    -- P: the provider on a real game (Blue's action menu, round 2)
    -- -------------------------------------------------------------------

    local function blue_menu_game()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            -- S194: on the old setup's board (setup v2 off): the cases are properties of it, and the
            -- default setup changed (SetupEval's sub-cells and checked closing moves)
            flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
            max_rounds = 3,
            freeze = function()
                local d = State.pending_decision
                return d ~= nil
                    and d.type == "action_choose_action"
                    and d.player_key == "player2"
                    and (State.round or 1) >= 2
            end,
        })
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action" and d.player_key == "player2", "the game reached Blue's menu")
        return d
    end

    it(
        "P1. Blue's menu: the engine's codes are the console's codes; the body hides the hand and the context",
        function()
            local d = blue_menu_game()
            local item = Bot.next_item()
            assert(item and item.decision == d, "the bot loop's item for Blue's menu")
            -- the console's list for the same item (golden: scripts/agent_bridge/bridge.lua with the console's host)
            local SHAPES = dofile("scripts/play_console/shapes.lua")
            rawset(_G, "GAME_REF", Game)
            rawset(_G, "C", {
                me = "player2",
                log = {},
                offered = function(it, a)
                    return SHAPES.offered(it and it.decision, a, Game.Recorder.is_dead_answer)
                end,
            })
            local AB0 = dofile("scripts/agent_bridge/bridge.lua")
            local console = AB0.options(item)
            rawset(_G, "C", nil)
            -- the mod: the module as the remote seat's provider, a sink
            local AV = fresh_av()
            local sent = {}
            AV.install("player2")
            assert.are.equal(AV.rows, Bot.remote_options, "installed as the provider")
            local ok_arm = Bot.set_remote("player2", true)
            assert.is_true(ok_arm)
            Bot.stop()
            State.set_bot_driving(true)
            Bot.set_remote_sink(function(p)
                table.insert(sent, p)
            end)
            Bot._cooldown = 0
            assert.are.equal("remote", Bot.tick())
            assert.are.equal(1, #sent)
            local p = sent[1]
            assert.are.equal("action_choose_action", p.type)
            assert.is_true(#p.options >= 3, "a real menu")
            -- catches: a row mapping that drops, adds or reorders an option (the agent's code would name another)
            assert.are.equal(#console, #p.options)
            for k, o in ipairs(p.options) do
                assert.are.equal(tostring(k), o.code)
                assert.are.equal(console[k].label, o.label, "option " .. k)
                assert.are.equal(console[k].kind, o.kind, "option " .. k)
            end
            -- the body: hand and deck of Red read as sizes only (they raise on any other read)
            local red = State.players.player1
            local secret = secrets(AV, "player2", "player1")
            local n_hand = #red.hand
            local real_hand, real_deck = red.hand, red.deck
            red.hand = hidden({ table.unpack(real_hand) }, "hand")
            red.deck = hidden({ table.unpack(real_deck) }, "deck")
            local body, why = AV.payload(p)
            red.hand, red.deck = real_hand, real_deck
            assert.is_table(body, tostring(why))
            assert.are.equal(p.id, body.id)
            assert.are.equal(p.gen, body.gen)
            assert.are.equal(#p.options, #body.options)
            for k, o in ipairs(body.options) do
                assert.are.equal(p.options[k].label, o.label)
                assert.are.equal(tostring(k), o.code)
            end
            assert.is_table(body.view, "the seat's view rides in the body")
            assert.are.equal(n_hand, body.view.opp.hand_size)
            local found = scan(body, d.context)
            -- catches: the decision's live context, or a delivery, put into the body
            assert.are.equal(0, found.same, "the decision's raw context is in the body")
            assert.are.equal(0, found.fn, "a function is in the body")
            local text = AV.json(body)
            for c in pairs(secret) do
                assert.is_nil(text:find(c, 1, true), "the body names the opponent's card " .. c)
            end
            -- a code is delivered as the console delivers it: "end" ends Blue's activation
            local end_code = nil
            for k, o in ipairs(p.options) do
                if o.kind == "end" and not end_code then
                    end_code = tostring(k)
                end
            end
            assert.is_string(end_code, "the menu offers end")
            local uid = State.current_activation and State.current_activation.unit_id
            assert.is_true(Bot.remote_answer(p.id, p.gen, { code = end_code }))
            assert.are_not.equal(d, State.pending_decision)
            local act = State.current_activation
            assert.is_true(act == nil or act.unit_id ~= uid, "the activation ended")
        end
    )

    it("P2. the body is refused when one row's label differs from the packet's (the same count)", function()
        local d = blue_menu_game()
        local item = Bot.next_item()
        local AV = fresh_av()
        local sent = {}
        AV.install("player2")
        assert.is_true(Bot.set_remote("player2", true))
        Bot.stop()
        State.set_bot_driving(true)
        Bot.set_remote_sink(function(p)
            table.insert(sent, p)
        end)
        Bot._cooldown = 0
        assert.are.equal("remote", Bot.tick())
        local p = sent[1]
        assert(p and item and d, "a packet")
        assert.is_table((AV.payload(p)), "the packet as sent builds")
        local o2 = p.options[2]
        local real = o2.label
        o2.label = real .. " (another option)"
        local body, why = AV.payload(p)
        o2.label = real
        -- catches: the count compared, the labels not (a code naming another option than the agent read)
        assert.is_nil(body)
        assert.truthy(tostring(why):find("option 2", 1, true), tostring(why))
    end)

    -- -------------------------------------------------------------------
    -- Q: the agent's queries see only the seat's own hidden information (fix round 11b, A1 / A3)
    -- -------------------------------------------------------------------

    it("Q1. every query op, at an enemy unit or at none during the enemy's activation, names no enemy card", function()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 3,
            freeze = function()
                local d = State.pending_decision
                return d ~= nil
                    and d.type == "action_choose_action"
                    and d.player_key == "player1"
                    and (State.round or 1) >= 2
            end,
        })
        local act = State.current_activation
        assert(act and State.units[act.unit_id].owner == "player1", "the game reached Red's activation")
        local AV = fresh_av()
        AV.install("player2")
        AV.C.me = "player2"
        local red = State.players.player1
        -- Red holds a spell it can cast on its own active unit (the shape of the leak: 'combos' listed it)
        local pub = public_names(AV, "player2")
        local names = {}
        for n, def in pairs(Spells.DEFINITIONS) do
            if type(def) == "table" and def.target_filter and CARD_DB[n] and not pub[n] then
                names[#names + 1] = n
            end
        end
        table.sort(names)
        local planted = nil
        for _, n in ipairs(names) do
            local okt, ts = pcall(Phases._get_valid_spell_targets, "player1", Spells.DEFINITIONS[n])
            for _, t in ipairs(okt and type(ts) == "table" and ts or {}) do
                local id = type(t) == "table" and (t.unit_id or t.id) or t
                planted = planted or ((id == act.unit_id) and n or nil)
            end
        end
        assert.is_string(planted, "precondition: a spell Red could cast on its active unit")
        table.insert(red.hand, planted)
        local e = AV.code(act.unit_id)
        local m = nil
        for uid, u in pairs(State.units) do
            if u.owner == "player2" and u.position and not m then
                m = AV.code(uid)
            end
        end
        assert.is_string(m, "Blue has a unit")
        local secret = secrets(AV, "player2", "player1")
        assert.is_true(secret[planted], "the planted spell is secret")
        local n_secret = 0
        for _ in pairs(secret) do
            n_secret = n_secret + 1
        end
        assert.is_true(n_secret >= 5, "precondition: hand and deck cards are secret")
        local reqs = every_query(e, m, State.units[act.unit_id].card_name)
        -- pass 1: Red's hand and deck raise on any read of a card (their sizes stay readable)
        local hand, deck = red.hand, red.deck
        local reads = {}
        red.hand = hidden({ table.unpack(hand) }, "hand")
        red.deck = hidden({ table.unpack(deck) }, "deck")
        for _, req in ipairs(reqs) do
            local ok, err = pcall(AV.query, req)
            if not ok and tostring(err):find("the opponent's", 1, true) then
                reads[#reads + 1] = req.op .. " " .. tostring(req.unit or req.target or "") .. ": " .. tostring(err)
            end
        end
        red.hand, red.deck = hand, deck
        -- pass 2: the replies' text, against the real piles
        local leaks = {}
        for _, req in ipairs(reqs) do
            local ok, res = pcall(AV.query, req)
            local text = ok and AV.json(res) or tostring(res)
            for c in pairs(secret) do
                if text:find(c, 1, true) then
                    leaks[#leaks + 1] = req.op .. " " .. tostring(req.unit or req.target or "") .. " names " .. c
                end
            end
        end
        -- catches: 'combos E1' (and 'combos' during Red's activation) listing Red's hand spells on its unit
        assert.are.same({}, reads)
        assert.are.same({}, leaks)
        -- the enemy unit's combos still say its public facts
        local ce = AV.query({ op = "combos", unit = e })
        assert.truthy(tostring(ce.text):find("hidden", 1, true), tostring(ce.text))
        -- the console's deck guide (DECKS.md) is read for the seat's own deck only: the enemy's section names cards
        -- its deck may hold
        local ecard = State.units[act.unit_id].card_name
        AV._decks = nil
        AV.read_decks = function()
            return "## Red\nSeeker: **"
                .. tostring(red.seeker_card)
                .. "**\nCombos\n- "
                .. ecard
                .. " + a guide combo\n"
        end
        assert.are.equal(1, #AV.deck_combos(ecard, "player1"), "precondition: the guide names the enemy's card")
        local cg = AV.query({ op = "combos", unit = e })
        -- catches: the enemy unit's combos reading the enemy's deck guide
        assert.is_nil(tostring(cg.text):find("a guide combo", 1, true), tostring(cg.text))
        AV.read_decks, AV._decks = nil, nil
        -- and the seat's own unit still lists the seat's own castable hand spells (not a blanket cut)
        local mine_spell = nil
        local blue = State.players.player2
        for _, n in ipairs(names) do
            local okt, ts = pcall(Phases._get_valid_spell_targets, "player2", Spells.DEFINITIONS[n])
            for _, t in ipairs(okt and type(ts) == "table" and ts or {}) do
                local id = type(t) == "table" and (t.unit_id or t.id) or t
                if not mine_spell and State.units[id] and State.units[id].owner == "player2" then
                    mine_spell = { n, AV.code(id) }
                end
            end
        end
        if mine_spell then
            table.insert(blue.hand, mine_spell[1])
            local cm = AV.query({ op = "combos", unit = mine_spell[2] })
            assert.truthy(tostring(cm.text):find("spell on it: " .. mine_spell[1], 1, true), tostring(cm.text))
            table.remove(blue.hand)
        end
        table.remove(red.hand)
    end)

    -- -------------------------------------------------------------------
    -- F: the row mapping
    -- -------------------------------------------------------------------

    local function blue_fixture()
        State.init()
        State.current_phase = "action"
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
        local u = State.units.T
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        State.initiative = "player2"
        Engagement.update()
        local r = Actions.begin_activation("T")
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
        Phases._prompt_action()
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
        return d, u
    end

    it("F1. a form row: its code is refused, a value of its action is delivered beside a row with a capture", function()
        local d = blue_fixture()
        local AV = fresh_av()
        -- the bot's list: end, and a cast whose `before` captures a card (it makes the menu code-only, S-B fix C)
        AV.bot_answers = function()
            return {
                { value = "end", label = "end activation" },
                {
                    value = { action = "spell", card_name = BARTER },
                    label = "cast " .. BARTER,
                    before = function() end,
                },
            }
        end
        local sent = {}
        AV.install("player2")
        assert.is_true(Bot.set_remote("player2", true))
        Bot.stop()
        State.set_bot_driving(true)
        Bot.set_remote_sink(function(p)
            table.insert(sent, p)
        end)
        Bot._cooldown = 0
        Bot.tick()
        local p = sent[#sent]
        assert.is_table(p)
        local form, toward = nil, nil
        for k, o in ipairs(p.options) do
            local row = Bot._remote.cur.options[k]
            if row.form then
                form = k
            elseif o.kind == "move" and o.x then
                toward = o
            end
        end
        assert.is_number(form, "the menu lists the move form (the bot listed no move)")
        assert.are.same({ action = "move" }, Bot._remote.cur.options[form].form)
        assert.is_table(toward, "and a move toward the nearest enemy")
        -- catches: a form delivered by code (bot.lua RM.answer_raw's form refusal)
        local ok, why = Bot.remote_answer(p.id, p.gen, { code = tostring(form) })
        assert.is_false(ok)
        assert.truthy(tostring(why):find("form", 1, true))
        assert.are.equal(d, State.pending_decision)
        -- catches: a form's value refused as code-only (RM.form_fits)
        local before = State.units.T.position
        local bx, bz = before[1], before[3]
        local x, z = toward.x * 0.5 + bx * 0.5, toward.z * 0.5 + bz * 0.5
        p = sent[#sent]
        ok, why = Bot.remote_answer(p.id, p.gen, { value = { action = "move", destination = { x, z } } })
        assert.is_true(ok, tostring(why))
        local now = State.units.T.position
        assert.is_true(math.abs(now[1] - x) < 0.01 and math.abs(now[3] - z) < 0.01, "T moved to the agent's point")
        -- a value of another action stays code-only there
        local d2 = State.pending_decision
        if d2 and d2.type == "action_choose_action" then
            Bot._cooldown = 0
            Bot.tick()
            local p2 = sent[#sent]
            local ok2, why2 = Bot.remote_answer(p2.id, p2.gen, { value = { action = "attack", target_id = "R" } })
            assert.is_false(ok2)
            assert.truthy(tostring(why2):find("option code", 1, true))
        end
    end)

    it(
        "F2. each console delivery maps onto the engine's row: i, send (value or a piece carried), call, then_target",
        function()
            local AV = fresh_av()
            AV.C.me = "player2"
            local spy = {}
            local real = {
                deliver_bid = Bot._deliver_bid,
                resolve = Bot._resolve,
                find = Bot.find_card_object,
                claim = Bridge.claim_standee_for_card,
                capture = Bridge.capture_spell_drop,
                ret = Bridge.return_standee_to_origin,
                gofg = rawget(_G, "getObjectFromGUID"),
            }
            Bot._deliver_bid = function(dd, card)
                spy[#spy + 1] = { "bid", dd, card }
            end
            Bot._resolve = function(v)
                spy[#spy + 1] = { "resolve", v }
            end
            Bot.find_card_object = function(pk, name)
                return {
                    pk = pk,
                    name = name,
                    getGUID = function()
                        return "card_" .. name
                    end,
                }
            end
            Bridge.claim_standee_for_card = function(name, pk, pos, cb)
                spy[#spy + 1] = { "claim", name, pk, pos }
                cb(true, "g1")
            end
            Bridge.capture_spell_drop = function(guid, pk, name)
                spy[#spy + 1] = { "capture", guid, pk, name }
            end
            Bridge.return_standee_to_origin = function(guid)
                spy[#spy + 1] = { "return", guid }
            end
            rawset(_G, "getObjectFromGUID", function(g)
                return { guid = g }
            end)
            local ok, err = pcall(function()
                local bot_row = {
                    value = { x = 1 },
                    label = "bot",
                    deliver = function() end,
                    before = function() end,
                    count_tag = "t",
                    accepted = function() end,
                }
                local function rows_for(ty, opts, list)
                    local d = { type = ty, player_key = "player2", context = {} }
                    State.pending_decision = d
                    State.deploy_state = { staged = { player2 = { { card_name = RAIDER } } } }
                    AV.options = function()
                        AV.cur.list = list or {}
                        return opts
                    end
                    return AV.rows({ kind = "decision", pk = "player2", decision = d }), d
                end
                -- i: the bot's own answer, its deliveries kept, its public fields the console's
                local r = rows_for(
                    "action_choose_action",
                    { { i = 1, label = "L", kind = "k", target = "E1", code = "1" } },
                    {
                        bot_row,
                    }
                )
                assert.are.equal(bot_row.deliver, r[1].deliver)
                assert.are.equal(bot_row.before, r[1].before)
                assert.are.same({ x = 1 }, r[1].value)
                -- fix round 11b (A8): the bot's measurement fields stay off a remote row (Bot._act would credit the
                -- agent's answer to the bot's counters)
                assert.is_nil(r[1].count_tag)
                assert.is_nil(r[1].accepted)
                assert.are.equal("L", r[1].label)
                assert.are.equal("E1", r[1].target)
                assert.is_nil(r[1].tried)
                assert.is_nil(r[1].code)
                -- send: a plain value
                r = rows_for("swift_reaction", { { send = "decline", label = "decline", kind = "decline" } })
                assert.are.equal("decline", r[1].value)
                assert.is_nil(r[1].deliver)
                -- send at a bid: the card carried (Bot._deliver_bid); a pass stays a value
                local d
                r, d = rows_for("initiative_bid_challenger", {
                    { send = BARTER, label = "bid", kind = "bid" },
                    { send = "pass", label = "pass", kind = "pass" },
                })
                assert.is_function(r[1].deliver, "catches: a bid by value leaves the card in the hand")
                r[1].deliver(d)
                assert.are.same({ "bid", d, BARTER }, spy[#spy])
                assert.is_nil(r[2].deliver)
                -- send at a deploy point: the staged unit's standee claimed and carried, then resolved with it
                r, d = rows_for("deploy_place", {
                    { send = { staged_idx = 1, position = { 1, 1.1, 2 } }, label = "place", kind = "point" },
                })
                assert.is_function(r[1].deliver, "catches: a placement by value leaves the standee in the tray")
                spy = {}
                r[1].deliver(d)
                assert.are.same({ "claim", RAIDER, "player2", { 1, 1.1, 2 } }, spy[1])
                assert.are.equal("resolve", spy[2][1])
                assert.are.same({ guid = "g1" }, spy[2][2].standee_obj)
                assert.are.same({ 1, 1.1, 2 }, spy[2][2].position)
                assert.are.same({ "return", "g1" }, spy[3], "a standee bound to nothing goes back")
                -- send at staging: the unit's real card
                r, d = rows_for("deploy_select", { { send = { card_name = RAIDER }, label = "stage", kind = "stage" } })
                spy = {}
                r[1].deliver(d)
                assert.are.equal("resolve", spy[1][1])
                assert.are.equal(RAIDER, spy[1][2].card_name)
                assert.is_table(spy[1][2].card_obj, "catches: staging by value leaves the card in the hand")
                -- send at the menu: a cast captures its card first
                r, d = rows_for("action_choose_action", {
                    { send = { action = "spell", card_name = BARTER }, label = "cast", kind = "spell" },
                })
                assert.is_function(r[1].before)
                spy = {}
                r[1].before()
                assert.are.same({ "capture", "card_" .. BARTER, "player2", BARTER }, spy[1])
                -- call: the equip
                local called = 0
                r = rows_for("deploy_equip_select", {
                    {
                        call = function()
                            called = called + 1
                        end,
                        label = "equip",
                        kind = "equip",
                    },
                })
                r[1].deliver(d)
                assert.are.equal(1, called)
                -- a form: no delivery
                r = rows_for("action_choose_action", {
                    { value = { action = "shift", destination = "[x, z]" }, label = "shift X,Z", kind = "shift" },
                })
                assert.are.same({ action = "shift" }, r[1].form)
                assert.is_nil(r[1].value)
                assert.is_nil(r[1].deliver)
                -- then_target: the skill, then its target prompt answered with the named target
                r, d = rows_for(
                    "action_choose_action",
                    { { i = 1, then_target = "T9", label = "skill Heal on M2", kind = "skill" } },
                    { { value = { action = "skill", skill_name = "Heal" }, label = "skill Heal T9" } }
                )
                local followed = {}
                local real_tt = AV.then_target
                AV.then_target = function(pk, tid)
                    followed[#followed + 1] = { pk, tid }
                end
                spy = {}
                r[1].deliver(d)
                AV.then_target = real_tt
                assert.are.same({ "resolve", { action = "skill", skill_name = "Heal" } }, spy[1])
                assert.are.same({ { "player2", "T9" } }, followed)
            end)
            Bot._deliver_bid, Bot._resolve, Bot.find_card_object = real.deliver_bid, real.resolve, real.find
            Bridge.claim_standee_for_card, Bridge.capture_spell_drop = real.claim, real.capture
            Bridge.return_standee_to_origin = real.ret
            rawset(_G, "getObjectFromGUID", real.gofg)
            State.deploy_state = nil
            assert(ok, err)
        end
    )

    it("F3. the skill's named target: one target, a repeat-allowed multi-target, a target not listed", function()
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 3, 1, 0 }, RAIDER)
        local AV = fresh_av()
        local function raise(ctx)
            local got = {}
            State.set_pending_decision({
                type = "action_select_skill_target",
                player_key = "player2",
                context = ctx,
                callback = function(v)
                    got[#got + 1] = v
                end,
            })
            return got
        end
        local got = raise({ valid_targets = { "R" } })
        AV.then_target("player2", "R")
        assert.are.same({ { target_id = "R" } }, got)
        got = raise({ valid_targets = { { unit_id = "R" } }, max_targets = 3 })
        AV.then_target("player2", "R")
        assert.are.same({ { targets = { "R", "R", "R" } } }, got)
        got = raise({ valid_targets = { "T" } })
        AV.then_target("player2", "R")
        assert.are.same({}, got, "a target the engine does not list is never sent")
        State.pending_decision = nil
        got = raise({ valid_targets = { "R" } })
        AV.then_target("player1", "R")
        assert.are.same({}, got, "another seat's prompt is never answered")
        State.pending_decision = nil
    end)

    it(
        "F4. an agent's value: its codes read back to unit ids, a point of two numbers, a shape no answer has refused",
        function()
            State.init()
            card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
            card_unit("R", "player1", { 3, 1, 0 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player2"
            assert.are.equal("M1", AV.code("T"))
            assert.are.equal("E1", AV.code("R"))
            assert.are.same(
                { action = "attack", target_id = "R" },
                AV.decode_value({ action = "attack", target_id = "E1" })
            )
            assert.are.same(
                { action = "move", destination = { 1, 1.1, 2 } },
                AV.decode_value({ action = "move", destination = { 1, 2 } })
            )
            assert.are.same({ targets = { "R", "T" } }, AV.decode_value({ targets = { "E1", "M1" } }))
            assert.are.equal("decline", AV.decode_value("decline"))
            assert.is_nil(AV.decode_value({ target_id = "E9" }), "a code that names no unit")
            assert.is_nil(AV.decode_value({ card_name = "x;os.exit()" }), "a name with characters a card never has")
            assert.is_nil(AV.decode_value(function() end))
            -- the engine checks it again (bot.lua Bot.remote_check_value): the decoded value passes there
            assert.is_table(Bot.remote_check_value(AV.decode_value({ action = "attack", target_id = "E1" })))
        end
    )

    -- -------------------------------------------------------------------
    -- J: the journal
    -- -------------------------------------------------------------------

    local function journal_fixture()
        State.init()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER)
        local AV = fresh_av()
        AV.install("player2")
        return AV
    end

    it("J1. the opponent's answers through the human door are journaled; the seat's own are not news to it", function()
        local AV = journal_fixture()
        local function ask(pk, ty, answer)
            State.set_pending_decision({ type = ty, player_key = pk, context = {}, callback = function() end })
            UI_Decision.resolve(answer)
        end
        -- (fix round 11b: a swift window's pass is no longer journaled, J8; a retaliation offer stands in for it)
        ask("player1", "retaliation_offer", { retaliate = false })
        ask("player1", "retaliation_offer", { retaliate = true })
        ask("player1", "knockback_decision", { distance = 2 })
        ask("player2", "retaliation_offer", { retaliate = true })
        local blue = AV.journal_events("player2")
        assert.are.same({
            "player1 retaliation offer: no retaliate",
            "player1 retaliation offer: retaliate",
            "player1 knockback decision: distance 2",
        }, blue)
        assert.are.same({}, AV.journal_events("player2"), "read once")
        -- catches: the seat's own answer read back to it
        local red = AV.journal_events("player1")
        assert.are.equal("player2 retaliation offer: retaliate", red[#red])
    end)

    it("J2. a hidden choice is never named: bids, the mulligan, a card from a hand outside a public play", function()
        local AV = journal_fixture()
        local function ask(pk, ty, answer)
            State.set_pending_decision({ type = ty, player_key = pk, context = {}, callback = function() end })
            UI_Decision.resolve(answer)
        end
        -- amended S181 fix round T-E: the bid card is in the bidder's hand (the engine refuses any other bid,
        -- bidding.lua _bid_answer_refusal), so the journal reads it as a face-down bid
        State.players.player1.hand = { BARTER }
        ask("player1", "setup_bid", BARTER)
        ask("player1", "initiative_bid_holder", BARTER)
        ask("player1", "mulligan", "mulligan")
        ask("player1", "swift_reaction", { card_name = WARD })
        -- a public play: the cast is announced (its own event line too)
        ask("player1", "action_choose_action", { action = "skill", skill_name = "Onslaught" })
        local text = table.concat(AV.journal_events("player2"), "\n")
        -- catches: a hidden choice's card named (answer_words' public-card test)
        assert.is_nil(text:find(BARTER, 1, true))
        assert.is_nil(text:find(WARD, 1, true))
        -- amended S181 fix round T-E: the setup bid reads "a face-down bid", as the console's line (never the card)
        assert.truthy(text:find("player1 setup bid: a face-down bid", 1, true))
        assert.truthy(text:find("player1 mulligan: (hidden)", 1, true))
        assert.truthy(text:find("Onslaught", 1, true))
        -- amended round 12c (review9b N5): delegated ruling 21 (scripts/cache/bridge_games/RULINGS_LOG.md) makes a PAID
        -- Andravon's Protection public to both seats, the discarded card and the damage prevented; it was "(hidden)"
        State.set_pending_decision({
            type = "andravons_protection",
            player_key = "player1",
            context = { damage = 4, prevent = 3 },
            callback = function() end,
        })
        UI_Decision.resolve({ card_name = BARTER })
        local paid = table.concat(AV.journal_events("player2"), "\n")
        assert.truthy(
            paid:find("player1 andravons protection: discards " .. BARTER .. ": prevents 3 of 4", 1, true),
            paid
        )
    end)

    it("J3. moves name the destination, the distance and the nearest enemy; shift, charge, push by name", function()
        local AV = journal_fixture()
        AV.code("T")
        local function move(extra, to)
            local o = State.units.R.position
            State.units.R.position = to
            local p = { unit_id = "R", origin = o, destination = to }
            for k, v in pairs(extra) do
                p[k] = v
            end
            Events.fire("on_move_resolved", p)
        end
        move({}, { 4, 1, 0 })
        move({ shift = true }, { 4, 1, 2 })
        move({ charge = true }, { 2, 1, 0 })
        move({ forced = true, force_type = "push" }, { 3, 1, 0 })
        local ev = AV.journal_events("player2")
        assert.are.equal(4, #ev)
        local head = string.format('E1 (%s) moved %.1f" to (', RAIDER, Movement.to_inches(2))
        assert.are.equal(head, ev[1]:sub(1, #head), ev[1])
        assert.truthy(ev[1]:find('^[^,]*%(4[.0]*,0[.0]*%), [%d.]+" from M1$', #head - 1), ev[1])
        assert.truthy(ev[2]:find("shifted", 1, true))
        assert.truthy(ev[3]:find("charged", 1, true))
        assert.truthy(ev[4]:find("was pushed", 1, true))
        -- Blue's own move is not news to Blue
        Events.fire("on_move_resolved", { unit_id = "T", origin = { 0, 1, 0 }, destination = { 0, 1, 1 } })
        assert.are.same({}, AV.journal_events("player2"))
    end)

    it(
        "J4. an attack, its damage, damage from a source, and a defeat: codes on both sides, hp before and after",
        function()
            local AV = journal_fixture()
            AV.code("T")
            Events.fire("on_attack_result", {
                attacker_id = "R",
                target_id = "T",
                attack_type = "melee",
                result = { die_value = 14, acc = 3, total = 17, def = 12, result_type = "hit", damage = 3 },
            })
            Combat.apply_damage("T", 3, { source = "attack", source_unit_id = "R" })
            Combat.apply_damage("T", 2, { source = "terrain" })
            Combat.apply_damage("T", 1, { source = "spell", source_unit_id = "R" })
            local ev = AV.journal_events("player2")
            assert.are.equal(
                "E1 (" .. RAIDER .. ") attacks M1 (" .. RAIDER .. ") (melee): d20=14 acc 3 = 17 vs def 12, hit",
                ev[1]
            )
            assert.are.equal("M1 (" .. RAIDER .. ") 12 -> 9 hp", ev[2])
            assert.are.equal("M1 (" .. RAIDER .. ") 9 -> 7 hp (Hazardous terrain)", ev[3])
            assert.are.equal("M1 (" .. RAIDER .. ") 7 -> 6 hp (a spell) from E1 (" .. RAIDER .. ")", ev[4])
            -- the defeat (a lethal hit, then the engine's defeat): the unit is gone, its code stays
            Combat.apply_damage("T", 6, { source = "attack", source_unit_id = "R" })
            Combat.process_defeat("T", "R")
            ev = AV.journal_events("player2")
            local line = ev[#ev]
            assert.truthy(line:find("^M1 %(" .. RAIDER:gsub("%-", "%%-") .. "%) is defeated by E1"), line)
            assert.truthy(line:find("player1 %+%d+ mastery"), line)
            assert.is_nil(line:find("Everlasting Heart", 1, true), "no hand note on an ordinary defeat: " .. line)
        end
    )

    it("J4b. S220: an Everlasting Heart carrier's defeat says its card returns to its owner's hand", function()
        local AV = journal_fixture()
        AV.code("T")
        assert.is_true(EffectRegistry.equip_attachment("T", "Everlasting Heart", "heart_card", { reason = "play" }))
        Combat.apply_damage("T", 50, { source = "attack", source_unit_id = "R" })
        Combat.process_defeat("T", "R")
        local ev = AV.journal_events("player2")
        local line = ev[#ev]
        -- the note sits right after "is defeated": a journal line is cut at 120 characters
        local head = "M1 (" .. RAIDER .. ") is defeated (Everlasting Heart: card to hand) by E1 (" .. RAIDER .. ")"
        assert.are.equal(head, line:sub(1, #head), line)
        assert.truthy(line:find("player1 %+%d+ mastery"), line)
    end)

    it("J5. an activation's lines indent under its header; a swift cast is named; 120 characters at most", function()
        local AV = journal_fixture()
        AV.code("T")
        State.current_activation = { unit_id = "R", ap = 2 }
        Events.fire("on_activation_start", { unit_id = "R" })
        Events.fire("on_move_resolved", { unit_id = "R", origin = { 6, 1, 0 }, destination = { 5, 1, 0 } })
        Events.fire(
            "on_spell_played",
            { player_key = "player1", card_name = WARD, card_type = "swift", targets = { "T" } }
        )
        AV.journal_note("player1", "result", string.rep("x", 300))
        local ev = AV.journal_events("player2")
        assert.are.equal("E1 (" .. RAIDER .. ") activates:", ev[1])
        assert.truthy(ev[2]:find("^  E1 %(" .. RAIDER:gsub("%-", "%%-") .. "%) moved"), ev[2])
        assert.are.equal("  player1 casts " .. WARD .. " (swift) on M1 (" .. RAIDER .. ")", ev[3])
        assert.are.equal(AV.LINE_MAX, #ev[4])
        -- Blue's own activation: no header for Blue, its results still read
        State.current_activation = { unit_id = "T", ap = 2 }
        Events.fire("on_activation_start", { unit_id = "T" })
        Combat.apply_damage("R", 1, { source = "attack" })
        ev = AV.journal_events("player2")
        assert.are.equal(1, #ev)
        assert.truthy(ev[1]:find("^E1"), ev[1])
        State.current_activation = nil
    end)

    it("J7. round 11 (review8 B7, B10): an armed prevention's amount, a spell's damage by its name", function()
        local AV = journal_fixture()
        AV.code("T")
        Spells.arm_activation_effect("resonant_guard", { target_id = "T", spell_count = 2 })
        Combat.apply_damage("T", 3, { source = "attack", source_unit_id = "R" })
        local ev = AV.journal_events("player2")
        local hit = nil
        for _, s in ipairs(ev) do
            hit = hit or (s:find("Resonant Guard prevented 2 of 3 damage to M1", 1, true) and s)
        end
        assert.truthy(hit, table.concat(ev, "\n"))
        assert.are.equal(11, State.units.T.health, "the engine prevented the same 2")
        -- a spell resolving now names itself in the damage line
        ResolutionStack.push({ type = "spell", source_id = "Death's Call", context = { player_key = "player1" } })
        Combat.apply_damage("T", 1, { source = "spell", source_unit_id = "R" })
        ResolutionStack.pop()
        ev = AV.journal_events("player2")
        assert.truthy(ev[#ev]:find("(a spell (Death's Call)) from E1", 1, true), ev[#ev])
    end)

    it("J6. the observers come back after the engine replaces its handler table (a new game, a reload)", function()
        local AV = journal_fixture()
        local saved, saved_src = Events._handlers, Events._handlers_by_source
        Events._handlers = {}
        Events._handlers_by_source = {}
        Events.fire("on_unit_staged", { card_name = RAIDER, owner = "player1", echo_paid = 2 })
        assert.are.same({}, AV.journal_events("player2"), "nothing is observed before the next ensure")
        AV.journal_ensure()
        Events.fire("on_unit_staged", { card_name = RAIDER, owner = "player1", echo_paid = 2 })
        assert.are.same({ "player1 stages " .. RAIDER }, AV.journal_events("player2"))
        -- idempotent: a second ensure registers nothing twice
        AV.journal_ensure()
        Events.fire("on_unit_staged", { card_name = RAIDER, owner = "player1", echo_paid = 2 })
        assert.are.equal(1, #AV.journal_events("player2"))
        Events._handlers, Events._handlers_by_source = saved, saved_src
    end)

    it("J8. a prompt raised only when a hand or deck holds a card makes no line; a public reveal names it", function()
        local AV = journal_fixture()
        local function ask(pk, ty, answer)
            State.set_pending_decision({ type = ty, player_key = pk, context = {}, callback = function() end })
            UI_Decision.resolve(answer)
        end
        -- the engine raises each of these only when the seat holds something (a castable swift, a deck match, the
        -- deck's top card it alone looks at): the prompt's existence, a pass included, is the secret
        local gated = {
            { "proactive_swift_window", "pass" },
            { "proactive_swift_window", { card_name = WARD } },
            { "swift_reaction", "decline" },
            { "swift_reaction", { card_name = WARD } },
            { "convoke_fallen", "decline" },
            { "call_the_fallen", "decline" },
            { "deaths_whisper", { order = { "1", "2" } } },
            -- round 17 (review14a J13(2)): Warding Insight left this list: its trigger is a played spell and the
            -- move to the top or bottom is seen at the table (its placement is told below, never the card)
            { "action_use_spelleater", { card_name = BARTER } },
            { "soul_tethering", "decline" },
        }
        for _, g in ipairs(gated) do
            ask("player1", g[1], g[2])
        end
        -- catches: "player1 proactive swift window: pass" (the window opens only for a castable swift)
        assert.are.same({}, AV.journal_events("player2"))
        ask("player1", "warding_insight", { place = "bottom" })
        assert.are.same(
            { "player1 warding insight: puts the card it looked at on the bottom of its deck" },
            AV.journal_events("player2")
        )
        -- a card the text makes public to both players is named: Echo of Sarstan's search ("reveal it"), Call the
        -- Fallen's ("reveal it"), Demand Confession's reveals and its discard
        ask("player1", "echo_of_sarstan", { card_name = BARTER })
        ask("player1", "call_the_fallen", { card_name = RAIDER })
        ask("player1", "demand_confession_reveal", { card_name = BARTER })
        ask("player1", "demand_confession_answer", { card_name = WARD })
        ask("player1", "demand_confession_discard", { card_name = BARTER })
        local ev = AV.journal_events("player2")
        assert.are.same({
            "player1 echo of sarstan: card_name " .. BARTER,
            "player1 call the fallen: card_name " .. RAIDER,
            "player1 demand confession reveal: card_name " .. BARTER,
            "player1 demand confession answer: card_name " .. WARD,
            "player1 demand confession discard: card_name " .. BARTER,
        }, ev)
    end)

    it("J9. a forced move of the seat's own unit (push, pull, swap) is shown to it", function()
        local AV = journal_fixture()
        AV.code("T")
        for _, f in ipairs({ "push", "pull", "swap" }) do
            Events.fire("on_move_resolved", {
                unit_id = "T",
                origin = { 0, 1, 0 },
                destination = { 0, 1, 1 },
                forced = true,
                force_type = f,
            })
        end
        local ev = AV.journal_events("player2")
        -- catches: the seat's own unit's forced move dropped as the seat's own action
        assert.are.equal(3, #ev, table.concat(ev, "\n"))
        assert.truthy(ev[1]:find("^M1 %(.-%) was pushed"), ev[1])
        assert.truthy(ev[2]:find("^M1 %(.-%) was pulled"), ev[2])
        assert.truthy(ev[3]:find("^M1 %(.-%) was swapped"), ev[3])
        -- its own plain move is still not news to it
        Events.fire("on_move_resolved", { unit_id = "T", origin = { 0, 1, 1 }, destination = { 0, 1, 2 } })
        assert.are.same({}, AV.journal_events("player2"))
    end)

    it("J10. the decision observer wraps UI_Decision.resolve once: ensure twice, a module reload", function()
        local AV = journal_fixture()
        local w1 = UI_Decision.resolve
        assert.are_not.equal(saved_resolve, w1, "wrapped")
        AV.journal_ensure()
        assert.are.equal(w1, UI_Decision.resolve, "a second ensure wraps nothing")
        -- a module reload (a new AgentView, ui.lua not reloaded): the door is not wrapped again
        local AV2 = fresh_av()
        AV2.install("player2")
        AV2.journal_ensure()
        -- catches: a wrapper per loaded module (each answer observed once per load)
        assert.are.equal(w1, UI_Decision.resolve, "a reload stacks no wrapper")
        local calls = 0
        State.set_pending_decision({
            type = "retaliation_offer",
            player_key = "player1",
            context = {},
            callback = function()
                calls = calls + 1
            end,
        })
        UI_Decision.resolve({ retaliate = true })
        assert.are.equal(1, calls, "the engine resolves once")
        assert.are.same({ "player1 retaliation offer: retaliate" }, AV2.journal_events("player2"))
        assert.are.same({}, AV.journal_events("player2"), "the old module observes nothing")
        -- ui.lua reloaded (a new resolve): wrapped again, once
        local fresh_real = function() end
        UI_Decision.resolve = fresh_real
        AV2.journal_ensure()
        local w2 = UI_Decision.resolve
        assert.are_not.equal(fresh_real, w2)
        AV2.journal_ensure()
        assert.are.equal(w2, UI_Decision.resolve)
    end)

    it(
        "J11. install resets the per-game memories on a new game, and keeps them on a re-arm in the same game",
        function()
            local AV = journal_fixture()
            AV.played.player1[BARTER] = 1
            AV.bids.player1[1] = { round = 1, card = BARTER, cost = 1 }
            AV.husk_claims.husk_1 = { seat = "player1", uid = "R" }
            AV.journal_note("player1", "result", "a line")
            AV.install("player2")
            assert.are.equal(1, AV.played.player1[BARTER], "a re-arm in the same game keeps them")
            assert.are.equal(1, #AV.J.lines)
            State.init()
            AV.install("player2")
            -- catches: the last game's casts, bids, claims and lines read into the new game
            assert.are.same({ player1 = {}, player2 = {} }, AV.played)
            assert.are.same({ player1 = {}, player2 = {} }, AV.bids)
            assert.are.same({}, AV.husk_claims)
            assert.are.same({}, AV.J.lines)
        end
    )

    it("R2. the console: a real move onto a table a probe used is never read back as a probe left behind", function()
        State.init()
        State.current_phase = "action"
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 9, 1, 0 }, RAIDER)
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", { me = "player2", log = {} })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        AB.seat_hooks = true -- the engine's own functions stay as they are in this spec
        local u = State.units.T
        local p = { 2, 1, 0 }
        -- a request whose helper probed T at p and restored it, outside the module's entry points (the console's
        -- decision / answer ops build the options through AB.options): the option it lists sends p
        local real_query = AB.query
        AB.query = function()
            local old = u.position
            AB.probe_put(u, p)
            u.position = old
            return { ok = true }
        end
        AB.call('{"op":"card","name":"x"}')
        AB.query = real_query
        -- the answer's move: the engine keeps the destination table it is given (actions.lua: unit.position =
        -- destination)
        u.position = p
        AB.call('{"op":"card","name":"' .. RAIDER .. '"}')
        -- catches: the next request putting T back where it stood before its real move
        assert.are.equal(p, u.position)
    end)

    it("R1. a probe aborted between its write and its restore is undone at the next entry point", function()
        State.init()
        State.current_phase = "action"
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 4, 1, 0 }, RAIDER)
        Engagement.update()
        local AV = fresh_av()
        AV.install("player2")
        local home = { table.unpack(State.units.T.position) }
        local eng0 = Engagement.is_engaged("T")
        -- MoonSharp: a CLR exception unwinds past pcall. Here: a coroutine yields from inside the probe's protected
        -- call and is never resumed (nothing after the yield runs, the restore included)
        local real_vm = Combat.validate_melee_attack
        local seen = nil
        Combat.validate_melee_attack = function(uid, ...)
            if uid == "T" and not seen then
                seen = { table.unpack(State.units.T.position) }
                coroutine.yield()
            end
            return real_vm(uid, ...)
        end
        local co = coroutine.create(function()
            AV.query({ op = "reach_point", unit = AV.code("T"), target = AV.code("R") })
        end)
        local okc, errc = coroutine.resume(co)
        Combat.validate_melee_attack = real_vm
        assert(okc, tostring(errc))
        assert.are.equal("suspended", coroutine.status(co), "the probe was cut")
        assert.is_table(seen, "precondition: the probe ran")
        local moved = math.abs(State.units.T.position[1] - home[1]) + math.abs(State.units.T.position[3] - home[3])
        assert.is_true(moved > 0.01, "precondition: T stands at a trial point")
        -- the next entry point puts it back and recomputes engagement
        AV.query({ op = "card", name = RAIDER })
        -- catches: the trial point kept (the next view, and the engine, read T where it never moved)
        assert.are.same(home, { table.unpack(State.units.T.position) })
        assert.are.equal(eng0, Engagement.is_engaged("T"))
        assert.are.same({}, AV._probes_left())
    end)

    -- -------------------------------------------------------------------
    -- H: a whole game with this module as the remote seat's provider
    -- -------------------------------------------------------------------

    it("H1. a headless game, Blue remote on these rows: answered throughout, no hidden card in any body", function()
        local AV = fresh_av()
        local real_sro, real_sink = Bot.set_remote_options, Bot.set_remote_sink
        local bodies, leaks, faults, checked, lines = 0, {}, 0, 0, {}
        -- the harness installs the bot's list as its provider (its spies count Bot.answers outside it): the module
        -- reads that list and becomes the provider in its place; the harness's sink sees every packet after the
        -- body is built and scanned
        Bot.set_remote_options = function(fn)
            if type(fn) == "function" and fn ~= AV.rows then
                AV.bot_answers = fn
                AV.install("player2")
                return
            end
            return real_sro(fn)
        end
        Bot.set_remote_sink = function(fn)
            if type(fn) ~= "function" then
                return real_sink(fn)
            end
            return real_sink(function(p)
                bodies = bodies + 1
                if p.type == "action_choose_action" or bodies % 7 == 0 then
                    checked = checked + 1
                    local secret = secrets(AV, "player2", "player1")
                    local ok, body = pcall(AV.payload, p)
                    if not (ok and type(body) == "table") then
                        faults = faults + 1
                    else
                        for _, s in ipairs(body.events or {}) do
                            lines[#lines + 1] = s
                        end
                        local text = AV.json(body)
                        -- fix round 11b (A3): the queries the agent may send at this decision, too (aimed at the
                        -- enemy's active unit, or at none during the enemy's activation)
                        local act = State.current_activation
                        local au = act and State.units[act.unit_id]
                        local e = au and au.owner == "player1" and AV.code(act.unit_id) or nil
                        for _, req in ipairs({
                            { op = "combos" },
                            { op = "threats" },
                            { op = "husks" },
                            e and { op = "combos", unit = e } or { op = "view" },
                            e and { op = "reach", unit = e } or { op = "view", full = true },
                        }) do
                            local okq, q = pcall(AV.query, req)
                            text = text .. "\n" .. (okq and AV.json(q) or tostring(q))
                        end
                        for c in pairs(secret) do
                            if text:find(c, 1, true) then
                                leaks[#leaks + 1] = c .. " at " .. tostring(p.type)
                            end
                        end
                    end
                end
                return fn(p)
            end)
        end
        local ok, r = pcall(Game.play_one, {
            seed = 3,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            remote = { player2 = "bot_first" },
            max_rounds = 2,
            deadline_s = 600,
        })
        Bot.set_remote_options, Bot.set_remote_sink = real_sro, real_sink
        assert(ok, r)
        local rm = r.remote
        assert.are.equal(0, r.tick_errors)
        assert.are.equal(0, rm.violations, table.concat(rm.violation_log or {}, ", "))
        assert.is_true(rm.packets >= 30, tostring(rm.packets) .. " packets")
        assert.are.equal(0, rm.finals, "no decision reached the refusal cap")
        assert.are.equal(0, rm.no_answer, "every packet had an answer among its rows")
        assert.is_true((rm.by_type.action_choose_action or 0) > 0)
        assert.is_true(checked >= 10)
        assert.are.equal(0, faults, "a body could not be built")
        assert.are.same({}, leaks)
        -- the journal saw the opponent: its activations and moves, in Blue's codes (read from the bodies: each body
        -- carries the lines since the one before)
        for _, s in ipairs(AV.journal_events("player2")) do
            lines[#lines + 1] = s
        end
        local all = table.concat(lines, "\n")
        assert.truthy(all:find("activates:", 1, true), "an enemy activation header")
        assert.truthy(all:find("moved", 1, true), "an enemy move")
    end)
end)
