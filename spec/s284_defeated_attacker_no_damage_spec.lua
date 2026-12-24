-- S284 (owner's decision 2026-12-23): an attacker defeated before its attack's damage is dealt deals no damage.
--
-- July 2026 FAQ, WILL OF THE FORGE: "Q: If a unit is equipped with an item that grants an effect that increases
-- [HP] has that item destroyed by the Caldera's Fist ability, decreasing its health to 0 or less, is the unit
-- defeated? A: Yes. Follow-up Question: If this unit is attacking, since it was defeated, does it deal damage?
-- A: No." REBOUNDING THROW: "Q: If a unit performing an attack as the result of this spell is defeated before
-- resolving that attack (such as by suffering retaliation), can I still return the item to my hand? A: No."
-- WILL OF THE FORGE + REBOUNDING THROW: "Follow-up Question: If I do destroy the item, does it return to my hand?
-- A: No."
--
-- Until S284 the engine applied the rule only on the Caldera's Fist path. Recorded in games: an attacker defeated
-- inside the defender's own reaction window (Echo of Sarstan revealing Somber Surrender, whose heal fed Essence
-- Burst for 3 onto the attacker) still dealt its damage. The rule now lives at one place, Combat.apply_damage: an
-- attack's damage whose attacker is defeated or off the battlefield when the damage would be dealt deals nothing.
--
-- Every fixture unit and card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite melee: ACC 2, POW 4/2, HP 12
local RESEARCHER = "Reckless Researcher" -- DEF 11, HP 12, RNG 4
local ECHO = "Echo of Sarstan" -- swift, damage_about_to_be_dealt (attack damage only)
local SOMBER = "Somber Surrender" -- elite swift, printed cost 3
local DISCHARGE = "Liastrum Discharge" -- basic channel: 2 damage to an enemy
local FILLER = "Healing Light"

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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local said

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { FILLER, FILLER, FILLER }
    end
    UI_Decision.hide()
    said = {}
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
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
    Combat._die_override = 15
    Combat._die_override_persist = true
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

---Answer every prompt with `answer(pd)` (nil = pass) until nothing (or the action menu) is pending.
local function drive(answer)
    local seen = {}
    for _ = 1, 80 do
        local pd = State.pending_decision
        if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        State.resolve_decision(answer and answer(pd) or nil)
    end
    return seen
end

---Blue's answers: Echo of Sarstan in `window` (once), the revealed `reveal`, then that spell's targets in order.
local function blue_answers(window, reveal, slot_answers)
    local log = { echo = 0, slots = 0, prompts = {} }
    local function answer(pd)
        log.prompts[#log.prompts + 1] = pd.type .. "@" .. tostring(pd.player_key)
        if pd.player_key ~= "player2" then
            return nil
        end
        if pd.type == "swift_reaction" then
            local w = pd.context and pd.context.window_type
            if w == window and log.echo == 0 then
                log.echo = log.echo + 1
                return { card_name = ECHO }
            end
            return nil
        end
        if pd.type == "echo_of_sarstan" then
            return { card_name = reveal }
        end
        log.slots = log.slots + 1
        local a = slot_answers[log.slots]
        if type(a) == "function" then
            return a(pd)
        end
        return a
    end
    return answer, log
end

-- Red's Boneclaw Raider `x` (melee, `x_health` left) attacks Blue's Reckless Researcher `d` (8/12, so a heal
-- lands). Blue's second Researcher `s` stands 6" away. Blue holds Echo of Sarstan; its deck holds Somber
-- Surrender; Blue's legacy is Essence Burst. Die 15: 15 + 2 = 17 vs DEF 11, a hit for 4.
local function recorded_board(x_health)
    Legacies.register("player2", "Essence Burst")
    card_unit("x", "player1", { 0, 1, 0 }, RAIDER, x_health)
    card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 8)
    card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
    State.players.player2.hand = { ECHO }
    State.players.player2.deck = { SOMBER, FILLER }
    activate("x")
end

---Somber Surrender's three slots: deal 3 to `s`, `d` recovers 3.
local SOMBER_SLOTS = {
    { target_id = "s" },
    { target_id = "d" },
    { card_name = 3 },
}

describe("S284 -- an attacker defeated before its attack's damage is dealt deals no damage", function()
    it("R1. the recorded shape: Echo of Sarstan -> Somber Surrender -> Essence Burst 3 defeats the attacker", function()
        recorded_board(3)
        local answer, log = blue_answers("damage_about_to_be_dealt", SOMBER, SOMBER_SLOTS)
        local calls = 0
        Actions.perform_attack("x", "d", "melee", function()
            calls = calls + 1
        end)
        drive(answer)
        local s = table.concat(log.prompts, ", ") .. "\n" .. chat()
        assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan was cast in the damage window: " .. s)
        assert.are.equal(
            9,
            State.units.s and State.units.s.health,
            "PRECONDITION: Somber Surrender dealt 3 to s: " .. s
        )
        assert.is_nil(State.units.x, "the attacker was defeated by Essence Burst: " .. s)
        assert.are.equal(11, State.units.d.health, "the defender recovered 3 and took nothing (8 + 3): " .. s)
        assert.are.equal(1, calls, "the attack's callback ran once: " .. s)
        assert.is_nil(State.current_activation, "the fallen attacker's activation ended (no frozen turn): " .. s)
        assert.is_truthy(
            chat():find("Boneclaw Raider was defeated before its attack's damage was dealt", 1, true),
            "the log says why the attack dealt nothing: " .. chat()
        )
        local log_text = table.concat(GameLog.lines(), "\n")
        assert.is_truthy(log_text:find("the attack deals no damage to Reckless Researcher", 1, true), log_text)
    end)

    it("R2. control: the attacker survives Essence Burst -- its damage lands as before", function()
        recorded_board(12)
        local answer, log = blue_answers("damage_about_to_be_dealt", SOMBER, SOMBER_SLOTS)
        Actions.perform_attack("x", "d", "melee", function() end)
        drive(answer)
        local s = table.concat(log.prompts, ", ") .. "\n" .. chat()
        assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan was cast: " .. s)
        assert.are.equal(9, State.units.x and State.units.x.health, "PRECONDITION: Essence Burst dealt 3: " .. s)
        assert.are.equal(8 + 3 - 4, State.units.d.health, "the hit for 4 landed: " .. s)
        assert.is_falsy(chat():find("deals no damage", 1, true), chat())
    end)

    it("R3. the attacker falls in the `damage_about_to_be_dealt` window: no damage pipeline runs for it", function()
        recorded_board(3)
        local pipeline_on_d = 0
        Events.on("on_damage_about_to_be_dealt", function(p)
            if p.target_id == "d" then
                pipeline_on_d = pipeline_on_d + 1
            end
        end, { source_id = "spec:s284_pipeline_spy" })
        local answer, log = blue_answers("damage_about_to_be_dealt", SOMBER, SOMBER_SLOTS)
        Actions.perform_attack("x", "d", "melee", function() end)
        drive(answer)
        local s = table.concat(log.prompts, ", ") .. "\n" .. chat()
        assert.is_nil(State.units.x, "PRECONDITION: the attacker fell: " .. s)
        assert.are.equal(0, pipeline_on_d, "no prevention / absorb pipeline for a damage that is not dealt: " .. s)
    end)

    it("R4. the attacker falls in an EARLIER window (hit_scored): the damage window is not even offered", function()
        -- Blue holds Disembody (so the hit window asks it) and Ward of Valcaris (a damage-window card). While the
        -- hit window's prompt is up, Blue plays Somber Surrender (a swift: "at any time during the Action phase");
        -- its heal feeds Essence Burst, which defeats the attacker. Then Blue passes the hit window.
        recorded_board(3)
        State.players.player2.hand = { "Disembody", SOMBER, "Ward of Valcaris" }
        local offered = {}
        local cast = 0
        Actions.perform_attack("x", "d", "melee", function() end)
        local seen = drive(function(pd)
            if pd.type == "swift_reaction" and pd.player_key == "player2" then
                local w = pd.context and pd.context.window_type
                offered[#offered + 1] = tostring(w)
                if w == "hit_scored" and cast == 0 then
                    cast = cast + 1
                    Spells.play_spell("player2", SOMBER, { "s", "d", 3 })
                end
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. table.concat(offered, ", ") .. "\n" .. chat()
        assert.are.equal(1, cast, "PRECONDITION: the hit window asked Blue: " .. s)
        assert.are.equal(9, State.units.s and State.units.s.health, "PRECONDITION: Somber Surrender resolved: " .. s)
        assert.is_nil(State.units.x, "PRECONDITION: Essence Burst defeated the attacker: " .. s)
        assert.are.equal(11, State.units.d.health, "no damage (8 + 3): " .. s)
        for _, w in ipairs(offered) do
            assert.are_not.equal("damage_about_to_be_dealt", w, "no ward offered for a damage that is not dealt: " .. s)
        end
        local ward = 0
        for _, c in ipairs(State.players.player2.hand) do
            if c == "Ward of Valcaris" then
                ward = ward + 1
            end
        end
        assert.are.equal(1, ward, "Ward of Valcaris still in hand: " .. s)
        assert.is_truthy(
            chat():find("Boneclaw Raider was defeated before its attack's damage was dealt", 1, true),
            "named and said defeated though it left the table before the damage step: " .. chat()
        )
    end)

    it(
        "C1. Caldera's Fist destroys the attacker's [HP] item to 0 health: not dealt (the S284 rule), not prevented",
        function()
            -- FAQ WILL OF THE FORGE: "If this unit is attacking, since it was defeated, does it deal damage? A: No."
            Legacies.register("player1", "Caldera's Fist")
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
            local ok, why = EffectRegistry.equip_attachment("x", "Amulet of Vigor", nil, { reason = "transfer" })
            assert.is_true(ok and true or false, "fixture: equip the Amulet: " .. tostring(why))
            assert.are.equal(15, State.units.x.max_health, "fixture: Max Health 3")
            State.units.x.health = 3
            card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
            activate("x")
            local prevented = 0
            Events.on("on_damage_prevented", function(p)
                if p.target_id == "d" then
                    prevented = prevented + 1
                end
            end, { source_id = "spec:s284_prevented_spy" })
            State._decision_auto_resolver = function(d)
                if d.type == "calderas_fist" then
                    return { card_name = "cf1" }
                end
                return nil
            end
            Actions.perform_attack("x", "d", "melee", function() end)
            drive()
            assert.is_nil(State.units.x, "PRECONDITION: the Amulet's loss defeated the attacker: " .. chat())
            assert.are.equal(12, State.units.d.health, "the defeated attacker dealt nothing: " .. chat())
            assert.are.equal(0, prevented, "not a prevention (no Divine Retribution reading): " .. chat())
            assert.is_truthy(chat():find("before its attack's damage was dealt", 1, true), chat())
        end
    )

    -- S289 (owner 2026-12-23; FAQ ATTACK p12 says "defeated", ECHO OF SARSTAN p24): was "nothing dealt".
    it("U1. an attacker no longer on the battlefield (not defeated): its attack's damage is dealt", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        State.units.x = nil -- returned to hand / removed by an effect: no defeat recorded
        local done = 0
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function()
            done = done + 1
        end)
        assert.are.equal(12 - result.damage, State.units.d.health, chat())
        assert.are.equal(1, done, "the caller's tail runs once")
        assert.is_nil(chat():find("no longer on the battlefield", 1, true), chat())
    end)

    it("U3. an attacker at 0 health whose defeat has not been processed yet: nothing dealt", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        State.units.x.health = 0
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function() end)
        assert.are.equal(12, State.units.d.health, chat())
        assert.is_truthy(
            chat():find("Boneclaw Raider was defeated before its attack's damage was dealt", 1, true),
            chat()
        )
    end)

    it("U4. an attacker whose defeat is under way (defeated standing, health above 0): nothing dealt", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        State.units.x._defeating = true
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function() end)
        assert.are.equal(12, State.units.d.health, chat())
    end)

    -- S289: a removed (not defeated) attacker deals its damage; was "nothing dealt, 'no longer on the battlefield'".
    it(
        "U5. a unit id once defeated and used again by a new unit, then removed: not 'defeated', damage dealt",
        function()
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
            State.units.x.health = 0
            Combat.process_defeat("x", nil, function() end)
            assert.is_nil(State.units.x, "fixture: the first x was defeated")
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
            local result = Combat.resolve_attack("x", "d", "melee", 15)
            -- Blue's Ward of Valcaris window: while it is up, the new x leaves the table (not a defeat)
            State.players.player2.hand = { "Ward of Valcaris" }
            State._decision_auto_resolver = function(pd)
                if pd.type == "swift_reaction" then
                    State.units.x = nil
                end
                return nil
            end
            Combat.apply_damage("d", result.damage, {
                source = "attack",
                source_unit_id = "x",
                source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
            }, function() end)
            drive()
            assert.is_nil(State.units.x, "PRECONDITION: the window removed x: " .. chat())
            assert.are.equal(12 - result.damage, State.units.d.health, chat())
            assert.is_nil(chat():find("was defeated before", 1, true), chat())
        end
    )

    it("U2. control: damage that names no attack (a rider, a spell) is not judged by the attacker", function()
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        Combat.apply_damage("d", 2, { source_unit_id = "gone", dealt_for = {} }, function() end)
        Combat.apply_damage("d", 3, { source = "spell", source_unit_id = "gone" }, function() end)
        assert.are.equal(12 - 5, State.units.d.health, chat())
    end)

    it("P1. a free hit (retaliation) whose retaliator falls in its damage window deals nothing", function()
        -- Red's Reckless Researcher `x` (ranged) is engaged with Blue's Boneclaw Raider `r` (2 health) and shoots
        -- Blue's `d`: `r` gets its free hit. In that hit's damage window Red (the target's owner) plays Echo of
        -- Sarstan, revealing Liastrum Discharge: 2 damage to `r`. Then Red's shot goes on.
        card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("r", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        card_unit("d", "player2", { 0, 1, 3.5 }, RESEARCHER)
        State.players.player1.hand = { ECHO }
        State.players.player1.deck = { DISCHARGE, FILLER }
        activate("x")
        local echo = 0
        local calls = 0
        Actions.perform_attack("x", "d", "ranged", function()
            calls = calls + 1
        end)
        local seen = drive(function(pd)
            if pd.type == "retaliation_offer" then
                return { retaliate = true }
            end
            if pd.type == "swift_reaction" and pd.player_key == "player1" then
                local w = pd.context and pd.context.window_type
                if w == "damage_about_to_be_dealt" and echo == 0 then
                    echo = echo + 1
                    return { card_name = ECHO }
                end
                return nil
            end
            if pd.type == "echo_of_sarstan" then
                return { card_name = DISCHARGE }
            end
            if pd.type == "action_select_spell_target" and pd.player_key == "player1" then
                return { target_id = "r" }
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, echo, "PRECONDITION: Echo of Sarstan cast in the free hit's damage window: " .. s)
        assert.is_nil(State.units.r, "PRECONDITION: Liastrum Discharge defeated the retaliator: " .. s)
        assert.are.equal(12, State.units.x.health, "the free hit dealt nothing: " .. s)
        assert.is_true(State.units.d.health < 12, "control: Red's shot went on and landed: " .. s)
        assert.are.equal(1, calls, s)
    end)

    it("P2. a skill attack (Wild Strike) whose attacker falls in its damage window deals nothing", function()
        Legacies.register("player2", "Essence Burst")
        card_unit("x", "player1", { 0, 1, 0 }, "Cabra Mauler", 3)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 8)
        card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
        State.players.player2.hand = { ECHO }
        State.players.player2.deck = { SOMBER, FILLER }
        activate("x")
        local answer, log = blue_answers("damage_about_to_be_dealt", SOMBER, SOMBER_SLOTS)
        local got = {}
        APSkills.use_skill("x", "Wild Strike", { "d" }, function(r)
            got[#got + 1] = r
        end)
        drive(function(pd)
            if pd.type == "knockback_decision" then
                return { distance = 0 }
            end
            return answer(pd)
        end)
        local s = table.concat(log.prompts, ", ") .. "\n" .. chat()
        assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan cast in the skill attack's damage window: " .. s)
        assert.is_nil(State.units.x, "PRECONDITION: Essence Burst defeated the attacker: " .. s)
        assert.are.equal(11, State.units.d.health, "no damage (8 + 3): " .. s)
        assert.are.equal(1, #got, s)
    end)

    it("P3. a Trial of Stone swing whose swinger falls before its damage deals nothing (no draw)", function()
        -- Red's Raider `a` (3 health) swings at Blue's `d`. Blue holds Disembody (the hit window asks it) and
        -- plays Somber Surrender while that window is up; Essence Burst defeats `a`. No swing back (a is gone), so
        -- 0 against 0: nobody draws.
        Legacies.register("player2", "Essence Burst")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 3)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 8)
        card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
        State.players.player2.hand = { "Disembody", SOMBER }
        activate("a")
        State.players.player1.hand = { "Trial of Stone" }
        local cast = 0
        Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        local seen = drive(function(pd)
            if pd.type == "swift_reaction" and pd.player_key == "player2" then
                local w = pd.context and pd.context.window_type
                if w == "hit_scored" and cast == 0 then
                    cast = cast + 1
                    Spells.play_spell("player2", SOMBER, { "s", "d", 3 })
                end
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, cast, "PRECONDITION: the swing's hit window asked Blue: " .. s)
        assert.is_nil(State.units.a, "PRECONDITION: Essence Burst defeated the swinger: " .. s)
        assert.are.equal(11, State.units.d.health, "the swing dealt nothing (8 + 3): " .. s)
        assert.are.equal(0, #State.players.player1.hand, "Red drew nothing: 0 against 0: " .. s)
    end)

    it("P3b. Trial of Stone: the DEFENDER falls before its swing back lands -- it deals 0, Red draws", function()
        -- Red's Raider `a` (8 health) hits Blue's `d` (7 health) for 4; `d` swings back. In the swing back's hit
        -- window Red (Disembody in hand) plays Somber Surrender: 3 to Red's `s`, `a` recovers 3; Red's Essence Burst
        -- deals 3 to `d` (engaged with `a`): defeated. The swing back deals nothing: 4 against 0, Red draws.
        Legacies.register("player1", "Essence Burst")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 8)
        card_unit("s", "player1", { 0, 1, 8 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 7)
        activate("a")
        State.players.player1.hand = { "Trial of Stone", "Disembody", SOMBER }
        local cast = 0
        Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        local seen = drive(function(pd)
            if pd.type == "swift_reaction" and pd.player_key == "player1" then
                local w = pd.context and pd.context.window_type
                if w == "hit_scored" and cast == 0 then
                    cast = cast + 1
                    Spells.play_spell("player1", SOMBER, { "s", "a", 3 })
                end
            end
            return nil
        end)
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, cast, "PRECONDITION: the swing back's hit window asked Red: " .. s)
        assert.are.equal(9, State.units.s and State.units.s.health, "PRECONDITION: Somber Surrender resolved: " .. s)
        assert.is_nil(State.units.d, "PRECONDITION: Essence Burst defeated the defender: " .. s)
        assert.are.equal(11, State.units.a.health, "the swing back dealt nothing (8 + 3): " .. s)
        local drew = 0
        for _, c in ipairs(State.players.player1.hand) do
            if c == FILLER then
                drew = drew + 1
            end
        end
        assert.are.equal(1, drew, "4 against 0: Red draws: " .. s)
    end)

    it(
        "P4. a Rebounding Throw whose thrower falls before its damage deals nothing; the item is not returned",
        function()
            -- FAQ REBOUNDING THROW: a thrower "defeated before resolving that attack ... can I still return the item
            -- to my hand? A: No." Red's Raider `a` (6 health, Oskarite Blade) throws at Blue's `d`, which is engaged
            -- with it: `d`'s free hit takes 3. In the hit window Blue plays Somber Surrender; Essence Burst's 3
            -- defeats `a`.
            Legacies.register("player2", "Essence Burst")
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 6)
            local ok, why = EffectRegistry.equip_attachment("a", "Oskarite Blade", nil, { reason = "transfer" })
            assert.is_true(ok and true or false, "fixture: equip the Blade: " .. tostring(why))
            card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 8)
            card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
            State.players.player2.hand = { "Disembody", SOMBER }
            activate("a")
            State.players.player1.hand = { "Rebounding Throw" }
            local cast = 0
            Spells.play_spell("player1", "Rebounding Throw", { "a", "d", "Oskarite Blade" })
            local seen = drive(function(pd)
                if pd.type == "retaliation_offer" then
                    return { retaliate = true }
                end
                if pd.type == "swift_reaction" and pd.player_key == "player2" then
                    local w = pd.context and pd.context.window_type
                    if w == "hit_scored" and cast == 0 then
                        cast = cast + 1
                        Spells.play_spell("player2", SOMBER, { "s", "d", 3 })
                    end
                end
                return nil
            end)
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, cast, "PRECONDITION: the throw's hit window asked Blue: " .. s)
            assert.is_nil(State.units.a, "PRECONDITION: Essence Burst defeated the thrower: " .. s)
            assert.are.equal(11, State.units.d.health, "the throw dealt nothing (8 + 3): " .. s)
            for _, c in ipairs(State.players.player1.hand) do
                assert.are_not.equal("Oskarite Blade", c, "the item is not returned: " .. s)
            end
        end
    )

    it(
        "L1. a Spirit attacker that falls with Last Wail: its Last Wail attack deals damage, the interrupted one none",
        function()
            -- Red's Armored Revenant `x` (a Spirit, 3 health; Red's legacy is Last Wail) attacks Blue's `d`. In the
            -- damage window Blue's Echo of Sarstan -> Somber Surrender feeds Essence Burst 3 onto `x`. Last Wail: `x`
            -- acts once more at 1 health and attacks `d` again; that attack is its own and deals damage. Then `x` is
            -- removed and the attack it was making when it fell deals nothing.
            Legacies.register("player1", "Last Wail")
            Legacies.register("player2", "Essence Burst")
            card_unit("x", "player1", { 0, 1, 0 }, "Armored Revenant", 3)
            assert.is_true(EffectRegistry.card_has_subtype("Armored Revenant", "Spirit"), "fixture: a Spirit")
            card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER, 8)
            card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
            State.players.player2.hand = { ECHO }
            State.players.player2.deck = { SOMBER, FILLER }
            activate("x")
            local answer, log = blue_answers("damage_about_to_be_dealt", SOMBER, SOMBER_SLOTS)
            local wail = 0
            local wail_attacks = 0
            local seen = {}
            Actions.perform_attack("x", "d", "melee", function() end)
            for _ = 1, 80 do
                local pd = State.pending_decision
                if not pd then
                    break
                end
                seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
                if pd.type == "last_wail" then
                    wail = wail + 1
                    State.resolve_decision({ last_wail = true })
                elseif pd.type == "action_granted_ap_choose" then
                    -- the Last Wail action: the spirit attacks d again (once), then ends the grant
                    if wail_attacks == 0 then
                        wail_attacks = wail_attacks + 1
                        State.resolve_decision({ target_id = "d", attack_type = "melee" })
                    else
                        State.resolve_decision("end_granted")
                    end
                elseif pd.type == "action_choose_action" or pd.type == "action_select_unit" then
                    break
                else
                    State.resolve_decision(answer(pd))
                end
            end
            local s = table.concat(seen, ", ") .. "\n" .. chat()
            assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan cast: " .. s)
            assert.are.equal(1, wail, "PRECONDITION: Last Wail offered once: " .. s)
            assert.are.equal(1, wail_attacks, "PRECONDITION: the spirit attacked again through Last Wail: " .. s)
            assert.is_nil(State.units.x, "the spirit is removed after its Last Wail action: " .. s)
            assert.are.equal(8 + 3 - 4, State.units.d.health, "only the Last Wail attack's hit for 4 landed: " .. s)
        end
    )

    it(
        "A1. control: an attacker defeated AFTER its damage (the defender's Counterattack) -- the damage stands",
        function()
            -- Armored Revenant: Counterattack ("retaliation on being hit"), resolved after the hit's damage.
            card_unit("x", "player1", { 0, 1, 0 }, RAIDER, 3)
            card_unit("d", "player2", { 1.6, 1, 0 }, "Armored Revenant")
            activate("x")
            State._decision_auto_resolver = function(d)
                if d.type == "retaliation_offer" then
                    return { retaliate = true }
                end
                return nil
            end
            Actions.perform_attack("x", "d", "melee", function() end)
            drive(function(pd)
                if pd.type == "retaliation_offer" then
                    return { retaliate = true }
                end
                return nil
            end)
            assert.is_nil(State.units.x, "PRECONDITION: the Counterattack defeated the attacker: " .. chat())
            assert.are.equal(12 - 4, State.units.d.health, "the attacker's hit for 4 landed first: " .. chat())
            assert.is_falsy(chat():find("deals no damage", 1, true), chat())
        end
    )
end)

-- =========================================================================
-- S284 fix round (independent review)
-- =========================================================================

---Red's Reckless Researcher `x` (ranged) is engaged with Blue's Raiders `r` (2 health) and `r2`, and shoots Blue's
---`d`: two free hits, `r`'s first. In `r`'s free hit's damage window Red plays Ward of Valcaris on `x` and then,
---when `echo` is set, Echo of Sarstan revealing Liastrum Discharge (2 to `r`). Returns the casts made.
local function ward_board(echo)
    card_unit("x", "player1", { 0, 1, 0 }, RESEARCHER)
    card_unit("r", "player2", { 1.6, 1, 0 }, RAIDER, 2)
    card_unit("r2", "player2", { -1.6, 1, 0 }, RAIDER)
    card_unit("d", "player2", { 0, 1, 3.5 }, RESEARCHER)
    State.players.player1.hand = { "Ward of Valcaris", ECHO }
    State.players.player1.deck = { DISCHARGE, FILLER }
    activate("x")
    local casts = {}
    Actions.perform_attack("x", "d", "ranged", function() end)
    local seen = drive(function(pd)
        if pd.type == "retaliation_offer" then
            return { retaliate = true }
        end
        if pd.type == "swift_reaction" and pd.player_key == "player1" then
            local w = pd.context and pd.context.window_type
            if w == "damage_about_to_be_dealt" and State.units.r and #casts < (echo and 2 or 1) then
                local c = (#casts == 0) and "Ward of Valcaris" or ECHO
                casts[#casts + 1] = c
                return { card_name = c }
            end
            return nil
        end
        if pd.type == "echo_of_sarstan" then
            return { card_name = DISCHARGE }
        end
        if pd.type == "action_select_spell_target" and pd.player_key == "player1" then
            local cn = pd.context and (pd.context.card_name or pd.context.spell_name)
            if cn == DISCHARGE then
                return { target_id = "r" }
            end
            return { target_id = "x" }
        end
        return nil
    end)
    return casts, table.concat(seen, ", ") .. "\n" .. chat()
end

local function armed_wards_on(uid)
    local n = 0
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if rec.kind == "prevent_damage" and rec.data and rec.data.target_id == uid then
            n = n + 1
        end
    end
    return n
end

describe("S284 fix round -- a ward cast for a damage that is not dealt is spent with it", function()
    it("W1. Ward of Valcaris cast in the fallen free hit's window does not eat the next free hit", function()
        -- Ward of Valcaris: "Prevent up to 5 damage that would be dealt to an ally from a single source."
        local casts, s = ward_board(true)
        assert.are.equal(2, #casts, "PRECONDITION: Ward then Echo of Sarstan cast in r's window: " .. s)
        assert.is_nil(State.units.r, "PRECONDITION: Liastrum Discharge defeated r: " .. s)
        assert.are.equal(12 - 4, State.units.x.health, "r's hit not dealt; r2's free hit of 4 lands: " .. s)
        assert.are.equal(0, armed_wards_on("x"), "no ward left armed on x: " .. s)
    end)

    it("W2. control: the ward cast for a free hit that IS dealt prevents it; the next one lands", function()
        local casts, s = ward_board(false)
        assert.are.equal(1, #casts, "PRECONDITION: Ward cast in r's window: " .. s)
        assert.are.equal(12 - 4, State.units.x.health, "r's 4 prevented, r2's 4 lands: " .. s)
        assert.are.equal(0, armed_wards_on("x"), s)
    end)

    it("W3. a ward armed BEFORE the window (another damage's) is not touched by the fallen attack", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        activate("x")
        Spells.arm_activation_effect("prevent_damage", { target_id = "d", prevention = 5 })
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        State.units.x.health = 0
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function() end)
        assert.are.equal(1, armed_wards_on("d"), "the earlier ward stays armed: " .. chat())
    end)
end)

describe("S284 fix round -- the window's wards on OTHER units", function()
    it("W4. in the window: the target's new ward is spent; another ally's, and an earlier one, stay", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        card_unit("s", "player2", { 0, 1, 8 }, RESEARCHER)
        activate("x")
        State.players.player2.hand = { "Ward of Valcaris" }
        -- armed before the window (not this damage's): kept
        Spells.arm_activation_effect("prevent_damage", { target_id = "d", prevention = 3 })
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        -- While Blue's damage window is up: a ward on `d` and one on `s` are armed, and the attacker falls.
        State._decision_auto_resolver = function(pd)
            if pd.type == "swift_reaction" then
                Spells.arm_activation_effect("prevent_damage", { target_id = "d", prevention = 5 })
                Spells.arm_activation_effect("prevent_damage", { target_id = "s", prevention = 5 })
                State.units.x.health = 0
            end
            return nil
        end
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function() end)
        drive()
        assert.are.equal(1, armed_wards_on("d"), "the target's window ward is spent, the earlier one kept: " .. chat())
        for _, rec in ipairs(State.activation_spell_effects or {}) do
            if rec.data and rec.data.target_id == "d" then
                assert.are.equal(3, rec.data.prevention, "the one kept is the earlier ward")
            end
        end
        assert.are.equal(1, armed_wards_on("s"), "the other ally's ward stays: " .. chat())
    end)
end)

describe("S284 fix round -- Resonant Guard", function()
    it("W5. Resonant Guard cast in the window of a damage that is not dealt is spent too", function()
        -- Resonant Guard: "Prevent up to X damage that would be dealt to an ally from a single source, where X is
        -- equal to the number of spell cards in your discard pile. You gain echo equal to that amount."
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        activate("x")
        State.players.player2.hand = { "Resonant Guard" }
        local result = Combat.resolve_attack("x", "d", "melee", 15)
        State._decision_auto_resolver = function(pd)
            if pd.type == "swift_reaction" then
                Spells.arm_activation_effect("resonant_guard", { target_id = "d", spell_count = 2 })
                State.units.x.health = 0
            end
            return nil
        end
        Combat.apply_damage("d", result.damage, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = result.result_type, attack = result, attack_type = "melee" },
        }, function() end)
        drive()
        for _, rec in ipairs(State.activation_spell_effects or {}) do
            assert.are_not.equal("resonant_guard", rec.kind, "spent: " .. chat())
        end
    end)
end)

describe("S284 fix round -- Bombardment's splash", function()
    -- Bombardment: "This unit performs a ranged attack. On a hit, it deals 3 damage to each other unit within 3
    -- inches of the defender." Red's Sek'Takar `x` bombards Blue's `d` (5" away); Blue's `s` stands 2" from `d`;
    -- Blue's `h` (8 health) is engaged with `x`: its free hit takes 3. In the damage window Blue's Echo of
    -- Sarstan -> Somber Surrender: 3 to `s`, `h` recovers 3; Essence Burst deals 3 to `x`.
    local function bomb(x_health)
        Legacies.register("player2", "Essence Burst")
        card_unit("x", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist", x_health)
        card_unit("d", "player2", { 5, 1, 0 }, RESEARCHER, 8)
        card_unit("s", "player2", { 7, 1, 0 }, RESEARCHER)
        card_unit("h", "player2", { 0, 1, 1.6 }, RESEARCHER, 8)
        State.players.player2.hand = { ECHO }
        State.players.player2.deck = { SOMBER, FILLER }
        activate("x")
        local answer0, log = blue_answers(
            "damage_about_to_be_dealt",
            SOMBER,
            { { target_id = "s" }, { target_id = "h" }, { card_name = 3 } }
        )
        local got = {}
        APSkills.use_skill("x", "Bombardment", { "d" }, function(r)
            got[#got + 1] = r
        end)
        drive(function(pd)
            if pd.type == "retaliation_offer" then
                return { retaliate = false }
            end
            return answer0(pd)
        end)
        return log, got, table.concat(log.prompts, ", ") .. "\n" .. chat()
    end

    -- S289 (December 2026 FAQ, GUISE OF THE VIDERE p26: Bombardment's splash is "flat damage"; owner 2026-12-23: the
    -- splash is not the attack's damage). Was: "no damage to the defender, no splash".
    it("B1. the attacker falls before its damage: no damage to the defender, the splash still lands", function()
        local log, got, s = bomb(6)
        assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan cast: " .. s)
        assert.is_nil(State.units.x, "PRECONDITION: Essence Burst defeated the attacker: " .. s)
        assert.are.equal(8, State.units.d.health, "no damage to the defender: " .. s)
        assert.are.equal(12 - 3 - 3, State.units.s.health, "Somber Surrender's 3 and the splash's 3: " .. s)
        assert.are.equal(1, #got, s)
        assert.is_nil(chat():find("no splash damage", 1, true), s)
    end)

    it("B2. control: the attacker survives -- the hit and the splash land", function()
        local log, _, s = bomb(16)
        assert.are.equal(1, log.echo, "PRECONDITION: Echo of Sarstan cast: " .. s)
        assert.are.equal(
            16 - 3 - 3,
            State.units.x.health,
            "PRECONDITION: the free hit and Essence Burst dealt 3 each: " .. s
        )
        assert.is_true(State.units.d == nil or State.units.d.health < 8, "the hit landed: " .. s)
        assert.are.equal(12 - 3 - 3, State.units.s.health, "Somber's 3 and the splash's 3: " .. s)
    end)
end)

describe("S284 fix round -- the rest", function()
    it("S1. a spell attack whose thrower fell before its damage: its target is not recorded as in the spell", function()
        -- Rebounding Throw's damage is spell damage; the record Mystic Reverberation reads (`requested_damage`) is
        -- written only once the entry check has passed.
        local recorded = {}
        local real = Combat._record_spell_effect
        stub(Combat, "_record_spell_effect", function(uid, field, n)
            recorded[#recorded + 1] = tostring(uid) .. ":" .. tostring(field)
            return real(uid, field, n)
        end)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RESEARCHER)
        local result = Combat.resolve_attack("a", "d", "ranged", 15)
        State.units.a.health = 0
        Combat.apply_damage("d", result.damage, {
            source = "spell",
            source_unit_id = "a",
            source_context = { rebounding_throw = true, attack = result, attack_type = "ranged" },
        }, function() end)
        assert.are.equal(12, State.units.d.health, chat())
        for _, r in ipairs(recorded) do
            assert.are_not.equal("d:requested_damage", r, "not recorded: " .. table.concat(recorded, ", "))
        end
        -- control: a thrower standing -> recorded as before
        State.units.a.health = 12
        Combat.apply_damage("d", 1, {
            source = "spell",
            source_unit_id = "a",
            source_context = { rebounding_throw = true, attack = result, attack_type = "ranged" },
        }, function() end)
        assert.are.equal("d:requested_damage", recorded[1], table.concat(recorded, ", "))
    end)

    it("S2. Combat.reset forgets the defeated units' names", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
        State.units.x.health = 0
        Combat.process_defeat("x", nil, function() end)
        assert.is_nil(State.units.x, "fixture: defeated")
        Combat.reset()
        local result = { result_type = "hit", damage = 4 }
        Combat.apply_damage("d", 4, {
            source = "attack",
            source_unit_id = "x",
            source_context = { attack_result = "hit", attack = result, attack_type = "melee" },
        }, function() end)
        -- S289: an attacker gone with no defeat remembered reads as removed, not defeated, and removed attackers deal
        -- their damage now (was: "The attacker is no longer on the battlefield", nothing dealt)
        assert.is_nil(chat():find("was defeated before", 1, true), chat())
        assert.are.equal(12 - 4, State.units.d.health, chat())
    end)

    it(
        "S3. a Spirit defeated STANDING with Last Wail is not fallen while it acts: its Last Wail attack lands",
        function()
            -- The on_before_defeat door (Combat.offer_before_defeat): a defeat with no damage (Pact of Demise, Gift
            -- of Flesh) at health above 0. Red's Armored Revenant `x` (Spirit, 12 health) is defeated standing; Last
            -- Wail: it attacks Blue's `d` before it is removed.
            Legacies.register("player1", "Last Wail")
            card_unit("x", "player1", { 0, 1, 0 }, "Armored Revenant")
            card_unit("d", "player2", { 1.6, 1, 0 }, RESEARCHER)
            activate("x")
            local wail, attacks = 0, 0
            local done = 0
            Combat.process_defeat("x", nil, function()
                done = done + 1
            end)
            for _ = 1, 40 do
                local pd = State.pending_decision
                if not pd then
                    break
                end
                if pd.type == "last_wail" then
                    wail = wail + 1
                    assert.is_true(
                        Combat._pre_defeat_asking.x == true,
                        "PRECONDITION: the standing-defeat door is open"
                    )
                    State.resolve_decision({ last_wail = true })
                elseif pd.type == "action_granted_ap_choose" then
                    if attacks == 0 then
                        attacks = attacks + 1
                        assert.is_true(State.units.x.health > 0, "PRECONDITION: acting at its own health")
                        State.resolve_decision({ target_id = "d", attack_type = "melee" })
                    else
                        State.resolve_decision("end_granted")
                    end
                elseif pd.type == "action_choose_action" or pd.type == "action_select_unit" then
                    break
                else
                    State.resolve_decision(nil)
                end
            end
            assert.are.equal(1, wail, "PRECONDITION: Last Wail offered: " .. chat())
            assert.are.equal(1, attacks, "PRECONDITION: the Spirit attacked: " .. chat())
            assert.are.equal(12 - 4, State.units.d.health, "its Last Wail attack's hit for 4 landed: " .. chat())
            assert.is_nil(State.units.x, "removed after its action: " .. chat())
            assert.are.equal(1, done, chat())
        end
    )
end)
