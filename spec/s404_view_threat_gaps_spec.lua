-- S404: the threats the planeval15 night games (wave 1, REPORT_w1.md "needs from the view") showed the agent view's
-- figures leave out. Every fixture unit is a REAL CARD_DB row; rules text relied on is quoted at each block.
--
--   T1  017 p1 R1: "[Molech's Augury] player2 reveals Liastrum Discharge (a spell): drawn" (Molech's Augury: "reveal
--       the top card of your deck. If it is a spell, draw that card") -- a public card in the enemy's hand, left out of
--       Griza's EXPOSURE ("kill 9%"); Discharge then killed her. Now known in its hand and counted.
--   T2  017 / 005: Liastrum Discharge "Deal 2 damage to an enemy. If a hit was scored against it during this
--       activation, deal 4 damage instead": the 4 when the casting enemy's own attacks hit (Actions.note_hit: a hit or
--       a critical hit, by anyone in the activation).
--   T3  017 R2: Liastrum Decimation drawn the same way ("Deal X damage to an enemy. If X is 6 or greater, deal X+2
--       damage instead"): X = its whole echo.
--   T4  004 p2 R6: "!!! YOUR WIN BY CLAIMS ... husk_7 by M6" with E1 still to act and Telekinesis in its discard,
--       castable through Runefold Acquisition ("You may play basic or elite spells from your discard pile by spending
--       1 extra echo"): the claimer's movers named.
--   T5  016 p2: "skill Spell Recall [2AP]" offered with nothing to recall (engine: "No recallable spells in discard").
--   T6  017 p1: "NOT OFFERED ...: charge E2 (... (blocked by deployed_tragedy_of_greed_7))": the unit's code.
--   T7  000 p1: a unit its own activation start defeats (Hazardous at lethal hp): a unit-row field.
--   T8  009 p1: E3's Teleport (Umbral Cloak: "Place this unit anywhere on the battlefield", 2 AP) never named on
--       Polinore's (a carrier's) EXPOSURE line.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S404_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local DEATHSINGER = "Masarin Deathsinger"
local ATHAN = "Athan, Prime Decimator" -- rng 12, POW 5/2
local XBOW = "Citadel Crossbowman"
local THAUMITE = "Thaumite Mercenary"
local CORPSE = "Stitched Corpse" -- Resistance 1, Clumsy 1, Swarm 2

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

-- =====================================================================
-- T1 / T2 / T3. Molech's Augury's drawn spell: known in the enemy's hand, counted with its attacks.
-- =====================================================================
describe("S404 T1-T3: a spell the enemy drew face up (game 017 R1-R2)", function()
    before_each(fresh)
    after_each(teardown)

    local AUG = "[Molech's Augury] player2 reveals Liastrum Discharge (a spell): drawn"

    local function board(log, hp)
        card_unit("g", "player1", { 0, 1, 0 }, DEATHSINGER, hp)
        card_unit("a", "player2", { 8, 1, 0 }, ATHAN)
        State.players.player2.hand = { "Liastrum Discharge", "Healing Light" }
        local AV = view("player1")
        AV.C.log = log
        Engagement.update()
        return AV
    end

    it("T1. the reveal line: an ENEMY KNOWN CARD, and Discharge in the exposure conditions", function()
        local AV = board({ AUG }, 8)
        local names = {}
        for _, c in ipairs(AV.exposure_conds("player2")) do
            names[#names + 1] = c.name .. "|" .. tostring(c.why)
        end
        local all = table.concat(names, " ; ")
        assert.truthy(
            all:find("Liastrum Discharge|known in its hand: revealed and drawn by Molech's Augury", 1, true),
            all
        )
        local kc = AV.known_cards("player1")
        local t = {}
        for _, k in ipairs(kc) do
            t[#t + 1] = k.text
        end
        assert.truthy(
            table.concat(t, " | "):find("ENEMY KNOWN CARD: Liastrum Discharge", 1, true),
            table.concat(t, " | ")
        )
    end)

    it("T1 control. no reveal line: no condition; a cast since: gone", function()
        local AV = board({}, 8)
        assert.are.equal(0, #AV.exposure_conds("player2"))
        AV = board({ AUG }, 8)
        AV.exposure_conds("player2")
        State.players.player2.discard = { "Liastrum Discharge" }
        assert.are.equal(0, #AV.known_drawn_live("player2"), "a copy put in its discard drops it")
        State.players.player2.discard = {}
        assert.are.equal(
            0,
            #AV.known_drawn_live("player2"),
            "the pile falling back (a Runefold banish) revives nothing"
        )
    end)

    it(
        "T1 control b. seen cast (the played count alone, no pile or table change): no longer known in its hand",
        function()
            local AV = board({ AUG }, 8)
            AV.exposure_conds("player2")
            assert.are.equal(1, #AV.known_drawn_live("player2"), "PRECONDITION: known")
            AV.played.player2 = AV.played.player2 or {}
            AV.played.player2["Liastrum Discharge"] = (AV.played.player2["Liastrum Discharge"] or 0) + 1
            assert.are.equal(2, #State.players.player2.hand, "PRECONDITION: the hand unchanged")
            assert.are.equal(0, #State.players.player2.discard, "PRECONDITION: no pile change")
            assert.are.equal(0, #AV.known_drawn_live("player2"))
        end
    )

    it("T2. the EXPOSURE line counts it with 4 after a hit by the enemy in its activation", function()
        local AV = board({ AUG }, 10)
        local x = AV.exposure("g")
        assert.is_table(x)
        assert.truthy(
            x.text:find(
                "+ Liastrum Discharge (known in its hand: revealed and drawn by Molech's Augury in R3; 2 dmg to it, 4 "
                    .. "after a hit by "
                    .. AV.code("a")
                    .. " in its activation): together kill ",
                1,
                true
            ),
            x.text
        )
    end)

    it("T2b. the conditional figure: exact against an enumeration (two hit-or-graze swings, hp 9)", function()
        local AV = view("player1")
        card_unit("a", "player2", { 8, 1, 0 }, ATHAN)
        -- (no miss class: every attack at least grazes: AB.swings_kill's CLASSES) E's swings: hit 5 or graze 1, even
        local s1 = { p = { hit = 0.5, graze = 0.5 }, dmg = { hit = 5, graze = 1 } }
        local s2 = { p = { hit = 0.5, graze = 0.5 }, dmg = { hit = 5, graze = 1 } }
        local p = { sw = { s1, s2 }, per = { { eid = "a", sw = { s1, s2 } } } }
        local k = AV.hit_conditional_kill(p, 2, 4, 9)
        -- by hand: HH (0.25) 10 kill; HG/GH (0.5) 6 + 4 = 10 kill; GG (0.25) 2 + 2 = 4 => 0.75
        assert.is_true(math.abs(k - 0.75) < 1e-9, tostring(k))
        -- the 2-damage-only reading: HG 6 + 2 = 8 < 9 => 0.25
        local base = AV.swings_kill({ s1, s2, { p = { hit = 1 }, dmg = { hit = 2 } } }, 9)
        assert.is_true(math.abs(base - 0.25) < 1e-9, tostring(base))
    end)

    it("T2c. another enemy's hit does not turn it on (its own activation)", function()
        local AV = view("player1")
        card_unit("a", "player2", { 8, 1, 0 }, ATHAN)
        card_unit("b", "player2", { -8, 1, 0 }, ATHAN)
        local s1 = { p = { hit = 1 }, dmg = { hit = 5 } } -- b's sure hit
        local s2 = { p = { graze = 1 }, dmg = { graze = 1 } } -- a's sure graze
        local p = { sw = { s1, s2 }, per = { { eid = "b", sw = { s1 } }, { eid = "a", sw = { s2 } } } }
        local k, by = AV.hit_conditional_kill(p, 2, 4, 9)
        -- cast in b's activation: 5 + 1 + 4 = 10 kills; in a's: 5 + 1 + 2 = 8 does not
        assert.are.equal(1, k)
        assert.are.equal(AV.code("b"), by)
        local p2 = { sw = { s1, s2 }, per = { { eid = "a", sw = { s2 } } } }
        assert.are.equal(0, (AV.hit_conditional_kill(p2, 2, 4, 9)))
    end)

    it("T3. Liastrum Decimation: X = its whole echo, X+2 at 6 or more", function()
        local AV = view("player1")
        State.players.player2.echo = 5
        assert.are.equal(5, AV.x_spell_damage("Liastrum Decimation", "player2"))
        State.players.player2.echo = 7
        assert.are.equal(9, AV.x_spell_damage("Liastrum Decimation", "player2"))
        State.players.player2.echo = 0
        assert.is_nil(AV.x_spell_damage("Liastrum Decimation", "player2"))
        assert.is_nil(AV.x_spell_damage("Liastrum Discharge", "player2"))
    end)
end)

-- =====================================================================
-- T4. YOUR WIN BY CLAIMS names what the enemy can still move the claimer with (game 004 p2 R6).
-- =====================================================================
describe("S404 T4: a Runefold Telekinesis in the enemy's discard and the claim win (game 004 R6)", function()
    before_each(fresh)
    after_each(teardown)

    local function board(legacy, hand)
        card_unit("h", "player2", { 0, 1, 0 }, "Striga Hunter")
        card_unit("p", "player1", { 14, 1, 10 }, "Polinore, Prime Archivist")
        State.players.player1.discard = { "Telekinesis" }
        State.players.player1.hand = hand or {}
        State.players.player1.echo = 4
        State.players.player1.mastery = 35
        State.players.player2.mastery = 32
        State._legacy_effects = { player1 = legacy and { "Runefold Gauntlet" } or {}, player2 = {} }
        local AV = view("player2")
        local race = {
            me = { mastery = 32, claims = { { husk = "husk_7", by = { AV.code("h") }, denied_by = {} } } },
            opp = { mastery = 35, claims = {} },
        }
        return AV, AV.win_defeats("player2", { "h", "p" }, {}, race)
    end

    it("T4. Runefold Acquisition, an empty hand, 4 echo: the claimer's mover named on the win line", function()
        local AV, w = board(true)
        assert.is_table(w)
        assert.truthy(w.text:find("with your claims (+10 each at the End Phase): husk_7 by ", 1, true), w.text)
        assert.truthy(
            w.text:find(
                "the enemy COULD move a claimer off before the End Phase: "
                    .. AV.code("h")
                    .. " by Telekinesis (their discard, Runefold Acquisition: 4 echo)",
                1,
                true
            ),
            w.text
        )
    end)

    it("T4 control. no Runefold Acquisition and an empty hand: nothing can move it", function()
        local _, w = board(false)
        assert.is_table(w)
        assert.is_nil(w.text:find("COULD move a claimer", 1, true), w.text)
    end)

    it("T4c. Spell Recall ('from any discard pile') of a unit still to act: the enemy's own discard too", function()
        local AV = view("player2")
        card_unit("h", "player2", { 0, 1, 0 }, "Striga Hunter")
        card_unit("p", "player1", { 14, 1, 10 }, "Polinore, Prime Archivist")
        assert.is_true((EffectRegistry.equip_attachment("p", "Ring of Time")))
        State.players.player1.discard = { "Telekinesis" }
        State.players.player1.echo = 0
        local mv = table.concat(AV.denier_movers("player2", "h"), " | ")
        assert.truthy(
            mv:find("Telekinesis (their discard, via their Spell Recall: " .. AV.code("p") .. ")", 1, true),
            mv
        )
    end)

    it("T4b. its echo short of the price + 1: not named", function()
        State.players.player1.echo = 3
        local AV = view("player2")
        card_unit("h", "player2", { 0, 1, 0 }, "Striga Hunter")
        card_unit("p", "player1", { 14, 1, 10 }, "Polinore, Prime Archivist")
        State.players.player1.discard = { "Telekinesis" }
        State._legacy_effects = { player1 = { "Runefold Gauntlet" }, player2 = {} }
        assert.are.equal(0, #AV.denier_movers("player2", "h"))
    end)
end)

-- =====================================================================
-- T5. Spell Recall with nothing to recall (game 016 p2).
-- =====================================================================
describe("S404 T5: Spell Recall's menu row with empty discards (game 016)", function()
    before_each(fresh)
    after_each(teardown)

    it("T5. nothing in either discard: said on the row", function()
        local AV = view("player1")
        local l = AV.spell_recall_label("skill Spell Recall")
        assert.truthy(l:find("^skill Spell Recall %(nothing to recall now: "), l)
    end)

    it("T5 control. one spell it can play in a discard: the label as before", function()
        local AV = view("player1")
        State.players.player2.discard = { "Liastrum Discharge" }
        assert.are.equal("skill Spell Recall", AV.spell_recall_label("skill Spell Recall"))
    end)
end)

-- =====================================================================
-- T6. A NOT OFFERED charge names the blocker by its code (game 017 p1).
-- =====================================================================
describe("S404 T6: a granted charge's blocker by its code (game 017 Last Wail)", function()
    before_each(fresh)
    after_each(teardown)

    it("T6. '(blocked by deployed_tragedy_of_greed_7)' reads its code and card", function()
        card_unit("w", "player1", { 0, 1, 0 }, "Griza, Lingering Wound")
        card_unit("e", "player2", { 6, 1, 0 }, DEATHSINGER)
        card_unit("deployed_tragedy_of_greed_7", "player1", { 3, 1, 0 }, "Tragedy of Greed")
        State.current_activation = {
            unit_id = "w",
            granted_actions = { { unit_id = "w", allow_charge = true, ap_budget = 2 } },
        }
        stub(Movement, "charge_door_landing", function()
            return nil, "could not draw straight line to the point you chose (blocked by deployed_tragedy_of_greed_7)"
        end)
        stub(Actions, "granted_move_action_refusal", function()
            return nil
        end)
        local AV = view("player1")
        local rows = AV.granted_charge_refusals("w", {})
        assert.are.equal(1, #rows)
        assert.is_nil(rows[1].reason:find("deployed_", 1, true), rows[1].reason)
        assert.truthy(rows[1].reason:find(AV.code("deployed_tragedy_of_greed_7") .. " (Tragedy of Greed)", 1, true))
    end)
end)

-- =====================================================================
-- T7. A unit its own activation start defeats: the unit row's act_defeat (game 000 p1).
-- =====================================================================
describe("S404 T7: act_defeat on the unit row (game 000)", function()
    before_each(fresh)
    after_each(teardown)

    it("T7. hp 1 on Hazardous 3, not yet activated: the field holds the trait's words", function()
        card_unit("t", "player1", { 0, 1, 0 }, DEATHSINGER, 1)
        card_unit("k", "player1", { 6, 1, 0 }, DEATHSINGER)
        card_unit("e", "player2", { 14, 1, 14 }, DEATHSINGER)
        stub(Bot, "hazard_at", function(p)
            return (p[1] or 0) < 1 and 3 or 0
        end)
        local AV = view("player1")
        local w = AV.activation_defeat("t")
        assert.truthy(w and w:find("^on activation: Hazardous 3 %(hp 1 %-> DEFEATED"), tostring(w))
        assert.is_nil(AV.activation_defeat("k"), "off the piece")
        card_unit("n", "player1", { 0.2, 1, 4 }, DEATHSINGER, 5)
        assert.is_nil(AV.activation_defeat("n"), "on the piece, not lethal (hp 5 -> 2)")
        local v = AV.view(nil, false)
        local got = {}
        for _, row in ipairs(v.units or {}) do
            got[row.id] = row.act_defeat
        end
        assert.are.equal(w, got[AV.code("t")])
        assert.is_nil(got[AV.code("k")])
    end)

    it("T7 control. exhausted: its next activation is next round, no flag now", function()
        card_unit("t", "player1", { 0, 1, 0 }, DEATHSINGER, 1)
        State.units.t.exhausted = true
        stub(Bot, "hazard_at", function()
            return 3
        end)
        local AV = view("player1")
        assert.is_nil(AV.activation_defeat("t"))
    end)
end)

-- =====================================================================
-- T7b. The acting unit's own start hit after its reductions (review of S404 T7). Stitched Corpse prints Resistance 1
-- ("suffers 1 fewer damage"); the Hazardous tick goes through Combat.apply_damage's reduction pipeline
-- (terrain.lua apply_hazardous_damage), so Hazardous 2 deals it 1. Its Shielded-style conditions read the unit as it is
-- now (exhausted from the start of its activation).
-- =====================================================================
describe("S404 T7b: an acting unit's Hazardous hit counts its Resistance (review)", function()
    before_each(function()
        fresh()
        stub(Phases, "_prompt_action", function() end)
        stub(Phases, "_action_after_activation", function() end)
        stub(UI_Engine, "update", function() end)
    end)
    after_each(teardown)

    local function piece(level)
        Terrain.register_terrain({
            guid = "haz",
            card_name = "Fleshgardens",
            position = { 0, 0, 0 },
            radius = 1.0,
            regions = {},
            skills = { { name = "Hazardous", level = level } },
        })
    end

    local function surge_board(hp)
        piece(2)
        card_unit("t", "player1", { 0, 1, 0 }, CORPSE, hp)
        card_unit("e", "player2", { 0, 1, 12 }, DEATHSINGER)
        Legacies.register("player1", "Relentless Surge")
        State.players.player1.hand = { "Healing Light" }
        assert.are.equal(2, Bot.hazard_at(State.units.t.position, Movement.base_radius_of(State.units.t)))
        set_order("player1")
        Phases._action_activate("player1", "t")
        assert.are.equal("relentless_surge", State.pending_decision and State.pending_decision.type)
    end

    it("T7b-1. queued at the Surge prompt, hp 2: 1 damage, not lethal, no flag; the engine deals 1", function()
        surge_board(2)
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(
            h and h:find("^Hazardous: 1 damage from starting this activation on it %(2 %- 1 reductions%), dealt"),
            tostring(h)
        )
        assert.is_nil(h:find("LETHAL", 1, true), h)
        assert.is_nil(AV.activation_defeat("t"))
        local pd = State.pending_decision
        local info = AV.CHOICE_INFO.relentless_surge(nil, pd, pd.context)
        assert.truthy(
            info and info:find("its 1 damage (2 - 1 reductions) is dealt after this Surge", 1, true),
            tostring(info)
        )
        assert.is_nil(info:find("LETHAL", 1, true), info)
        State.resolve_decision({})
        assert.are.equal(1, State.units.t.health, "the engine: Hazardous 2 - Resistance 1")
    end)

    it("T7b-1 control. queued, hp 1: lethal and flagged", function()
        surge_board(1)
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(h and h:find("(hp 1: LETHAL)", 1, true), tostring(h))
        assert.are.equal(h, AV.activation_defeat("t"))
    end)

    it("T7b-2. start triggers still to come, hp 2: 1 damage, not lethal; hp 1: lethal", function()
        piece(2)
        card_unit("t", "player1", { 0, 1, 0 }, CORPSE, 2)
        State.units.t.exhausted = true
        State.current_activation = { unit_id = "t", start_triggers_pending = true }
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(
            h and h:find("^in Hazardous 2: it starts this activation on it: 1 damage %(2 %- 1 reductions%) when"),
            tostring(h)
        )
        assert.is_nil(h:find("LETHAL", 1, true), h)
        assert.is_nil(AV.activation_defeat("t"))
        State.units.t.health = 1
        h = AV.standing_hazard("t")
        assert.truthy(h and h:find("(hp 1: LETHAL)", 1, true), tostring(h))
        assert.are.equal(h, AV.activation_defeat("t"))
    end)

    it("T7b-3. not acting: Resistance counted; Shielded (on while refreshed) is off at its own tick", function()
        piece(2)
        card_unit("c", "player1", { 0, 1, 0 }, CORPSE, 2)
        local AV = view("player1")
        local h = AV.standing_hazard("c")
        assert.truthy(
            h and h:find("in Hazardous 2: 1 damage (2 - 1 reductions) when its next activation starts (hp 2)", 1, true),
            tostring(h)
        )
        State.units.c = nil
        -- Kar-Mamok: "Shielded 2" (Templates: a reduction only while the unit is refreshed); hp 3, refreshed now
        card_unit("k", "player1", { 0, 1, 0 }, "Kar-Mamok", 3)
        assert.are.equal(0, Templates.reduced_for("k", 2), "PRECONDITION: Shielded on now")
        h = AV.standing_hazard("k")
        assert.truthy(
            h and h:find("in Hazardous 2: 2 damage when its next activation starts (hp 3)", 1, true),
            tostring(h)
        )
        assert.falsy(State.units.k.exhausted, "the view put its flag back")
        activate("k")
        assert.are.equal(1, State.units.k.health, "the engine: exhausted at its tick, Shielded off: 2 dealt")
    end)
end)

-- =====================================================================
-- T8. An enemy that can Teleport this round, on a carrier's EXPOSURE line (game 009 p1).
-- =====================================================================
describe("S404 T8: Teleport named on a carrier's EXPOSURE (game 009 R4)", function()
    before_each(fresh)
    after_each(teardown)

    local function board(exhausted)
        card_unit("c", "player1", { 0, 1, 0 }, XBOW)
        State.units.c.attachments = { "Tempest Scepter" }
        card_unit("a", "player2", { 8, 1, 0 }, ATHAN)
        card_unit("m", "player2", { 30, 1, 20 }, THAUMITE)
        assert.is_true((EffectRegistry.equip_attachment("m", "Umbral Cloak")))
        State.units.m.exhausted = exhausted or nil
        local AV = view("player1")
        Engagement.update()
        return AV
    end

    it("T8. the Umbral Cloak holder still to act: named, not counted", function()
        local AV = board(false)
        local x = AV.exposure("c")
        assert.is_table(x)
        assert.truthy(
            x.text:find(
                "not counted: " .. AV.code("m") .. " can Teleport this round (2 AP: placed anywhere on the",
                1,
                true
            ),
            x.text
        )
    end)

    it("T8 control. exhausted: not named", function()
        local AV = board(true)
        local x = AV.exposure("c")
        assert.is_table(x)
        assert.is_nil(x.text:find("Teleport", 1, true), x.text)
    end)

    it("T8 control. not a carrier: not named", function()
        local AV = board(false)
        card_unit("d", "player1", { -2, 1, 0 }, DEATHSINGER)
        local x = AV.exposure("d")
        assert.is_table(x)
        assert.is_nil(x.text:find("Teleport", 1, true), x.text)
    end)
end)

-- =====================================================================
-- T9. The 'reach_point' query (core.py's 'move to reach') moves only as far as the attack needs (game 009 p1).
-- =====================================================================
describe("S404 T9: the reach_point query on an open line (game 009 R3)", function()
    before_each(fresh)
    after_each(teardown)

    it('T9. 1.1" out of range: the query answers a move of about 1.1", not the whole 5"', function()
        card_unit("a", "player1", { 0, 1, 0 }, ATHAN) -- RNG 12, SPD 5
        local ra = Movement.base_radius_of(State.units.a)
        card_unit("t", "player2", { 0, 1, 0 }, DEATHSINGER)
        local rt = Movement.base_radius_of(State.units.t)
        -- off the axis, as in 009 (M1 at (9.6,5.5), E2 at (-4.3,-5.2))
        local d = 12 + 1.1 + ra + rt
        State.units.t.position = { -d * 0.79, 1, -d * 0.61 }
        activate("a")
        local AV = view("player1")
        local r = AV.query({ op = "reach_point", unit = AV.code("a"), target = AV.code("t"), kind = "ranged" })
        assert.is_table(r)
        assert.is_nil(r.error, AV.json(r))
        assert.truthy(tonumber(r.move) and r.move <= 1.5, AV.json(r))
    end)
end)

-- =====================================================================
-- T10. No enemy attack reaches a unit, but a known spell alone defeats it (wave 2 games 006 / 007).
-- =====================================================================
describe("S404 T10: a Runefold Twin Flames on a 1-hp carrier out of every reach (w2 game 006 R7)", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hp, legacy)
        card_unit("c", "player1", { 0, 1, 0 }, XBOW, hp)
        State.units.c.attachments = { "Tempest Scepter" }
        card_unit("p", "player2", { 40, 1, 40 }, "Polinore, Prime Archivist")
        State.players.player2.discard = { "Twin Flames" }
        State.players.player2.echo = 5
        State._legacy_effects = { player2 = legacy and { "Runefold Gauntlet" } or {}, player1 = {} }
        local AV = view("player1")
        Engagement.update()
        return AV
    end

    local function row_of(AV, uid)
        for _, row in ipairs(AV.view(nil, false).units or {}) do
            if row.id == AV.code(uid) then
                return row
            end
        end
    end

    it("T10. hp 1: the unit row's EXPOSURE says the spell defeats it", function()
        local AV = board(1, true)
        assert.is_nil(AV.exposure("c"), "PRECONDITION: no enemy attack reaches it")
        local row = row_of(AV, "c")
        local t = row and row.exposure and row.exposure.text or ""
        assert.truthy(
            t:find(
                "EXPOSURE " .. AV.code("c") .. ": no enemy attack reaches it, but one spell alone defeats it",
                1,
                true
            ),
            t
        )
        assert.truthy(t:find("Twin Flames (in its discard: Runefold Acquisition", 1, true), t)
    end)

    it("T10 control. more hp than the spell deals, or no Runefold: nothing", function()
        local AV = board(5, true)
        local row = row_of(AV, "c")
        assert.is_nil(row and row.exposure)
        AV = board(1, false)
        row = row_of(AV, "c")
        assert.is_nil(row and row.exposure)
    end)
end)

-- =====================================================================
-- T11. An Ambush deploy inside an Obscuring piece: sight only, not spells (game 001 p1 R1).
-- Deathshroud Mire: Concealing ("Units with Ambush may use this terrain as a deploy zone"), Obscuring ("Only units on
-- this terrain can trace line of sight through it"); no spell of the engine tests line of sight.
-- =====================================================================
describe("S404 T11: the Ambush note on an Obscuring piece (game 001 R1)", function()
    before_each(fresh)
    after_each(teardown)

    local function note(skills)
        card_unit("E", "player2", { 4, 1, 0 }, DEATHSINGER)
        State.terrain_pieces = {
            { card_name = "Deathshroud Mire", position = { 0, 1, 0 }, radius = 3, skills = skills },
        }
        local AV = view("player1")
        AV.place_ok_entry = function(_, _, p)
            return math.abs(p[1]) < 0.01 and math.abs(p[3]) < 0.01
        end
        return AV.ambush_stage_note("player1", "Farsight Ambusher")
    end

    it("T11. Concealing + Obscuring: said", function()
        local n = note({ { name = "Concealing" }, { name = "Obscuring" } })
        assert.truthy(n and n:find("; its Obscuring blocks line of sight, not spells", 1, true), n)
    end)

    it("T11 control. Concealing only: not said", function()
        local n = note({ { name = "Concealing" } })
        assert.truthy(n, "PRECONDITION: a note")
        assert.is_nil(n:find("Obscuring", 1, true), n)
    end)
end)
