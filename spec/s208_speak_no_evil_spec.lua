-- S208 (Nar'Tak stage 12): Speak no Evil (Spell Swift, Elite, 3).
--
--   "Choose an enemy that is being activated. During this activation, that enemy cannot use action abilities and
--   spells cannot be played."
--
-- Rulings (docs/decisions.md, Nar'Tak stage 12): played only as the enemy's activation starts (Curse of Lethargy's
-- window, enemy_activation_start). (a) the chosen enemy uses no AP-cost ability -- an APSkills skill, a charge skill
-- (Rushdown), a granted AP skill use -- while move, attack, charge and shift stay legal. (b) no spell is played by
-- either player through any door; a Mystic Reverberation copy is not played. The ban starts when the spell
-- resolves: a counter against Speak no Evil itself is still legal. (c) an enemy that ignores it through Spell
-- Immunity ignores the whole spell. (d) every reader respects it. The ban lives on the activation record
-- (`current_activation.speak_no_evil`), so it ends with the activation on every path and rides a reload; inside a
-- sub-activation the parent's ban still holds for spells (the sub-activation is "during this activation"), and the
-- ability ban stays with the chosen unit's id.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_PROMPT = Phases._prompt_action

local SPEAK = "Speak no Evil"
local REASON = "Speak no Evil: spells cannot be played this activation"
local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, SPD 6
local SHAMAN = "Spirit Shaman" -- Battle Cry, Heal (AP skills)
local BLUEBANE = "Nar'Tak Bluebane" -- Rushdown (a charge skill)
local LONDRIEL = "Londriel, Spellwarden" -- Spell Immunity 1
local HEAL = "Healing Light" -- channel 2
local DROWN = "Drown in Oblivion" -- swift 2, proactive
local CURSE = "Curse of Lethargy"
local WARD = "Runefold Ward" -- swift 4, counters any spell (spell_play)

local said, saved_print, told

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.set_bot_driving(false)
end

local saved_tell

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    told = {}
    saved_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    saved_tell = Bridge.tell
    Bridge.tell = function(pk, msg)
        told[#told + 1] = tostring(pk) .. ": " .. tostring(msg)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Bridge.tell = saved_tell
    Combat._die_override = nil
    Combat._die_override_persist = false
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Actions._saved_activation = nil
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, extra_skills)
    card_name = card_name or RAIDER
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, { name = s, level = 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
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

---Answer the prompts: a swift_reaction takes the next card of `script[seat]`; a spell_immunity prompt `immune`;
---anything else nil. Records every prompt type raised.
local function answers(script, immune)
    local seen = {}
    local idx = { player1 = 0, player2 = 0 }
    State._decision_auto_resolver = function(d)
        seen[#seen + 1] = d.type .. ":" .. tostring(d.player_key)
        if d.type == "spell_immunity" then
            return { ignore = immune == true }
        end
        if d.type == "swift_reaction" then
            local list = script and script[d.player_key] or {}
            idx[d.player_key] = idx[d.player_key] + 1
            local c = list[idx[d.player_key]]
            if c then
                return { card_name = c }
            end
            return "decline"
        end
        return nil
    end
    return seen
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

---Red's `act` (a Spirit Shaman unless `card`) next to Blue's Raider `e`; a second Red unit `b`. Both seats hold
---20 echo; Blue holds Speak no Evil (unless `no_speak`) and Red a Healing Light and a Drown in Oblivion.
local function board(opts)
    opts = opts or {}
    card_unit("act", "player1", { 0, 1, 0 }, opts.card or SHAMAN, opts.extra)
    card_unit("b", "player1", { -3, 1, -3 }, RAIDER)
    card_unit("e", "player2", { 0, 1, 1.5 }, RAIDER)
    State.units.b.health = 6
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.hand = { HEAL, DROWN }
    State.players.player2.hand = opts.no_speak and { DROWN } or { SPEAK, DROWN }
end

---Board, then Red activates `act` with Blue answering the enemy_activation_start window with Speak no Evil.
local function banned(opts)
    board(opts)
    local seen = answers({ player2 = { SPEAK } }, opts and opts.immune)
    activate("act")
    State._decision_auto_resolver = nil
    return seen
end

-- =========================================================================
describe("S208 SN1 -- the definition and the window", function()
    it("a swift, elite, 3 echo, Curse of Lethargy's window, no target; Mystic Reverberation no_unit", function()
        local def = Spells.DEFINITIONS[SPEAK]
        assert.is_table(def)
        assert.are.equal("swift", def.spell_type)
        assert.are.equal(3, def.echo_cost)
        assert.are.equal(CARD_DB[SPEAK].echo_cost, def.echo_cost)
        assert.are.equal(Spells.DEFINITIONS[CURSE].timing.window, def.timing.window)
        assert.is_nil(def.target_filter)
        assert.is_true(SpellsSwift.is_reaction_only(SPEAK))
        assert.are.equal("no_unit", MysticReverberation.CLASS[SPEAK])
    end)

    it(
        "cast at the enemy's activation start: the ban names the activating enemy and the caster; chat says so",
        function()
            local seen = banned()
            assert.are.equal(0, count(State.players.player2.hand, SPEAK), "cast: " .. table.concat(seen, ","))
            assert.are.equal(17, State.players.player2.echo)
            assert.are.same({ unit_id = "act", by = "player2" }, State.current_activation.speak_no_evil)
            assert.is_truthy(chat():find("[Speak no Evil]", 1, true), chat())
        end
    )

    it("control: without the card, no ban", function()
        board({ no_speak = true })
        answers({})
        activate("act")
        assert.is_nil(State.current_activation.speak_no_evil)
        assert.is_nil(Spells.spell_ban())
    end)

    it(
        "the resolver bans only an ENEMY being activated (a replay on the caster's own activation does nothing)",
        function()
            board({ no_speak = true })
            answers({})
            activate("act")
            SpellsSwift._swift_resolvers["speak_no_evil"](Spells.DEFINITIONS[SPEAK], {}, "player1")
            assert.is_nil(Spells.spell_ban(), "Red's own unit")
            SpellsSwift._swift_resolvers["speak_no_evil"](Spells.DEFINITIONS[SPEAK], {}, "player2")
            assert.are.same({ unit_id = "act", by = "player2" }, Spells.spell_ban(), "control: Blue's resolution")
        end
    )

    it("not castable outside its window: not at a quiet point, not dropped on the caster's own activation", function()
        board()
        answers({})
        activate("e")
        assert.are.equal(0, count(SpellsSwift.proactive_window_swifts("player2"), SPEAK))
        assert.is_false(Spells.can_play_spell("player2", SPEAK).valid)
        local list = SpellsSwift.proactive_window_swifts("player1")
        assert.are.equal(0, count(list, SPEAK))
    end)
end)

-- =========================================================================
describe("S208 SN2 -- (a) the chosen enemy uses no action ability", function()
    it("AP skills: Spirit Shaman's list empties and can_use_skill names the ban; control before the cast", function()
        board({ no_speak = true })
        answers({})
        activate("act")
        assert.is_true(#APSkills.get_available_skills("act") > 0, "control: the Shaman has an AP skill to use")
        reset_all()
        banned()
        assert.are.same({}, APSkills.get_available_skills("act"))
        local r = APSkills.can_use_skill("act", "Battle Cry")
        assert.is_false(r.valid)
        assert.are.equal(Spells.SPEAK_NO_EVIL_ABILITY_REASON, r.reason)
    end)

    it("a charge skill: Rushdown is not offered; the plain charge, move and attack stay legal", function()
        board({ card = BLUEBANE, no_speak = true })
        answers({})
        activate("act")
        assert.are.equal("Rushdown", Phases.usable_charge_skill("act"), "control")
        reset_all()
        banned({ card = BLUEBANE })
        assert.is_nil(Phases.usable_charge_skill("act"))
        assert.is_true(Combat.validate_melee_attack("act", "e").valid, "attacking is not an ability")
        assert.is_true(Actions.has_ap(2))
        local res
        Combat._die_override = 15
        Actions.perform_attack("act", "e", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, tostring(res and res.reason))
    end)

    it("granted AP: the chosen unit gets no grantable skill; another unit does (control)", function()
        banned()
        assert.are.same({}, APSkills.get_grantable_skills("act", 2, {}))
        card_unit("s2", "player1", { 5, 1, 5 }, SHAMAN)
        assert.is_true(#APSkills.get_grantable_skills("s2", 2, {}) > 0, "not the chosen unit: unaffected")
        local got
        APSkills.use_skill_from_grant("act", "Battle Cry", {}, { ap_budget = 2 }, function(r)
            got = r
        end)
        assert.is_false(got.valid)
        assert.are.equal(Spells.SPEAK_NO_EVIL_ABILITY_REASON, got.reason)
    end)
end)

-- =========================================================================
describe("S208 SN3 -- (b) no spell is played, by either player, through any door", function()
    it("can_play_spell: both seats, channel and swift, with the reason; control before the cast", function()
        board({ no_speak = true })
        answers({})
        activate("act")
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid, "control: Red's channel")
        assert.is_true(Spells.can_play_spell("player2", DROWN).valid, "control: Blue's swift")
        reset_all()
        banned()
        for _, c in ipairs({ { "player1", HEAL }, { "player1", DROWN }, { "player2", DROWN } }) do
            local r = Spells.can_play_spell(c[1], c[2])
            assert.is_false(r.valid, c[2])
            assert.are.equal(REASON, r.reason)
        end
        local got
        Spells.play_spell("player1", HEAL, { "b" }, function(r)
            got = r
        end)
        assert.is_false(got.valid)
        assert.are.equal(1, count(State.players.player1.hand, HEAL), "nothing left the hand")
        assert.are.equal(20, State.players.player1.echo, "nothing paid")
    end)

    it("the quiet-point lists are empty for both seats (no window paints a dead card)", function()
        board({ no_speak = true })
        answers({})
        activate("act")
        assert.is_true(count(SpellsSwift.proactive_window_swifts("player2"), DROWN) > 0, "control")
        reset_all()
        banned()
        assert.are.same({}, SpellsSwift.proactive_window_swifts("player1"))
        assert.are.same({}, SpellsSwift.proactive_window_swifts("player2"))
    end)

    it("a hand drop is refused with the reason, and the card stays", function()
        banned()
        Phases._action_spell("player1", HEAL, {})
        assert.is_truthy(
            table.concat(told, "\n"):find("Cannot cast Healing Light: " .. REASON, 1, true),
            table.concat(told, "\n")
        )
        assert.are.equal(1, count(State.players.player1.hand, HEAL))
    end)

    it("the reaction windows: no prompt at all (no stalled window); control: a window offers the card", function()
        -- Blue holds a reaction swift (Ward of Valcaris) for a damage window on its Raider
        board({ no_speak = true })
        State.players.player2.hand = { "Ward of Valcaris" }
        answers({})
        activate("act")
        local seen = answers({})
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", { target_id = "e", amount = 3 }, function() end)
        assert.are.equal(1, #seen, "control: the window asks Blue")
        reset_all()
        banned()
        State.players.player2.hand = { "Ward of Valcaris" }
        local seen2 = answers({})
        local out
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", { target_id = "e", amount = 3 }, function(r)
            out = r
        end)
        assert.are.equal(0, #seen2, "no prompt under the ban")
        assert.is_false(out.responded)
    end)

    it("Spell Recall (a sub-activation's unit, not the chosen one): refused above the discard removal", function()
        banned()
        card_unit("rc", "player1", { 6, 1, 6 }, RAIDER, { "Spell Recall" })
        State.players.player1.discard = { HEAL }
        Actions.begin_sub_activation("rc", 2, {})
        assert.is_truthy(Spells.spell_ban(), "the parent's ban holds in the sub-activation")
        assert.is_false(Spells.action_abilities_banned("rc"), "rc is not the chosen enemy")
        local got
        APSkills.use_skill("rc", "Spell Recall", { HEAL, "player1", { "b" } }, function(r)
            got = r
        end)
        assert.is_false(got.valid)
        assert.are.equal(REASON, got.reason)
        assert.are.same({ HEAL }, State.players.player1.discard, "the card stayed in the discard")
        Actions.end_sub_activation()
    end)

    it("fix round F2: Spell Recall is never offered under the ban; the same unit's Spell Focus is (control)", function()
        local function names(list)
            local out = {}
            for _, s in ipairs(list) do
                out[s.skill_name] = true
            end
            return out
        end
        local function sub_skills()
            card_unit("rc", "player1", { 6, 1, 6 }, RAIDER, { "Spell Recall", "Spell Focus" })
            State.players.player1.discard = { HEAL }
            Actions.begin_sub_activation("rc", 2, {})
            local avail = names(APSkills.get_available_skills("rc"))
            local recall = APSkills.can_use_skill("rc", "Spell Recall")
            local focus = APSkills.can_use_skill("rc", "Spell Focus")
            Actions.end_sub_activation()
            return avail, recall, focus
        end
        board({ no_speak = true })
        answers({})
        activate("act")
        local avail0, recall0 = sub_skills()
        assert.is_true(recall0.valid, "control: no ban, Spell Recall is usable: " .. tostring(recall0.reason))
        assert.is_truthy(avail0["Spell Recall"], "control: listed")
        reset_all()
        banned()
        local avail1, recall1, focus1 = sub_skills()
        assert.is_false(recall1.valid)
        assert.are.equal(REASON, recall1.reason)
        assert.is_nil(avail1["Spell Recall"], "not listed under the ban")
        assert.is_true(focus1.valid, "a skill that plays no spell stays usable: " .. tostring(focus1.reason))
        assert.is_truthy(avail1["Spell Focus"])
    end)

    it("Runefold: the replay list is empty under the ban; control: it lists the spell", function()
        board({ no_speak = true })
        answers({})
        activate("act")
        State.players.player1.discard = { HEAL }
        State.current_activation._runefold_available = true
        assert.are.equal(1, #Legacies.get_runefold_spells("player1"), "control")
        reset_all()
        banned()
        State.players.player1.discard = { HEAL }
        State.current_activation._runefold_available = true
        assert.are.same({}, Legacies.get_runefold_spells("player1"))
    end)
end)

-- =========================================================================
describe("S208 SN4 -- what the ban does not touch, and Spell Immunity", function()
    it("a counter against Speak no Evil itself is legal: Runefold Ward cancels it, no ban", function()
        board()
        State.players.player1.hand = { WARD }
        answers({ player2 = { SPEAK }, player1 = { WARD } })
        activate("act")
        assert.are.equal(0, count(State.players.player1.hand, WARD), "Red countered: " .. chat())
        assert.are.equal(0, count(State.players.player2.hand, SPEAK), "Speak no Evil was played")
        assert.is_nil(Spells.spell_ban(), "countered: no ban")
    end)

    it("Spell Immunity: an ignoring enemy ignores the whole spell; an allowing one is banned", function()
        for _, immune in ipairs({ true, false }) do
            reset_all()
            banned({ card = LONDRIEL, immune = immune })
            assert.are.equal(0, count(State.players.player2.hand, SPEAK), "cast")
            if immune then
                assert.is_nil(Spells.spell_ban(), "ignored: no spell ban either")
                assert.is_true(Spells.can_play_spell("player1", HEAL).valid)
            else
                assert.is_truthy(Spells.spell_ban())
            end
        end
    end)

    it("a sub-activation for another unit: spells stay banned, its abilities do not", function()
        banned()
        card_unit("s2", "player1", { 5, 1, 5 }, SHAMAN)
        Actions.begin_sub_activation("s2", 2, {})
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid)
        assert.is_true(#APSkills.get_available_skills("s2") > 0, "s2 is not the chosen enemy")
        Actions.end_sub_activation()
    end)
end)

-- =========================================================================
describe("S208 SN5 -- the ban ends with the activation; a reload keeps it", function()
    it("End Activation: the next activation is free", function()
        banned()
        State.pending_decision = nil
        Actions.end_activation()
        assert.is_nil(Spells.spell_ban())
        answers({})
        activate("e")
        assert.is_nil(Spells.spell_ban())
        assert.is_true(Spells.can_play_spell("player2", DROWN).valid)
    end)

    it("the chosen enemy's defeat ends its activation and the ban with it", function()
        banned()
        State.end_activation_if_active("act", State.units.act)
        assert.is_nil(Spells.spell_ban())
    end)

    it("a reload keeps the ban (and the HUD context carries it)", function()
        local store = {}
        local n = 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        _G.JSON.encode = function(v)
            n = n + 1
            store["S208SJSON#" .. n] = deep(v)
            return "S208SJSON#" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        banned()
        local saved = onSave()
        Actions._saved_activation = nil
        SpellsSwift.clear_open_reaction()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        assert.are.same({ unit_id = "act", by = "player2" }, Spells.spell_ban())
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid)
        assert.are.same({}, APSkills.get_available_skills("act"))
    end)
end)

-- =========================================================================
describe("S208 SN6 -- the HUD and the undriven bot seat", function()
    it("the action menu's context names the ban; the banner prints it; control: no banner", function()
        local function menu_text()
            State.pending_decision = nil
            State._decision_auto_resolver = nil
            local d
            State._on_pending_decision = function(x)
                d = d or x
            end
            REAL_PROMPT({ quiet_point_done = true })
            State._on_pending_decision = nil
            assert.are.equal("action_choose_action", d and d.type)
            local text
            local saved_set = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, v)
                if id == "enginePromptText" and attr == "text" then
                    text = v
                end
            end
            UI_Decision._show_action_choose_action(d)
            _G.UI.setAttribute = saved_set
            return d.context.speak_no_evil, tostring(text)
        end
        board({ no_speak = true })
        answers({})
        activate("act")
        local ctx0, text0 = menu_text()
        assert.is_nil(ctx0)
        assert.is_falsy(text0:find("SPEAK NO EVIL", 1, true), text0)
        assert.is_truthy(text0:find("Drop spell=Cast", 1, true), "control: the cast hint without a ban")
        reset_all()
        banned()
        local ctx1, text1 = menu_text()
        assert.are.equal("unit", ctx1, "the active unit is the chosen enemy")
        assert.is_truthy(text1:find("SPEAK NO EVIL — no spells, no action abilities", 1, true), text1)
        assert.is_falsy(text1:find("Drop spell=Cast", 1, true), "fix round F5: no cast hint under the ban")
        assert.is_truthy(text1:find("Drop unit=Move, Click target=Attack", 1, true), text1)
        -- a sub-activation of another unit: spells only
        card_unit("s2", "player1", { 5, 1, 5 }, SHAMAN)
        Actions.begin_sub_activation("s2", 2, {})
        local ctx2, text2 = menu_text()
        Actions.end_sub_activation()
        assert.are.equal("spells", ctx2)
        assert.is_truthy(text2:find("[SPEAK NO EVIL — no spells this activation]", 1, true), text2)
        assert.is_falsy(text2:find("Drop spell=Cast", 1, true), "fix round F5: the spells-only banner too")
    end)

    it("an undriven bot seat is never asked: the window declines, the card stays in hand", function()
        board()
        State.bot_players = { player2 = true }
        State.set_bot_driving(false)
        local seen = answers({ player2 = { SPEAK } })
        activate("act")
        assert.are.equal(0, #seen, "no prompt for an undriven bot seat")
        assert.are.equal(1, count(State.players.player2.hand, SPEAK))
        assert.is_nil(Spells.spell_ban())
    end)
end)
