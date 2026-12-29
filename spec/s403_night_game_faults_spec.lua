-- S403: the possible rules-engine faults and view gaps of the planeval15 night games (wave 1, REPORT_w1.md). Every
-- fixture unit is a REAL CARD_DB row. Rules text relied on is quoted at each block.
--
--   E1a 016: Twin Flames + Empower Spell on a Resistance 2 target took 0: "whenever a unit SUFFERS damage from a spell
--       you play, it suffers 1 extra damage" (Empower Spell); a hit the target's reductions take to 0 suffers none
--       (the engine's standing reading, S69 ADJ-1; December FAQ p19 ANDRAVON + Frailty: "If the damage is fully
--       prevented, does the unit still suffer the extra damage from Frailty? A: No."). Pinned, unchanged.
--   E1b 016: a Runefold Twin Flames charged 2 after a charge onto Arcane terrain (Starcast Halls: "channels you play
--       cost 1 fewer echo while that ally is on this terrain"; Runefold Acquisition: "by spending 1 extra echo"):
--       2 + 1 - 1 = 2, the engine right; the view now names the parts.
--   E3  016: no Convoke Fallen: Mashr's owner had no Fallen unit of its rank or lower left in the deck (CF-b: no
--       prompt). Pinned: a Twin Flames kill with one in the deck raises the prompt.
--   E5  004: "[OPP] cleave_attack -> cleave M3" was Rushdown's extra attack ("If it scores a hit, it may perform a
--       melee attack after the charge resolves"), raised on the cleave_attack prompt; the line now names Rushdown.
--   E6  004: Everlasting Heart (Max Health 5) + Intemerate Charm (Max Health 5) on Nar'Tak (hp 16): 21. Rulebook (game
--       rules 6): "If a unit has the same ability twice ... only the instance with the highest modifier applies."
--   E7  013: a natural 1 Focused Blast ("deals 5 extra damage") dealt 1 + 5; the roll line now names the 5.
--   E8a 005: a relic carrier's defeat cost its owner 10 mastery with no chat line; now one line says it.
--   E8b 005: a refused move's "nearest legal point" now says that point's own path length.
--   E4  021: the Soul Tethering prompt at Morrida's activation: the card is picked first, the basic Fallen ally next.
--   V1  a later leg of a walk that leaves a husk's 1" an earlier leg entered: said ("passes through").
--   V2  a later leg's exposure stop compares the landing with where the unit really stands.
--   V4  Rush of Salvation points: each says its distance from the defender; the defender's points first.
--   V5  Demand Spell: the decline figure is labelled an estimate; the decline row's figures are before reductions.
--   V8  a large base is on the unit line.
--   V10 'move to reach' on an open line moves only as far as the attack needs.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S403_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local POLINORE = "Polinore, Prime Archivist" -- Empower Spell
local DEAD = "Dead-at-Arms" -- basic Fallen, hp 10
local DEATHSINGER = "Masarin Deathsinger" -- no reduction
local MASHR = "Mashr" -- Convoke Fallen, basic, hp 6
local CORPSE = "Stitched Corpse" -- basic Fallen
local NARTAK = "Nar'Tak Bluebane" -- hp 16, Rushdown
local ATHAN = "Athan, Prime Decimator" -- Focused Blast, rng 12
local XBOW = "Citadel Crossbowman"
local MORRIDA = "Countess Morrida Umberland"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
end

local lines = {}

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
    ConvokeFallen.register()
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
    lines = {}
    stub(_G, "printToAll", function(m)
        lines[#lines + 1] = tostring(m)
    end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "hide_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "discard_hand_card_by_name", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
    keep(Terrain, "get_terrain_with_skill")
    keep(Combat, "apply_damage")
    keep(Combat, "process_defeat")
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
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Actions._start_drain = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function set_order(owner)
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    State.initiative = owner
end

local function activate(uid)
    set_order(State.units[uid].owner)
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function said(s)
    local n = 0
    for _, l in ipairs(lines) do
        if l:find(s, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function opts_of(AV, d, pk)
    return AV.options({ pk = pk or d.player_key or "player1", kind = "decision", decision = d }) or {}
end

-- =====================================================================
-- E1a. Empower Spell adds to damage a unit SUFFERS: none on a hit its Resistance takes to 0 (pinned, unchanged).
-- =====================================================================
describe("S403 E1a: Twin Flames + Empower Spell against Resistance 2 (game 016 R7)", function()
    before_each(fresh)
    after_each(teardown)

    it("E1a. the Resistance 2 target suffers 0 and gets no Empower; the other target suffers 2 + 1", function()
        card_unit("p", "player2", { 0, 1, 0 }, POLINORE)
        card_unit("a", "player1", { 6, 1, 0 }, DEAD, 3)
        card_unit("b", "player1", { -6, 1, 0 }, DEATHSINGER)
        assert.is_true((EffectRegistry.equip_attachment("a", "Helm of Wrath")))
        State.units.a.health = 3 -- at half its HP or lower: Helm of Wrath's Resistance 2 on
        assert.are.equal(0, Templates.reduced_for("a", 2), "PRECONDITION: Resistance 2 takes 2 to 0")
        activate("p")
        local hb = State.units.b.health
        Combat.apply_damage("a", 2, { source = "spell" }, function() end)
        Combat.apply_damage("b", 2, { source = "spell" }, function() end)
        assert.are.equal(3, State.units.a.health, "0 suffered: no Empower on it")
        assert.are.equal(hb - 3, State.units.b.health, "2 + 1 Empower")
        assert.are.equal(1, said("Empower Spell of Polinore, Prime Archivist: +1 spell damage to"))
    end)
end)

-- =====================================================================
-- E1b / V6. A Runefold price's parts: the printed cost, Runefold's +1, the normal price's own cut.
-- =====================================================================
describe("S403 E1b: a Runefold cast's price says its parts (game 016 R7)", function()
    before_each(fresh)
    after_each(teardown)

    local function board(arcane)
        card_unit("p", "player2", { 0, 1, 0 }, POLINORE)
        card_unit("e", "player1", { 6, 1, 0 }, DEATHSINGER)
        if arcane then
            stub(Terrain, "get_terrain_with_skill", function(uid, skill)
                if uid == "p" and skill == "Arcane" then
                    return { card_name = "Starcast Halls" }
                end
                return nil
            end)
        end
        activate("p")
        State.current_activation._runefold_available = true
        State.players.player2.discard = { "Twin Flames" }
        return view("player2")
    end

    it("E1b. on Arcane terrain: 2 printed + 1 Runefold - 1 Arcane = 2, the engine's own price", function()
        local AV = board(true)
        local ok, _, cost = Legacies.can_play_runefold("player2", "Twin Flames")
        assert.is_true(ok)
        assert.are.equal(2, cost, "the engine charges 2 + 1 - 1")
        local w = AV.runefold_price_words("player2", "Twin Flames", cost)
        assert.truthy(
            w:find("Twin Flames 2 = 2 printed + 1 Runefold Acquisition - 1 Arcane (Starcast Halls under ", 1, true),
            w
        )
        assert.is_nil(w:find("engine's price", 1, true), w)
    end)

    it("E1b control. off Arcane terrain: 2 + 1 = 3, nothing else said", function()
        local AV = board(false)
        local _, _, cost = Legacies.can_play_runefold("player2", "Twin Flames")
        assert.are.equal(3, cost)
        assert.are.equal(
            "Twin Flames 3 = 2 printed + 1 Runefold Acquisition",
            AV.runefold_price_words("player2", "Twin Flames", cost)
        )
    end)
end)

-- =====================================================================
-- E3. Convoke Fallen after a spell kill: offered when the deck holds a Fallen unit of Mashr's rank or lower.
-- =====================================================================
describe("S403 E3: Mashr defeated by Twin Flames (game 016 R6)", function()
    before_each(fresh)
    after_each(teardown)

    local function kill(deck)
        card_unit("p", "player2", { 0, 1, 0 }, POLINORE)
        card_unit("m", "player1", { 6, 1, 0 }, MASHR, 2)
        card_unit("d", "player1", { -6, 1, 0 }, DEAD)
        State.players.player1.deck = deck
        activate("p")
        Combat.apply_damage_seq({ "m", "d" }, 2, { source = "spell" }, nil, function() end)
    end

    it("E3. a basic Fallen unit in the deck: the Convoke Fallen prompt is raised", function()
        kill({ "Healing Light", CORPSE })
        local pd = State.pending_decision
        assert.is_table(pd, "a prompt is up")
        assert.are.equal("convoke_fallen", pd.type)
        assert.are.equal("player1", pd.player_key)
    end)

    it("E3 control. no Fallen unit in the deck (both Corpses out, as in 016): no prompt (CF-b)", function()
        kill({ "Healing Light", MASHR })
        local pd = State.pending_decision
        assert.is_true(pd == nil or pd.type ~= "convoke_fallen", tostring(pd and pd.type))
        assert.is_nil(State.units.m, "Mashr is gone")
    end)
end)

-- =====================================================================
-- E5. Rushdown's extra attack in the other seat's journal.
-- =====================================================================
describe("S403 E5: the [OPP] line of Rushdown's extra attack (game 004)", function()
    before_each(fresh)
    after_each(teardown)

    it("E5. a cleave_attack prompt raised by Rushdown reads 'Rushdown attack <unit>'", function()
        card_unit("n", "player2", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player1", { 1.6, 1, 0 }, DEATHSINGER)
        local AV = view("player1")
        local d = { type = "cleave_attack", player_key = "player2", context = { source = "Rushdown", unit_id = "n" } }
        local w = AV.opp_answer_text(d, "cleave t", { target_id = "t" }, "cleave t {x}")
        assert.are.equal("Rushdown attack t", w)
    end)

    it("E5 control. a real Cleave (no source) keeps its label", function()
        local AV = view("player1")
        local d = { type = "cleave_attack", player_key = "player2", context = {} }
        local w = AV.opp_answer_text(d, "cleave t", { target_id = "t" }, "cleave t")
        assert.are.equal("cleave t", w)
    end)
end)

-- =====================================================================
-- E6. Two Max Health 5 on one unit: the highest instance applies once (rulebook: the same ability twice).
-- =====================================================================
describe("S403 E6: Everlasting Heart + Intemerate Charm on Nar'Tak (game 004)", function()
    before_each(fresh)
    after_each(teardown)

    it("E6. 16 + 5 = 21, not 26", function()
        card_unit("n", "player2", { 0, 1, 0 }, NARTAK)
        assert.is_true((EffectRegistry.equip_attachment("n", "Everlasting Heart")))
        assert.are.equal(21, State.units.n.max_health)
        assert.is_true((EffectRegistry.equip_attachment("n", "Intemerate Charm")))
        assert.are.equal(21, State.units.n.max_health, "the same ability twice: the highest instance only")
    end)
end)

-- =====================================================================
-- E7. A skill attack's own extra damage is named on the roll line.
-- =====================================================================
describe("S403 E7: Focused Blast's 5 extra damage on a natural 1 (game 013 R3)", function()
    before_each(fresh)
    after_each(teardown)

    it("E7. d20 = 1: 'natural 1: 1 + 5 Focused Blast', 6 lands", function()
        card_unit("a", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("t", "player2", { 8, 1, 0 }, DEATHSINGER)
        activate("a")
        Combat._die_override = 1
        local h0 = State.units.t.health
        APSkills.use_skill("a", "Focused Blast", { "t" }, function() end)
        assert.are.equal(h0 - 6, State.units.t.health, "1 + 5 (December FAQ: named extra damage applies)")
        assert.are.equal(1, said("crit_graze, damage=6 (natural 1: 1 + 5 Focused Blast)"), table.concat(lines, " | "))
        assert.are.equal(0, said("from modifiers"), table.concat(lines, " | "))
    end)

    it("E7b. damage_note: named extras first, a remainder still called modifiers", function()
        card_unit("a", "player1", { 0, 1, 0 }, ATHAN) -- POW 5/2
        local fb = { { name = "Focused Blast", amount = 5 } }
        assert.are.equal(" (POW 5 + 5 Focused Blast)", Combat.damage_note("a", "hit", 10, fb))
        assert.are.equal(" (POW 5 + 5 Focused Blast + 2 from modifiers)", Combat.damage_note("a", "hit", 12, fb))
        assert.are.equal(" (POW 5 + 2 from modifiers)", Combat.damage_note("a", "hit", 7), "no named list: as before")
    end)
end)

-- =====================================================================
-- E8a. A relic carrier's defeat: the mastery loss is said (rules 11: "Owner loses 10 mastery").
-- =====================================================================
describe("S403 E8a: the carrier's -10 mastery is said (game 005 R2)", function()
    before_each(fresh)
    after_each(teardown)

    it("E8a. 20 -> 10, one line naming the relic and the carrier", function()
        card_unit("x", "player2", { 0, 1, 0 }, XBOW)
        State.units.x.attachments = { "Tempest Scepter" }
        State.players.player2.mastery = 20
        Combat.lose_relic_on_defeat("x", State.units.x)
        assert.are.equal(10, State.players.player2.mastery)
        assert.are.equal(
            1,
            said("loses 10 Mastery (now 10): its relic carrier Citadel Crossbowman lost Tempest Scepter (defeat)."),
            table.concat(lines, " | ")
        )
    end)

    it("E8a control. nothing to lose (mastery 0): no line", function()
        card_unit("x", "player2", { 0, 1, 0 }, XBOW)
        State.units.x.attachments = { "Tempest Scepter" }
        Combat.lose_relic_on_defeat("x", State.units.x)
        assert.are.equal(0, said("Mastery (now"), table.concat(lines, " | "))
    end)
end)

-- =====================================================================
-- E8b. A refused move's nearest point says its own path from where the unit stands.
-- =====================================================================
describe("S403 E8b: a refused move's nearest point and its path (game 005 #63)", function()
    before_each(fresh)
    after_each(teardown)

    it('E8b. 12" away at SPD 6: the nearest point is about 6" by path, said with the speed', function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local r = AV.query({ op = "check_move", unit = AV.code("m"), target = { 0, 12 } })
        assert.is_false(r.valid, AV.json(r))
        assert.truthy(r.reason:find("nearest legal point toward it", 1, true), r.reason)
        local len = tonumber(r.reason:match('; that point is ([%d%.]+)" by path from where ' .. AV.code("m")))
        assert.truthy(len and len <= 6.05 and len >= 5, r.reason)
        assert.truthy(r.reason:find('stands (within its 6")', 1, true), r.reason)
    end)
end)

-- =====================================================================
-- E4. Soul Tethering at the active Seeker's activation: the ally is picked next, from the basic Fallen allies.
-- =====================================================================
describe("S403 E4: the Soul Tethering prompt names who can gain the ability (game 021)", function()
    before_each(fresh)
    after_each(teardown)

    it("E4. Morrida active, a Stitched Corpse ally: the step, the allies, and Morrida not among them", function()
        card_unit("mo", "player1", { 0, 1, 0 }, MORRIDA)
        card_unit("c", "player1", { 4, 1, 0 }, CORPSE)
        activate("mo")
        local AV = view("player1")
        local ctx = { discardable = { CORPSE }, allies = { "c" }, entries = { { label = CORPSE, name = CORPSE } } }
        local w = AV.CHOICE_INFO.soul_tethering({ pk = "player1" }, { type = "soul_tethering" }, ctx)
        assert.truthy(w:find("this step picks the basic Fallen card from your hand to discard", 1, true), w)
        assert.truthy(w:find("picked at the next step", 1, true), w)
        assert.truthy(w:find(AV.code("c") .. " (Stitched Corpse", 1, true), w)
        assert.truthy(
            w:find("the active unit " .. AV.code("mo") .. " (Countess Morrida Umberland) is not one of them", 1, true),
            w
        )
    end)
end)

-- =====================================================================
-- V1. A later leg that leaves a husk's 1" an earlier leg entered.
-- =====================================================================
describe("S403 V1: a walk that passes through a husk's 1\"", function()
    before_each(fresh)
    after_each(teardown)

    local function check(start_z)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 0, 1, start_z }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local r = Movement.base_radius_of(State.units.m)
        local fz = hr + r + 0.3
        return AV.query({ op = "check_move", unit = AV.code("m"), target = { 0, fz + 5 }, from = { 0, fz } }), AV
    end

    it("V1. the walk starts outside, its first move ends inside, the second leaves: 'passes through'", function()
        local res, AV = check(-7)
        assert.is_true(res.valid, AV.json(res))
        local w = tostring(res.warning)
        assert.truthy(w:find('passes through husk_1\'s 1" (the earlier move ends 0.3" from it', 1, true), w)
        assert.is_nil(w:find("leaves husk_1's 1\"", 1, true), w)
    end)

    it("V1 control. the walk starts inside it: 'leaves', not 'passes through'", function()
        local hr = Endgame.husk_radius({ position = { 0, 1, 0 } })
        local res, AV = check(-(hr + 0.9))
        assert.is_true(res.valid, AV.json(res))
        local w = tostring(res.warning)
        assert.truthy(w:find("leaves husk_1's 1\"", 1, true), w)
        assert.is_nil(w:find("passes through", 1, true), w)
    end)
end)

-- =====================================================================
-- V2. A later leg's exposure stop: "where it stands now" is the unit's real position.
-- =====================================================================
describe("S403 V2: a later leg's exposure figure 'where it stands now'", function()
    before_each(fresh)
    after_each(teardown)

    it("V2. the walk's start is read, not the earlier leg's end", function()
        card_unit("m", "player1", { 3, 1, 4 }, MASHR, 1) -- put at the earlier leg's end, as check_move `from` does
        card_unit("e", "player2", { 12, 1, 12 }, MASHR)
        activate("m")
        local AV = view("player1")
        local asked = {}
        AV.exposure = function(_, x, z)
            asked[#asked + 1] = x and string.format("%g,%g", x, z) or "here"
            if x and math.abs(x - 5) < 0.01 then
                return { hp = 1, now = { pkill = 0.8, mean = 5 }, text = "EXPOSURE M1 at (5,5): ..." }
            end
            return { hp = 1, now = { pkill = 0.1, mean = 0.5 }, text = "EXPOSURE M1: ..." }
        end
        AV._walk_from = { uid = "m", pos = { -3, 1, -3 } }
        local st = AV.exposure_stop("m", { 5, 1.1, 5 }, 0, { kind = "move", from_leg = true })
        AV._walk_from = nil
        assert.is_table(st)
        assert.truthy(st.text:find("(where it stands now, at (-3,-3): kill 10% this round", 1, true), st.text)
        assert.truthy(table.concat(asked, " "):find("-3,-3", 1, true), table.concat(asked, " "))
    end)
end)

-- =====================================================================
-- V4. Rush of Salvation ("as long as it finishes that action nearby the defender"): every point's distance from the
-- defender, the defender's points first.
-- =====================================================================
describe("S403 V4: Rush of Salvation points by the defender", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "V4. the defender's points first; the rings round the moved ally say their distance from the defender",
        function()
            card_unit("a", "player2", { 0, 1, -4 }, MASHR) -- the attacker
            card_unit("d", "player1", { 0, 1, 0 }, MASHR) -- the defender
            card_unit("g", "player1", { 2, 1, 0 }, MASHR) -- another ally beside it
            card_unit("m", "player1", { -5, 1, 0 }, MASHR) -- the ally Rush moves
            local AV = view("player1")
            local function near_d(p)
                local u = State.units.d
                local dd = math.sqrt((p[1] - u.position[1]) ^ 2 + (p[3] - u.position[3]) ^ 2)
                return dd - Movement.base_radius_of(u) - Movement.base_radius_of(State.units.m) <= 1.0
            end
            local d = {
                type = "action_select_spell_slot_position",
                player_key = "player1",
                context = {
                    card_name = "Rush of Salvation",
                    unit_id = "m",
                    check = near_d,
                    trigger_context = { target_id = "d", attacker_id = "a" },
                },
            }
            local pts = {}
            for _, o in ipairs(opts_of(AV, d)) do
                if o.kind == "point" then
                    pts[#pts + 1] = o
                end
            end
            assert.is_true(#pts > 2, "PRECONDITION: points")
            assert.truthy(pts[1].label:find("near " .. AV.code("d") .. " ", 1, true), pts[1].label)
            local rings = 0
            for _, o in ipairs(pts) do
                if o.label:find('^point [%d%.]+" from ' .. AV.code("m")) then
                    rings = rings + 1
                    assert.truthy(o.label:find("from the defender " .. AV.code("d"), 1, true), o.label)
                end
            end
            assert.is_true(rings > 0, "PRECONDITION: ring points round the moved ally")
        end
    )
end)

-- =====================================================================
-- V5. Demand Spell ("Before resolving damage, the defender's owner may discard a spell. If they don't, this attack
-- deals 2 extra damage"): the view's figure for a decline is labelled an estimate; the decline row says its figures
-- are before the target's reductions.
-- =====================================================================
describe("S403 V5: Demand Spell's figures are labelled", function()
    before_each(fresh)
    after_each(teardown)

    it("V5. the stakes note says 'an estimate'; the decline row 'before the target's reductions'", function()
        card_unit("a", "player2", { 0, 1, 0 }, MASHR)
        card_unit("t", "player1", { 1.6, 1, 0 }, DEATHSINGER)
        local AV = view("player1")
        local d = {
            type = "optional_discard",
            player_key = "player1",
            context = {
                demand = true,
                bonus = 2,
                damage = 4,
                damage_if_declined = 6,
                target_id = "t",
                attacker_id = "a",
                candidates = { "Twin Flames" },
            },
        }
        local st = AV.prompt_stakes(d)
        local notes = tostring(type(st) == "table" and st.attacks_note or "")
        assert.truthy(notes:find("if you decline (an estimate:", 1, true), AV.json(st))
        local decline = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "decline" then
                decline = o.label
            end
        end
        assert.are.equal(
            "do not discard: the attack deals 2 extra damage (4 -> 6 before the target's reductions)",
            decline
        )
    end)
end)

-- =====================================================================
-- V8. A large base on the unit line.
-- =====================================================================
describe("S403 V8: a large base is said on the unit line (game 009)", function()
    before_each(fresh)
    after_each(teardown)

    it("V8. radius 1.2: said; the engine's fallback 0.75: not", function()
        card_unit("j", "player2", { 0, 1, 0 }, MASHR)
        card_unit("k", "player2", { 6, 1, 0 }, MASHR)
        State.units.j.base_radius = 1.2
        local AV = view("player1")
        assert.truthy(table.concat(AV.traits("j"), "; "):find('large base: radius 1.2"', 1, true))
        assert.is_nil(table.concat(AV.traits("k"), "; "):find("large base", 1, true))
    end)
end)

-- =====================================================================
-- V10. 'move to reach' on an open line: the least move that brings the target into reach.
-- =====================================================================
describe("S403 V10: move to reach moves as far as the attack needs (game 009)", function()
    before_each(fresh)
    after_each(teardown)

    it('V10. 1.1" out of range: a move of about 1.1", not a 2" ring point', function()
        card_unit("a", "player1", { 0, 1, 0 }, ATHAN) -- RNG 12, SPD 5
        local ra = Movement.base_radius_of(State.units.a)
        card_unit("t", "player2", { 0, 1, 0 }, DEATHSINGER)
        local rt = Movement.base_radius_of(State.units.t)
        State.units.t.position = { 12 + 1.1 + ra + rt, 1, 0 }
        activate("a")
        local AV = view("player1")
        local rp = AV.reach_point("a", "t", "ranged")
        assert.is_table(rp)
        assert.is_nil(rp.error, rp.error)
        assert.truthy(rp.move and rp.move <= 1.5, AV.json(rp))
    end)
end)
