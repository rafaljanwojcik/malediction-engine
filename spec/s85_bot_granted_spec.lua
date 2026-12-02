-- S85 (Stage 3 milestone 3, stage 1): the bot answers GRANTED actions.
--
-- Delegated rulings, as built (recorded here by id; the full text and the cost
-- of each if wrong are in the S85 progress log):
--   BOT3-a  action_granted_attack_target: the painted targets only
--           (context.targets, `{ target_id, attack_type }` with the painted
--           attack_type), ranked from the GRANTED unit's side -- a likely kill
--           first, then the lowest HP (BOT-g). Never a unit the bot owns.
--   BOT3-b  action_granted_move: Bot.granted_moves -- the M1 sampler aimed at
--           Bot.move_goal, every sample judged by Movement.validate_move WITH
--           Movement.grant_move_opts(uid, context.max_inches) (Relentless
--           Surge's 3"), the run itself capped too. Nothing while the unit is
--           engaged and the grant provokes (no_retaliation false), nothing when
--           the unit already has an attack target; no legal sample -> decline.
--   BOT3-c  action_granted_choose: a painted attack first, else a move, else
--           decline.
--   BOT3-d  action_granted_ap_choose: the engine's grant is ONE action costing
--           up to ap_budget (Actions.execute_granted_ap_action consumes it after
--           a single sub-action; a refusal is refunded and re-prompted) -- the
--           brief's "loop" does not exist. The answer is the best single
--           action: per target (kill first, then lowest HP) the attack skills
--           of Bot.SKILL_KINDS the prompt offers (plan set for the picker),
--           then the plain painted attack (BOT2-e's order); then a move; then
--           "end_granted". A skill chosen at a budget is tried at that budget
--           (no re-choice after a refusal); the watchdog key carries
--           context.ap_budget. Since S85 fix round 1 (BOT3-ctl-2, an ENGINE
--           fix in lua/actions.lua) the granted-AP move provokes the free hits
--           for leaving an engagement, as the bot always assumed.
--   BOT3-l  (fix round 1) ONE rule for a BORROWED unit (Entrap the Mind's
--           controlled enemy, Last Wail's dying spirit): it only ever ATTACKS
--           the opponent -- never moved on any prompt, never picked for a
--           move-only grant -- and the opponent's unit under the bot's Entrap
--           is never a friendly effect's target (_own honours
--           _entrapped_true_owner at every friendly read).
--   BOT3-m  (fix round 1) The activation's one spell slot goes by VALUE TIER
--           before cost: damage / heal, then grant / control, then utility; a
--           move grant never on the active unit while it can still move.
--   BOT3-e  action_granted_ap_skill_target: the M2 skill-target answer, behind
--           the same plan gate (_slot_owned).
--   BOT3-f  Entrap the Mind: castable only on a non-Seeker enemy that, once
--           flipped, could attack one of ITS OWN side's units (its true
--           owner's), and that is not a likely kill for the active unit's own
--           attack this activation (the flip would cost that kill); ranked by
--           its best such target. Its attacks then land on
--           the opponent's units only (the engine paints from the flipped
--           owner; the bot also filters).
--   BOT3-g  Grant spells (Valorous Command, Liastrum Stride, Adrenaline Rush,
--           Unstoppable Rush) are unlocked; each is cast only when some ally
--           benefits -- an attack target for the attack / AP grants, a useful
--           move for the move grant -- and the ally is ranked per effect:
--           best attack target for attack / AP, farthest from its goal for move.
--   BOT3-h  Battle Cry joins Bot.SKILL_KINDS as kind "grant": its ally is the
--           one with the best attack target, else the one farthest from its
--           goal with a useful move. With an attacking ally it ranks after the
--           active unit's own attacks and after a legal charge (fix round 1:
--           its 1 AP would make the charge unaffordable); a move-only Battle
--           Cry ranks with the utilities.
--   BOT3-i  relentless_surge: discard a DEAD card (a spell Bot.spell_exclusion
--           rules out) for the 3" move, only when the move has a legal sample.
--   BOT3-j  dreadful_command: the eligible ally with an attack target, else a
--           useful move; none -> decline.
--   BOT3-k  last_wail: yes when the spirit has an attack target; else no (its
--           one action could only be a move, which a borrowed unit never
--           makes).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, 12 HP, melee 4/2, SPD 6, no AP skills
local MAULER = "Cabra Mauler" -- basic, Wild Strike (a grantable attack skill), SPD 6
local COMMANDER = "Warfront Commander" -- elite, Battle Cry, SPD 6
local VALOROUS = "Valorous Command" -- 2 echo, grant_attack
local STRIDE = "Liastrum Stride" -- 1 echo, grant_move, no retaliation
local ADRENALINE = "Adrenaline Rush" -- 3 echo, grant_ap_action budget 1
local UNSTOPPABLE = "Unstoppable Rush" -- 4 echo, grant_ap_action budget 2
local ENTRAP = "Entrap the Mind" -- 6 echo, enemies, control for 2 AP
local ARCHER = "Deadeye Archer" -- basic, range 8, SPD 6
local SEEKER = "Thundersteps" -- a Seeker, melee, SPD 6
local PRIEST = "Valcarist Priest" -- Heal 2, range 6
local DEAD = "Corpse Explosion" -- a spell the bot never casts (Bot.SPELL_EXCLUDED)
local LIVE = "Liastrum Discharge" -- a spell the bot casts
local DEAD2 = "Death's Call" -- another spell the bot never casts
local HEALING = "Healing Light" -- channel, allies, heal
local RITES = "Rites of Healing" -- channel, a MODE slot first, then an ally slot
local BINDINGS = "Dark Bindings" -- channel, 2 echo, exhaust a basic enemy (a utility)

local said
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

local function activate(uid)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

local function offered_spells(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        if type(a.value) == "table" and a.value.action == "spell" then
            table.insert(out, a.value.card_name)
        end
    end
    return out
end

---The menu's answers as short words (tried ones included).
local function words(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" then
            table.insert(out, "skill:" .. v.skill_name)
        elseif type(v) == "table" and v.action == "attack" then
            table.insert(out, "attack:" .. v.target_id)
        elseif type(v) == "table" and v.action ~= nil then
            table.insert(out, tostring(v.action))
        elseif type(v) == "table" and v.target_id then
            table.insert(out, "target:" .. v.target_id)
        elseif type(v) == "table" and v.destination then
            table.insert(out, "dest")
        elseif type(v) == "table" then
            table.insert(out, tostring(v.action))
        else
            table.insert(out, tostring(v))
        end
    end
    return out
end

local function index_of(list, w)
    for i, x in ipairs(list) do
        if x == w then
            return i
        end
    end
    return nil
end

local function dist(a, b)
    local dx, dz = a[1] - b[1], a[3] - b[3]
    return Movement.to_inches(math.sqrt(dx * dx + dz * dz))
end

before_each(function()
    _tts_mock.snapshot()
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 20
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S85 BOT3-a / BOT3-g -- a granted attack (Valorous Command), end to end", function()
    it("casts on the ally with a target, then the granted attack kills the low-HP enemy", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("low", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        card_unit("big", "player1", { 0, 1, 1.6 }, RAIDER, 9)
        State.players.player2.hand = { VALOROUS }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = VALOROUS }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_spell_target", picker.type)
        assert.are.same({ target_id = "pal" }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        local g = State.pending_decision
        assert.are.equal("action_granted_attack_target", g.type)
        assert.are.equal("player2", g.player_key)
        assert.are.same({ target_id = "low", attack_type = "melee" }, Bot.choose(g), "kill first")
        assert.are.equal("acted", Bot.tick())
        assert.is_true(State.units.low == nil or State.units.low.health <= 0, "the kill landed")
        assert.are.equal(9, State.units.big.health)
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)

    it("not cast when no ally has a target; ranked by the best target when several do", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("pal2", "player2", { 8, 1, 8 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, -12 }, RAIDER)
        State.players.player2.hand = { VALOROUS }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        -- pal can hit a 9-HP enemy, pal2 a 3-HP one (a kill).
        card_unit("e9", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        card_unit("e3", "player1", { 9.6, 1, 8 }, RAIDER, 3)
        assert.are.same({ VALOROUS }, offered_spells(menu("me")))
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = VALOROUS }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = VALOROUS, valid_targets = { { unit_id = "pal" }, { unit_id = "pal2" } } },
        }
        -- _rank_allies (most damaged) would also say pal2 here; flip the damage
        -- so only the grant ranking picks pal2.
        State.units.pal.health = 1
        State.units.pal2.health = 12
        assert.are.same({ target_id = "pal2" }, Bot.choose(d), "the ally with the kill, not the most damaged")
    end)

    it("the granted attack never names a unit the bot owns and keeps the painted attack_type", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("mine", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("foe", "player1", { 0, 1, 1.6 }, RAIDER, 9)
        local d = {
            type = "action_granted_attack_target",
            player_key = "player2",
            context = {
                unit_id = "pal",
                targets = {
                    { unit_id = "mine", attack_type = "melee" },
                    { unit_id = "foe", attack_type = "ranged" },
                },
            },
        }
        local answers = Bot.decision_answers(d)
        assert.are.same({ target_id = "foe", attack_type = "ranged" }, answers[1].value)
        for _, a in ipairs(answers) do
            if type(a.value) == "table" then
                assert.are_not.equal("mine", a.value.target_id)
            end
        end
        assert.are.equal("decline", answers[2].value)
    end)
end)

-- =========================================================================
describe("S85 BOT3-b -- a granted move", function()
    it("Relentless Surge's 3-inch cap: every destination is within 3 inches and passes the grant validation", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "action_granted_move",
            player_key = "player2",
            context = { unit_id = "pal", max_inches = 3, no_retaliation = false },
        }
        local n = 0
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.destination then
                n = n + 1
                assert.is_true(dist({ 0, 1, 0 }, a.value.destination) <= 3.001, "within the 3-inch cap")
                local v = Movement.validate_move("pal", a.value.destination, Movement.grant_move_opts("pal", 3))
                assert.is_true(v.valid, tostring(v.reason))
            end
        end
        assert.is_true(n > 0, "a legal destination was found")
        -- Uncapped (an ordinary grant) the same unit runs its full SPD.
        d.context.max_inches = nil
        local first = Bot.choose(d)
        assert.is_true(dist({ 0, 1, 0 }, first.destination) > 5, "SPD 6 run without the cap")
    end)

    it("the engine's own granted-move door accepts the capped answer (end to end)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        activate("me")
        local done = 0
        local ga = { unit_id = "pal", action = "move", max_inches = 3 }
        table.insert(State.current_activation.granted_actions, ga)
        Phases._prompt_granted_move(ga, function()
            done = done + 1
        end)
        assert.are.equal("action_granted_move", State.pending_decision.type)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, done)
        assert.is_true(ga.consumed == true, "the grant was spent on a move")
        local moved = dist({ 0, 1, 0 }, State.units.pal.position)
        assert.is_true(moved > 2 and moved <= 3.001, "moved " .. moved .. " inches")
    end)

    it("an engaged unit does not take a provoking granted move; a no-retaliation one does", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player1", { -15, 1, 0 }, RAIDER, 1)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("pal"), "fixture: engaged")
        local d = {
            type = "action_granted_move",
            player_key = "player2",
            context = { unit_id = "pal", no_retaliation = false },
        }
        assert.are.same({ "decline" }, words(d))
        d.context.no_retaliation = true
        assert.are.same({ "decline" }, words(d), "a unit with an attack target stays put")
        -- Nothing in reach, and a goal far away: only the retaliation rule is left.
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Bot, "move_goal", function()
            return { position = State.units.far.position, radius = 0.75, kind = "enemy", id = "far" }
        end)
        d.context.no_retaliation = false
        assert.are.same({ "decline" }, words(d), "engaged + provoking: decline")
        d.context.no_retaliation = true
        assert.are.equal("dest", words(d)[1], "no retaliation: the move is taken")
    end)

    it("a unit that can already shoot something does not take a granted move", function()
        card_unit("archer", "player2", { 0, 1, 0 }, ARCHER)
        card_unit("foe", "player1", { 6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_false(Engagement.is_engaged("archer"), "fixture: not engaged")
        assert.is_true(#Phases._get_valid_attack_targets("archer") > 0, "fixture: a ranged target")
        local d = { type = "action_granted_move", player_key = "player2", context = { unit_id = "archer" } }
        assert.are.same({ "decline" }, words(d))
        State.units.foe.position = { 0, 1, 14 } -- out of range: now it approaches
        assert.are.equal("dest", words(d)[1])
    end)

    it("the cap bounds the PATH too: a sample whose detour is longer than 3 inches is never offered", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("wall", "player2", { 1.6, 1, 0.6 }, RAIDER) -- across the straight line to the goal
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "action_granted_move",
            player_key = "player2",
            context = { unit_id = "pal", max_inches = 3, no_retaliation = false },
        }
        local straight = Movement.validate_move("pal", { 3, 1, 0 })
        local capped = Movement.validate_move("pal", { 3, 1, 0 }, Movement.grant_move_opts("pal", 3))
        assert.is_true(straight.valid and not capped.valid, "fixture: only a >3-inch detour reaches it")
        local n = 0
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.destination then
                n = n + 1
                local v = Movement.validate_move("pal", a.value.destination, Movement.grant_move_opts("pal", 3))
                assert.is_true(v.valid, tostring(v.reason))
            end
        end
        assert.is_true(n > 0, "a capped answer was still produced")
    end)

    it("no legal destination: decline", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        stub(Movement, "validate_move", function()
            return { valid = false, reason = "spec: blocked" }
        end)
        local d = { type = "action_granted_move", player_key = "player2", context = { unit_id = "pal" } }
        assert.are.equal("decline", Bot.choose(d))
    end)

    it("a refused destination is followed by the next one, then the decline (no spin)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        activate("me")
        local done = 0
        local ga = { unit_id = "pal", action = "move" }
        table.insert(State.current_activation.granted_actions, ga)
        -- The bot's own sampler judges legality with the real validate_move;
        -- the door (Phases._granted_destination) refuses every answer.
        local door = 0
        stub(Phases, "_granted_destination", function(_, _, _, _, _, reraise, give_up)
            door = door + 1
            if door > 20 then
                give_up("destination")
                return nil
            end
            reraise()
            return nil
        end)
        Phases._prompt_granted_move(ga, function()
            done = done + 1
        end)
        for _ = 1, 40 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done, "the drain moved on")
        assert.is_true(ga.skipped == true, "declined, not consumed")
        assert.is_true(door <= Bot.MOVE_KEEP + 1, "each sample tried once: " .. door)
    end)
end)

-- =========================================================================
describe("S85 BOT3-c -- a granted attack-or-move (Battle Cry / Dreadful Command)", function()
    it("attack when something is painted, else move, else decline", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "action_granted_choose",
            player_key = "player2",
            context = { unit_id = "pal", targets = {}, no_retaliation = false },
        }
        assert.are.equal("dest", words(d)[1])
        d.context.targets = { { unit_id = "foe", attack_type = "melee" } }
        assert.are.equal("target:foe", words(d)[1])
        d.context.targets = {}
        State.units.foe = nil
        assert.are.equal("decline", Bot.choose(d), "nothing to do")
    end)

    it("an engaged unit: no move while the grant provokes, a move when it does not", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("far", "player1", { -15, 1, 0 }, RAIDER)
        Engagement.update()
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Bot, "move_goal", function()
            return { position = State.units.far.position, radius = 0.75, kind = "enemy", id = "far" }
        end)
        local d = {
            type = "action_granted_choose",
            player_key = "player2",
            context = { unit_id = "pal", targets = {}, no_retaliation = false },
        }
        assert.are.same({ "decline" }, words(d))
        d.context.no_retaliation = true
        assert.are.equal("dest", words(d)[1])
    end)

    it("a borrowed unit is never moved on a granted move or attack-or-move prompt", function()
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local mv = { type = "action_granted_move", player_key = "player2", context = { unit_id = "h1" } }
        local ch = {
            type = "action_granted_choose",
            player_key = "player2",
            context = { unit_id = "h1", targets = {}, no_retaliation = true },
        }
        assert.are.equal("dest", words(mv)[1], "fixture: an own unit moves")
        assert.are.equal("dest", words(ch)[1], "fixture: an own unit moves")
        State.units.h1._entrapped_true_owner = "player1"
        assert.are.same({ "decline" }, words(mv))
        assert.are.same({ "decline" }, words(ch))
    end)
end)

-- =========================================================================
describe("S85 BOT3-d -- the granted AP action (Adrenaline / Unstoppable Rush)", function()
    it("the grant is ONE action: nothing in reach -> one move toward the goal, and the grant is spent", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 6, 1, 0 }, RAIDER, 9)
        activate("me")
        local done = 0
        local entry = { unit_id = "pal", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._run_granted_ap_action(entry, function()
            done = done + 1
        end)
        local first = State.pending_decision
        assert.are.equal("action_granted_ap_choose", first.type)
        assert.is_not_nil(Bot.choose(first).destination, "nothing painted: move")
        for _ = 1, 20 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done, "the prompt ended by itself")
        assert.is_true(entry.consumed == true, "one sub-action spent the grant")
        assert.is_true(dist({ 0, 1, 0 }, State.units.pal.position) > 3, "it approached")
        assert.are.equal(9, State.units.foe.health)
    end)

    it("a second grant to the same unit straight after one that changed nothing is a fresh question", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        activate("me")
        -- Each sub-action is spent the way the door spends it (debit, consume)
        -- but changes nothing on the board -- the public fingerprint is equal.
        local attacks = 0
        stub(Actions, "execute_granted_ap_action", function(uid, kind, _, cb)
            for _, ga in ipairs(State.current_activation.granted_actions) do
                if ga.unit_id == uid and not ga.consumed and not ga.closed then
                    ga.ap_budget = ga.ap_budget - 1
                    ga.consumed = true
                    break
                end
            end
            if kind == "attack" then
                attacks = attacks + 1
            end
            cb({ valid = true })
        end)
        local done = 0
        local first = { unit_id = "pal", action = "ap_action", ap_budget = 2 }
        local second = { unit_id = "pal", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, first)
        table.insert(State.current_activation.granted_actions, second)
        Phases._run_granted_ap_action(first, function()
            -- straight into a second grant: nothing resolved in between
            Phases._run_granted_ap_action(second, function()
                done = done + 1
            end)
        end)
        for _ = 1, 20 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done)
        assert.are.equal(2, attacks, "each grant went on the attack (answer #1), not the next fallback")
        assert.is_true(first.consumed and second.consumed)
    end)

    it("an attack in reach is the one action (a hit lands)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        activate("me")
        local done = 0
        local entry = { unit_id = "pal", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._run_granted_ap_action(entry, function()
            done = done + 1
        end)
        assert.are.same({ target_id = "foe", attack_type = "melee" }, Bot.choose(State.pending_decision))
        for _ = 1, 20 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done)
        assert.are.equal(5, State.units.foe.health, "4 damage")
        assert.is_true(entry.consumed == true)
    end)

    it("refusals cannot spin: the skill tried once, the attack, then end_granted", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        activate("me")
        local calls = {}
        stub(Actions, "execute_granted_ap_action", function(_, kind, params, cb)
            table.insert(calls, kind .. ":" .. tostring(params.skill_name or params.target_id))
            cb({ valid = false, reason = "spec: refused" })
        end)
        local done = 0
        local entry = { unit_id = "pal", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._run_granted_ap_action(entry, function()
            done = done + 1
        end)
        local skills = {}
        for _, s in ipairs(State.pending_decision.context.available_skills) do
            skills[s.skill_name] = true
        end
        assert.is_true(skills["Wild Strike"], "fixture: Wild Strike is grantable")
        local w = words(State.pending_decision)
        assert.are.equal("skill:Wild Strike", w[1], "the attack skill on the best target first (BOT2-e order)")
        assert.are.equal("target:foe", w[2], "then the plain attack on it")
        assert.are.equal("end_granted", w[#w])
        for _ = 1, 60 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done, "the prompt ended")
        local skill_uses = 0
        for _, c in ipairs(calls) do
            if c:find("^skill:") then
                skill_uses = skill_uses + 1
            end
        end
        assert.are.equal(1, skill_uses, "the refused skill was not chosen again: " .. table.concat(calls, ","))
        assert.is_true(#calls <= 3, "bounded: " .. table.concat(calls, ","))
        assert.is_true(entry.closed == true)
    end)

    it("the granted skill picker is answered from the plan the prompt set", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, MAULER)
        card_unit("hi", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        card_unit("lo", "player1", { 0, 1, 1.6 }, RAIDER, 5)
        activate("me")
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        local done = 0
        local entry = { unit_id = "pal", action = "ap_action", ap_budget = 1 }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._run_granted_ap_action(entry, function()
            done = done + 1
        end)
        assert.are.same({ action = "skill", skill_name = "Wild Strike" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_granted_ap_skill_target", picker.type)
        assert.are.same({ target_id = "lo" }, Bot.choose(picker), "lowest HP")
        assert.are.equal("acted", Bot.tick())
        -- S112: a hit may raise Knockback's push prompt first (the die is
        -- not fixed here; the RNG stream moved) -- tick it through, bounded.
        for _ = 1, 5 do
            if done > 0 then
                break
            end
            Bot.tick()
        end
        assert.are.equal(1, done)
        assert.is_true(State.units.lo == nil or State.units.lo.health < 5)
        assert.are.equal(9, State.units.hi.health)
    end)
end)

-- =========================================================================
describe("S85 BOT3-f -- Entrap the Mind", function()
    it("castable only on an enemy that could hit its OWN side once flipped", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        -- lone sits next to the bot's unit: BEFORE the flip it has a target
        -- (me), after it has none (its allies are far away).
        card_unit("lone", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("other", "player1", { -14, 1, 14 }, RAIDER)
        State.players.player2.hand = { ENTRAP }
        activate("me")
        assert.is_true(#Phases._get_valid_attack_targets("lone") > 0, "fixture: lone can hit me pre-flip")
        assert.are.same({}, offered_spells(menu("me")))
        -- Now two enemies stand together: either could hit the other.
        card_unit("h2", "player1", { -14, 1, 15.6 }, RAIDER, 4)
        assert.are.same({ ENTRAP }, offered_spells(menu("me")))
    end)

    it("a borrowed unit never moves: with nothing in reach its one action is end_granted", function()
        card_unit("h1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("h2", "player1", { 10, 1, 0 }, RAIDER)
        card_unit("me", "player2", { -10, 1, 0 }, RAIDER)
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "h1", ap_budget = 2, targets = {}, available_skills = {} },
        }
        -- An own unit in the same spot would approach.
        State.units.h1.owner = "player2"
        Engagement.update()
        assert.are.equal("dest", words(d)[1], "fixture: an own unit moves")
        -- Flipped by Entrap the Mind: the same unit, borrowed.
        State.units.h1._entrapped_true_owner = "player1"
        assert.are.same({ "end_granted" }, words(d))
        -- A spirit inside its Last Wail sub-activation is borrowed too.
        State.units.h1._entrapped_true_owner = nil
        assert.are.equal("dest", words(d)[1], "fixture: own again")
        State.current_activation = { unit_id = "h1", ap = 2, granted_actions = {} }
        Legacies._last_wail_active = true
        local ok, w = pcall(words, d)
        Legacies._last_wail_active = false
        State.current_activation = nil
        assert.is_true(ok, tostring(w))
        assert.are.same({ "end_granted" }, w)
    end)

    it("a ranged enemy counts: castable when it could SHOOT one of its own side once flipped", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("a", "player1", { 0, 1, 10 }, ARCHER)
        card_unit("b", "player1", { 6, 1, 10 }, RAIDER)
        State.players.player2.hand = { ENTRAP }
        activate("me")
        assert.are.same({ ENTRAP }, offered_spells(menu("me")))
        State.units.b.position = { 0, 1, -2 } -- out of the archer's 8 inches
        assert.are.same({}, offered_spells(menu("me")))
    end)

    it("end to end: the controlled enemy attacks its own side, never the bot's unit", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("h1", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("h2", "player1", { 3.2, 1, 0 }, RAIDER, 4)
        State.players.player2.hand = { ENTRAP }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = ENTRAP }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_spell_target", picker.type)
        local pick = Bot.choose(picker)
        -- h1 would hit h2 (4 HP: a kill); h2 would hit h1 (12 HP): h1.
        assert.are.equal("h1", pick.target_id)
        local controlled = pick.target_id
        local victim = (controlled == "h1") and "h2" or "h1"
        assert.are.equal("acted", Bot.tick())
        local loop = State.pending_decision
        assert.are.equal("action_granted_ap_choose", loop.type)
        assert.are.equal("player2", loop.player_key, "the bot drives the controlled enemy")
        local a = Bot.choose(loop)
        assert.are.equal(victim, a.target_id, "its own side, not the bot's unit")
        local hp_before = State.units[victim].health
        for _ = 1, 20 do
            local d = State.pending_decision
            if not d or d.type ~= "action_granted_ap_choose" then
                break
            end
            Bot.tick()
        end
        assert.is_true(State.units[victim] == nil or State.units[victim].health < hp_before)
        assert.are.equal(12, State.units.me.health, "the bot's unit untouched")
    end)
end)

-- =========================================================================
describe("S85 BOT3-g -- grant spells are cast only when an ally benefits", function()
    it("Liastrum Stride: an ally far from its goal; none -> not cast; farthest first", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { STRIDE }
        activate("me")
        -- me is in contact (an attack target); nobody else to move.
        assert.are.same({}, offered_spells(menu("me")))
        card_unit("near", "player2", { 0, 1, 6 }, RAIDER)
        card_unit("far", "player2", { 0, 1, 14 }, RAIDER)
        assert.are.same({ STRIDE }, offered_spells(menu("me")))
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = STRIDE }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = {
                card_name = STRIDE,
                valid_targets = { { unit_id = "me" }, { unit_id = "near" }, { unit_id = "far" } },
            },
        }
        local ids = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.target_id then
                table.insert(ids, a.value.target_id)
            end
        end
        assert.are.same({ "far", "near" }, ids, "farthest from its goal first; me (in contact) never")
    end)

    it("Adrenaline / Unstoppable Rush: only when some ally has an attack target", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 0 }, RAIDER)
        State.players.player2.hand = { ADRENALINE, UNSTOPPABLE }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        State.units.foe.position = { 1.6, 1, 0 }
        Engagement.update()
        assert.are.same({ ADRENALINE, UNSTOPPABLE }, offered_spells(menu("me")))
    end)
end)

-- =========================================================================
describe("S85 BOT3-h -- Battle Cry", function()
    it("is offered, and its ally is the one with the best attack target (not the most damaged)", function()
        card_unit("me", "player2", { 0, 1, 0 }, COMMANDER)
        card_unit("pal", "player2", { 5.6, 1, 1.6 }, RAIDER) -- beside foe, clear of the charge lane
        card_unit("hurt", "player2", { -4, 1, 0 }, RAIDER, 2)
        card_unit("foe", "player1", { 5.6, 1, 0 }, RAIDER, 3)
        activate("me")
        assert.are.equal("grant", Bot.SKILL_KINDS["Battle Cry"])
        local w = words(menu("me"))
        assert.is_not_nil(index_of(w, "skill:Battle Cry"), table.concat(w, ","))
        -- Fix round 1 (MINOR-4): a legal charge comes FIRST -- Battle Cry's
        -- 1 AP would leave it unaffordable (the earlier pin had Battle Cry
        -- suppress the charge; ruled wrong).
        assert.is_true(Movement.validate_charge("me", "foe").valid, "fixture: a charge is legal")
        assert.are.equal("charge", w[1], table.concat(w, ","))
        assert.are.equal("skill:Battle Cry", w[2], table.concat(w, ","))
        -- With no charge to make, Battle Cry leads; walk it end to end.
        stub(Movement, "validate_charge", function()
            return { valid = false, reason = "spec: no charge" }
        end)
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("skill:Battle Cry", words(d)[1], table.concat(words(d), ","))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_skill_target", picker.type)
        assert.are.same({ target_id = "pal" }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        local g = State.pending_decision
        assert.are.equal("action_granted_choose", g.type)
        assert.are.same({ target_id = "foe", attack_type = "melee" }, Bot.choose(g))
        assert.are.equal("acted", Bot.tick())
        assert.is_true(State.units.foe == nil or State.units.foe.health <= 0)
    end)

    it("no ally benefits: Battle Cry is not offered", function()
        card_unit("me", "player2", { 0, 1, 0 }, COMMANDER)
        card_unit("pal", "player2", { 0, 1, 1.6 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        -- pal touches me only; foe is engaged with me, and pal can reach it?
        -- Make pal stationary and target-less to be sure.
        stub(Phases, "_get_valid_attack_targets", function(uid)
            if uid == "pal" then
                return {}
            end
            return { { unit_id = "foe", attack_type = "melee" } }
        end)
        State.units.pal.stats.spd = nil
        assert.is_nil(index_of(words(menu("me")), "skill:Battle Cry"))
    end)
end)

-- =========================================================================
describe("S85 BOT3-i..k -- the may-prompts that lead to a grant", function()
    it("relentless_surge: discards a dead card for a useful move; else declines", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local d =
            { type = "relentless_surge", player_key = "player2", context = { unit_id = "me", card_name = RAIDER } }
        State.players.player2.hand = { LIVE, DEAD }
        assert.is_not_nil(Bot.spell_exclusion(DEAD), "fixture: a dead card")
        assert.is_nil(Bot.spell_exclusion(LIVE), "fixture: a live card")
        assert.are.same({ card_name = DEAD }, Bot.choose(d))
        State.players.player2.hand = { LIVE, RAIDER }
        assert.are.equal("decline", Bot.choose(d), "no dead card: keep the hand")
        State.players.player2.hand = { DEAD }
        State.units.foe.position = { 1.6, 1, 0 }
        Engagement.update()
        assert.are.equal("decline", Bot.choose(d), "engaged / in reach: no move worth a card")
    end)

    it("dreadful_command: the eligible ally with an attack target", function()
        card_unit("a", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "dreadful_command",
            player_key = "player2",
            context = {
                eligible = { "a", "b" },
                entries = { { label = RAIDER, name = "a" }, { label = RAIDER, name = "b" } },
            },
        }
        assert.are.same({ card_name = "b" }, Bot.choose(d))
        State.units.a.stats.spd = nil
        State.units.foe = nil
        assert.are.equal("decline", Bot.choose(d), "nobody would use it")
    end)

    it("last_wail: yes when the spirit can still hit an enemy", function()
        card_unit("sp", "player2", { 0, 1, 0 }, RAIDER, 0)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local d =
            { type = "last_wail", player_key = "player2", context = { unit_id = "sp", card_name = RAIDER, ap = 2 } }
        assert.are.same({ last_wail = true }, Bot.choose(d))
        State.units.foe.position = { 6, 1, 0 }
        Engagement.update()
        assert.are.same({ last_wail = false }, Bot.choose(d), "out of reach: its one action buys nothing")
        State.units.foe = nil
        assert.are.same({ last_wail = false }, Bot.choose(d), "no enemy left: no")
    end)
end)

-- =========================================================================
describe("S85 fix round 1 -- Entrap ranking, Seekers, the active unit's kill", function()
    local function entrap_picker(ids)
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = ENTRAP }
        local vt = {}
        for _, id in ipairs(ids) do
            table.insert(vt, { unit_id = id })
        end
        return {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = ENTRAP, valid_targets = vt },
        }
    end

    local function picked(d)
        local out = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.target_id then
                table.insert(out, a.value.target_id)
            end
        end
        return out
    end

    it("ranks the enemy whose own-side victim is a kill first", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("b", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("vb", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        card_unit("a", "player1", { 10, 1, 10 }, RAIDER)
        card_unit("va", "player1", { 11.6, 1, 10 }, RAIDER, 3)
        activate("me")
        local ids = picked(entrap_picker({ "a", "b" }))
        assert.are.same({ "a", "b" }, ids, "a's victim (3 HP) is a kill, b's (9 HP) is not")
    end)

    it("never a Seeker (the engine refuses one: 6 echo for nothing)", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("s", "player1", { 0, 1, 0 }, SEEKER)
        card_unit("h", "player1", { 1.6, 1, 0 }, RAIDER, 3)
        activate("me")
        assert.are.equal("seeker", CARD_DB[SEEKER].card_type, "fixture: a Seeker")
        assert.are.same({}, picked(entrap_picker({ "s" })))
        assert.are.same({ "h" }, picked(entrap_picker({ "s", "h" })))
    end)

    it("never the active unit's own likely kill (the flip would cost it)", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("h1", "player1", { 1.6, 1, 0 }, RAIDER, 3) -- me kills it
        card_unit("h2", "player1", { 3.2, 1, 0 }, RAIDER, 9)
        activate("me")
        assert.are.same({ "h2" }, picked(entrap_picker({ "h1", "h2" })))
        State.units.h1.health = 9 -- no longer a kill for me: eligible again
        assert.are.same({ "h1", "h2" }, picked(entrap_picker({ "h1", "h2" })))
    end)
end)

-- =========================================================================
describe("S85 fix round 1 -- after the bot's own Entrap, the controlled enemy is never treated as its own", function()
    it("no Heal on the borrowed unit after Entrap resolves (real doors)", function()
        card_unit("me", "player2", { -3, 1, 0 }, PRIEST)
        card_unit("h1", "player1", { 0, 1, 0 }, RAIDER, 6)
        card_unit("h2", "player1", { 1.6, 1, 0 }, RAIDER, 6)
        State.players.player2.hand = { ENTRAP }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = ENTRAP }, Bot.choose(State.pending_decision))
        for _ = 1, 12 do
            local d = State.pending_decision
            if d and d.type == "action_choose_action" and State.current_activation.spell_played then
                break
            end
            Bot.tick()
        end
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        -- S122 amendment (engine S121, the Entrap the Mind erratum): FAQ July
        -- 2026 -- "You may have that unit use up to 2AP to perform actions
        -- ... Then, return that unit to its owner's control." and "Q: Does the
        -- enemy become an ally I own while I control it? A: No, just an
        -- ally." Control returns right after its 2 AP, so by the caster's
        -- next decision the borrowed unit is the opponent's again: the
        -- damaged one of the two (its own attack hit the other, or itself
        -- was struck) is the unit that must not be healed.
        local borrowed = (State.units.h1 and State.units.h1.health < 12) and "h1" or "h2"
        assert.truthy(State.units[borrowed], "fixture: the borrowed unit is on the board")
        assert.are.equal("player1", State.units[borrowed].owner, "control returned to its owner")
        assert.is_nil(State.units[borrowed]._entrapped_true_owner, "no longer borrowed")
        assert.is_true(State.units[borrowed].health < 12, "fixture: a damaged enemy a Heal could reach")
        for _, w in ipairs(words(d)) do
            assert.is_nil(w:find("^skill:Heal"), "healed the opponent's unit: " .. w)
        end
        local hp = State.units[borrowed].health
        for _ = 1, 6 do
            if not (State.pending_decision and State.pending_decision.type ~= "action_choose_action") then
                if State.current_activation == nil then
                    break
                end
            end
            Bot.tick()
        end
        assert.is_true(State.units[borrowed] == nil or State.units[borrowed].health <= hp, "never healed")
    end)

    it("no friendly spell slot answers the borrowed unit; a COST pick may use it", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 5)
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER, 2)
        State.units.h1._entrapped_true_owner = "player1"
        activate("me")
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = HEALING }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = HEALING, valid_targets = { { unit_id = "h1" }, { unit_id = "me" } } },
        }
        local ids = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.target_id then
                table.insert(ids, a.value.target_id)
            end
        end
        assert.are.same({ "me" }, ids, "the borrowed unit is not healed even though it is the most damaged")
        -- Soul Tithe pays with a unit: the opponent's borrowed unit is fine.
        Bot._skill_plan = { pk = "player2", unit_id = "me", skill_name = "Soul Tithe" }
        local cost = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Soul Tithe", valid_targets = { { unit_id = "h1" } } },
        }
        State.units.h1.health = 9
        assert.are.same({ target_id = "h1" }, Bot.choose(cost))
    end)

    it("a grant spell is not cast for a borrowed unit's benefit (castability agrees with the picker)", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.units.h1._entrapped_true_owner = "player1"
        State.players.player2.hand = { VALOROUS }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")), "only the borrowed unit has a target")
        State.units.h1._entrapped_true_owner = nil
        assert.are.same({ VALOROUS }, offered_spells(menu("me")), "fixture: an own unit with a target")
    end)

    it("the bot's own damaged count ignores the borrowed unit (no heal spell for it)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.units.h1._entrapped_true_owner = "player1"
        State.players.player2.hand = { HEALING }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        State.units.h1._entrapped_true_owner = nil
        assert.are.same({ HEALING }, offered_spells(menu("me")), "fixture: an own damaged unit would be healed")
    end)
end)

-- =========================================================================
describe("S85 fix round 1 -- the one spell slot goes by value", function()
    it("a lethal Liastrum Discharge beats a cheaper Liastrum Stride", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 10, 1, -14 }, RAIDER)
        card_unit("foe", "player1", { 10, 1, 10 }, RAIDER, 2)
        State.players.player2.hand = { STRIDE, LIVE }
        activate("me")
        local offered = offered_spells(menu("me"))
        assert.are.same({ LIVE, STRIDE }, offered, "damage (tier 0) before grant (tier 1), whatever the price")
    end)

    it("a move grant is never spent on the active unit while it can still move", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { STRIDE }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        State.current_activation.ap = 0
        assert.are.same({ STRIDE }, offered_spells(menu("me")), "out of AP: the free step is worth the card")
    end)
end)

-- =========================================================================
describe("S85 fix round 1 -- cover", function()
    it("Liastrum Stride: an ally whose goal is within the sampler's stop is not a candidate", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("near", "player2", { 2.1, 1, 0 }, RAIDER) -- stop 0.1 inch
        card_unit("far", "player2", { 0, 1, 14 }, RAIDER)
        activate("me")
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = STRIDE }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = STRIDE, valid_targets = { { unit_id = "near" }, { unit_id = "far" } } },
        }
        local ids = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            if type(a.value) == "table" and a.value.target_id then
                table.insert(ids, a.value.target_id)
            end
        end
        assert.are.same({ "far" }, ids)
    end)

    it("Liastrum Stride's no-retaliation reaches castability: an engaged ally may take it", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("eng", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { STRIDE }
        activate("me")
        assert.is_true(Engagement.is_engaged("eng"), "fixture: engaged")
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Bot, "move_goal", function()
            return { position = { 0, 1, 14 }, radius = 0.75, kind = "enemy", id = "x" }
        end)
        assert.are.same({ STRIDE }, offered_spells(menu("me")))
    end)

    it("dreadful_command reads the entries when no eligible list is given", function()
        card_unit("a", "player2", { -12, 1, -12 }, RAIDER)
        card_unit("b", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "dreadful_command",
            player_key = "player2",
            context = { entries = { { label = RAIDER, name = "a" }, { label = RAIDER, name = "b" } } },
        }
        assert.are.same({ card_name = "b" }, Bot.choose(d))
    end)

    it("relentless_surge: the dead card picked is the first by name; the cap is the engine's 3 inches", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        assert.are.equal(3, Bot.RELENTLESS_SURGE_INCHES)
        assert.is_not_nil(Bot.spell_exclusion(DEAD2), "fixture: dead")
        State.players.player2.hand = { DEAD2, LIVE, DEAD }
        local caps = {}
        local real = Bot.sample_moves
        stub(Bot, "sample_moves", function(uid, goal, opts)
            table.insert(caps, opts and opts.max_inches)
            return real(uid, goal, opts)
        end)
        local d =
            { type = "relentless_surge", player_key = "player2", context = { unit_id = "me", card_name = RAIDER } }
        assert.are.same({ card_name = DEAD }, Bot.choose(d), "Corpse Explosion sorts before Death's Call")
        assert.is_true(#caps > 0)
        for _, c in ipairs(caps) do
            assert.are.equal(3, c)
        end
    end)

    it("Last Wail's borrowed clause names the dying spirit only", function()
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 15, 1, 0 }, RAIDER)
        Engagement.update()
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "h1", ap_budget = 1, targets = {}, available_skills = {} },
        }
        Legacies._last_wail_active = true
        State.current_activation = { unit_id = "someone_else", ap = 2, granted_actions = {} }
        local ok, w = pcall(words, d)
        Legacies._last_wail_active = false
        State.current_activation = nil
        assert.is_true(ok, tostring(w))
        assert.are.equal("dest", w[1], "another unit's Last Wail does not borrow h1")
    end)

    it("a granted attack skill costing more than the budget is not offered", function()
        card_unit("pal", "player2", { 0, 1, 0 }, MAULER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 9)
        Engagement.update()
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "pal",
                ap_budget = 1,
                targets = {},
                available_skills = { { skill_name = "Smite", ap_cost = 2 } },
            },
        }
        assert.is_true(#Bot.skill_targets("pal", "Smite") > 0, "fixture: Smite would have a target")
        assert.is_nil(index_of(words(d), "skill:Smite"))
        d.context.ap_budget = 2
        assert.are.equal("skill:Smite", words(d)[1])
    end)
end)

-- =========================================================================
describe("S85 BOT3-ctl-2 -- the granted-AP move provokes (engine, lua/actions.lua)", function()
    ---Run the granted AP move of `mover` (owned by `seat`) away from `foe`.
    local function ap_move(seat, no_retaliation, mover_hp, foe_card, push)
        local other = (seat == "player1") and "player2" or "player1"
        -- player2 stays the bot seat (before_each): a human mover and a bot mover.
        card_unit("act", seat, { -14, 1, -14 }, RAIDER)
        -- Cabra Mauler: no Nimble (a Raider's Nimble leaves engagements freely).
        card_unit("mover", seat, { 0, 1, 0 }, MAULER, mover_hp)
        card_unit("foe", other, { 1.6, 1, 0 }, foe_card or RAIDER)
        State.initiative = seat
        State.active_player = seat
        State.activation_order = { last_player = other, player1_done = false, player2_done = false }
        Engagement.update()
        local r = Actions.begin_activation("act")
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
        local entry = { unit_id = "mover", action = "ap_action", ap_budget = 1, no_retaliation = no_retaliation }
        table.insert(State.current_activation.granted_actions, entry)
        local results = {}
        Actions.execute_granted_ap_action("mover", "move", { destination = { -4, 1, 0 } }, function(res)
            table.insert(results, res)
        end)
        -- Any offer the free hit raises is answered "swing".
        for _ = 1, 10 do
            local d = State.pending_decision
            if not d then
                break
            end
            if d.type == "retaliation_offer" then
                State.resolve_decision({ retaliate = true })
            elseif d.type == "knockback_decision" then
                State.resolve_decision(push or 0)
            else
                break
            end
        end
        return results, entry
    end

    for _, seat in ipairs({ "player1", "player2" }) do
        it(seat .. "'s mover leaving an engagement takes the free hit, then moves", function()
            local results, entry = ap_move(seat, false)
            assert.are.equal(1, #results, "callback once")
            assert.is_true(results[1].valid)
            assert.are.equal(8, State.units.mover.health, "the free hit landed (4)")
            assert.are.equal(-4, State.units.mover.position[1], "then it moved")
            assert.is_true(entry.consumed == true)
        end)
    end

    it("a mover the free hit defeats does not move; the callback runs once; the grant stays spent", function()
        local results, entry = ap_move("player2", false, 3)
        assert.is_nil(State.units.mover)
        assert.are.equal(1, #results)
        assert.is_true(results[1].cancelled == true)
        assert.is_true(entry.consumed == true, "no refund: the action was paid")
    end)

    it("a free hit that PUSHES the mover interrupts the move: it ends at the push spot", function()
        -- The retaliator is a Cabra Mauler (Knockback): its free hit pushes the
        -- mover 1 inch straight back, and the granted move then ends there
        -- (Actions._granted_ap_move_tail's push-interrupt branch, the same
        -- ruling as execute_granted_move's R-S52-1).
        local results, entry = ap_move("player1", false, nil, MAULER, 1)
        assert.are.equal(1, #results, "callback once")
        assert.is_true(results[1].valid)
        local x = State.units.mover.position[1]
        assert.is_true(x < -0.5 and x > -1.5, "pushed about 1 inch back, not moved to -4: x = " .. tostring(x))
        assert.is_true(entry.consumed == true, "the grant is spent")
        local announced = 0
        for _, line in ipairs(said) do
            if line:find("Granted move interrupted", 1, true) then
                announced = announced + 1
            end
        end
        assert.are.equal(1, announced, "the interruption is announced")
    end)

    it("a no-retaliation grant moves without the free hit", function()
        local results = ap_move("player1", true)
        assert.are.equal(1, #results)
        assert.are.equal(12, State.units.mover.health)
        assert.are.equal(-4, State.units.mover.position[1])
    end)
end)

-- =========================================================================
describe("S85 fix round 2 -- cover for the fix-round-1 changes", function()
    it("BOT3-ctl-2, bot side: an engaged unit with nothing to hit is not moved by a Rush grant (free hit)", function()
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("pal"), "fixture: engaged")
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Bot, "move_goal", function()
            return { position = { -15, 1, 0 }, radius = 0.75, kind = "enemy", id = "x" }
        end)
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = { unit_id = "pal", ap_budget = 1, targets = {}, available_skills = {} },
        }
        assert.are.same({ "end_granted" }, words(d))
        -- The same unit, not engaged, does approach (the gate is the free hit).
        State.units.foe.position = { 15, 1, 15 }
        Engagement.update()
        assert.are.equal("dest", words(d)[1], "fixture: unengaged, it moves")
    end)

    it("a Battle Cry planned on the opponent's borrowed unit (it has a target) is answered at the picker", function()
        card_unit("me", "player2", { 0, 1, 0 }, COMMANDER)
        card_unit("h1", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 5.6, 1, 0 }, RAIDER, 9)
        State.units.h1._entrapped_true_owner = "player1"
        activate("me")
        stub(Movement, "validate_charge", function()
            return { valid = false, reason = "spec: no charge" }
        end)
        Phases._prompt_action()
        local w = words(State.pending_decision)
        assert.are.equal("skill:Battle Cry", w[1], table.concat(w, ","))
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_skill_target", picker.type)
        -- Its ATTACK lands on the opponent, so the borrowed unit is a fair pick;
        -- the plan names it, and the picker must not answer cancel.
        assert.are.same({ target_id = "h1" }, Bot.choose(picker))
    end)

    it("value tier: a grant spell comes before an equally cheap utility", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("pal", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, MAULER) -- basic: Dark Bindings may exhaust it
        State.players.player2.hand = { BINDINGS, VALOROUS }
        activate("me")
        assert.are.equal(2, Spells.get_echo_cost("player2", BINDINGS), "fixture: same price")
        assert.are.equal(2, Spells.get_echo_cost("player2", VALOROUS), "fixture: same price")
        -- By name Dark Bindings would come first; the tier puts the grant ahead.
        assert.are.same({ VALOROUS, BINDINGS }, offered_spells(menu("me")))
    end)

    it("splash: the opponent's borrowed unit may be splashed, a true own unit may not", function()
        -- Bombardment is a ranged attack skill: the archer shoots foe at 5 inches.
        card_unit("pal", "player2", { 0, 1, 0 }, ARCHER)
        card_unit("foe", "player1", { 5, 1, 0 }, RAIDER, 9)
        card_unit("near", "player2", { 6.6, 1, 0 }, RAIDER) -- within Bombardment's 3 inches of foe
        Engagement.update()
        local d = {
            type = "action_granted_ap_choose",
            player_key = "player2",
            context = {
                unit_id = "pal",
                ap_budget = 1,
                targets = {},
                available_skills = { { skill_name = "Bombardment", ap_cost = 1 } },
            },
        }
        assert.is_true(#Bot.skill_targets("pal", "Bombardment") > 0, "fixture: Bombardment has a target")
        assert.is_nil(index_of(words(d), "skill:Bombardment"), "an own unit in the splash: refused")
        State.units.near._entrapped_true_owner = "player1"
        assert.are.equal("skill:Bombardment", words(d)[1], "only the opponent's borrowed unit in the splash")
    end)

    it("the Liastrum Stride picker keeps an engaged ally (no retaliation reaches the ranking)", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("eng", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("me")
        assert.is_true(Engagement.is_engaged("eng"), "fixture: engaged")
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Bot, "move_goal", function()
            return { position = { 0, 1, 14 }, radius = 0.75, kind = "enemy", id = "x" }
        end)
        Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
        Bot._cast_plan = { pk = "player2", card_name = STRIDE }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = STRIDE, valid_targets = { { unit_id = "eng" } } },
        }
        assert.are.same({ target_id = "eng" }, Bot.choose(d))
    end)

    it("a mode-first heal (Rites of Healing) is not cast when only the opponent's borrowed unit is hurt", function()
        -- Rites of Healing's FIRST slot is a mode, so _spell_live never reaches
        -- _unit_wanted: only _any_own_damaged can say no here.
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("h1", "player2", { 0, 1, 0 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.units.h1._entrapped_true_owner = "player1"
        State.players.player2.hand = { RITES }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        State.units.h1._entrapped_true_owner = nil
        assert.are.same({ RITES }, offered_spells(menu("me")), "fixture: an own hurt unit would be healed")
    end)
end)
