-- S361: step 13 triage (planeval13, TRIAGE13.md), the second batch of rows owned by lua/agent_view.lua (M19 and on,
-- plus the M7 / M44 / M47 leftovers). Every fixture unit is a REAL CARD_DB row; card text relied on is quoted at each
-- block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S361_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S361_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; hp 12, SPD 6

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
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
    Templates.reset()
    Terrain.reset()
    APSkills.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.deploy_state = nil
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    Engagement.update()
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV._exp_cache = nil
    AV.cur = AV.cur or { id = 0 }
    return AV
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
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function enemy_list(AV, list)
    AV.standard_deck = function(pk)
        if pk == "player2" then
            return list
        end
        return {}
    end
end

-- the action menu's rows (the S341 R46 shape: the bot's own list holds only 'end', so the view adds its rows)
local function menu_rows(AV, uid)
    AV.bot_answers = function()
        return { { label = "end activation", value = "end" } }
    end
    local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = uid } }
    return AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
end

-- =====================================================================
-- M19 (012 p2): Body Harvest ("banish a unit card defeated this activation ... search your deck for a unit of the
-- same rank or sharing an ability") says when the seat's own deck holds no unit that answers the banished one, by the
-- engine's own search test (JonruSpells.harvest_match).
-- =====================================================================
describe("S361 M19: Body Harvest's search that finds nothing", function()
    before_each(fresh)
    after_each(teardown)

    local function board(deck)
        card_unit("j", "player1", { 0, 1, 0 }, "Mad Jonru, Starving Maw")
        card_unit("e", "player2", { 0, 1, 20 }, MASHR)
        activate("j")
        State.current_activation.defeated_allies = { { owner = "player1", card_name = "Epitaph Librarian" } }
        State.players.player1.discard = { "Epitaph Librarian" }
        State.players.player1.hand = { "Body Harvest" }
        State.players.player1.deck = deck
        return view("player1")
    end

    it("M19. a deck of a basic unit and spells (Librarian: unique; no shared ability): finds nothing", function()
        local AV = board({ MASHR, "Healing Light" })
        assert.is_true(JonruSpells.harvest_fallen("player1", "Epitaph Librarian"), "PRECONDITION: harvestable")
        assert.is_false(JonruSpells.harvest_match("Epitaph Librarian", MASHR), "PRECONDITION: the engine's test")
        local want = "your deck holds no unit that answers Epitaph Librarian: the search finds nothing"
        assert.are.equal(want, AV.harvest_finds_nothing("player1"))
        local jn = AV.jonru_notes("player1")
        assert.truthy(jn["Body Harvest"]:find(want, 1, true), jn["Body Harvest"])
        local d = {
            type = "proactive_swift_window",
            player_key = "player1",
            context = { available_swifts = { { card_name = "Body Harvest" } } },
        }
        local rows = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        local row = nil
        for _, o in ipairs(rows) do
            if o.card == "Body Harvest" then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: a Body Harvest row")
        assert.truthy(row.text:find(want, 1, true), row.text)
    end)

    it("M19 control. a unique unit in the deck answers it: no such line", function()
        local AV = board({ "Mad Jonru, Starving Maw", MASHR })
        local unique = nil
        for name, c in pairs(CARD_DB) do
            if c.card_type == "unit" and c.rank == "unique" and name ~= "Epitaph Librarian" then
                unique = unique or name
            end
        end
        State.players.player1.deck = { unique }
        assert.is_true(JonruSpells.harvest_match("Epitaph Librarian", unique), "PRECONDITION: the engine's test")
        assert.is_nil(AV.harvest_finds_nothing("player1"))
    end)
end)

-- =====================================================================
-- M21 (013 p2): Writhing Pain ("Choose an enemy. During this activation, that enemy gains Frailty 2") pays off on any
-- damage this activation, so "M7 can attack no enemy" is no waste while a Graft ("another ally you own within 3
-- inches performs an action of up to 1AP using the chosen ability or stat") gives an ally an attack, or a no-roll
-- damage spell of the hand (Twin Flames: "Deal 2 damage to each of them") is paid for.
-- =====================================================================
describe("S361 M21: Writhing Pain's warning counts a Graft attack and damage spells", function()
    before_each(fresh)
    after_each(teardown)

    local function board(ally_z)
        card_unit("g", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("a", "player1", { 0, 1, ally_z }, MASHR)
        card_unit("e", "player2", { 0, 1, 3.2 }, MASHR)
        State.players.player1.hand = { "Writhing Pain", MASHR }
        State.players.player1.echo = 2
        -- the grafter itself cannot reach: a ranged unit (RNG 3) behind its own ally is still in range, so the
        -- enemy is put out of its reach by its AP: none left for an attack after the Graft (1 AP) is not the test --
        -- the active unit's attack menu is stubbed empty, as AB.attackable reads it
        activate("g")
        local AV = view("player1")
        AV.attackable = function()
            return {}
        end
        return AV
    end

    it("M21. an ally within 3\" that a Graft lets attack E1: no 'pays off nothing' warning", function()
        local AV = board(2)
        local _, ids = AV.graft_allies_now("g")
        assert.is_table(ids, "PRECONDITION: a Graft ally")
        assert.are.equal("a", ids[1])
        assert.is_nil(AV.cast_warning("g", "Writhing Pain"))
    end)

    -- S362 (review H1): Writhing Pain is a channel and only one channel per activation comes from the hand (rules
    -- 7.1), so a damage CHANNEL in hand (Twin Flames) cannot follow it; a damage SWIFT can (Brutal Outburst: "Deal 2
    -- damage to a unit"). The earlier case here asserted the false rule.
    it("M21. no Graft ally, a damage channel in hand: it cannot follow a channel, the warning stands", function()
        local AV = board(12)
        assert.is_nil((AV.graft_allies_now("g")), 'PRECONDITION: no ally within 3"')
        State.players.player1.hand = { "Writhing Pain", "Twin Flames" }
        State.players.player1.echo = 10
        assert.is_string(AV.cast_warning("g", "Writhing Pain"))
    end)

    it("M21. no Graft ally, a damage swift in hand and echo for both: no warning", function()
        local AV = board(12)
        local bo = tonumber(CARD_DB["Brutal Outburst"].echo_cost)
        assert.are.equal("swift", CARD_DB["Brutal Outburst"].card_type, "PRECONDITION: a swift")
        State.players.player1.hand = { "Writhing Pain", "Brutal Outburst" }
        State.players.player1.echo = 2 + bo
        assert.is_nil(AV.cast_warning("g", "Writhing Pain"))
        State.players.player1.echo = 2 + bo - 1
        assert.is_string(AV.cast_warning("g", "Writhing Pain"), "echo pays Writhing Pain (2), not the swift too")
    end)

    it("M21 control. no Graft ally and no damage spell: the warning stands", function()
        local AV = board(12)
        local w = AV.cast_warning("g", "Writhing Pain")
        assert.is_string(w)
        assert.truthy(w:find("can attack no enemy", 1, true), w)
    end)
end)

-- =====================================================================
-- M25 (000 p2, 003 p1): the Graft row names the allies within 3" the graft can use, and what each can do.
-- =====================================================================
describe("S361 M25: the Graft row names its allies", function()
    before_each(fresh)
    after_each(teardown)

    it('M25. one ally within 3": named with its actions', function()
        card_unit("g", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("a", "player1", { 0, 1, 2 }, MASHR)
        card_unit("far", "player1", { 10, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 3.2 }, MASHR)
        State.players.player1.hand = { MASHR }
        activate("g")
        local AV = view("player1")
        local what, ids = AV.graft_allies_now("g")
        assert.are.same({ "a" }, ids)
        local opts = menu_rows(AV, "g")
        local row = nil
        for _, o in ipairs(opts or {}) do
            if o.kind == "skill" and o.skill == "Graft" then
                row = o
            end
        end
        if not row then
            for _, o in ipairs(opts or {}) do
                print(o.kind, o.skill, o.label, o.text)
            end
        end
        assert.is_table(row, "PRECONDITION: a Graft row")
        local want = 'allies within 3" that can act: ' .. AV.code("a") .. " (" .. table.concat(what.a, ", ") .. ")"
        assert.truthy(row.text:find(want, 1, true), row.text)
        assert.truthy(row.text:find("an attack", 1, true), row.text)
        assert.is_nil(row.text:find(AV.code("far"), 1, true), row.text)
    end)
end)

-- =====================================================================
-- M23 (008 p1): GAINS / BEST SHOTS carry the kill plan's COULD-be-blanked figure (Chimer Improvement: "During this
-- activation, an ally gains Resistance 2"), seen played with a copy to come and the echo for it.
-- =====================================================================
describe("S361 M23: GAINS / BEST SHOTS name a seen Chimer Improvement that could blank the attack", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(played, echo)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3)
        activate("m")
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = played and { ["Chimer Improvement"] = 1 } or {} }
        State.players.player2.echo = echo
        local ids = { "e", "m" }
        local r = AV.shot_rows("player1", ids)
        return AV, r, AV.gains("player1", ids, r), AV.best_shots("player1", ids, r)
    end

    it("M23. seen played, echo 5: the row, GAINS and BEST SHOTS carry the blanked kill", function()
        local AV, r, g, bs = rows(true, 5)
        assert.is_table(r[1], "PRECONDITION: a shot row")
        local note = (r[1].notes or {})[1]
        assert.is_string(note, AV.json(r[1]))
        local want = "COULD be blanked: the enemy's Chimer Improvement (seen played, a copy to come; its echo 5, the "
            .. "card 3) gives "
            .. AV.code("e")
            .. " Resistance 2 in this activation: kill "
        assert.truthy(note:find(want, 1, true), note)
        local k1 = tonumber(note:match("kill (%d+)%%$"))
        assert.is_true(k1 < r[1].kill, note .. " vs " .. tostring(r[1].kill))
        assert.are.same(r[1].notes, g[1].notes)
        assert.are.same(r[1].notes, bs.shots[1].notes)
        assert.truthy(bs.legend:find(want, 1, true), bs.legend)
    end)

    it("M23 control. not seen played, or no echo for it: no note", function()
        local _, r = rows(false, 5)
        assert.is_nil(r[1].notes)
        teardown()
        fresh()
        _, r = rows(true, 2)
        assert.is_nil(r[1].notes)
    end)
end)

-- =====================================================================
-- M27 (010 p1): a Tempest Scepter bearer's shot rows name the own units on the line (Tempest Scepter: every unit on
-- the line between the bearer and its target is attacked too, allies included).
-- =====================================================================
describe("S361 M27: GAINS / BEST SHOTS of a Tempest Scepter bearer name its own units on the line", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(mid_owner)
        card_unit("a", "player1", { -3, 1, 0 }, "Deadeye Archer")
        card_unit("t", "player2", { 3, 1, 0 }, MASHR)
        card_unit("mid", mid_owner, { 0, 1, 0.2 }, MASHR)
        State.units.a.attachments = { "Tempest Scepter" }
        activate("a")
        local AV = view("player1")
        local ids = { "a", "mid", "t" }
        local r = AV.shot_rows("player1", ids)
        local row = nil
        for _, x in ipairs(r) do
            if x.unit == AV.code("a") and x.target == AV.code("t") and x.kind == "ranged" then
                row = x
            end
        end
        return AV, row, AV.gains("player1", ids, r)
    end

    it("M27. an own unit on the line: named YOURS with its hp", function()
        local AV, row, g = rows("player1")
        assert.is_table(row, "PRECONDITION: a ranged row on t")
        assert.are.same({ "mid" }, AV.tempest_line("a", "t"), "PRECONDITION: the line")
        local note = (row.notes or {})[1]
        assert.is_string(note, AV.json(row))
        assert.truthy(
            note:find("TEMPEST SCEPTER: the shot also attacks YOUR " .. AV.code("mid") .. " (hp 6", 1, true),
            note
        )
        assert.is_table(g[1].notes)
    end)

    it("M27 control. an enemy on the line: no own-unit note", function()
        local _, row = rows("player2")
        assert.is_table(row, "PRECONDITION: a ranged row on t")
        assert.is_nil(row.notes)
    end)
end)

-- =====================================================================
-- M26 (003 p2): the deploy list's self-probe budget is shared per staged unit, so the third staged unit's points are
-- checked for ways out too ("its check budget is spent" fell on it alone).
-- =====================================================================
describe("S361 M26: every staged unit's listed points get their ways-out check", function()
    before_each(fresh)
    after_each(teardown)

    it("M26. three staged units, every probe boxed in: each unit has a checked point", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = {
            staged = { player1 = { { card_name = MASHR }, { card_name = MASHR }, { card_name = RAIDER } } },
        }
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local AV = view("player1")
        local vm0, n = AV.vm, 0
        AV.vm = function(uid, dest)
            if uid == "__ab_deploy_probe" then
                n = n + 1
                return { valid = false }
            end
            return vm0(uid, dest)
        end
        local checked = {}
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "place" and not tostring(o.text):find("not checked in this list", 1, true) then
                checked[o.staged_idx] = true
            end
        end
        assert.is_true(checked[1] and checked[2] and checked[3] or false, AV.json(checked))
        assert.is_true(n <= 3 * AV.SELF_PROBE_SHARE, "move checks " .. n)
    end)
end)

-- =====================================================================
-- M33 (010 p2, 018 p1): each push / pull landing says whether the attacker (the active unit, an attack left) can
-- attack the target again from there, and why not.
-- =====================================================================
describe("S361 M33: a push landing says whether the attacker can attack the target again", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 1.6 }, MASHR)
        activate("a")
        State.current_activation.ap_remaining = 1
        local AV = view("player1")
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "a", target_id = "t", max_inches = 5, pending_damage = 1 },
        }
        return AV, d
    end

    it("M33. a landing still in melee: 'can attack E1 again from there (melee, without moving)'", function()
        local AV, d = board()
        local s = AV.forced_landing_facts(d, "push", { 0, 1.1, 1.7 })
        local want = AV.code("a") .. " can attack " .. AV.code("t") .. " again from there (melee, without moving)"
        assert.truthy(s:find(want, 1, true), s)
    end)

    it(
        "M33. a landing out of every reach (1 AP, SPD 6, 28\" away): 'cannot ... (melee: <the check's reason>)'",
        function()
            local AV, d = board()
            local s = AV.forced_landing_facts(d, "push", { 0, 1.1, 30 })
            local want = AV.code("a") .. " cannot attack " .. AV.code("t") .. " again from there (melee: "
            assert.truthy(s:find(want, 1, true), s)
        end
    )

    it("M33 control. no attack left (0 AP): no such clause", function()
        local AV, d = board()
        State.current_activation.ap_remaining = 0
        local s = AV.forced_landing_facts(d, "push", { 0, 1.1, 1.7 }) or ""
        assert.is_nil(s:find("again", 1, true), s)
    end)
end)

-- =====================================================================
-- M38 (002 p2, 022): a move-toward row's tail tests a charge from the landing too (the charge door's own landing
-- search), and a skill's free position prompt gives the unit's base radius.
-- =====================================================================
describe("S361 M38: a move's landing says when a charge from there is legal", function()
    before_each(fresh)
    after_each(teardown)

    it("M38. no attack from the landing, a charge is: said", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 10 }, MASHR)
        activate("m")
        local AV = view("player1")
        assert.is_false((AV.attack_ok_from("m", "e", { 0, 1.1, 4 }, "melee")), "PRECONDITION: no melee from there")
        local s = AV.goal_left_words("m", 0, 4, "e", nil)
        local want = "no attack on it from there passes the attack check, but a charge on "
            .. AV.code("e")
            .. " from there is legal (2 AP; 2 left after the move)"
        assert.truthy(s:find(want, 1, true), s)
        -- S362 (review M-b): a paid 1-AP move to the landing leaves 1 AP: no charge said
        local s2 = AV.goal_left_words("m", 0, 4, "e", nil, 1)
        assert.is_nil(s2:find("a charge on", 1, true), s2)
        assert.are.same({ 0, 1, 0 }, State.units.m.position, "the probe is put back")
    end)

    it("M38 control. a landing beyond charge reach: the plain words", function()
        card_unit("m", "player1", { 0, 1, -30 }, MASHR)
        card_unit("e", "player2", { 0, 1, 10 }, MASHR)
        activate("m")
        local AV = view("player1")
        local s = AV.goal_left_words("m", 0, -20, "e", nil)
        assert.truthy(s:find("no attack on it from there passes the attack check)", 1, true), s)
    end)
end)

local NARTAK = "Nar'Tak Bluebane" -- Disruptor 4: "During this unit's activation and the activation of enemies within 3
-- inches, spells your opponents play cost 4 more echo"

-- =====================================================================
-- M41 (004 p1, 007): Disruptor is said in prices: an X spell's amounts at the engine's price, and an enemy channel's
-- cast line with the price it paid.
-- =====================================================================
describe("S361 M41: Disruptor in an X spell's amounts and in an enemy's cast line", function()
    before_each(fresh)
    after_each(teardown)

    it("M41. Decimation's X amounts beside an enemy Disruptor: 'costs X + 4'", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("n", "player2", { 0, 1, 1.6 }, NARTAK)
        activate("m")
        State.players.player1.echo = 17
        local AV = view("player1")
        assert.are.equal(5, Spells.get_echo_cost("player1", "Liastrum Decimation"), "PRECONDITION: X 1 + Disruptor 4")
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player1",
            context = { card_name = "Liastrum Decimation", options = { 1, 7, 13 } },
        }
        local rows = AV.full_options({ pk = "player1", decision = d })
        local t = nil
        for _, o in ipairs(rows) do
            if type(o.send) == "table" and o.send.card_name == 7 then
                t = o.text
            end
        end
        assert.are.equal("costs 11 (X 7 + 4 Disruptor (" .. AV.code("n") .. "))", t)
    end)

    it("M41 control. no Disruptor near: the amounts carry no price", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("n", "player2", { 0, 1, 12 }, NARTAK)
        activate("m")
        local AV = view("player1")
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player1",
            context = { card_name = "Liastrum Decimation", options = { 1, 7 } },
        }
        for _, o in ipairs(AV.full_options({ pk = "player1", decision = d })) do
            assert.is_nil(o.text and o.text:find("costs", 1, true))
        end
    end)

    it("M41. an enemy channel cast beside the seat's Disruptor: its price", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("e")
        local AV = view("player1")
        AV.C.log = {}
        AV.spell_cast_line({ player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = {} })
        local line = AV.C.log[#AV.C.log]
        assert.truthy(line:find("(price 6: printed 2 + 4 Disruptor (" .. AV.code("n") .. "))", 1, true), line)
    end)

    it("M41 control. an enemy channel with no surcharge: no price", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        activate("e")
        local AV = view("player1")
        AV.C.log = {}
        AV.spell_cast_line({ player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = {} })
        assert.is_nil(AV.C.log[#AV.C.log]:find("price", 1, true))
    end)
end)

-- =====================================================================
-- M42 (012 p1): an action-granting spell in hand (Adrenaline Rush: "An ally performs an action or uses an ability that
-- costs 1AP") is named in the not-counted tail with how it reaches: a granted move, then the unit's own attack.
-- =====================================================================
describe("S361 M42: Adrenaline Rush in the not-counted tail says how it reaches", function()
    before_each(fresh)
    after_each(teardown)

    it("M42. in hand, echo for it: named with the move-then-attack words", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 30 }, MASHR)
        State.players.player1.hand = { "Adrenaline Rush", "Valorous Command" }
        State.players.player1.echo = 3
        local AV = view("player1")
        local w = AV.attack_grant_words("player1")
        assert.truthy(
            w:find(
                "Adrenaline Rush (in your hand; an ally's 1-AP action: a granted move, then its own charge or attack)",
                1,
                true
            ),
            w
        )
        assert.truthy(w:find("Valorous Command (in your hand)", 1, true), w)
    end)
end)

-- =====================================================================
-- M44 (Lua half, 014 p2): a carrier's hit row marks damage its own side caused (`self`), by the console's judge
-- (AB.enemy_caused, scripts/agent_bridge/bridge.lua; the view alone has none): core.py skips such a row.
-- =====================================================================
describe("S361 M44: a carrier's own-side damage is marked self in its hit row", function()
    before_each(fresh)
    after_each(teardown)

    local function hit(AV, judge)
        card_unit("c", "player1", { 0, 1, 0 }, MASHR)
        State.units.c.attachments = { "Fang of the Damned" }
        assert.are.equal("relic", (CARD_DB["Fang of the Damned"] or {}).card_type, "PRECONDITION: a relic")
        AV.enemy_caused = judge
        AV._hits = { seq = 0, list = {} }
        AV.note_hit_source({ target_id = "c", amount = 3 })
        AV.note_hit({ target_id = "c", amount = 3 })
        return AV.quiet_carriers_hit("player1")
    end

    it("M44. the judge says its own side caused it: self = true", function()
        local rows = hit(view("player1"), function(tid, _ctx, amount)
            assert.are.equal("c", tid)
            assert.are.equal(3, amount)
            return false
        end)
        assert.are.equal(1, #rows)
        assert.is_true(rows[1].self)
    end)

    it("M44 control. the enemy caused it, or no judge (the mod): no mark", function()
        local rows = hit(view("player1"), function()
            return true
        end)
        assert.is_nil(rows[1].self)
        teardown()
        fresh()
        rows = hit(view("player1"), nil)
        assert.is_nil(rows[1].self)
    end)
end)

-- =====================================================================
-- M7 leftover (018 p2): the single denier's own entry in the HUSKS line carries the "COULD be moved by" note
-- (Telekinesis: "Place a unit anywhere within 5 inches of its current position ignoring obstacles.").
-- =====================================================================
describe("S361 M7: the lone denier's own HUSKS entry says it could be moved", function()
    before_each(fresh)
    after_each(teardown)

    local function board(list)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("f", "player2", { 0, 1, 1.8 }, MASHR)
        State.players.player1.mastery = 22
        State.players.player2.mastery = 30
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.echo = 5
        local AV = view("player1")
        enemy_list(AV, list)
        local hv = {
            {
                id = "husk_6",
                mine = {},
                deny_mine = {},
                theirs = { AV.code("f") },
                deny_theirs = { AV.code("m") .. ' (within 1" of it now)' },
            },
        }
        local rc = AV.race("player1", { "m", "f" }, hv)
        return AV, rc, hv
    end

    it(
        "M7. the denier's entry: '...; M1 COULD be moved by Telekinesis (...): the enemy's claim takes it to 40'",
        function()
            local AV, rc, hv = board({ "Telekinesis", "Telekinesis", "Healing Light" })
            assert.is_table(rc.me.claim_one_denier, "PRECONDITION: the alarm")
            assert.are.equal(
                AV.code("m")
                    .. ' (within 1" of it now); '
                    .. AV.code("m")
                    .. " COULD be moved by Telekinesis (their list, 2 to come): the enemy's claim takes it to 40",
                hv[1].deny_theirs[1]
            )
        end
    )

    it("M7 control. nothing moves it: the entry unchanged", function()
        local AV, _, hv = board({ "Healing Light" })
        assert.are.equal(AV.code("m") .. ' (within 1" of it now)', hv[1].deny_theirs[1])
    end)
end)

-- =====================================================================
-- M47 (001): Thunderous Devastation's push prompt gives the damage dealt beside the scored damage ("X is equal to the
-- damage dealt by that attack"; owner ruling 2026-12-24: always the damage dealt). M48 (001 p1): a push whose every
-- distance moves the target 0" is one answer, "no push", with why.
-- =====================================================================
describe("S361 M47 / M48: the push prompt's dealt damage, and a push that moves nothing", function()
    before_each(fresh)
    after_each(teardown)

    local function devast_handler(aid)
        Events.on("on_attack_resolved", function() end, { source_id = "spell:thunderous_devastation:" .. aid })
    end

    it(
        "M47. 15 scored, 7 dealt, the defender on 1 with Persist: 'dealt 7 (15 rolled, Persist left it on 1)'",
        function()
            card_unit("a", "player1", { 0, 1, 0 }, MASHR)
            card_unit("t", "player2", { 0, 1, 1.6 }, MASHR, 1, { { name = "Persist", level = 1 } })
            devast_handler("a")
            local AV = view("player1")
            AV.note_damage(
                "t",
                { source = "attack", source_unit_id = "a", source_context = { attack = { damage = 15 } } }
            )
            local d = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "a", target_id = "t", max_inches = 7 },
            }
            local s = AV.CHOICE_INFO.knockback_decision({ pk = "player1", decision = d }, d, d.context)
            assert.truthy(
                s:find(
                    "(X = the damage that attack dealt; dealt 7 (15 rolled, Persist left it on 1); not a Knockback)",
                    1,
                    true
                ),
                s
            )
        end
    )

    it("M47 control. no record of a larger score: the words as before", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 1.6 }, MASHR)
        devast_handler("a")
        local AV = view("player1")
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "a", target_id = "t", max_inches = 7 },
        }
        local s = AV.CHOICE_INFO.knockback_decision({ pk = "player1", decision = d }, d, d.context)
        assert.truthy(s:find("(X = the damage that attack dealt; not a Knockback)", 1, true), s)
    end)

    it("M48. a target against the board edge: one row, 'no push', with why", function()
        card_unit("a", "player1", { 0, 1, 12.5 }, MASHR)
        card_unit("t", "player2", { 0, 1, 14.2 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "a", target_id = "t", max_inches = 3, pending_damage = 1 },
        }
        local st = Movement.forced_move_stop("t", 0, 1, 3)
        assert.is_true((tonumber(st.distance_inches) or 9) < 0.05, "PRECONDITION: the edge stops it: " .. AV.json(st))
        local rows = AV.full_options({ pk = "player1", decision = d })
        assert.are.equal(1, #rows, AV.json(rows))
        assert.are.equal("no push", rows[1].label)
        assert.truthy(
            rows[1].text:find('every push distance (1-3") moves ' .. AV.code("t") .. ' 0"', 1, true),
            rows[1].text
        )
    end)

    it("M48 control. room to push: the distances listed", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("t", "player2", { 0, 1, 1.6 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "knockback_decision",
            player_key = "player1",
            context = { attacker_id = "a", target_id = "t", max_inches = 3, pending_damage = 1 },
        }
        assert.is_true(#AV.full_options({ pk = "player1", decision = d }) > 1)
    end)
end)

-- =====================================================================
-- Wording rows: M32, M34, M37, M50, M51, M52, M56, M57, M58, M60.
-- =====================================================================
describe("S361 wording rows", function()
    before_each(fresh)
    after_each(teardown)

    it('M32. Telekinesis lists points at 4.9" by its own check, the centre-to-centre measure said', function()
        card_unit("m", "player1", { -10, 1, -10 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local pf = Spells.DEFINITIONS["Telekinesis"].target_slots[2].position_filter
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                card_name = "Telekinesis",
                unit_id = "e",
                check = function(p)
                    return pf(p, { "e" })
                end,
            },
        }
        local far = nil
        for _, o in ipairs(AV.full_options({ pk = "player1", decision = d }) or {}) do
            if tostring(o.label):find('point 4.9" from', 1, true) then
                far = o
            end
        end
        assert.is_table(far)
        assert.truthy(far.label:find('(centre to centre; Telekinesis allows at most 5.0")', 1, true), far.label)
        assert.is_true((pf(far.send.destination, { "e" })), "the engine's own check takes it")
    end)

    local function catalyst_d()
        return {
            type = "catalyst",
            player_key = "player1",
            context = { card_name = "Twin Flames", cost = 2, reduced_cost = 0, unit_id = "c", echo = 3 },
        }
    end

    it("M34. a Catalyst prompt after a Runefold pick: '2 +1 Runefold = 3 -> 1'", function()
        card_unit("c", "player1", { 0, 1, 0 }, MASHR)
        activate("c")
        State.players.player1.discard = { "Twin Flames" }
        local AV = view("player1")
        AV.options({ pk = "player1", kind = "decision", decision = { type = "runefold_pick", player_key = "player1" } })
        local rows = AV.full_options({ pk = "player1", decision = catalyst_d() })
        assert.truthy(rows[1].label:find("Twin Flames costs 2 +1 Runefold = 3 -> 1", 1, true), rows[1].label)
    end)

    it("M34 control. no Runefold pick seen, or the card in hand: the plain price", function()
        card_unit("c", "player1", { 0, 1, 0 }, MASHR)
        activate("c")
        State.players.player1.discard = { "Twin Flames" }
        local AV = view("player1")
        local rows = AV.full_options({ pk = "player1", decision = catalyst_d() })
        assert.truthy(rows[1].label:find("Twin Flames costs 2 -> 0", 1, true), rows[1].label)
        AV.options({ pk = "player1", kind = "decision", decision = { type = "runefold_pick", player_key = "player1" } })
        State.players.player1.hand = { "Twin Flames" }
        rows = AV.full_options({ pk = "player1", decision = catalyst_d() })
        assert.truthy(rows[1].label:find("Twin Flames costs 2 -> 0", 1, true), rows[1].label)
    end)

    it("M60 (B28). a refreshed Catalyst bearer that is not active: exhausting it costs its activation", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("c", "player1", { 2, 1, 0 }, MASHR)
        activate("a")
        local AV = view("player1")
        local d = catalyst_d()
        local s = AV.CHOICE_INFO.catalyst({ pk = "player1", decision = d }, d, d.context)
        assert.truthy(
            s:find(AV.code("c") .. " is refreshed and has not activated this round: exhausting it means", 1, true),
            s
        )
        State.units.c.exhausted = true
        s = AV.CHOICE_INFO.catalyst({ pk = "player1", decision = d }, d, d.context)
        assert.is_nil(s:find("is refreshed", 1, true), s)
    end)

    it("M37. Mastercraft's note: a first ally carrying a relic says the relic moves", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.units.m.attachments = { "Fang of the Damned" }
        State.players.player1.hand = { "Jonru's Mastercraft" }
        local AV = view("player1")
        local jn = AV.jonru_notes("player1")
        local n = jn and jn["Jonru's Mastercraft"]
        assert.is_string(n)
        assert.truthy(
            n:find(AV.code("m") .. " carries Fang of the Damned: it moves to the new unit (no husk, no -10)", 1, true),
            n
        )
    end)

    it("M50. Choice of Brutality's keep prompt names the top two cards", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.deck = { "Adrenaline Rush", "Adrenaline Rush", "Healing Light" }
        local AV = view("player1")
        assert.are.equal(2, AV.DECK_TAKE["Choice of Brutality"].peek)
        local top = AV.peek_top("player1", 2)
        assert.are.equal(2, #top)
    end)

    it("M51. the seat's own spell below the one a window answers", function()
        local AV = view("player1")
        ResolutionStack._stack = {
            { type = "spell", source_id = "Demanifest", context = { player_key = "player1" } },
            { type = "spell", source_id = "For Hate's Sake", context = { player_key = "player2" } },
        }
        assert.are.same({ "Demanifest" }, AV.own_spells_below("player1", "For Hate's Sake"))
        assert.are.same({}, AV.own_spells_below("player2", "For Hate's Sake"))
        ResolutionStack._stack = {}
    end)

    it("M52. Runefold / Spell Recall leave out a unique spell, said", function()
        State.players.player1.discard = { "Liastrum Decimation", "Twin Flames" }
        local AV = view("player1")
        assert.are.equal("Liastrum Decimation (unique)", AV.rank_left_out({ "player1" }))
        State.players.player1.discard = { "Twin Flames" }
        assert.is_nil(AV.rank_left_out({ "player1" }))
    end)

    it("M56. a hit turned into a graze is logged with the damage dealt", function()
        card_unit("a", "player2", { 0, 1, 0 }, MASHR)
        card_unit("t", "player1", { 0, 1, 1.6 }, MASHR)
        local AV = view("player1")
        AV.C.log = {}
        AV.note_graze_conversion({
            attacker_id = "a",
            target_id = "t",
            result = { converted_to_graze = true, damage = 3, dealt_to = { t = 1 } },
        })
        assert.are.equal("[Disembody] the hit of \1a\1 on \1t\1 became a graze: 1 dealt", AV.C.log[#AV.C.log])
        AV.note_graze_conversion({ attacker_id = "a", target_id = "t", result = { damage = 3 } })
        assert.are.equal(1, #AV.C.log, "a plain hit: no line")
    end)

    it("M57. 'odds ... with Rushdown' is modelled: a charge, then one melee on a hit", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("n")
        local AV = view("player1")
        local s = AV.odds("n", "e", "Rushdown").text
        assert.truthy(s:find("with Rushdown (2 AP): a charge, then one melee attack if the charge hits", 1, true), s)
        assert.is_nil(s:find("not in the attack model", 1, true), s)
    end)

    it("M58. Deadly Bargain at an echo that pays for no Spirit: said", function()
        local spirit = nil
        for name, c in pairs(CARD_DB) do
            if
                c.card_type == "unit"
                and EffectRegistry.card_has_subtype(c, "Spirit")
                and (tonumber(c.echo_cost) or 0) > 0
            then
                spirit = spirit or name
            end
        end
        assert.is_string(spirit, "PRECONDITION: a Spirit unit card")
        State.players.player1.hand = { "Deadly Bargain", spirit }
        State.players.player1.echo = 2
        local AV = view("player1")
        local n = AV.bargain_no_spirit_note("player1")
        assert.truthy(tostring(n):find("no Spirit offered: your echo after this cast (0) pays for none", 1, true), n)
        State.players.player1.echo = 30
        assert.is_nil(AV.bargain_no_spirit_note("player1"))
    end)

    it("M60 (B27). Single Minded with no attack from here names the nearest enemy and why", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        local AV = view("player1")
        local s = AV.single_minded_note("m")
        assert.truthy(s:find("where it stands now: none (nearest enemy " .. AV.code("e") .. ", ", 1, true), s)
    end)

    it("M60 (B23). the enemy casts while the seat's Bloodboil has no card to discard", function()
        local holder = nil
        for name, c in pairs(CARD_DB) do
            for _, sk in ipairs(c.skills or {}) do
                if sk.name == "Bloodboil" then
                    holder = holder or name
                end
            end
        end
        assert.is_string(holder, "PRECONDITION: a Bloodboil legacy")
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        State._legacy_effects = { player1 = { holder } }
        activate("e")
        State.players.player1.hand = {}
        local AV = view("player1")
        AV.C.log = {}
        AV.spell_cast_line({ player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = {} })
        local line = AV.C.log[#AV.C.log]
        assert.truthy(
            line:find("your Bloodboil is not offered: it discards a card, and your hand is empty", 1, true),
            line
        )
        State.players.player1.hand = { "Healing Light" }
        AV.spell_cast_line({ player_key = "player2", card_name = "Twin Flames", card_type = "channel", targets = {} })
        assert.is_nil(AV.C.log[#AV.C.log]:find("Bloodboil", 1, true))
    end)

    it("M60 (B24). a shot on a Persist-ready target says what Persist does to the kill", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 1, { { name = "Persist", level = 1 } })
        activate("m")
        State.current_activation.ap_remaining = 1 -- one attack: Persist decides it
        local AV = view("player1")
        local r = AV.shot_rows("player1", { "e", "m" })
        assert.is_table(r[1])
        local note = table.concat(r[1].notes or {}, " | ")
        assert.truthy(
            note:find(AV.code("e") .. "'s Persist is ready: lethal damage lets its owner exhaust it", 1, true),
            note
        )
    end)
end)

-- =====================================================================
-- M43 (014 p1): 'move to reach E4 <kind>' whose spot search was refused on a tall-block overlap answers with the
-- nearest toward point when the move check and the attack check both take it (it was only named in the refusal).
-- =====================================================================
describe("S361 M43: the toward point that passes both checks is the reach spot", function()
    before_each(fresh)
    after_each(teardown)

    local function board(px)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.attack_spot = function()
            return nil, "destination overlaps the tall block @(2,0) r1 of Astarian Pathways"
        end
        AV.toward = function()
            return { x = px, z = 0, moved = math.abs(px), left = 0.2 }
        end
        return AV
    end

    it("M43. the point passes the move and the melee check: returned as the spot", function()
        local AV = board(3.6)
        assert.is_true((AV.attack_ok_from("m", "e", { 3.6, 1.1, 0 }, "melee")), "PRECONDITION: melee from there")
        local rp = AV.reach_point("m", "e")
        assert.is_nil(rp.error, rp.error)
        assert.are.equal("melee", rp.attack_type)
        assert.is_true(math.abs(rp.x - 3.6) < 0.25, AV.json(rp))
    end)

    it("M43 control. no attack from the toward point: the refusal stands, the point named", function()
        local AV = board(1)
        local rp = AV.reach_point("m", "e")
        assert.is_string(rp.error)
        assert.truthy(rp.error:find("no attack on it from there (the attack check refuses it)", 1, true), rp.error)
    end)
end)
