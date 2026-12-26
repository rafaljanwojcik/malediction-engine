-- S164 (agent bridge round 15, the Lua side: reviews 12a-12d in scripts/cache/bridge_games/): the seat's view facts
-- (lua/agent_view.lua). docs/dev/agent_bridge.md "Round 15 -- the Lua side".
--
--   B1 / D1   the allow-list of what the other seat reads of an answer; every engine decision type and spell choice
--             slot classified; Rewrite Destiny by its public shape; a hidden-window cast makes no line
--   C6        Molech's Augury: rows, the reveal public, the kept card known
--   B3        the relic claim rows name their husk; the claim sets
--   B4 C4     post-damage stakes (hp before -> after, never LETHAL for a survivor); Death Throes victims
--   B6        the carrier key holds hp and attackers; one attack that can defeat it
--   B5        a SPD-0 unit is a permanent blocker; the route-out fact
--   A1 A2     known cards expire: every printed copy gone; a banished top card
--   A5 D9     a hand-typed deploy point's facts; the listed point's engaged landing
--   A6        Price of Devotion's sacrifice costs; the one-answer save prompt
--   A9 D4     kill-plan turn order before the first activator is chosen; never a negative count
--   Z13 C3 C8 D7 D12 C7  units to activate; Empower in the exposure; the need past an enemy at 40; the end stop;
--                       one revealed bid; the trend for a seat losing ground
--   W12 Z12 Y15 A12 B9 C1 C5 D8 D16  give-up last; "gets there"; "chooses corner"; Death Throes landing; leaving a
--                                   husk's 1"; a relocated enemy's reach; the runefold row; the gain; kill_plan all

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local RELIC = "Everlasting Heart"
local BOAR = "Cursehost Boar" -- Death Throes 3, hp 6
local SCHOLAR = "Conclave Scholar" -- Empower Spell 1
local TOTEM = "Primal Totem" -- SPD 0
local LONDRIEL = "Londriel, Spellwarden"

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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

local function ids()
    local out = {}
    for uid in pairs(State.units) do
        out[#out + 1] = uid
    end
    table.sort(out)
    return out
end

local function row_of(opts, f)
    for _, o in ipairs(opts) do
        if f(o) then
            return o
        end
    end
    return nil
end

local function read_file(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

describe("S164 agent bridge round 15 (Lua view facts)", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function board(me)
        State.init()
        State.round = 5
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 2.5, 1, 0 }, MAULER)
        card_unit("C", "player2", { -12, 1, 12 }, RAIDER)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        return AV
    end

    -- the other seat's event line for an answer (helpers.lua opp_line's call), as seat_line renders it
    local function line(AV, d, label, value, plain)
        local w = AV.opp_answer_text(d, label, value, plain or (tostring(label) .. " {x}"), function()
            return false
        end)
        AV.C.log = { "[OPP] " .. tostring(d.type) .. " -> " .. w .. " (act=nil)" }
        AV.C.log_seat = { d.player_key or "player2" }
        return AV.seat_line(1)
    end

    it("B1. Rewrite Destiny is told by its public shape: never the deck cards its labels name", function()
        local AV = board("player1")
        local ctx = {
            card_name = "Rewrite Destiny",
            options = {
                { value = "both_top", label = "Both on top: Conclave Artillerist, then Death Undone" },
                { value = "bottom_first", label = "Conclave Artillerist to the bottom; Death Undone on top" },
            },
        }
        local d = { type = "action_select_spell_slot_mode", player_key = "player2", context = ctx }
        local s = line(AV, d, "Both on top: Conclave Artillerist, then Death Undone", "both_top")
        assert.truthy(s and s:find("both back on top", 1, true), tostring(s))
        assert.is_nil(s:find("Artillerist", 1, true), s)
        assert.is_nil(s:find("Death Undone", 1, true), s)
        s = line(AV, d, "Conclave Artillerist to the bottom; Death Undone on top", "bottom_first")
        assert.truthy(s:find("1 to the bottom of its deck, 1 back on top", 1, true), s)
        assert.is_nil(s:find("Artillerist", 1, true), s)
        -- the journal (the mod's path) reads the same shape
        AV.journal_reset()
        -- (the menu step that began the cast in the open, as the journal observes it)
        AV.on_decision(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { action = "spell", card_name = "Rewrite Destiny" }
        )
        AV.on_decision(d, "both_top")
        -- round 17 (review14d M1, ruling 40): a cast's slot lines are held until the cast is played
        AV.journal_flush_cast("player2")
        local j = AV.J.lines[#AV.J.lines]
        assert.truthy(j and j.text:find("both back on top", 1, true), j and j.text)
        -- a public mode is still told (Rites of Healing: the heals show)
        local rd = {
            type = "action_select_spell_slot_mode",
            player_key = "player2",
            context = {
                card_name = "Rites of Healing",
                options = { { value = "single", label = "An ally recovers 10" } },
            },
        }
        line(AV, { type = "action_choose_action", player_key = "player2", context = {} }, "me", {
            action = "spell",
            card_name = "Rites of Healing",
        })
        s = line(AV, rd, "An ally recovers 10", "single")
        assert.truthy(s:find("chose: An ally recovers 10", 1, true), s)
    end)

    it("B1. an unclassified decision type or spell slot shows nothing; Hunter's Sense's kept card is secret", function()
        local AV = board("player1")
        local s = line(AV, { type = "some_new_prompt", player_key = "player2", context = {} }, "pick", "x")
        assert.are.equal("[OPP] some_new_prompt -> (a hidden choice)", s)
        assert.are.equal(
            "hidden",
            AV.choice_class("action_select_spell_slot_card_name", { card_name = "Hunter's Sense" })
        )
        assert.are.equal("hidden", AV.choice_class("action_select_spell_slot_mode", { card_name = "No Such Spell" }))
        assert.are.equal("public", AV.choice_class("action_select_spell_slot_mode", { card_name = "Rites of Healing" }))
    end)

    it("B1. every engine decision type and every spell choice slot is classified (a new one fails here)", function()
        local AV = board("player1")
        local files = {}
        for _, f in ipairs(Game.engine_files and Game.engine_files() or {}) do
            files[#files + 1] = f
        end
        if #files == 0 then
            local list = read_file("lua/_build_order.txt")
            for name in list:gmatch("[^\r\n]+") do
                local n = name:gsub("^%s+", ""):gsub("%s+$", "")
                if n ~= "" and not n:find("^#") then
                    files[#files + 1] = "lua/" .. n
                end
            end
        end
        local found = {}
        for _, f in ipairs(files) do
            if
                not f:find("agent_view", 1, true)
                and not f:find("test_harness", 1, true)
                and not f:find("bot.lua", 1, true)
            then
                local okr, src = pcall(read_file, f)
                if okr then
                    local pos = 1
                    while true do
                        local a, b = src:find("set_pending_decision%s*%(", pos)
                        local a2, b2 = src:find("enqueue_decision%s*%(", pos)
                        if a2 and (not a or a2 < a) then
                            a, b = a2, b2
                        end
                        if not a then
                            break
                        end
                        local ty = src:sub(b + 1, b + 600):match('type%s*=%s*"([%w_]+)"')
                        if ty then
                            found[ty] = f
                        end
                        pos = b + 1
                    end
                    for ty in src:gmatch('_prompt_spell_slot_choice%([^,]+,%s*"([%w_]+)"') do
                        found[ty] = f
                    end
                end
            end
        end
        assert.truthy(found.relic_claim and found.molechs_augury and found.persist, "the scan found the engine's types")
        local missing = {}
        for ty, f in pairs(found) do
            if AV.CHOICE_CLASS[ty] == nil then
                missing[#missing + 1] = ty .. " (" .. f .. ")"
            end
        end
        table.sort(missing)
        assert.are.same({}, missing, "classify each in AB.CHOICE_CLASS by its card text")
        local slots = {}
        for name, def in pairs(Spells.DEFINITIONS) do
            for _, sl in ipairs(type(def.target_slots) == "table" and def.target_slots or {}) do
                local k = sl.kind
                if (k == "mode" or k == "number" or k == "card_name" or k == "item") and AV.SLOT_CLASS[name] == nil then
                    slots[#slots + 1] = name .. " (" .. k .. ")"
                end
            end
        end
        table.sort(slots)
        assert.are.same({}, slots, "classify each spell in AB.SLOT_CLASS by its card text")
    end)

    it("D1. a swift begun at a hidden window makes no line (a target, a cancel); a menu cast's prompts do", function()
        local AV = board("player1")
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Arcane Mirroring" },
        }
        assert.is_nil(line(AV, d, "cancel", "cancel"))
        assert.is_nil(line(AV, d, "me", { target_id = "B" }))
        -- the journal: no line either
        AV.journal_reset()
        AV.on_decision(d, "cancel")
        AV.on_decision(d, { target_id = "B" })
        assert.are.equal(0, #AV.J.lines)
        -- a cast begun from the menu in the open: S314 (triage6 L1, amended on purpose): a CHANNEL's target answer
        -- comes before its counter window, which shows no targets (S289 ruling): not told here; the resolve line
        -- names it (AB.spell_resolved_line)
        line(AV, { type = "action_choose_action", player_key = "player2", context = {} }, "me", {
            action = "spell",
            card_name = "Twin Flames",
        })
        local s = line(
            AV,
            { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } },
            "me",
            { target_id = "A" }
        )
        assert.is_nil(s)
    end)

    it("C6. Molech's Augury: the reveal is public, a kept card becomes known; its rows are words", function()
        local AV = board("player1")
        State.players.player2.deck = { RAIDER, MAULER }
        local d = { type = "molechs_augury", player_key = "player2", context = { card = RAIDER } }
        local s = line(AV, d, "generic", { place = "top" })
        assert.truthy(s:find("reveals " .. RAIDER .. ": kept on top of its deck", 1, true), s)
        local kc = AV.known_cards("player1")
        assert.truthy(kc[1] and kc[1].text:find("revealed by Molech's Augury", 1, true), AV.json(kc))
        assert.truthy(kc[1].text:find("on top of its deck", 1, true), kc[1].text)
        -- own prompt rows: words, never raw JSON
        AV.C.me = "player2"
        local opts = AV.options({ pk = "player2", kind = "decision", decision = d })
        local keep = row_of(opts, function(o)
            return o.label == "keep it on top of your deck"
        end)
        local disc = row_of(opts, function(o)
            return o.label == "discard it"
        end)
        assert.truthy(keep and disc, AV.json(opts))
        assert.truthy(AV.PROMPT_WORDS.molechs_augury:find("revealed", 1, true))
    end)

    it("B3. each relic claim row names its husk; the INFO says which unit can claim which husk", function()
        local AV = board("player1")
        State.husks = {
            husk_1 = { position = { 3, 1, 3 } },
            husk_5 = { position = { -3, 1, 3 } },
        }
        local ctx = {
            claimable = {
                { unit_id = "A", husk_id = "husk_1" },
                { unit_id = "A", husk_id = "husk_5" },
                { unit_id = "D", husk_id = "husk_1" },
            },
            available_relics = { RELIC },
            deck_has_cards = false,
        }
        card_unit("D", "player1", { 1, 1, 4 }, MAULER)
        local d = { type = "relic_claim", player_key = "player1", context = ctx }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local labels, seen = {}, {}
        for _, o in ipairs(opts) do
            if o.husk then
                assert.is_nil(seen[o.label], "two rows with one label: " .. o.label)
                seen[o.label] = true
                labels[#labels + 1] = o.label
            end
        end
        assert.truthy(#labels >= 3, AV.json(opts))
        assert.truthy(table.concat(labels, "|"):find("at husk_5 (-3,3)", 1, true), table.concat(labels, "|"))
        local info = AV.claim_sets(ctx)
        assert.truthy(info:find(AV.code("D") .. " can claim only at husk_1", 1, true), info)
        assert.truthy(info:find(AV.code("A") .. ": husk_1 or husk_5", 1, true), info)
    end)

    it(
        "B4 / C4. a post-damage window: hp before -> after, never LETHAL for a survivor; Death Throes victims",
        function()
            local AV = board("player1")
            card_unit("T", "player1", { -1, 1, -1 }, BOAR, 2) -- took 4: 6 -> 2
            card_unit("V", "player1", { -1, 1, -3 }, RAIDER, 3)
            State.units.V.attachments = { RELIC }
            local d = {
                type = "swift_reaction",
                player_key = "player1",
                context = { window_type = "damage_suffered", trigger_context = { target_id = "T", amount = 4 } },
            }
            local st = AV.prompt_stakes(d)
            assert.is_falsy(st.lethal, AV.json(st))
            assert.are.equal(6, st.hp_before)
            assert.is_nil(st.damage)
            assert.truthy(st.attacks_note:find(AV.code("T") .. " took 4: hp 6 -> 2", 1, true), st.attacks_note)
            -- C4: its defeat's Death Throes, with the carrier flag and the hp
            assert.truthy(
                st.attacks_note:find("if " .. AV.code("T") .. " is defeated: Death Throes 3", 1, true),
                st.attacks_note
            )
            assert.truthy(
                st.attacks_note:find(AV.code("V") .. " (RELIC carrier, hp 3 LETHAL)", 1, true),
                st.attacks_note
            )
            -- a unit at 0 there is defeated
            State.units.T.health = 0
            assert.is_true(AV.prompt_stakes(d).lethal)
        end
    )

    it("B6. the carrier key changes with its hp and its attackers; one attack that can defeat it is said", function()
        local AV = board("player1")
        State.units.A.attachments = { RELIC }
        State.units.A.health = 2
        local rc = AV.race("player1", ids(), {})
        local c = nil
        for _, x in ipairs(rc.opp.carriers) do
            if x.target == AV.code("A") then
                c = x
            end
        end
        assert.truthy(c, AV.json(rc.opp))
        assert.truthy(c.key:find("hp2", 1, true), c.key)
        assert.truthy(c.text:find("ONE attack by " .. AV.code("B"), 1, true), c.text)
        State.units.A.health = 12
        AV._rc, AV._ap_memo = {}, nil
        local rc2 = AV.race("player1", ids(), {})
        local c2 = rc2.opp.carriers[1]
        assert.are_not.equal(c.key, c2.key)
    end)

    it("B5. a SPD-0 own unit is never 'move it first': the way is closed for the game", function()
        local AV = board("player1")
        card_unit("T", "player1", { 0, 1, 3 }, TOTEM)
        card_unit("M", "player1", { 3, 1, 3 }, MAULER)
        assert.are.equal(0, AV.spd_of("T"), "fixture: the Totem has no speed")
        -- the route: open only when the Totem is taken out of the way (the straight line through it)
        local real_route = AV.route
        AV.route = function(_uid, _tx, _tz, _stop, opts)
            local ex = opts and opts.exclude or {}
            if ex.T then
                return { len = 9, pts = { { 0, 0 }, { 0, 9 } } }
            end
            return nil
        end
        local ok, ob = pcall(AV.own_blockers, "A", 0, 9, nil, nil)
        AV.route = real_route
        assert.is_true(ok, tostring(ob))
        assert.truthy(ob, "the Totem closes the way")
        assert.are.same({ AV.code("T") }, ob.never)
        assert.is_true(ob.boxed)
        assert.is_nil(ob.text:find("move " .. AV.code("T") .. " first", 1, true), ob.text)
        assert.truthy(ob.text:find("SPD 0: it never moves", 1, true), ob.text)
        -- a movable own blocker is still "move it first" (the Totem off the line)
        State.units.T.position = { 9, 1, 9 }
        State.units.M.position = { 0, 1, 3 }
        AV.route = function(_uid, _tx, _tz, _stop, opts)
            local ex = opts and opts.exclude or {}
            if ex.M then
                return { len = 9, pts = { { 0, 0 }, { 0, 9 } } }
            end
            return nil
        end
        local ok2, ob2 = pcall(AV.own_blockers, "A", 0, 9, nil, nil)
        AV.route = real_route
        assert.is_true(ok2, tostring(ob2))
        assert.truthy(ob2 and ob2.text:find("move " .. AV.code("M") .. " first", 1, true), ob2 and ob2.text)
    end)

    it("B5. the route-out fact: every legal move crosses Hazardous terrain", function()
        local AV = board("player1")
        -- S185 fix round (amended on purpose): route_out asks its hazard question only with a Hazardous piece within
        -- reach (review m7), so the stubbed cost needs one on the board
        Terrain.register_terrain({
            guid = "s185_hz",
            card_name = "Noxious Test",
            position = { 3, 0, 0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        local real = Bot.hazard_cost
        Bot.hazard_cost = function()
            return 3, 3
        end
        local ok, ro = pcall(AV.route_out, "A")
        Bot.hazard_cost = real
        assert.is_true(ok, tostring(ro))
        assert.truthy(ro and ro:find("route out: only through Hazardous 3", 1, true), tostring(ro))
        assert.is_nil(AV.route_out("A"), "dry ground: no fact")
    end)

    it("A1 / A2. known-card facts expire: every printed copy gone; a revealed top card banished by a bid", function()
        local AV = board("player1")
        AV.standard_deck = function(pk)
            if pk == "player2" then
                return { "Cataclysmic Blast", RAIDER, RAIDER }
            end
            return nil, "none"
        end
        card_unit("A2", "player1", { 1, 1, 1.6 }, RAIDER)
        State.players.player2.discard = { "Cataclysmic Blast" }
        assert.is_true(AV.all_copies_gone("player2", "Cataclysmic Blast"))
        for _, k in ipairs(AV.known_cards("player1")) do
            assert.is_nil(k.text:find("radius", 1, true), k.text)
        end
        -- with two printed copies one may still come
        AV.standard_deck = function()
            return { "Cataclysmic Blast", "Cataclysmic Blast" }
        end
        assert.is_false(AV.all_copies_gone("player2", "Cataclysmic Blast"))
        -- A2: a known top card bid away (banished) is gone
        State.players.player2.deck = { RAIDER, MAULER }
        AV.note_known_top("player2", "Chaotic Bargain", "Chaotic Impulse")
        assert.truthy(AV.known_top.player2)
        State.players.player2.banish = { "Chaotic Bargain" }
        AV.known_cards("player1")
        assert.is_nil(AV.known_top.player2)
        -- a shuffle while it is on top ends it too
        AV.note_known_top("player2", RAIDER, "Chaotic Impulse")
        AV.shuffles.player2 = (AV.shuffles.player2 or 0) + 1
        AV.known_cards("player1")
        assert.is_nil(AV.known_top.player2)
    end)

    it("A5 / D9. a hand-typed deploy point: engaged on landing, its worth against the enemy's total, a stop", function()
        local AV = board("player1")
        State.round = 8
        State.current_phase = "deployment"
        State.initiative = "player2"
        State.players.player2.mastery = 35
        local f = AV.deploy_point_facts("player1", RAIDER, { 2.5, 1.1, 1.6 }, 0.75, false)
        assert.truthy(f and f.text:find("lands ENGAGED with " .. AV.code("B"), 1, true), f and f.text)
        local okw, worth = pcall(Combat.defeat_mastery, RAIDER)
        assert.is_true(okw)
        assert.truthy(
            f.text:find("its defeat gives the enemy " .. worth .. ": 35 -> " .. (35 + worth), 1, true),
            f.text
        )
        assert.truthy(f.text:find("the enemy holds initiative", 1, true), f.text)
        assert.truthy(f.stops and f.stops[1]:find("engaged with it", 1, true), AV.json(f))
        -- far from every enemy, worth short of 40: no stop
        State.players.player2.mastery = 10
        local g = AV.deploy_point_facts("player1", RAIDER, { -2, 1.1, -12 }, 0.75, false)
        assert.is_nil(g and g.stops)
    end)

    it("A6. Price of Devotion: each sacrifice row its cost and flags; the one-answer save row", function()
        local AV = board("player1")
        card_unit("S", "player1", { -1, 1, -1.6 }, RAIDER)
        State.units.S.attachments = { RELIC }
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            prompt = 'Which ally is defeated instead? (a different ally within 6")',
            context = { card_name = "Price of Devotion", valid_targets = { "S" } },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local r = row_of(opts, function(o)
            return o.target == AV.code("S")
        end)
        assert.truthy(r, AV.json(opts))
        local okw, worth = pcall(Combat.defeat_mastery, RAIDER)
        assert.truthy(
            r.label:find("DEFEATED: +" .. tostring(okw and worth) .. " to the enemy; RELIC carrier: you -10", 1, true),
            r.label
        )
        local save = {
            type = "action_select_spell_target",
            player_key = "player1",
            prompt = "Price of Devotion: save which ally?",
            context = { card_name = "Price of Devotion", valid_targets = { "A" } },
        }
        local o2 = AV.options({ pk = "player1", kind = "decision", decision = save })
        local rr = row_of(o2, function(o)
            return o.target == AV.code("A")
        end)
        assert.is_true(rr and rr.auto_answerable, AV.json(o2))
    end)

    it("A9 / D4. kill-plan turn order before the first activator is chosen; never a negative count", function()
        local AV = board("player1")
        State.current_phase = "deployment"
        State.initiative = "player1"
        local to = AV.turn_order("player1", { "A" })
        assert.is_true(to.undecided)
        assert.are.equal(0, to.before[1])
        assert.truthy(AV.UNDECIDED_ORDER[1]:find("you hold initiative", 1, true))
        State.current_phase = "action"
        local kp = AV.kill_plan("B")
        assert.is_nil(kp.text:find("%-%d+ enemy activation"), kp.text)
    end)

    it("Z13 / C8 / D12. units to activate; the need past an enemy over 40; one revealed bid", function()
        local AV = board("player1")
        State.units.C.exhausted = true
        local v = AV.view(nil)
        assert.are.equal(1, v.opp.to_activate, AV.json(v.opp))
        assert.are.same({ AV.code("B") }, v.opp.to_activate_units)
        assert.are.equal(1, v.me.to_activate)
        State.players.player1.mastery = 28
        State.players.player2.mastery = 42
        local rc = AV.race("player1", ids(), {})
        assert.are.equal(15, rc.me.need)
    end)

    it("C3. the spell exposure counts the enemy's Empower Spell (a public skill) in LETHAL", function()
        local AV = board("player1")
        card_unit("E", "player2", { -6, 1, -12 }, SCHOLAR)
        State.units.A.health = 3
        State.players.player2.discard = { "Twin Flames" }
        State.players.player2.echo = 10
        local lines = AV.spell_exposure("player2", "A")
        assert.truthy(lines, "an exposure line")
        local l = table.concat(lines, "|")
        assert.truthy(l:find("Empower Spell", 1, true), l)
        assert.truthy(l:find("LETHAL on " .. AV.code("A") .. " (hp 3)", 1, true), l)
    end)

    it("D7. ending a unit whose defeat takes the enemy to 40, with an enemy in reach: a stop on the end row", function()
        local AV = board("player1")
        -- the enemy needs exactly the unit's worth (the boundary)
        local okw, worth = pcall(Combat.defeat_mastery, RAIDER)
        assert.is_true(okw)
        State.players.player2.mastery = 40 - worth
        -- round 18 (review15a P3): reach alone no longer stops; the summed kill chance must reach 10% (A on 1 hp)
        State.units.A.health = 1
        AV._exp_cache = nil
        local s = AV.end_stop("player1", "A")
        assert.truthy(s and s:find("stays in reach of " .. AV.code("B"), 1, true), tostring(s))
        State.players.player2.mastery = 10
        assert.is_nil(AV.end_stop("player1", "A"))
    end)

    it("C7. a seat the enemy is outscoring reads the trend since a recent round", function()
        local AV = board("player1")
        AV.mastery_hist = { [3] = { player1 = 30, player2 = 10 } }
        State.players.player1.mastery = 32
        State.players.player2.mastery = 22
        local rc = AV.race("player1", ids(), {})
        assert.truthy(rc.me.trend, AV.json(rc.me))
        assert.are.equal("since R3: you +2, enemy +12", rc.me.trend.text)
    end)

    it("W12 / Y15 / Z12. give-up answers last; 'chooses corner N'; 'gets there'", function()
        local AV = board("player1")
        local d = { type = "persist", player_key = "player1", context = { target_id = "A" } }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local last = opts[#opts]
        local v = last.send or {}
        assert.is_true(v.persist == false or last.decline_last == true, AV.json(opts))
        local s = line(AV, { type = "deployment_zone_choice", player_key = "player2", context = {} }, "corner 1", 1)
        assert.are.equal("[OPP] deployment_zone_choice -> chooses corner 1", s)
        assert.are.equal(" (gets there)", AV.left_words(0))
        assert.are.equal(' (2.5" left)', AV.left_words(2.5))
    end)

    it("A12 / B9. a move's landing: within an own Death Throes radius; out of a husk's 1 inch", function()
        local AV = board("player1")
        card_unit("O", "player1", { -6, 1, -6 }, BOAR)
        local w = AV.landing_warning("A", { -6, 1.1, -4.4 }, nil, false, false, false)
        assert.truthy(w and w:find('ends within 3" of your Death Throes ' .. AV.code("O"), 1, true), tostring(w))
        -- the husk 0.85" from A's rim before the move (inside the 1", not touching)
        State.husks = { husk_1 = { position = { 0, 1, 2.0 } } }
        local w2 = AV.landing_warning("A", { 0, 1.1, -3 }, nil, false, false, false)
        assert.truthy(w2 and w2:find("leaves husk_1's 1\"", 1, true), tostring(w2))
    end)

    it("C1. a spell that places an enemy not yet activated: what it can attack from the point", function()
        local AV = board("player1")
        local can = AV.relocated_reach("C", { 2.5, 1.1, 1.6 })
        assert.truthy(table.concat(can, "|"):find(AV.code("A"), 1, true), table.concat(can, "|"))
        State.units.C.exhausted = true
        assert.are.same({}, AV.relocated_reach("C", { 2.5, 1.1, 1.6 }))
    end)

    it("D16. kill_plan all: one line per enemy", function()
        local AV = board("player1")
        local r = AV.query({ op = "kill_plan", target = "all" })
        assert.truthy(r.text and r.text:find("KILL PLANS", 1, true), AV.json(r))
        assert.truthy(r.text:find(AV.code("B") .. ":", 1, true), r.text)
        assert.truthy(r.text:find(AV.code("C") .. ":", 1, true), r.text)
    end)

    it("D8 / Q10 / Y4. the gain; an own carrier tagged on its kill-plan step; Dash for a unit not active", function()
        local AV = board("player1")
        local pf = AV.progress_facts("A", { 0, 1.1, 2 }, { 0, 10 })
        assert.are.equal(2, pf.gain, AV.json(pf))
        State.units.A.attachments = { RELIC }
        local kp = AV.kill_plan("B")
        assert.truthy(kp.text:find(AV.code("A") .. " (RELIC carrier)", 1, true), kp.text)
        -- Y4: the Raider (Dash) not yet active; an enemy beyond one move and its reach, within two
        State.units.A.attachments = {}
        State.units.B.position = { 30, 1, 30 }
        State.units.C.position = { 30, 1, -30 }
        local spd = AV.spd_of("A")
        card_unit("F", "player2", { 0, 1, 2 * spd - 0.5 }, MAULER)
        -- an own base on the straight line: no charge (its line is blocked), a route round it exists
        card_unit("G", "player1", { 0, 1, spd - 0.5 }, MAULER)
        Engagement.update()
        AV._rc = {}
        local c = AV.reach_ctx("A")
        local x = AV.reach_one("A", "F", c, true, true)
        assert.truthy(x.after_move and x.after_move.dash, AV.json(x))
    end)

    it("B2 view side: Londriel is a real Spell Immunity row (the engine fix: s164_spell_immunity_spec)", function()
        -- the engine fix is pinned in spec/s164_spell_immunity_spec.lua; here only that Londriel is a real immune row
        local AV = board("player1")
        card_unit("L", "player1", { 0, 1, 6 }, LONDRIEL)
        assert.truthy(EffectRegistry.has_skill("L", "Spell Immunity"))
        assert.truthy(AV.spell_immunity_note("L"))
    end)
end)
