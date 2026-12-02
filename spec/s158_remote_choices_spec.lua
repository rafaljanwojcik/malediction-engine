-- S158 (agent bridge round 12c; review9b N1 and N12, scripts/cache/bridge_games/review9b.md;
-- docs/progress/phase_4h.md).
--
-- N1: the play console never marked a piloted seat REMOTE, so every choice read of the S152 audit
-- (State.bot_picks: Enforce Balance's discards, the 14.4 trigger order and side, Essence Burst, Soul Sacrifice,
-- Catalyst, Convoke Fallen, Necrophage, the quiet-point swift window ...) read the agent's seat as a Hard bot seat
-- and the bot chose silently. The console now marks every piloted seat remote (C.mark_remote), so the console's
-- seats and the mod's agent seat run the same engine path; and the agent's view lists every answer of those
-- prompts the engine accepts, with a line of facts (lua/agent_view.lua AB.CHOICE_INFO).
--
-- N12: Price of Devotion was offered again for the same blow right after it prevented the damage (the window's
-- chain re-check reuses the same context); its timing filter now refuses a prevented blow.
--
--   K  the console: piloted seats are remote, the other seat is not; a two-seat game's Enforce Balance reaches the
--      caster as a quiet-point window and the discarder as its own enforce_balance_discard
--   R  the agent's rows and facts for each prompt type, each row's answer accepted by the engine's own callback
--   P  Price of Devotion is not offered twice for one blow
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local OUTBURST = "Brutal Outburst"
local GRIZA = "Griza, Lingering Wound"
local ACC = "Liastrum Accumulator"
local HEAL = "Healing Light"
local MASHR = "Mashr"
local DAA = "Dead-at-Arms"
local DEFILER = "Barrow Defiler"
local BOAR = "Cursehost Boar"
local EB = "Enforce Balance"

local PRISTINE_EVENTS = Events.snapshot()

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function powner()
    return State.pending_decision and State.pending_decision.player_key or nil
end

-- =========================================================================
-- K. The console
-- =========================================================================

---Load scripts/play_console/console.lua as a library (CONSOLE_LIB) with `args`; returns its C. The output
---directory does not exist, so the console's decision record writes nothing.
local function console(args)
    local saved_arg = rawget(_G, "arg")
    local a = { ".", "spec/__s158_no_such_dir__" }
    for _, x in ipairs(args) do
        a[#a + 1] = x
    end
    rawset(_G, "arg", a)
    rawset(_G, "CONSOLE_LIB", true)
    local ok, C = pcall(dofile, "scripts/play_console/console.lua")
    rawset(_G, "arg", saved_arg)
    rawset(_G, "CONSOLE_LIB", nil)
    assert(ok, tostring(C))
    return C
end

---Answer with the console's first offered answer (the bot's own list) until `pred(item)` holds; the item, or nil.
local function drive(C, pred, cap)
    for _ = 1, cap or 3000 do
        local it = C.pending
        if not it then
            return nil
        end
        if pred(it) then
            return it
        end
        rawget(_G, "pick")(1)
    end
    return nil
end

describe("S158 K -- console-piloted seats are remote seats", function()
    local real_owes
    before_each(function()
        _tts_mock.snapshot()
        real_owes = Bot.remote_owes
    end)
    after_each(function()
        Bot.remote_owes = real_owes
        if State then
            State.bot_players = {}
            State.remote_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
        for _, g in ipairs({ "C", "GAME_REF", "p", "pick", "send", "go", "show", "ans", "card", "dist", "U" }) do
            rawset(_G, g, nil)
        end
    end)

    it("K1. me=player1: the piloted seat is remote (no silent pick), the bot's seat is not", function()
        local C = console({ "p1=sigrith:normal", "p2=thundersteps:normal", "me=player1", "seed=3", "record=0" })
        C.go()
        assert.truthy(C.pending, "the console reached a decision of the piloted seat")
        -- catches: the console never marking its seat (State.bot_picks read true for the pilot)
        assert.is_true(State.is_remote("player1"))
        assert.is_false(State.bot_picks("player1"))
        assert.is_true(State.is_bot("player1"), "the physical gates keep the seat on the bot roster")
        -- the bot's own seat still picks silently, exactly as before
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.bot_picks("player2"))
    end)

    it(
        "K2. me=both: a two-seat game's Enforce Balance is cast by its seat and discarded by the other's choice",
        function()
            local C = console({ "p1=sigrith:normal", "p2=thundersteps:normal", "me=both", "seed=3", "record=0" })
            C.go()
            assert.is_true(State.is_remote("player1") and State.is_remote("player2"), "both piloted seats are remote")
            local it = drive(C, function(x)
                local d = x.decision
                return d ~= nil and d.type == "action_select_unit" and x.pk == "player1"
            end)
            assert.truthy(it, "the console reached Red's first unit choice")
            -- the bot's silent hooks for either seat: never asked
            local asked = { enforce = 0, proactive = 0 }
            local real_enf, real_pro = SpellsSwift.bot_enforce_discard, SpellsSwift.bot_proactive_chooser
            stub(SpellsSwift, "bot_enforce_discard", function(...)
                asked.enforce = asked.enforce + 1
                return real_enf(...)
            end)
            stub(SpellsSwift, "bot_proactive_chooser", function(...)
                asked.proactive = asked.proactive + 1
                return real_pro(...)
            end)
            State.players.player1.hand = { "Shatter", "Shatter", HEAL, BOAR, RAIDER }
            State.players.player2.hand = { EB }
            State.players.player2.echo = 10
            rawget(_G, "pick")(1)
            -- catches: the quiet-point read on bot_picks (the bot's chooser decides for Blue, no prompt)
            it = drive(C, function(x)
                return x.decision ~= nil and x.decision.type == "proactive_swift_window"
            end, 40)
            assert.truthy(it, "Blue's quiet-point window reached Blue's pilot")
            assert.are.equal("player2", it.pk)
            rawget(_G, "send")({ card_name = EB })
            -- catches: the opponent read on bot_picks (the bot's discard hook picks Red's four cards, no prompt)
            it = drive(C, function(x)
                return x.decision ~= nil and x.decision.type == "enforce_balance_discard"
            end, 40)
            assert.truthy(it, "Red's discard reached Red's pilot")
            assert.are.equal("player1", it.pk)
            assert.are.equal(5, #State.players.player1.hand)
            -- Red chooses each card while its hand holds two different names, in its own order; two copies of one name
            -- left are no choice (the engine discards them without a prompt)
            local order = { BOAR, RAIDER, HEAL }
            local k = 0
            while C.pending and C.pending.decision and C.pending.decision.type == "enforce_balance_discard" do
                k = k + 1
                rawget(_G, "send")({ card_name = order[k] })
            end
            assert.are.equal(3, k, "one prompt per card while there is a choice")
            assert.are.equal(0, #State.players.player1.hand)
            local disc = State.players.player1.discard
            assert.are.same({ BOAR, RAIDER, HEAL, "Shatter", "Shatter" }, { table.unpack(disc, #disc - 4, #disc) })
            assert.are.same({ enforce = 0, proactive = 0 }, asked)
        end
    )
end)

-- =========================================================================
-- R. The agent's rows and facts
-- =========================================================================

describe("S158 R -- every answer the engine accepts, as the agent's rows", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        ResolutionStack.reset()
        State.current_phase = "action"
        State.round = 2
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        -- Blue is a remote seat (the console's and the mod's), Red a human seat
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        State.set_bot_driving(true)
        State.players.player1.hand = {}
        State.players.player2.hand = {}
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        UI_Decision.hide()
        Combat._die_override = 15
        Combat._die_override_persist = true
        stub(_G, "printToAll", function() end)
        stub(_G, "broadcastToAll", function() end)
        stub(Bridge, "show_spell_target_buttons", function() end)
        stub(Bridge, "show_attack_target_buttons", function() end)
        stub(Bridge, "clear_unit_buttons", function() end)
    end)
    after_each(function()
        for i = #saved, 1, -1 do
            saved[i].tbl[saved[i].key] = saved[i].val
        end
        saved = {}
        State.set_bot_driving(false)
        State.bot_players = {}
        State.remote_players = {}
        State.pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
        _tts_mock.restore()
        rawset(_G, "C", nil)
    end)

    local function av()
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        return AgentView
    end

    local function item_of()
        local d = State.pending_decision
        return { pk = d.player_key, kind = "decision", decision = d }
    end

    ---The agent's options for the pending decision, and its facts line.
    local function rows()
        local AV = av()
        local it = item_of()
        local opts = AV.options(it)
        local d = it.decision
        local info = AV.prompt_info(it, d, d.context or {}, opts) or ""
        return opts, info, AV
    end

    local function sends(opts)
        local out = {}
        for _, o in ipairs(opts) do
            out[#out + 1] = AgentView.json(o.send)
        end
        return out
    end

    local function activate(uid)
        local u = State.units[uid]
        State.activation_order = {
            last_player = (u.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        State.active_player = u.owner
        State.initiative = u.owner
        Engagement.update()
        local r = Actions.begin_activation(uid)
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    end

    it("R1. enforce_balance_discard: one discard per distinct card, no automatic pick; the facts", function()
        card_unit("sm", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player1", { 14, 1, 14 }, RAIDER)
        Engagement.update()
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        assert(Actions.begin_activation("sm").valid)
        State.players.player1.hand = { EB, "Shatter", "Shatter" }
        State.players.player1.echo = 5
        State.players.player2.hand = { "Rites of Might", "Second Wind", BOAR, BOAR, HEAL }
        stub(Phases, "_prompt_action", Phases._prompt_action)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype(), "fixture: Red's quiet-point window")
        State.resolve_decision({ card_name = EB })
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal("player2", powner())
        local opts, info = rows()
        -- catches: the bot's { auto = true } (the engine's first sorted card) offered as an answer
        assert.are.same({
            '{"card_name":"Cursehost Boar"}',
            '{"card_name":"Healing Light"}',
            '{"card_name":"Rites of Might"}',
            '{"card_name":"Second Wind"}',
        }, sends(opts))
        assert.truthy(opts[1].label:find("you hold 2", 1, true), opts[1].label)
        assert.truthy(info:find("ENFORCE BALANCE", 1, true), info)
        assert.truthy(info:find("you hold 5, the enemy 2: 3 more to discard", 1, true), info)
        -- the first row's answer is the engine's: that card leaves the hand
        State.resolve_decision(opts[2].send)
        assert.are.equal(4, #State.players.player2.hand)
        assert.are.equal(HEAL, State.players.player2.discard[#State.players.player2.discard])
    end)

    local function triggers(owners)
        local out = {}
        for i, owner in ipairs(owners) do
            table.insert(out, {
                key = "k" .. i,
                owner = owner,
                source_id = "src_" .. i .. "_u" .. i,
                label = "trigger " .. i,
                items = {
                    function(done)
                        if done then
                            done()
                        end
                    end,
                },
            })
        end
        return out
    end

    it("R2. concurrent_trigger_order: each trigger a row; the row's answer orders it first", function()
        card_unit("u2", "player2", { 0, 1, 0 }, RAIDER)
        local tr = triggers({ "player2", "player2" })
        tr[2].source_id = "regen:u2"
        local ordered = nil
        Events._choose_concurrent_order("on_activation_start", tr, function(items)
            ordered = items
        end)
        assert.are.equal("concurrent_trigger_order", ptype())
        local opts, info = rows()
        -- catches: the bot's "default" alone (the listed order kept, no choice)
        assert.are.same({ '"k1"', '"k2"' }, sends(opts))
        assert.truthy(opts[2].label:find("[" .. AgentView.code("u2") .. "]", 1, true), opts[2].label)
        assert.truthy(info:find("RULES 14.4", 1, true), info)
        State.resolve_decision(opts[2].send)
        assert.are.same({ tr[2].items[1], tr[1].items[1] }, ordered)
    end)

    it("R3. concurrent_trigger_side: both sides as rows (the enemy's by count); 'enemy first' is accepted", function()
        State.initiative = "player2"
        local tr = triggers({ "player1", "player2" })
        local ordered = nil
        Events._choose_concurrent_order("on_activation_start", tr, function(items)
            ordered = items
        end)
        assert.are.equal("concurrent_trigger_side", ptype())
        local opts, info = rows()
        assert.are.same({ '"player2"', '"player1"' }, sends(opts))
        assert.truthy(opts[1].label:find("trigger 2", 1, true), opts[1].label)
        assert.falsy(opts[2].label:find("trigger 1", 1, true), "the enemy's triggers are counted, not named")
        assert.truthy(info:find("You hold initiative", 1, true), info)
        State.resolve_decision(opts[2].send)
        assert.are.same({ tr[1].items[1], tr[2].items[1] }, ordered)
    end)

    it("R4. essence_burst: each engaged enemy a row with its damage; the row's answer strikes it", function()
        Legacies._register_essence_burst("player2")
        card_unit("a1", "player2", { 0, 1, 0 }, RAIDER, 5)
        card_unit("e1", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("e2", "player1", { -1.6, 1, 0 }, RAIDER)
        Engagement.update()
        Events.fire(
            "on_spell_resolved",
            { player_key = "player2", card_name = HEAL, spell_cost = 2, healed_ids = { "a1" } }
        )
        assert.are.equal("essence_burst", ptype())
        local opts, info = rows()
        assert.are.same({ '{"card_name":"e1"}', '{"card_name":"e2"}' }, sends(opts))
        assert.truthy(opts[2].label:find("2 damage to " .. AgentView.code("e2"), 1, true), opts[2].label)
        assert.truthy(info:find("ESSENCE BURST", 1, true), info)
        State.resolve_decision(opts[2].send)
        assert.are.equal(State.units.e2.max_health - 2, State.units.e2.health)
        assert.are.equal(State.units.e1.max_health, State.units.e1.health)
    end)

    it("R5. soul_sacrifice: pay with health or with echo, as rows; the health row pays with health", function()
        card_unit("griza", "player2", { 0, 1, 0 }, GRIZA)
        card_unit("a1", "player2", { 10, 1, 10 }, RAIDER, 4)
        card_unit("p1u", "player1", { -20, 1, -20 }, RAIDER)
        State.players.player2.echo = 0
        activate("griza")
        table.insert(State.players.player2.hand, HEAL)
        Spells.play_spell("player2", HEAL, { "a1" }, function() end)
        assert.are.equal("soul_sacrifice", ptype())
        local opts, info = rows()
        assert.are.same({ '{"sacrifice":true}', '{"sacrifice":false}' }, sends(opts))
        assert.are.equal("cancel", opts[2].kind, "no echo: the decline refuses the cast")
        assert.truthy(info:find("SOUL SACRIFICE", 1, true), info)
        local hp = State.units.griza.health
        State.resolve_decision(opts[1].send)
        assert.are.equal(hp - Spells.get_echo_cost("player2", HEAL), State.units.griza.health)
    end)

    it("R6. catalyst: exhaust or not, as rows, with the reduced cost", function()
        card_unit("act", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player2", { 7, 1, 0 }, ACC)
        card_unit("ally", "player2", { 0, 1, 3 }, RAIDER, 4)
        card_unit("p1u", "player1", { -20, 1, -20 }, RAIDER)
        State.players.player2.echo = 0
        activate("act")
        table.insert(State.players.player2.hand, HEAL)
        Spells.play_spell("player2", HEAL, { "ally" }, function() end)
        assert.are.equal("catalyst", ptype())
        local opts, info = rows()
        assert.are.same({ '{"exhaust":true}', '{"exhaust":false}' }, sends(opts))
        assert.truthy(opts[1].label:find("-> 0", 1, true), opts[1].label)
        assert.truthy(info:find("CATALYST", 1, true), info)
        State.resolve_decision(opts[1].send)
        assert.is_true(State.units.acc.exhausted == true)
    end)

    it("R7. proactive_swift_window: every castable swift a row beside pass; the cast row casts it", function()
        card_unit("actor", "player1", { 20, 1, 20 }, RAIDER, 2)
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER)
        activate("actor")
        State.players.player2.hand = { OUTBURST }
        SpellsSwift.offer_proactive_window("player1", "actor", { on_pass = function() end, on_cast = function() end })
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", powner())
        local opts, info = rows()
        -- catches: the bot's "pass" alone (the remote seat could never cast here)
        assert.are.same({ '{"card_name":"Brutal Outburst"}', '"pass"' }, sends(opts))
        assert.truthy(
            info:find("A QUIET POINT in the enemy's activation of " .. AgentView.code("actor"), 1, true),
            info
        )
        State.resolve_decision(opts[1].send)
        -- the cast walks on to its target, at Blue's seat
        assert.are.equal("player2", powner())
        assert.are_not.equal("proactive_swift_window", ptype())
    end)

    it("R8. convoke_fallen: each deck card a row beside decline", function()
        card_unit("m", "player2", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player1", { 10, 1, 10 }, RAIDER)
        State.players.player2.deck = { DAA }
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player2",
            { unit_id = "m", owner = "player2", continuations = conts, in_place = {} }
        )
        assert.are.equal(1, #conts)
        conts[1](function() end)
        assert.are.equal("convoke_fallen", ptype())
        local opts, info = rows()
        assert.are.same({ '{"card_name":"Dead-at-Arms"}', '"decline"' }, sends(opts))
        assert.truthy(info:find("CONVOKE FALLEN", 1, true), info)
    end)

    it("R9. necrophage: each banishable card a row (the abilities it gives) beside decline", function()
        card_unit("bd", "player2", { 0, 1, 0 }, DEFILER)
        card_unit("e", "player1", { 1.6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "bd" }
        State.players.player1.discard = { BOAR }
        local conts = {}
        Necrophage._on_activation_start("player2", { unit_id = "bd", continuations = conts })
        assert.are.equal(1, #conts)
        conts[1](function() end)
        assert.are.equal("necrophage", ptype())
        local opts, info = rows()
        assert.are.same({ '{"card_name":"player1|Cursehost Boar"}', '"decline"' }, sends(opts))
        assert.truthy(opts[1].label:find("banish Cursehost Boar (opponent's discard): gain ", 1, true), opts[1].label)
        assert.truthy(info:find("NECROPHAGE", 1, true), info)
        State.current_activation = nil
    end)
end)

-- =========================================================================
-- P. Price of Devotion, once per blow
-- =========================================================================

describe("S158 P -- Price of Devotion is not offered again after it prevented the damage", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.current_phase = "action"
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State.bot_players = {}
        State.remote_players = {}
        State._decision_auto_resolver = nil
        State._on_pending_decision = function() end
        stub(_G, "printToAll", function() end)
    end)
    after_each(function()
        for i = #saved, 1, -1 do
            saved[i].tbl[saved[i].key] = saved[i].val
        end
        saved = {}
        State._on_pending_decision = nil
        State.pending_decision = nil
        _tts_mock.restore()
    end)

    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    it("P1. two copies in hand: the second copy is not offered for the blow the first prevented", function()
        make_unit({ unit_id = "v", owner = "player1", position = { 0, 1, 0 }, health = 4, max_health = 10 })
        make_unit({ unit_id = "friend", owner = "player1", position = { 2, 1, 0 }, health = 5, max_health = 10 })
        make_unit({ unit_id = "friend2", owner = "player1", position = { -2, 1, 0 }, health = 5, max_health = 10 })
        State.players.player1.hand = { "Price of Devotion", "Price of Devotion" }
        State.players.player1.echo = 20
        local done = 0
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = done + 1
        end)
        assert.are.equal("swift_reaction", ptype(), "fixture: the lethal blow opens the window")
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })
        -- catches: the chain re-check offering the second copy for the same, already prevented, blow
        assert.is_nil(State.pending_decision, "nothing more is asked for this blow")
        assert.are.equal(1, done, "the damage tail ran once")
        assert.is_nil(State.units.friend, "the first sacrifice was made")
        assert.is_table(State.units.friend2, "no second sacrifice")
        assert.are.equal(9, State.units.v.health, "4, the damage prevented, + 5")
        assert.are.same({ "Price of Devotion" }, State.players.player1.hand)
    end)

    it("P2. the window still opens for a blow nothing has prevented (the filter passes a fresh context)", function()
        local def = Spells.DEFINITIONS["Price of Devotion"]
        assert.is_true(def.timing.filter({ target_id = "v", amount = 9 }))
        assert.is_false(def.timing.filter({ target_id = "v", amount = 9, damage_prevented = true }))
    end)

    it(
        "P3. 'As an ally would suffer lethal damage': a blow no longer lethal (healed in the window) is refused",
        function()
            local def = Spells.DEFINITIONS["Price of Devotion"]
            make_unit({ unit_id = "v", owner = "player1", position = { 0, 1, 0 }, health = 4, max_health = 20 })
            assert.is_true(def.timing.filter({ target_id = "v", amount = 9 }), "4 health, a blow of 9: lethal")
            assert.is_true(def.timing.filter({ target_id = "v", amount = 4 }), "exactly lethal")
            -- a swift answered earlier in the same window healed the ally past the blow
            State.units.v.health = 12
            -- catches: the filter reading damage_prevented alone (the card offered for a blow nobody would die of)
            assert.is_false(def.timing.filter({ target_id = "v", amount = 9 }))
        end
    )
end)
