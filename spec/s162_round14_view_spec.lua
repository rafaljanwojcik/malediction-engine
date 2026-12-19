-- S162 (agent bridge round 14, the Lua side: review11a-d in scripts/cache/bridge_games/): the seat's view facts
-- (lua/agent_view.lua). docs/dev/agent_bridge.md "Round 14 -- the Lua side (view)".
--
--   V1        a quiet-point window names the event that made a card castable (Death Undone after an own defeat)
--   Y1 / V5   a retaliation or free hit only where the engine raises one; attack rows say what they draw
--   Y2        'move toward' judged on the engine's route; W27 a unit standing in Hazardous terrain
--   Y3        the Legacy's every skill; the Knockback prompt names Brutal Charge
--   Z2 / Z3   Last Wail: the prompt, the defeated unit, no husk claim through it
--   Z5 / Y10  forced moves told to both seats; an opponent's refused attempt left out
--   Y9 V9     the dead "first option"; the deploy order's own labels
--   V3 V4 Z4  the absorber's stake; an area spell's units, landings and own stakes
--   Q3 Q2     the deck-end kill facts, the alarm's condition and the rounds left
--   Q1 W13    a stopped move's landing and progress; a refusal's way out
--   Q5 Q7     relocation spells beside a carrier; Disembody no extender
--   Z1        a card revealed and left on top of the enemy's deck
--   V8 V10 V11 Y12 Y14 U15(1)  Persist, aura sources, an immaterial order, the undeployed Seeker, skill texts, "still"
--   cost      CARRIERS and HUSKS diff keys

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"
local RELIC = "Everlasting Heart"
local LANCER = "Warden's Lancer" -- Riposte
local ARCHER = "Deadeye Archer" -- Persist, ranged
local VORENDAL = "Vorendal, the Dreadheart" -- Aura of Fear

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

describe("S162 agent bridge round 14 (Lua view facts)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved.hazard_at, saved.hazard_cost = Bot.hazard_at, Bot.hazard_cost
        saved.lw = Legacies._last_wail_active
    end)
    after_each(function()
        Bot.hazard_at, Bot.hazard_cost = saved.hazard_at, saved.hazard_cost
        Legacies._last_wail_active = saved.lw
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

    -- A (player1) at the centre; B (player2) in melee reach of it; C (player2) far away
    local function board(me)
        State.init()
        State.round = 10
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

    it(
        "V1. Death Undone after an own defeat carries its trigger; the same card without the defeat is not offered",
        function()
            local AV = board("player1")
            State.players.player1.hand = { "Death Undone" }
            State.players.player1.discard = { RAIDER }
            State.players.player1.echo = 10
            State.current_activation = {
                unit_id = "B",
                ap_remaining = 1,
                granted_actions = {},
                defeated_allies = { { unit_id = "Z", card_name = RAIDER, owner = "player1" } },
            }
            local avail = SpellsSwift.proactive_window_swifts("player1")
            assert.are.same({ "Death Undone" }, avail, "precondition: the engine offers it after the defeat")
            local d = {
                type = "proactive_swift_window",
                player_key = "player1",
                context = { unit_id = "B", available_swifts = avail },
            }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local r = row_of(opts, function(o)
                return o.card == "Death Undone"
            end)
            assert.truthy(r, AV.json(opts))
            -- catches: a trigger read from anything but the engine's own check with the defeat set aside
            assert.are.equal("own_defeat", r.trigger.kind)
            assert.truthy(r.trigger.text:find("your " .. RAIDER, 1, true), r.trigger.text)
            -- the record is put back
            assert.are.equal(1, #State.current_activation.defeated_allies)
            -- an enemy's defeat: the kind says whose
            local tr = AV.window_triggers("player1", { "Death Undone" })
            assert.are.equal("own_defeat", tr["Death Undone"].kind)
            State.current_activation.defeated_allies = { { unit_id = "Y", card_name = MAULER, owner = "player2" } }
            assert.are.same({}, SpellsSwift.proactive_window_swifts("player1"), "only the owner's defeat counts")
            assert.are.same({}, AV.window_triggers("player1", {}))
        end
    )

    it("V1. Consume Carcass's Quicken after a unit card entered a discard: the discard trigger", function()
        local AV = board("player1")
        State.players.player1.hand = { "Consume Carcass" }
        State.players.player1.discard = { RAIDER }
        State.players.player2.discard = { MAULER }
        State.players.player1.echo = 10
        State.current_activation = {
            unit_id = "B",
            ap_remaining = 1,
            granted_actions = {},
            defeated_allies = {},
            unit_discarded_this_activation = true,
        }
        local avail = SpellsSwift.proactive_window_swifts("player1")
        assert.are.same({ "Consume Carcass" }, avail, "precondition: its Quicken holds")
        local tr = AV.window_triggers("player1", avail)
        assert.are.equal("discard", tr["Consume Carcass"].kind)
        assert.is_true(State.current_activation.unit_discarded_this_activation)
    end)

    it("V1. a swift castable at any quiet moment has no trigger", function()
        local AV = board("player1")
        State.players.player1.hand = { "Endless Rage" }
        State.players.player1.echo = 10
        State.units.A.exhausted = true
        State.current_activation = {
            unit_id = "B",
            ap_remaining = 1,
            granted_actions = {},
            defeated_allies = { { unit_id = "Z", card_name = RAIDER, owner = "player1" } },
        }
        local tr = AV.window_triggers("player1", { "Endless Rage" })
        assert.is_nil(tr["Endless Rage"])
    end)

    it("Y1. a plain melee attack draws nothing; Riposte is named only where it reaches", function()
        local AV = board("player1")
        assert.is_nil(AV.attack_answers("A", "B", "melee"))
        local o = AV.odds("A", "B").text
        -- catches: the old unconditional "retaliation if it survives"
        assert.is_nil(o:find("retaliation if it survives", 1, true), o)
        assert.is_nil(o:find("this attack", 1, true), o)
        card_unit("L", "player2", { 0, 1, -1.9 }, LANCER)
        Engagement.update()
        assert.truthy(EffectRegistry.has_skill("L", "Riposte"), "precondition: the Lancer's Riposte")
        assert.is_true(Templates.retaliation_reaches("L", "A"), "precondition: the Lancer reaches A")
        local ans = AV.attack_answers("A", "L", "melee")
        assert.truthy(ans, "Riposte answers a graze")
        assert.are.same({ "Riposte" }, ans.skills)
        assert.truthy(ans.text:find("has Riposte (retaliates on a graze", 1, true), ans.text)
        local o2 = AV.odds("A", "L").text
        assert.truthy(o2:find("Riposte of " .. AV.code("L"), 1, true), o2)
        -- a shot from beyond the Lancer's melee reach: Riposte cannot answer it (Templates.retaliation_reaches)
        card_unit("F", "player1", { 0, 1, -12 }, ARCHER)
        assert.is_false(Templates.retaliation_reaches("L", "F"), "precondition: out of its reach")
        assert.is_nil(AV.attack_answers("F", "L", "ranged"))
    end)

    it("V5. an engaged shooter's ranged attack draws the free hit, on the attack row, and the step stops", function()
        local AV = board("player1")
        card_unit("S", "player1", { 2.5, 1, 2.4 }, ARCHER)
        card_unit("T", "player2", { 8, 1, 8 }, RAIDER)
        Engagement.update()
        assert.is_true(Engagement.is_engaged("S"), "precondition: the archer is engaged with B")
        local ans = AV.attack_answers("S", "T", "ranged")
        assert.truthy(ans, "an engaged shooter's ranged attack draws a free hit")
        -- catches: the free hit taken from the target, or from a melee kind
        assert.are.same({ AV.code("B") }, ans.free_hits)
        assert.is_nil(AV.attack_answers("S", "T", "melee"))
        -- the attack row says it and stops the step
        State.current_activation = { unit_id = "S", ap_remaining = 2, granted_actions = {} }
        local out = { { kind = "attack", target = AV.code("T"), send = { target_id = "T", attack_type = "ranged" } } }
        AV.tag_attack_rows(out, { type = "action_choose_action", context = { unit_id = "S" } }, nil)
        assert.truthy(
            tostring(out[1].text):find("DRAWS: draws a free hit first from " .. AV.code("B"), 1, true),
            out[1].text
        )
        assert.truthy(out[1].stops and out[1].stops[1], AV.json(out[1]))
        -- the granted menu too (Dreadful Command's grant raises action_granted_attack_target)
        local gd = {
            type = "action_granted_attack_target",
            player_key = "player1",
            context = { unit_id = "S", targets = { { unit_id = "T", attack_type = "ranged" } } },
        }
        local gopts = AV.options({ pk = "player1", kind = "decision", decision = gd })
        local g = row_of(gopts, function(o)
            return o.kind == "attack"
        end)
        assert.truthy(g and g.answers, AV.json(gopts))
    end)

    it("Y2. 'move toward' judges the landing on the engine's route, not the straight line", function()
        local AV = board("player1")
        local seen = {}
        local real = AV.landing_warning
        AV.landing_warning = function(uid, dest, path, ...)
            seen[#seen + 1] = path
            return real(uid, dest, path, ...)
        end
        State.current_activation = { unit_id = "A", ap_remaining = 2, granted_actions = {} }
        AV.query({ op = "toward", unit = AV.code("A"), target = { 6, -6 } })
        AV.landing_warning = real
        assert.is_true(#seen > 0, "the toward reply built its warning")
        -- catches: path = nil (Bot.hazard_cost then reads the chord)
        assert.are.equal("table", type(seen[1]))
        local p = AV.engine_path("A", 3, -3)
        assert.are.equal("table", type(p))
    end)

    it(
        "W27. a unit standing in Hazardous terrain: the damage at its next activation start, LETHAL at its hp",
        function()
            local AV = board("player1")
            Bot.hazard_at = function(p, _r)
                return (p[1] == 0 and p[3] == 0) and 3 or 0
            end
            State.units.A.health = 2
            local t = AV.standing_hazard("A")
            assert.truthy(
                t and t:find("in Hazardous 3: 3 damage when its next activation starts (hp 2: LETHAL)", 1, true),
                t
            )
            local tr = table.concat(AV.traits("A"), "; ")
            -- amended S166 (round 16, review13c G1): a unit still to activate carries ONE activation-damage fact
            -- ("on activation: Hazardous 3 (hp 2 -> DEFEATED ...)", AB.activation_damage); the standing fact stays for
            -- an exhausted unit and in AB.standing_hazard
            assert.truthy(tr:find("on activation: Hazardous 3 (hp 2 -> DEFEATED", 1, true), tr)
            State.units.A.exhausted = true
            local tr2 = table.concat(AV.traits("A"), "; ")
            assert.truthy(tr2:find("in Hazardous 3", 1, true), tr2)
            State.units.A.exhausted = nil
            -- exactly its health: lethal too
            State.units.A.health = 3
            assert.truthy(AV.standing_hazard("A"):find("(hp 3: LETHAL)", 1, true))
            State.units.A.health = 10
            assert.is_nil(AV.standing_hazard("A"):find("LETHAL", 1, true))
            assert.is_nil(AV.standing_hazard("B"))
        end
    )

    it("Y3. the seat's Legacy with every skill; the Knockback prompt names Brutal Charge", function()
        local AV = board("player1")
        State.players.player1.legacy_card = "Storm's Eye"
        State._legacy_effects = { player1 = { "Storm's Eye" } }
        local v = AV.view(nil, false)
        assert.are.equal("Storm's Eye", v.me.legacy.card)
        local names = {}
        for _, s in ipairs(v.me.legacy.skills) do
            names[#names + 1] = s.name
        end
        assert.are.same({ "Relentless Surge", "Brutal Charge" }, names)
        assert.truthy(v.me.legacy.skills[2].text:find("Knockback", 1, true), v.me.legacy.skills[2].text)
        State.current_activation = { unit_id = "A", ap_remaining = 0, granted_actions = {}, is_charging = true }
        local info = AV.CHOICE_INFO.knockback_decision({ pk = "player1" }, {}, { attacker_id = "A", target_id = "B" })
        assert.truthy(
            info:find("KNOCKBACK 5 of " .. AV.code("A") .. ", from Brutal Charge (your Legacy Storm's Eye", 1, true),
            info
        )
        -- not charging: the unit's own source (none here: level 0 says the unit's skill)
        State.current_activation.is_charging = false
        local info2 = AV.CHOICE_INFO.knockback_decision({ pk = "player1" }, {}, { attacker_id = "A" })
        assert.is_nil(info2:find("Brutal Charge", 1, true), info2)
    end)

    it("Z2 / Z3. Last Wail: the use first, the defeated unit and its worth; never a husk claim through it", function()
        local AV = board("player1")
        State.players.player1.legacy_card = "Heartlock"
        local d =
            { type = "last_wail", player_key = "player1", context = { unit_id = "A", card_name = RAIDER, ap = 2 } }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.are.equal(true, opts[1].send.last_wail, AV.json(opts))
        assert.are.equal("1", opts[1].code)
        assert.are.equal("decline", opts[2].kind)
        local info = AV.CHOICE_INFO.last_wail({ pk = "player1" }, d, d.context)
        -- S269: the unit stands (a defeat by an effect, S266's second door): it acts at its current health
        assert.truthy(
            info:find("is defeated by an effect (it acts at its current health 12); +6 mastery", 1, true),
            info
        )
        assert.truthy(info:find("cannot claim, deny", 1, true), info)
        State.pending_decision = d
        local mp = AV.mastery_pending("player1")
        assert.truthy(mp and mp:find(AV.code("A"), 1, true), mp)
        State.pending_decision = nil
        -- acting through it: hp 0 in the view, the trait, out of the husk ids. S269: a damage kill, as the engine
        -- leaves one (lifted to 1 health, its lethal damage in Combat._lethal_ctx); a unit defeated standing shows
        -- its true health (spec/s269_view_fix_spec.lua L1)
        State.units.A.health = 1
        Combat._lethal_ctx.A = { source = "attack" }
        Legacies._last_wail_active = true
        State.current_activation =
            { unit_id = "A", ap_remaining = 2, granted_actions = { { unit_id = "A", last_wail = true } } }
        assert.are.equal("A", AV.last_wail_unit())
        local v = AV.view(nil, false)
        for _, u in ipairs(v.units) do
            if u.id == AV.code("A") then
                assert.are.equal(0, u.hp)
                assert.truthy(table.concat(u.traits, "; "):find("DEFEATED (acting once through Last Wail", 1, true))
            end
        end
        Combat._lethal_ctx.A = nil
        assert.is_true(AV.NO_CLAIM_EXT["Last Wail"])
        -- a Spirit (Last Wail's own scope) that a granted move would carry into claim range: still not counted
        Legacies._last_wail_active = false
        card_unit("W", "player1", { -6, 1, -6 }, "Umberland Shade")
        local real = AV.public_extenders
        AV.public_extenders = function()
            return {
                { name = "Last Wail", from = "your Legacy", kind = "move", n = 0 },
                { name = "Liastrum Stride", from = "in your hand", kind = "move", n = 0 },
            }
        end
        local w = AV.could_with("player1", "W", 3)
        AV.public_extenders = real
        assert.truthy(table.concat(w, ";"):find("Liastrum Stride", 1, true), "precondition: a move grant counts")
        assert.is_nil(table.concat(w, ";"):find("Last Wail", 1, true), table.concat(w, ";"))
    end)

    it("Z5 / Y10. a forced move is one line with from and to; an opponent's refused step is left out", function()
        local AV = board("player1")
        local t = AV.forced_move_line({
            unit_id = "B",
            origin = { 0, 1, -2.9 },
            destination = { -1.9, 1, -3.5 },
            forced = true,
            force_type = "push",
        })
        assert.truthy(t:find('was pushed 2" (0,-2.9) -> (-1.9,-3.5)', 1, true), t)
        assert.is_nil(AV.forced_move_line({ unit_id = "nope", destination = { 0, 1, 0 } }))
        -- the events: a refused enemy step and its "Invalid" line both gone
        AV.C.log = {
            "[OPP] action_select_unit -> activate B",
            "[OPP] action_choose_action -> move to (-0.8,-3.7)",
            "Invalid move: path blocked by husk_1",
            "[OPP] action_choose_action -> attack A",
        }
        AV.C.log_seat = { "player2", "player2", nil, "player2" }
        AV.log_mark = 0
        local ev = table.concat(AV.events(), "\n")
        assert.is_nil(ev:find("Invalid move", 1, true), ev)
        assert.is_nil(ev:find("-0.8,-3.7", 1, true), ev)
        assert.truthy(ev:find("attack", 1, true), ev)
    end)

    it("Y9 / V9. the dead 'first option'; the deploy order's own labels", function()
        local AV = board("player1")
        local d = { type = "deploy_order", player_key = "player1", context = {} }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local labels = {}
        for _, o in ipairs(opts) do
            labels[#labels + 1] = o.label
        end
        local all = table.concat(labels, "|")
        assert.truthy(all:find("I deploy first", 1, true), all)
        assert.is_nil(all:find("I go first", 1, true), all)
        local d2 = { type = "setup_bid_choice", player_key = "player1", context = {} }
        -- the bot's list as the trail showed it (review11a #22): the two answers and its generic fallback
        local real = AV.bot_answers
        AV.bot_answers = function()
            return {
                { label = "deployment_zone", value = { card_name = "deployment_zone" } },
                { label = "first option", value = { card_name = "deployment_zone", x = 1 } },
                { label = "initiative", value = { card_name = "initiative" } },
            }
        end
        local o2 = AV.options({ pk = "player1", kind = "decision", decision = d2 })
        AV.bot_answers = real
        assert.are.equal(2, #o2, AV.json(o2))
        for _, o in ipairs(o2) do
            assert.are_not.equal("first option", o.label, AV.json(o2))
        end
    end)

    it("V3. the absorber's own stake: carrier, Seeker, health after", function()
        local AV = board("player1")
        card_unit("K", "player1", { -2.4, 1, 0 }, ARCHER)
        State.units.K.attachments = { RELIC }
        local d = {
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "K", target_id = "A", damage = 3 },
        }
        local st = AV.prompt_stakes(d)
        assert.is_true(st.absorber_carrier)
        assert.are.equal(math.max(0, State.units.K.health - 3), st.absorber_hp_after)
        assert.truthy(st.attacks_note:find("absorber " .. AV.code("K") .. " (RELIC carrier", 1, true), st.attacks_note)
    end)

    it(
        "V4 / Z4. an area spell's target names every unit hit, the push landing, own stakes; hits nothing flagged",
        function()
            local AV = board("player1")
            card_unit("K", "player1", { -2.4, 1, 0 }, RAIDER)
            State.units.K.attachments = { RELIC }
            Engagement.update()
            local f = AV.area_facts("player1", "Heartstab Blast", "A")
            assert.truthy(f, "Heartstab is an area spell")
            assert.truthy(f.text:find(AV.code("B") .. " 3 (hp", 1, true), f.text)
            assert.truthy(f.text:find("pushed ", 1, true), f.text)
            assert.truthy(f.text:find("your " .. AV.code("K") .. " (RELIC carrier)", 1, true), f.text)
            assert.is_true(f.harm)
            local none = AV.area_facts("player1", "Heartstab Blast", "C")
            assert.is_true(none.nothing)
            -- the rows: a harmful target stops, an empty one is useless
            State.players.player1.hand = { "Heartstab Blast" }
            local d = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = { card_name = "Heartstab Blast", valid_targets = { "A", "K" } },
            }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local ra = row_of(opts, function(o)
                return o.target == AV.code("A")
            end)
            assert.truthy(ra and ra.stops, AV.json(opts))
            -- round 14b: the own units hit, as data
            assert.are.same({ { id = AV.code("K"), hp = State.units.K.health, damage = 3 } }, ra.hits_own)
        end
    )

    it(
        "Q3o (S178 round 5, REVIEW5B H-H). the spell kills follow no table order (the targets reversed: the same text)",
        function()
            local function kills(rev)
                local AV = board("player1")
                State.players.player1.deck = { RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER }
                State.players.player2.deck = { RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER }
                State.players.player1.mastery, State.players.player2.mastery = 20, 30
                State.players.player1.hand = { "Unmake" }
                State.players.player1.echo = 20
                State.units.B.health = 2
                State.units.C.health = 1
                local real = Phases._get_valid_spell_targets
                Phases._get_valid_spell_targets = function(...)
                    local t = real(...)
                    if rev and type(t) == "table" then
                        local r = {}
                        for i = #t, 1, -1 do
                            r[#r + 1] = t[i]
                        end
                        return r
                    end
                    return t
                end
                local ok, rc = pcall(AV.race, "player1", ids(), {})
                Phases._get_valid_spell_targets = real
                assert(ok, rc)
                return rc.me.spell_kills, rc.me.deck_end_key
            end
            local a, ka = kills(false)
            local b, kb = kills(true)
            assert.are.same(a, b)
            assert.are.equal(ka, kb)
        end
    )

    it("Q3 / Q2. the deck end: a spell that kills, the rounds left, and the alarm whatever the recent score", function()
        local AV = board("player1")
        local deck = {}
        for i = 1, 6 do
            deck[i] = RAIDER
        end
        State.players.player1.deck = deck
        State.players.player2.deck = { RAIDER, RAIDER, RAIDER, RAIDER, RAIDER, RAIDER }
        State.players.player1.mastery, State.players.player2.mastery = 20, 30
        State.players.player1.hand = { "Unmake" }
        State.players.player1.echo = 20
        State.units.B.health = 2
        local rc = AV.race("player1", ids(), {})
        assert.truthy(rc.me.alarm, AV.json(rc.me))
        assert.truthy(rc.me.alarm.text:find("round", 1, true), rc.me.alarm.text)
        assert.are.equal(rc.me.alarm.round - 10, rc.me.alarm.rounds_left)
        assert.truthy(rc.me.spell_kills, AV.json(rc.me))
        assert.truthy(rc.me.spell_kills[1]:find("Unmake (", 1, true), rc.me.spell_kills[1])
        assert.truthy(rc.me.spell_kills[1]:find("kills " .. AV.code("B"), 1, true), rc.me.spell_kills[1])
        assert.truthy(rc.me.kills and rc.me.kills[1].text, AV.json(rc.me))
    end)

    it("Q1. a stopped move says where it lands and that it is no closer; an engaged unit's shift", function()
        local AV = board("player1")
        local t = AV.progress_tail("A", { 4, 1, 0 }, { -4, 0 })
        assert.truthy(t:find("this move ends at (4,0)", 1, true), t)
        assert.truthy(t:find("NO CLOSER", 1, true), t)
        assert.truthy(t:find("shift", 1, true), "A is engaged with B: the shift fact")
        local t2 = AV.progress_tail("A", { -2, 1, 0 }, { -4, 0 })
        assert.is_nil(t2:find("NO CLOSER", 1, true), t2)
        assert.are.equal("", AV.progress_tail("A", { 1, 1, 0 }, nil))
        -- the reply fields core.py reads (round 14b)
        local pf = AV.progress_facts("A", { 4, 1, 0 }, { -4, 0 })
        assert.is_false(pf.closer)
        assert.are.equal(4, pf.goal_now)
        assert.are.equal(8, pf.goal_after)
        assert.truthy(pf.shift_alt and pf.shift_alt:find("shift", 1, true))
        State.current_activation = { unit_id = "A", ap_remaining = 2, granted_actions = {} }
        local r = AV.query({ op = "toward", unit = AV.code("A"), target = { -6, 0 } })
        assert.is_true(r.closer, AV.json(r))
        assert.truthy(r.progress and r.goal_after < r.goal_now, AV.json(r))
    end)

    it("W13. a refused move names the speed, the distance and the nearest legal point toward it", function()
        local AV = board("player1")
        State.current_activation = { unit_id = "A", ap_remaining = 2, granted_actions = {} }
        local r = AV.query({ op = "check_move", unit = AV.code("A"), target = { -14, -14 } })
        assert.is_false(r.valid)
        assert.truthy(r.reason:find("its speed is", 1, true), r.reason)
        assert.truthy(r.reason:find("nearest legal point toward it", 1, true), r.reason)
        assert.truthy(r.nearest and r.nearest.x, AV.json(r))
    end)

    it("Q5 / Q7. a seen relocation spell beside the seat's carrier; Disembody never an extender", function()
        local AV = board("player1")
        State.units.A.attachments = { RELIC }
        State.players.player2.discard = { "Telekinesis" }
        local rc = AV.race("player1", ids(), {})
        local ct = rc.opp.carriers[1].text
        assert.truthy(ct:find("COULD be moved first by Telekinesis (seen played: discard)", 1, true), ct)
        assert.is_false(AV.EXT_SCOPE.Disembody({}, "A"))
    end)

    it("Z1. a card revealed and left on top of the enemy's deck stays known until it is drawn and played", function()
        local AV = board("player1")
        State.players.player2.legacy_card = "Effigy of Chaos"
        assert.is_truthy(CARD_DB["Effigy of Chaos"], "fixture drift: the Chaotic Impulse legacy")
        State.players.player2.deck = { RAIDER, RAIDER }
        AV.C.log = { "[Chaotic Impulse] Cataclysmic Blast was not played -- it stays on top of the deck." }
        -- two of the seat's units within one 3" radius
        card_unit("D", "player1", { 0, 1, -2.5 }, RAIDER)
        local kc = AV.known_cards("player1")
        local all = {}
        for _, k in ipairs(kc) do
            all[#all + 1] = k.text
        end
        local s = table.concat(all, " | ")
        assert.truthy(s:find("ENEMY KNOWN CARD: Cataclysmic Blast", 1, true), s)
        assert.truthy(s:find("on top of its deck", 1, true), s)
        assert.truthy(s:find('of your units are within one 3" radius', 1, true), s)
        -- the owner does not read it as the enemy's
        assert.are.same({}, AV.known_cards("player2"))
        -- drawn: said so; played after: gone
        State.players.player2.deck = { RAIDER }
        local s2 = AV.known_cards("player1")[1].text
        assert.truthy(s2:find("drawn since", 1, true), s2)
        AV.played.player2["Cataclysmic Blast"] = 1
        local kc3 = AV.known_cards("player1")
        assert.is_nil((kc3[1] or {}).card)
    end)

    it("V8 / V10 / V11 / Y12 / Y14 / U15(1). small facts", function()
        local AV = board("player1")
        card_unit("P", "player1", { 8, 1, 8 }, ARCHER)
        assert.truthy(AV.persist_trait("P"):find("Persist ready", 1, true))
        State.units.P.exhausted = true
        assert.truthy(AV.persist_trait("P"):find("NOT available", 1, true))
        assert.is_nil(AV.persist_trait("A"))
        card_unit("V", "player1", { 0, 1, 5 }, VORENDAL)
        local au = AV.stat_auras("B")
        assert.truthy(au[1] and au[1]:find("acc -2: Aura of Fear of " .. AV.code("V"), 1, true), AV.json(au))
        assert.is_true(
            AV.order_immaterial({ options = { { label = "Regeneration" }, { label = "Martyr's Vexillum" } } })
        )
        assert.is_nil(AV.order_immaterial({ options = { { label = "Regeneration" }, { label = "Decaying" } } }))
        assert.are.equal("still 0%", AV.pct_vs(0, 0))
        -- S270: a 0.1% chance reads 1% (AB.pct_n: 0% only when impossible)
        assert.are.equal("0%, not 1%", AV.pct_vs(0, 0.001))
        assert.are.equal("25%, not 40%", AV.pct_vs(0.25, 0.4))
        local c = AV.query({ op = "card", name = "Horned Helmet" })
        assert.truthy(c.text:find("SKILLS: Knockback", 1, true), c.text)
    end)

    it("cost. CARRIERS and HUSKS keys hold only the statuses that matter", function()
        local AV = board("player1")
        State.units.B.attachments = { RELIC }
        local rc = AV.race("player1", ids(), {})
        local c = rc.me.carriers[1]
        assert.truthy(c.key:find("^" .. AV.code("B")), c.key)
        -- the statuses only: no counts, no distances (S164, amended for review12b B6: the carrier's hp and the
        -- codes of its attackers are statuses too, so a 2-hp carrier is never "as before")
        -- S270: and the husk spot to the inch ("@x,z": a moved carrier's husk is news)
        assert.truthy(c.key:match("^E%d+[D%-][R%-][A%-][W%-]hp%d+by[%w,]*one[%w,]*@%-?%d+,%-?%d+$"), c.key)
        assert.is_nil(c.text:find("its defeat gives", 1, true), c.text)
        assert.is_nil(c.text:find("claims it back", 1, true), c.text)
        State.units.C.position = { -11, 1, 11 }
        local rc2 = AV.race("player1", ids(), {})
        assert.are.equal(c.key, rc2.me.carriers[1].key)
    end)
end)
