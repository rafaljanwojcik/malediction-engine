-- S93 (Stage 3 milestone 6, stage 1): the bot equips item cards at deploy.
--
-- Rulings:
--   M6-own-2  items apply at EVERY level, Easy included.
--   M6-ctl-1  the bot equips through the human's door: the attachment card is
--             DROPPED (onObjectDrop, the deploy_equip_select branch), the
--             bearer's Target button is CLICKED (onUnitTargetClick), and the
--             equip-confirm dialog's Equip is pressed
--             (UI_Decision.resolve_equip_confirm). Never Phases.* directly.
--   M6S1-1    the legal bearers are the engine's own list
--             (Phases._get_equip_targets, deploy_phase = true -- the filter
--             _prompt_deploy_equip_target paints); the bot only ranks them.
--   M6S1-2    the M2 deploy reserve (Bot.echo_reserve) is kept; it is 0 when
--             the hand holds no unit card.
--   M6S1-3    the attachment swap stays "done" (never offered).
--   M6S1-4    a refused / cancelled equip marks the card tried for the round.
--
-- Every fixture is a REAL CARD_DB row. Each example names what it catches.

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

local SHIELD = "Great Shield" -- basic item, 1 echo: Shield Wall 1, Defense 1 (guard)
local BOW = "Hunter's Bow" -- elite item, 2 echo: Ranged Expert 1, Range 3 (ranged)
local HELMET = "Horned Helmet" -- elite item, 2 echo: Knockback 4, Power 1 (attack)
local KNIGHT = "Knight of Astaris" -- basic, 12 HP, melee
local CROSSBOW = "Citadel Crossbowman" -- basic, 8 HP, RNG 8
local SHIELDMAGE = "Akhenzan Shieldmage" -- elite, 12 HP, POW 3, RNG 8
local RAIDER = "Boneclaw Raider" -- elite, 12 HP, POW 4, melee
local AMBUSHER = "Farsight Ambusher" -- elite, 10 HP, POW 3, RNG 12
local HEAL = "Healing Light" -- channel, not an attachment
local BEAST = "Tarok Beast" -- unit card, 2 echo

local saved = {}
local said
local drops, clicks, confirms

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function ptype()
    return State.pending_decision and State.pending_decision.type
end

local function tick_until(pred, n)
    for _ = 1, n or 30 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

---Physical hand objects for the seat at `colour`: one fake card per logical
---hand card (the bot finds its card by name, as live).
local guid_n = 0
local hand_objects_on = true
local function fake_player()
    return setmetatable({}, {
        __index = function(_, colour)
            return {
                color = colour,
                seated = false,
                getHandObjects = function()
                    if not hand_objects_on then
                        return {}
                    end
                    local pk = nil
                    for _, k in ipairs({ "player1", "player2" }) do
                        if State.players[k].color == colour then
                            pk = k
                        end
                    end
                    local out = {}
                    for _, name in ipairs((pk and State.players[pk].hand) or {}) do
                        guid_n = guid_n + 1
                        local g = "s93c" .. guid_n
                        Bridge._card_owners[g] = pk
                        table.insert(out, {
                            type = "Card",
                            getGUID = function()
                                return g
                            end,
                            getName = function()
                                return name
                            end,
                            getData = function()
                                return { Nickname = name }
                            end,
                            getPosition = function()
                                return { x = 0, y = 1, z = 0 }
                            end,
                            getRotation = function()
                                return { x = 0, y = 0, z = 0 }
                            end,
                            setPosition = function() end,
                            setPositionSmooth = function() end,
                            setRotation = function() end,
                        })
                    end
                    return out
                end,
            }
        end,
    })
end

---Open the bot's (player1) item_equip sub-phase the way the deploy turn does.
local function open_equip()
    State.current_phase = "deploy"
    State.deploy_state = {
        active_deployer = "player1",
        sub_phase = "item_equip",
        staged = { player1 = {}, player2 = {} },
        done = { player1 = false, player2 = false },
        swapped = { player1 = {}, player2 = {} },
    }
    State.active_player = "player1"
    Phases._prompt_deploy_equip("player1")
end

---Run the bot until its equip turn is over (the seat handed off).
local function run_equips()
    return tick_until(function()
        return State.deploy_state == nil or State.deploy_state.done.player1 == true
    end, 40)
end

local function bearer_of(item)
    for uid, u in pairs(State.units) do
        for _, a in ipairs(u.attachments or {}) do
            local n = type(a) == "table" and (a.card_name or a.name) or a
            if n == item then
                return uid
            end
        end
    end
    return nil
end

local saved_pace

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
    Flow._record = nil
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.round = 2
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    -- State.init restarts the resolve counter, so the previous example's
    -- watch would read as "the engine asked again" (a spec-only artifact).
    Bot._watch = nil
    State.set_bot_driving(true)
    saved_pace = Bot.PACE_TICKS
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    said = {}
    drops, clicks, confirms = 0, 0, 0
    hand_objects_on = true
    stub(_G, "Player", fake_player())
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(UI_Engine, "update", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "move_card_to_attachment_slot", function() end)
    stub(Bridge, "return_bid_card_to_hand", function() end)
    -- The opponent's deploy turn after the hand-off is not under test.
    stub(Phases, "_prompt_deploy_stage", function() end)
    -- The human doors, spied and called through.
    local real_drop, real_click, real_confirm = onObjectDrop, onUnitTargetClick, UI_Decision.resolve_equip_confirm
    stub(_G, "onObjectDrop", function(...)
        drops = drops + 1
        return real_drop(...)
    end)
    stub(_G, "onUnitTargetClick", function(...)
        clicks = clicks + 1
        return real_click(...)
    end)
    stub(UI_Decision, "resolve_equip_confirm", function(...)
        confirms = confirms + 1
        return real_confirm(...)
    end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot.PACE_TICKS = saved_pace
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    State.deploy_state = nil
    _tts_mock.restore()
end)

describe("S93 I -- the bot equips items at deploy", function()
    it("I1. Normal: a guard item goes on the unit nearest the enemy, through the drop and the Target click", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("xbow", "player1", { 0, 1, 12 }, CROSSBOW)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        hand("player1", SHIELD)
        open_equip()
        assert.are.equal("deploy_equip_select", ptype(), "precondition: the equip panel is up")
        assert.is_true(run_equips(), "the bot's equip turn ends")
        -- catches: the bot answering "done" without equipping (the M5 table)
        assert.are.equal("knight", bearer_of(SHIELD))
        assert.are.equal(9, State.players.player1.echo, "the item's echo was paid at confirm")
        assert.are.equal(0, count_in(State.players.player1.hand, SHIELD))
        -- catches: an equip that bypasses the human doors (M6-ctl-1)
        assert.are.equal(1, drops, "the card was dropped")
        assert.are.equal(1, clicks, "the bearer's Target button was clicked")
        assert.are.equal(1, confirms, "the equip-confirm dialog was answered")
        assert.are.equal(1, Bot._answer_counts.m6_equip_normal)
    end)

    it("I2. a guard item prefers the unit holding a husk over one merely nearer the enemy", function()
        card_unit("knight", "player1", { 0, 1, 6 }, KNIGHT)
        card_unit("holder", "player1", { 10, 1, 9 }, KNIGHT)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        State.add_test_husk({ husk_id = "h1", position = { 10, 1, 10.6 } })
        local plan = Bot.equip_plan("player1")
        -- (no item yet: nothing is planned)
        assert.are.equal(0, #plan)
        hand("player1", SHIELD)
        plan = Bot.equip_plan("player1")
        -- catches: the husk term missing from the guard score
        assert.are.equal("holder", plan[1].target_id)
    end)

    it("I3. a ranged item goes on the ranged unit, an attack item on the hardest hitter", function()
        card_unit("mage", "player1", { 0, 1, 8 }, SHIELDMAGE)
        card_unit("raider", "player1", { 4, 1, 8 }, RAIDER)
        card_unit("foe", "player2", { 0, 1, -8 }, KNIGHT)
        hand("player1", BOW, HELMET)
        State.players.player1.echo = 10
        local by_item = {}
        for _, e in ipairs(Bot.equip_plan("player1")) do
            by_item[e.item] = e.target_id
        end
        -- catches: one score for every item (the role split reverted)
        assert.are.equal("mage", by_item[BOW])
        assert.are.equal("raider", by_item[HELMET])
        open_equip()
        assert.is_true(run_equips())
        assert.are.equal("mage", bearer_of(BOW))
        assert.are.equal("raider", bearer_of(HELMET))
        assert.are.equal(6, State.players.player1.echo)
        assert.are.equal(2, Bot._answer_counts.m6_equip_normal)
    end)

    it("I4. the deploy reserve is kept while a unit card is in hand, and dropped without one", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        hand("player1", HELMET, BEAST)
        -- 3 echo: the 2-echo Helmet would leave 1, short of the 2-echo Beast.
        State.players.player1.echo = 3
        -- catches: the reserve read missing from the affordability test
        assert.are.equal(0, #Bot.equip_plan("player1"))
        open_equip()
        assert.is_true(run_equips())
        assert.is_nil(bearer_of(HELMET), "nothing equipped")
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal(0, drops)
        -- No unit card left: the reserve is 0 and the Helmet goes on.
        State.players.player1.hand = { HELMET, HEAL }
        State.players.player1.echo = 2
        local plan = Bot.equip_plan("player1")
        -- catches: an "always keep some echo" rule instead of the M2 reserve
        assert.are.equal(1, #plan)
        assert.are.equal(HELMET, plan[1].item)
        -- 1 echo: the Helmet costs 2 -- unaffordable whatever the reserve.
        State.players.player1.echo = 1
        assert.are.equal(0, #Bot.equip_plan("player1"))
    end)

    it("I5. the legal bearers are the engine's own list: a unit whose item slot is full is never planned", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("xbow", "player1", { 0, 1, 12 }, CROSSBOW)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("knight", "Tear of Gold"))
        hand("player1", SHIELD)
        local plan = Bot.equip_plan("player1")
        -- catches: the bot re-deriving bearers (the full knight is nearer the foe)
        assert.are.equal("xbow", plan[1].target_id)
        -- And an attachment-free Clumsy-free check goes through the engine:
        local legal = Phases._get_equip_targets("player1", SHIELD, { deploy_phase = true })
        assert.are.equal(1, #legal)
    end)

    it("I6. a refused equip is tried once: no loop, and the turn still ends", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        hand("player1", SHIELD, SHIELD)
        stub(EffectRegistry, "equip_attachment", function()
            return false, "test refusal"
        end)
        open_equip()
        assert.is_true(run_equips(), "the equip turn ends")
        -- catches: re-dropping the refused card every fresh raise (M6S1-4)
        assert.are.equal(1, drops, "the refused card was dropped exactly once")
        assert.are.equal(2, count_in(State.players.player1.hand, SHIELD), "refunded")
        assert.are.equal(10, State.players.player1.echo, "refunded")
        assert.is_nil(Bot._answer_counts.m6_equip_normal)
        assert.are.equal(1, Bot._answer_counts.m6_equip_refused)
    end)

    it("I7. Easy equips too, by the simpler rule: the sturdiest bearer, whatever the item", function()
        -- Fix round (#3): three units, each the pick of a DIFFERENT rule.
        -- Sturdiest: Auric Evenhand (20 HP, POW 5 ACC 4); hardest hitter:
        -- Rogarth (16 HP, POW 6 ACC 4); ranged AND nearest the foe: the
        -- Farsight Ambusher (10 HP, RNG 12).
        card_unit("auric", "player1", { 8, 1, 12 }, "Auric Evenhand")
        card_unit("rogarth", "player1", { -8, 1, 12 }, "Rogarth, the Breaker")
        card_unit("ambusher", "player1", { 0, 1, 2 }, AMBUSHER)
        card_unit("foe", "player2", { 0, 1, -4 }, KNIGHT)
        hand("player1", BOW)
        assert.are.equal("ambusher", Bot.equip_plan("player1")[1].target_id, "Normal: the ranged unit")
        Bot.set_level("player1", "easy")
        -- catches: Easy left at "done" (M6-own-2), Easy as clever as Normal,
        -- or Easy scoring by any role other than the sturdiest (attack ->
        -- Rogarth, guard / ranged -> the Ambusher)
        assert.are.equal("auric", Bot.equip_plan("player1")[1].target_id)
        open_equip()
        assert.is_true(run_equips())
        assert.are.equal("auric", bearer_of(BOW))
        assert.are.equal(1, Bot._answer_counts.m6_equip_easy)
        assert.is_true((Bot._level_hits.player1 or {}).equip ~= nil, "the Easy branch is on the canary")
    end)

    it("I8. Hard equips by Normal's rule", function()
        card_unit("mage", "player1", { 0, 1, 8 }, SHIELDMAGE)
        card_unit("raider", "player1", { 4, 1, 8 }, RAIDER)
        card_unit("foe", "player2", { 0, 1, -8 }, KNIGHT)
        hand("player1", BOW)
        Bot.set_level("player1", "hard")
        open_equip()
        assert.is_true(run_equips())
        assert.are.equal("mage", bearer_of(BOW))
        assert.are.equal(1, Bot._answer_counts.m6_equip_hard)
    end)

    it("I9. no physical card in the hand: no equip answer (the bot never calls the engine's equip itself)", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        hand("player1", SHIELD)
        hand_objects_on = false
        open_equip()
        local answers = Bot.decision_answers(State.pending_decision)
        -- catches: an answer that reaches Phases._deploy_equip_drop without a drop
        assert.are.equal("done", answers[1].value)
        assert.is_true(run_equips())
        assert.is_nil(bearer_of(SHIELD))
    end)

    it("I10. the attachment swap is never offered (M6S1-3)", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("xbow", "player1", { 0.5, 1, 5.4 }, CROSSBOW)
        assert.is_true(EffectRegistry.equip_attachment("knight", "Tear of Gold"))
        open_equip()
        assert.are.equal("deploy_equip_select", ptype())
        -- S160 (round 13, review10d X6): amended. The answer LIST now carries the swap after "done" (Bot.LISTED_ONLY:
        -- the remote seat's rows are built from it), but the bot still never takes it: its answer is "done".
        local answers = Bot.decision_answers(State.pending_decision)
        assert.are.equal("done", answers[1].value)
        local chosen = Bot.choose(State.pending_decision)
        assert.is_false(type(chosen) == "table" and chosen.swap == true, "the bot never swaps")
    end)

    it(
        "I11. the target prompt follows the plan, and a target prompt nobody planned is ranked, then cancelled",
        function()
            card_unit("mage", "player1", { 0, 1, 8 }, SHIELDMAGE)
            card_unit("raider", "player1", { 4, 1, 8 }, RAIDER)
            card_unit("foe", "player2", { 0, 1, -8 }, KNIGHT)
            hand("player1", BOW)
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            -- No plan: raised by hand (a human-dropped card on the bot's seat).
            Phases._prompt_deploy_equip_target("player1", BOW, nil)
            local answers = Bot.decision_answers(State.pending_decision)
            -- catches: the blind first-target fallback in place of the ranking
            assert.are.equal("mage", answers[1].value.target_id)
            assert.are.equal("raider", answers[2].value.target_id)
            assert.are.equal("cancel", answers[3].value, "then the generic cancel")
            -- With the plan pointing at the raider, the raider comes first.
            Bot._M6S1.plan = { pk = "player1", item = BOW, target_id = "raider" }
            answers = Bot.decision_answers(State.pending_decision)
            -- catches: the target answer ignoring the drop's plan
            assert.are.equal("raider", answers[1].value.target_id)
            assert.are.equal("mage", answers[2].value.target_id)
        end
    )
end)

describe("S93 I (continued)", function()
    it("I12. Normal spends on the costliest item first; Easy in hand order", function()
        card_unit("raider", "player1", { 0, 1, 8 }, RAIDER)
        card_unit("xbow", "player1", { 4, 1, 8 }, CROSSBOW)
        card_unit("foe", "player2", { 0, 1, -8 }, KNIGHT)
        hand("player1", SHIELD, HELMET)
        State.players.player1.echo = 2
        -- catches: cheapest-first (the 1-echo Shield would strand the Helmet)
        assert.are.equal(HELMET, Bot.equip_plan("player1")[1].item)
        open_equip()
        assert.is_true(run_equips())
        assert.are.equal("raider", bearer_of(HELMET))
        assert.is_nil(bearer_of(SHIELD), "nothing left for the Shield")
        Bot.set_level("player1", "easy")
        State.players.player1.hand = { SHIELD, HELMET }
        State.players.player1.echo = 3
        assert.are.equal(SHIELD, Bot.equip_plan("player1")[1].item)
    end)

    it("I14. a mobility item goes on a melee hitter, even past a harder-hitting ranged unit", function()
        -- Scout's Boots (basic: Hit and Run 1, Speed 2). The Devourer (RNG 4,
        -- POW 4, ACC 4) out-hits the Knight (melee, POW 4, ACC 2).
        card_unit("knight", "player1", { 0, 1, 8 }, KNIGHT)
        card_unit("devourer", "player1", { 4, 1, 8 }, "Spellbound Devourer")
        hand("player1", "Scout's Boots", HELMET)
        State.players.player1.echo = 10
        local by_item = {}
        for _, e in ipairs(Bot.equip_plan("player1")) do
            by_item[e.item] = e.target_id
        end
        -- catches: mobility scored like attack, or toward ranged units
        assert.are.equal("knight", by_item["Scout's Boots"])
        assert.are.equal("devourer", by_item[HELMET], "the attack item still takes the harder hitter")
    end)

    it("I15. the Easy canary is bumped only when Normal would have picked differently (#6)", function()
        -- One legal bearer: Easy and Normal agree.
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        hand("player1", SHIELD)
        Bot.set_level("player1", "easy")
        open_equip()
        Bot.decision_answers(State.pending_decision)
        -- catches: a canary bumped on every Easy equip prompt
        assert.is_nil((Bot._level_hits.player1 or {}).equip)
        -- A second bearer Normal prefers (nearer the foe); Easy keeps the
        -- sturdier one.
        card_unit("xbow", "player1", { 0, 1, 1 }, CROSSBOW)
        card_unit("foe", "player2", { 0, 1, -1 }, RAIDER)
        State.units.knight.position = { 0, 1, 14 }
        Bot.decision_answers(State.pending_decision)
        assert.is_true((Bot._level_hits.player1 or {}).equip ~= nil)
    end)

    it("I16. a drop the engine refuses outright marks the card tried and counts it (#4)", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        hand("player1", SHIELD, HELMET)
        State.players.player1.echo = 10
        -- The refusal SHAPE of _deploy_equip_drop's echo / no-bearer arms:
        -- no picker, equip-select re-raised.
        stub(Phases, "_deploy_equip_drop", function(pk)
            Phases._prompt_deploy_equip(pk)
        end)
        open_equip()
        assert.is_true(run_equips())
        -- catches: the drop-refused branch not marking (each item re-dropped)
        assert.are.equal(2, drops, "each item dropped exactly once")
        assert.are.equal(2, Bot._answer_counts.m6_equip_refused)
        assert.is_nil(bearer_of(SHIELD))
        assert.is_nil(Bot._M6S1.plan, "the stale plan was cleared")
        -- A FRESH raise in the same deploy phase (the watchdog's "asked
        -- again" memory gone): the refused cards stay tried.
        State.deploy_state.done.player1 = false
        Bot._watch = nil
        Phases._prompt_deploy_equip("player1")
        assert.is_true(run_equips())
        -- catches: the drop-refused branch not marking (re-dropped on a fresh raise)
        assert.are.equal(2, drops, "neither card dropped again")
    end)

    it("I17. item roles follow each item's printed effect, for every item in the harness decks", function()
        local want = {
            ["Great Shield"] = "guard",
            ["Horned Helmet"] = "attack",
            ["Feral Gauntlets"] = "attack",
            ["Ring of Vitality"] = "guard",
            ["Winged Sandals"] = "mobility",
            ["Shadow Shroud"] = "attack", -- Ambush: +1 POW vs refreshed enemies
            ["Sacred Prayerbook"] = "aura", -- Inspire / Pray: allies within 6"
            ["Hunter's Bow"] = "ranged",
            ["Tear of Gold"] = "caster", -- Empower Healing: during its activation
            ["Umberland Lantern"] = "mobility",
            ["Goredrinker Axe"] = "attack",
            ["Seal of the Nexi"] = "caster", -- Empower Spell + Spell Focus
        }
        for item, role in pairs(want) do
            -- catches: a harness item left on the HP-only "support" fallback
            assert.are.equal(role, Bot._M6S1.item_role(item), item)
        end
    end)

    it(
        "I18. a caster item goes on the unit farthest from the enemy; an aura item on the one with most allies near",
        function()
            card_unit("front", "player1", { 0, 1, 0 }, KNIGHT)
            -- The farthest unit is NOT the sturdiest (8 HP vs the Knight's 12).
            card_unit("back", "player1", { 10, 1, 14 }, CROSSBOW)
            card_unit("mid", "player1", { -6, 1, 8 }, CROSSBOW)
            card_unit("pal1", "player1", { -12, 1, 8 }, CROSSBOW)
            card_unit("pal2", "player1", { 0, 1, 8 }, CROSSBOW)
            card_unit("foe", "player2", { 0, 1, -3 }, RAIDER)
            local function pick(item)
                return Bot._M6S1.rank_targets("player1", item)[1].unit_id
            end
            -- catches: the caster role scored by HP / nearness (the old "support")
            assert.are.equal("back", pick("Tear of Gold"))
            assert.are.equal("back", pick("Seal of the Nexi"))
            -- catches: the aura role ignoring the allies within 6"
            assert.are.equal("mid", pick("Sacred Prayerbook"))
        end
    )

    it("I13. a target prompt cancelled after the drop marks the card tried: it is not dropped again", function()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        hand("player1", SHIELD)
        open_equip()
        tick_until(function()
            return ptype() == "deploy_equip_target"
        end)
        assert.are.equal("deploy_equip_target", ptype(), "precondition: dropped, picker up")
        -- Somebody cancels the picker (the generic answer, a driver).
        UI_Decision.resolve("cancel")
        assert.are.equal("deploy_equip_select", ptype())
        assert.is_true(run_equips())
        -- catches: the pending drop never converted to "tried" (a re-drop loop)
        assert.are.equal(1, drops)
        assert.are.equal(1, Bot._answer_counts.m6_equip_refused)
        assert.is_nil(bearer_of(SHIELD))
    end)
end)

describe("S93 W -- the match harness world's hand cards", function()
    it("W1. attachment cards are physical only while the seat's equip prompt is up", function()
        local World = dofile("scripts/bot_match/world.lua")
        _G.Player = saved[1].val -- the mock's own Player (stubbed in before_each)
        World.install({ husks = false })
        State.players.player1.hand = { SHIELD, HEAL, SHIELD }
        -- No prompt: unreadable, as before S93 (no getHandObjects at all).
        -- catches: a hand readable everywhere (every hand-card discard turns red)
        assert.is_nil(Player.Red.getHandObjects)
        open_equip()
        assert.are.equal("deploy_equip_select", ptype())
        local objs = Player.Red.getHandObjects()
        -- catches: non-attachment cards listed (staging / bids would see them)
        assert.are.equal(2, #objs)
        assert.are.equal("Card", objs[1].type)
        assert.are.equal(SHIELD, objs[1].getName())
        assert.are_not.equal(objs[1].getGUID(), objs[2].getGUID(), "one object per copy")
        assert.are.equal("player1", Bridge._card_owners[objs[1].getGUID()])
        -- The same copy is the same object (the drop delivers what was found).
        assert.are.equal(objs[1], Player.Red.getHandObjects()[1])
        -- Never a table piece.
        assert.is_nil(getAllObjects()[1])
        -- The other seat's colour is not readable during player1's prompt.
        assert.is_nil(Player.Blue.getHandObjects)
    end)

    it("W2. two copies equip onto two DISTINCT card GUIDs (#1)", function()
        local World = dofile("scripts/bot_match/world.lua")
        _G.Player = saved[1].val
        World.install({ husks = false })
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("xbow", "player1", { 0, 1, 12 }, CROSSBOW)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
        hand("player1", SHIELD, SHIELD)
        open_equip()
        assert.is_true(run_equips())
        local g1 = State.units.knight.attachment_guids and State.units.knight.attachment_guids[1]
        local g2 = State.units.xbow.attachment_guids and State.units.xbow.attachment_guids[1]
        assert.is_truthy(g1 ~= nil and g1 ~= "", "the first copy's card is bound")
        assert.is_truthy(g2 ~= nil and g2 ~= "", "the second copy's card is bound")
        -- catches: the per-(name, ordinal) cache handing copy 2 copy 1's object
        assert.are_not.equal(g1, g2)
    end)
end)
