-- S159 (agent bridge round 12c, the Lua side; review9b in scripts/cache/bridge_games/review9b.md): the seat's view
-- facts (lua/agent_view.lua) and the console's placement answer (scripts/agent_bridge/bridge.lua).
-- docs/dev/agent_bridge.md "Round 12c -- the Lua side (view facts)".
--
--   N2   an engaged unit may move away (free hits) and then attack: reach, threats, exposure, RACE, husk claimers
--   N3   the opponent's deploy-equip prompts are hand-gated (no line)
--   N7   a carrier's husk spot measured from the husk's base, as the engine's claim check measures
--   N8   RACE lists carriers (the -10, the claim at the spot), also for a side at 40 or more
--   N4   Andravon's Protection / Divine Retribution read from the legacy card (the old compare never matched)
--   N5   a paid Andravon's Protection names the card and the prevented amount (delegated ruling 21)
--   N6   Divine Retribution's damage names its attacker and roll
--   N11  an activation-start swift window: the activating enemy and what it can attack; mine = false
--   N13  Corpse Explosion on the active unit says it ends the activation
--   N14  the kill plan's headline counts Persist while the target can still use it
--   N18  a move that leaves an engagement stops with the free hits
--   N15  Hunter's Sense takes a card off the deck; its look lists the top cards and says there is no decline
--   N19  placement: a spread of the engine's legal points, a free legal point, the seat's own cards a trait names
--   leftovers: line-of-sight blockers named; Battle Cry's rank; the mulligan's draw; deploy points that clash

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider" -- Nimble: never draws a free hit
local RIPPER = "Fleshripper" -- no Nimble
local ARCHER = "Deadeye Archer" -- Persist
local MAULER = "Cabra Mauler" -- no Nimble, no Clumsy
local RELIC = "Everlasting Heart"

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

local function text_of(x)
    if type(x) == "table" then
        return table.concat(x, "\n")
    end
    return tostring(x)
end

local saved_resolve = nil

describe("S159 agent bridge round 12c (Lua view facts)", function()
    before_each(function()
        _tts_mock.snapshot()
        saved_resolve = UI_Decision and UI_Decision.resolve
    end)
    after_each(function()
        if Events and Events.off then
            Events.off("agent_view_journal")
        end
        if UI_Decision and saved_resolve then
            UI_Decision.resolve = saved_resolve
        end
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

    -- B (player1) is engaged with E (player2); C, player1's relic carrier, stands 2.9" (rim) from E
    local function board(me)
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("B", "player1", { 0, 1, 0 }, RIPPER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        card_unit("C", "player1", { 6, 1, 0 }, RAIDER)
        State.units.C.attachments = { RELIC }
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        return AV
    end

    it("N2. an engaged enemy that moves away to attack is counted, with the free hits it draws", function()
        local AV = board("player1")
        assert.is_true(Engagement.is_engaged("E"), "precondition: E is engaged with B")
        local row = nil
        for _, x in ipairs(AV.reach("E", true)) do
            if x.id == AV.code("C") then
                row = x
            end
        end
        assert.truthy(row, "a reach row for C")
        -- catches: `and not engaged(uid)` on the after-a-move search (an engaged unit never moves and attacks)
        assert.truthy(row.after_move, AV.json(row))
        assert.are.same({ AV.code("B") }, row.after_move.free_hits)
        local plan = AV.attack_plan("E", "C")
        assert.truthy(plan, "E can attack C this round")
        assert.are.same({ AV.code("B") }, plan.free_hits)
        -- the consumers: exposure, threats, RACE
        local ex = AV.exposed_at("C", nil, nil, nil)
        assert.truthy(
            -- S272: the unit that leaves is named in the clause (AB.leave_tail's `mover`)
            text_of(ex):find(
                AV.code("E") .. " (" .. AV.code("E") .. " leaving its engagement draws free hits from " .. AV.code("B"),
                1,
                true
            ),
            text_of(ex)
        )
        local th = AV.threats("C").text
        assert.truthy(th:find("leaving its engagement draws free hits from " .. AV.code("B"), 1, true), th)
        -- the leave list is the engine's disengage list: a Nimble unit draws none
        assert.are.same({}, AV.leave_hits("C", "move"))
    end)

    it("N2 (husks). a claimer in range held back only by an engager is named, with the engager's health", function()
        local AV = board("player1")
        State.husks = { husk_1 = { position = { 2.9, 1, 0 }, active = true } }
        -- E is within 1" of the husk (rim 2.9 - 1.6 - 0.75 - 0.4 = 0.15) and engaged with B only
        local hb = AV.held_back("E", "husk_1")
        assert.truthy(hb, "E is held back")
        assert.truthy(hb:find("held back only by " .. AV.code("B") .. " (hp 18", 1, true), hb)
        assert.truthy(hb:find(AV.code("E") .. " can attack it this round", 1, true), hb)
        local hr = AV.query({ op = "husks" }).text
        assert.truthy(hr:find("held back only by " .. AV.code("B"), 1, true), hr)
    end)

    it("N7. a carrier's husk spot is measured from the husk's base, as the claim check measures", function()
        local AV = board("player1")
        -- D at 2.3" (centre) from C: unit to unit 0.8" (the old line's reading), from a husk base there 1.15"
        card_unit("D", "player1", { 6, 1, 2.3 }, RAIDER)
        local s = AV.carrier_spot("C")
        assert.are.equal(0, #s.deny, AV.json(s))
        local t = AV.carrier_spot_text("C")
        -- (round 14: the compact CARRIERS wording, "enemy claim NOT denied")
        -- (S341 R18: "NOT denied now")
        assert.truthy(t:find("enemy claim NOT denied now (nearest yours " .. AV.code("D"), 1, true), t)
        -- D at 1.9": 0.75" from the husk's base: denied (catches: the husk's radius left out of the measure)
        State.units.D.position = { 6, 1, 1.9 }
        local t2 = AV.carrier_spot_text("C")
        assert.truthy(t2:find("DENIED by " .. AV.code("D"), 1, true), t2)
        local hr = AV.query({ op = "husks" }).text
        assert.truthy(hr:find("if carrier " .. AV.code("C") .. " falls: husk at (6,0)", 1, true), hr)
    end)

    it("N8. RACE lists the carriers with the -10 and the claim at the spot, also at 40 or more", function()
        local AV = board("player1")
        State.players.player1.mastery = 42
        State.players.player2.mastery = 10
        local ids = {}
        for uid in pairs(State.units) do
            ids[#ids + 1] = uid
        end
        table.sort(ids)
        local rc = AV.race("player1", ids, {})
        local cs = rc.opp.carriers
        assert.are.equal(1, #cs, AV.json(rc))
        assert.are.equal(AV.code("C"), cs[1].target)
        assert.are.equal(10, cs[1].penalty)
        assert.is_true(cs[1].below_win)
        local t = cs[1].text
        assert.truthy(t:find("you -10 (42 -> 32, below 40)", 1, true), t)
        -- (round 14: the compact CARRIERS wording)
        assert.truthy(t:find("husk at (6,0)", 1, true), t)
        assert.truthy(t:find("attackable this round by " .. AV.code("E"), 1, true), t)
        -- the viewer's own side has no enemy carrier: nothing listed
        assert.are.same({}, rc.me.carriers)
    end)

    it("N4. Andravon's Protection and Divine Retribution are read from the legacy card", function()
        local AV = board("player1")
        State._legacy_effects = { player2 = { "Andravon" } }
        State.players.player2.hand = { "Answer the Call", "Answer the Call" }
        local names = {}
        for _, m in ipairs(AV.damage_mods("E")) do
            names[#names + 1] = m.name
        end
        local s = table.concat(names, "|")
        -- catches: `l == "Andravon's Protection"` (the table holds the legacy card's name)
        assert.truthy(s:find("Andravon's Protection", 1, true), s)
        assert.truthy(s:find("Divine Retribution", 1, true), s)
        local kp = AV.kill_plan("E").text
        assert.truthy(kp:find("ANDRAVON'S PROTECTION (the enemy's legacy; its hand 2)", 1, true), kp)
        assert.truthy(kp:find("Divine Retribution", 1, true), kp)
        -- an empty hand: no prevention
        State.players.player2.hand = {}
        local kp2 = AV.kill_plan("E").text
        assert.is_nil(kp2:find("ANDRAVON'S PROTECTION", 1, true), kp2)
    end)

    it(
        "N5. a paid Andravon's Protection is public: the card and the amount (ruling 21); a decline says no more",
        function()
            local AV = board("player2")
            local d = { type = "andravons_protection", context = { target_id = "B", damage = 6, prevent = 3 } }
            local w = AV.opp_answer_text(d, "me", { card_name = "Answer the Call" }, "me {card_name=Answer the Call}")
            assert.truthy(w:find("discards Answer the Call: prevents 3 of 6 damage to", 1, true), w)
            AV.C.log =
                { "[OPP] andravons_protection -> " .. w .. " (act=nil)", "[OPP] andravons_protection -> decline" }
            AV.C.log_seat = { "player1", "player1" }
            local s = AV.seat_line(1)
            -- catches: the line redacted to "(a hidden choice)"
            assert.truthy(s:find("discards Answer the Call: prevents 3 of 6 damage to " .. AV.code("B"), 1, true), s)
            assert.are.equal("[OPP] andravons_protection -> decline", AV.seat_line(2))
            -- the mod's journal: the same words
            AV.install("player2")
            State.set_pending_decision({
                type = "andravons_protection",
                player_key = "player1",
                context = { target_id = "B", damage = 5, prevent = 3 },
                callback = function() end,
            })
            UI_Decision.resolve({ card_name = "Answer the Call" })
            local j = table.concat(AV.journal_events("player2"), "\n")
            assert.truthy(j:find("discards Answer the Call: prevents 3 of 5 damage", 1, true), j)
        end
    )

    it("N6. Divine Retribution's damage names its attacker and its roll", function()
        local AV = board("player1")
        local s = AV.damage_source({
            source = "legacy",
            source_unit_id = "E",
            source_context = { attack_result = "graze", attack = { result_type = "graze", die_value = 7 } },
        }, "B", 2)
        assert.are.equal("a Divine Retribution attack by \1E\1 (" .. MAULER .. ") (graze, d20 7)", s)
        -- Essence Burst (source "legacy", a skill name, no attack) by its name
        assert.are.equal("Essence Burst", AV.damage_source({ source = "legacy", skill_name = "Essence Burst" }, "B", 2))
    end)

    it("N3. the opponent's deploy-equip prompts make no line (their opening tells an attachment is in hand)", function()
        local AV = board("player2")
        assert.is_true(AV.HAND_GATED.deploy_equip_select)
        assert.is_true(AV.HAND_GATED.deploy_equip_target)
        AV.C.log = {
            "[OPP] deploy_equip_select -> me (act=nil)",
            "[OPP] deploy_equip_target -> cancel (act=nil)",
            "[OPP] deploy_equip_select -> me done (act=nil)",
        }
        AV.C.log_seat = { "player1", "player1", "player1" }
        for i = 1, 3 do
            assert.is_nil(AV.seat_line(i), AV.C.log[i])
        end
    end)

    it("N11. an activation-start window: the activating enemy, what it can attack, and mine = false", function()
        local AV = board("player1")
        local d = {
            type = "swift_reaction",
            player_key = "player1",
            context = { window_type = "enemy_activation_start", trigger_context = { unit_id = "E" } },
        }
        local st = AV.prompt_stakes(d)
        assert.truthy(st, "stakes for the window")
        -- catches: no stakes (core.py's 'vs any' read `mine` as true and cast at the first enemy activation)
        assert.is_false(st.mine)
        assert.are.equal(AV.code("E"), st.activation.unit)
        local can = table.concat(st.activation.can_attack, ",")
        assert.truthy(can:find(AV.code("C"), 1, true), can)
        assert.is_true(st.activation.can_attack_carrier)
        assert.truthy(st.attacks_note:find("is being activated", 1, true), st.attacks_note)
        local w = AV.swift_window({ pk = "player1" }, d.context)
        assert.are.equal("activation", w.kind)
        assert.is_false(w.mine)
        assert.are.equal(AV.code("E"), w.activating)
    end)

    it("N13. Corpse Explosion on the active unit says it ends the activation", function()
        local AV = board("player1")
        State.current_activation = { unit_id = "B", ap_remaining = 1, granted_actions = {} }
        State._legacy_effects = { player1 = { "Dreadful Command" } }
        local t = AV.self_defeat_tail("player1", "Corpse Explosion", "B")
        assert.truthy(
            t:find(AV.code("B") .. " is the active unit: this defeats it, which ends this activation", 1, true),
            t
        )
        assert.truthy(t:find("its 1 AP left are lost", 1, true), t)
        assert.truthy(t:find("no Dreadful Command grant follows", 1, true), t)
        -- another unit: nothing
        assert.are.equal("", AV.self_defeat_tail("player1", "Corpse Explosion", "C"))
    end)

    it("N14. Persist: the kill figure counts it while the target can use it; an exhausted one cannot", function()
        local AV = board("player1")
        -- the dynamic program: one sure 10 on 8 health is a kill without Persist, a survivor on 1 with it
        local one = { p = { hit = 1 }, dmg = { hit = 10 } }
        local k, dealt = AV.swings_kill_persist({ one }, 8)
        assert.are.equal(0, k)
        -- catches: Persist leaving a wrong health (it leaves 1)
        assert.are.equal(7, dealt)
        local k2 = AV.swings_kill_persist({ one, one }, 8)
        assert.are.equal(1, k2)
        card_unit("A", "player2", { -1.6, 1, 0 }, ARCHER)
        Engagement.update()
        AV._rc = {}
        assert.truthy(EffectRegistry.has_skill("A", "Persist"), "precondition: A has Persist")
        assert.is_falsy(State.units.A.exhausted, "precondition: A is refreshed")
        assert.is_true(AV.persist_ready("A"))
        local kp = AV.kill_plan("A").text
        assert.truthy(kp:find("with Persist used on its first lethal damage", 1, true), kp)
        State.units.A.exhausted = true
        AV._rc = {}
        local kp2 = AV.kill_plan("A").text
        assert.is_nil(kp2:find("with Persist used", 1, true), kp2)
        assert.truthy(kp2:find("Persist (NOT applied: not available: exhausted)", 1, true), kp2)
    end)

    it("N18. a move that leaves an engagement stops with each free hit's odds", function()
        local AV = board("player1")
        -- round 18 (review15d T1): a stop may be {text, kind} (kind "free_hit" / "exposure"); read the texts
        local function texts(list)
            local out = {}
            for _, x in ipairs(list) do
                out[#out + 1] = type(x) == "table" and x.text or x
            end
            return table.concat(out, " | ")
        end
        local st = AV.move_stops("B", { -4, 1.1, 0 }, { kind = "move", moved = 4 })
        local s = texts(st)
        assert.truthy(s:find(AV.code("B") .. " leaves its engagement: " .. AV.code("E") .. " (hit ", 1, true), s)
        assert.truthy(s:find("gets a free hit before it moves", 1, true), s)
        -- a Nimble mover draws none
        local st2 = AV.move_stops("C", { 9, 1.1, 0 }, { kind = "move", moved = 3 })
        assert.is_nil(texts(st2):find("leaves its engagement", 1, true))
    end)

    it("N15. Hunter's Sense takes one card off the deck; its look shows the top cards and no decline", function()
        local AV = board("player1")
        assert.are.equal(1, AV.DECK_TAKE["Hunter's Sense"].n)
        State.players.player1.deck = { "Boar", "Boar", "Unmake", "Unmake", "Unmake" }
        local ctx = { card_name = "Hunter's Sense", mandatory = true, options = { "Boar", "Unmake" } }
        local d = { type = "action_select_spell_slot_card_name", player_key = "player1", context = ctx }
        local info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, ctx, {}))
        assert.truthy(info:find("DECK: this takes 1 card off your deck (5 -> 4)", 1, true), info)
        assert.truthy(info:find("the top 3 cards of your deck: Boar, Boar, Unmake", 1, true), info)
        assert.truthy(info:find("no decline", 1, true), info)
        -- the clock's takers read the card's own words
        local txt = CARD_DB["Hunter's Sense"].ability_text:lower()
        assert.truthy(txt:find("top three cards of your deck", 1, true))
    end)

    it("N19. husk placement: a spread of the engine's legal points; a free point by the engine's check", function()
        local AV = board("player1")
        State.husks = {}
        State.terrain_pieces = {}
        State.husk_tray = { hg1 = { home = { 0, 1, 0 } } }
        local item = { pk = "player1", kind = "placement", stage = "husks" }
        local pts = AV.placement_spread(item, {})
        assert.is_true(#pts >= 6, AV.json(pts))
        local minx, maxx, minz, maxz = 99, -99, 99, -99
        for _, p in ipairs(pts) do
            assert.is_true(Placement.validate_husk_placement({ p.x, 1.05, p.z }), AV.json(p))
            minx, maxx = math.min(minx, p.x), math.max(maxx, p.x)
            minz, maxz = math.min(minz, p.z), math.max(maxz, p.z)
        end
        -- catches: points clumped round the centre (the bot's three), or neighbours on the probe's lattice
        assert.is_true(maxx - minx >= 12 and maxz - minz >= 12, AV.json(pts))
        local closest = math.huge
        for i = 1, #pts do
            for j = i + 1, #pts do
                closest = math.min(closest, math.sqrt((pts[i].x - pts[j].x) ^ 2 + (pts[i].z - pts[j].z) ^ 2))
            end
        end
        assert.is_true(closest >= 6, tostring(closest) .. " " .. AV.json(pts))
        local a = AV.placement_answer(item, 0, 0)
        assert.truthy(a, "the centre is a legal husk point")
        assert.are.equal("husk at 0,0", a.label)
        assert.are.equal("hg1", a.guid)
        local no, why = AV.placement_answer(item, 14, 14)
        assert.is_nil(no)
        assert.are.equal("overlaps deployment zone", why)
    end)

    it("round 12d. a real setup (seed 3): the spread offers legal, spread points for terrain and husks", function()
        local AV = fresh_av()
        local seen, calls, faults = {}, {}, {}
        local function check(item)
            AV.C = AV.C or {}
            AV.C.me = item.pk
            local taken = {}
            for _, a in ipairs(Bot.answers(item) or {}) do
                if type(a.point) == "table" then
                    taken[#taken + 1] = { x = a.point.x, z = a.point.z }
                end
            end
            local real_t, real_h = Placement.validate_terrain_placement, Placement.validate_husk_placement
            local n = 0
            Placement.validate_terrain_placement = function(...)
                n = n + 1
                return real_t(...)
            end
            Placement.validate_husk_placement = function(...)
                n = n + 1
                return real_h(...)
            end
            AV._spread = nil
            local ok, pts = pcall(AV.placement_spread, item, taken)
            Placement.validate_terrain_placement, Placement.validate_husk_placement = real_t, real_h
            if not ok then
                faults[#faults + 1] = tostring(pts)
                return
            end
            -- every point passes the engine's own check, with the bot's jitters
            for _, p in ipairs(pts) do
                if not AV.place_check(item, p.x, p.z, p.yaw, true) then
                    faults[#faults + 1] = item.stage .. " " .. AV.json(p) .. " refused by the engine"
                end
            end
            calls[#calls + 1] = n
            return pts, n, AV._spread.calls
        end
        local okg, res = pcall(Game.play_one, {
            seed = 3,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            deadline_s = 120,
            freeze = function()
                if seen.husk then
                    return true
                end
                local it = Bot.next_item()
                if not (it and it.kind == "placement") then
                    return false
                end
                if it.stage == "husks" and not seen.husk then
                    seen.husk = { check(it) }
                elseif it.stage ~= "husks" and #(State.terrain_pieces or {}) == 1 and not seen.terrain then
                    -- the first terrain turn with a piece already on the board (Red's terrain_1: the old 4" lattice
                    -- had no legal point here, and the bot's own (10,6) / (-6,10) / (6,-10) sat off it)
                    seen.terrain = { check(it) }
                elseif it.stage ~= "husks" and #(State.terrain_pieces or {}) == 7 and not seen.last then
                    -- the last piece: little room is left, the spread may be short, never clumped
                    seen.last = { check(it) }
                end
                return false
            end,
        })
        assert(okg, res)
        assert.are.same({}, faults)
        for _, k in ipairs({ "terrain", "husk" }) do
            local s = seen[k]
            assert.truthy(s, "precondition: the game reached a " .. k .. " placement turn")
            local pts, n, counted = s[1], s[2], s[3]
            -- catches: the 4" lattice (no legal point), `bd = -1` (nothing but (0,0) as the first point)
            assert.is_true(#pts >= 4, k .. ": " .. AV.json(pts))
            -- the cost: capped and counted (the validator calls this spec counts are the ones the spread reports)
            assert.is_true(n <= AV.PLACE_SPREAD_CALLS + 5, k .. " calls " .. n)
            assert.are.equal(n, counted)
            local far = false
            for i = 1, #pts do
                for jj = i + 1, #pts do
                    if math.sqrt((pts[i].x - pts[jj].x) ^ 2 + (pts[i].z - pts[jj].z) ^ 2) > 4 then
                        far = true
                    end
                end
            end
            assert.is_true(far, k .. ": all within 4 inches of each other: " .. AV.json(pts))
        end
        -- no two offered points within 2" of each other (catches: neighbours on the lattice offered side by side
        -- where little room is left)
        assert.truthy(seen.last, "precondition: the game reached the last terrain piece")
        for _, k in ipairs({ "terrain", "husk", "last" }) do
            local pts = seen[k][1]
            for i = 1, #pts do
                for jj = i + 1, #pts do
                    local dd = math.sqrt((pts[i].x - pts[jj].x) ^ 2 + (pts[i].z - pts[jj].z) ^ 2)
                    assert.is_true(dd >= 2 - 1e-9, k .. ": " .. AV.json(pts))
                end
            end
        end
    end)

    it("N19. a terrain trait names the seat's OWN cards it reads (card data)", function()
        local AV = board("player1")
        State.players.player1.deck = { "Farsight Ambusher", "Farsight Ambusher", "Unmake", RAIDER }
        State.players.player1.hand = {}
        local t = AV.terrain_deck_facts("player1", "Concealing", SKILL_DB.Concealing.levels[1])
        assert.truthy(t:find("Farsight Ambusher x2 (Ambush)", 1, true), t)
        assert.is_nil(t:find("Unmake", 1, true), t)
        -- catches: any skill counted (the Raider has Dash and Nimble, no Ambush)
        assert.is_nil(t:find(RAIDER, 1, true), t)
        local a = AV.terrain_deck_facts("player1", "Arcane", SKILL_DB.Arcane.levels[1])
        assert.truthy(a:find("Unmake (channel)", 1, true), a)
    end)

    it("leftovers: a line-of-sight refusal names the blocker; Battle Cry's rank; the mulligan's draw", function()
        local AV = board("player1")
        card_unit("X", "player1", { 10, 1, 0 }, RAIDER)
        card_unit("Y", "player2", { 14, 1, 0 }, RAIDER)
        card_unit("Z", "player1", { 12, 1, 0 }, RAIDER)
        local t = AV.los_blockers_tail("X", "Y")
        assert.truthy(t:find("blocked by " .. AV.code("Z") .. " (" .. RAIDER .. ")", 1, true), t)
        -- Battle Cry: an ally of a higher rank is refused by rank
        local def = APSkills.DEFINITIONS["Battle Cry"]
        card_unit("U", "player1", { 10, 1, 2 }, "Sestinar, the Silent")
        State.current_activation = { unit_id = "X", ap_remaining = 2, skill_usage = {}, granted_actions = {} }
        local r = AV.skill_target_reasons("X", "Battle Cry", def)
        assert.truthy(r:find(AV.code("U") .. " rank unique above " .. AV.code("X") .. "'s elite", 1, true), r)
        State.current_activation = nil
        -- the mulligan draws 7 - (mulligans taken + 1)
        local d = { type = "mulligan", player_key = "player1", context = { mulligan_count = 0 } }
        local opts = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        assert.truthy(opts[2].label:find("draw 6 new cards", 1, true), opts[2].label)
        d.context.mulligan_count = 1
        opts = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        assert.truthy(opts[2].label:find("draw 5 new cards", 1, true), opts[2].label)
    end)

    it("round 12d. the blocker names follow the engine's base trace: a hidden centre, a visible rim: none", function()
        local AV = board("player1")
        card_unit("X", "player1", { 10, 1, 0 }, ARCHER)
        card_unit("Y", "player2", { 14, 1, 0 }, RAIDER)
        card_unit("Z", "player1", { 12, 1, 0 }, RAIDER)
        Engagement.update()
        -- the control: Z square on the line hides all of Y's base -- the engine refuses, the tail names Z
        local ok0, why0 = AV.attack_ok_from("X", "Y", nil, "ranged")
        assert.is_false(ok0, "precondition: the shot is refused with Z in the way")
        assert.are.equal("no line of sight", why0)
        assert.truthy(AV.los_blockers_tail("X", "Y"):find("blocked by " .. AV.code("Z"), 1, true))
        -- Z slid off the line until the engine sees a rim point of Y past it while the centre line is still blocked
        -- (found by the engine's own predicates, not by hand)
        local found = nil
        for k = 1, 40 do
            local dz = k * 0.05
            State.units.Z.position = { 12, 1, dz }
            local centre = Movement.has_los(State.units.X.position, State.units.Y.position, { "X", "Y" })
            local shot = AV.attack_ok_from("X", "Y", nil, "ranged")
            if not centre.clear and shot then
                found = dz
                break
            end
        end
        assert.truthy(found, "precondition: a Z offset where the centre and the base variants disagree")
        -- catches: the centre-line trace (Movement.has_los to Y's centre) -- it names Z for a shot the engine allows
        assert.are.equal("", AV.los_blockers_tail("X", "Y"))
    end)

    it("N10. a skill extender honours the engine's target check and the source's state", function()
        local AV = board("player1")
        card_unit("X", "player1", { 10, 1, 0 }, "Warfront Commander")
        card_unit("V", "player1", { 10, 1, 3 }, RAIDER)
        card_unit("U", "player1", { 10, 1, -3 }, "Sestinar, the Silent")
        local e = { name = "Battle Cry", src = "X", skill = "Battle Cry", kind = "move" }
        local xr = CARD_DB["Warfront Commander"].rank
        local ro = Config.RANK_ORDER
        assert.is_true((ro.unique or 0) > (ro[xr] or 0), "precondition: Sestinar ranks above the Commander")
        assert.is_true(AV.extender_ok(e, "V"))
        -- catches: COULD lines that ignore the grant's own terms (rank, another ally)
        assert.is_false(AV.extender_ok(e, "U"))
        assert.is_false(AV.extender_ok(e, "X"))
        State.units.X.exhausted = true
        assert.is_false(AV.extender_ok(e, "V"))
        -- an effect that is not a unit's activated skill passes
        assert.is_true(AV.extender_ok({ name = "Forced March", kind = "move" }, "V"))
    end)

    it("N12 / N17. a reopened window says the damage is prevented; Caldera's Fist names the damage's source", function()
        local AV = board("player1")
        local st = AV.prompt_stakes({
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "ally_lethal_damage",
                trigger_context = { target_id = "B", damage = 30, damage_prevented = true },
            },
        })
        assert.is_true(st.damage_prevented)
        assert.truthy(st.attacks_note:find("already prevented", 1, true), st.attacks_note)
        card_unit("E2", "player2", { -8, 1, -8 }, RAIDER)
        State.current_activation = { unit_id = "E2", ap_remaining = 1 }
        AV._dsrc.B = { source = "attack", unit = "E" }
        local cf = AV.prompt_stakes({
            type = "calderas_fist",
            player_key = "player1",
            context = { target_id = "B", damage = 4 },
        })
        -- catches: the active unit named as the attacker (E2), not the damage's source (E)
        assert.are.equal(AV.code("E"), cf.attacker)
        AV._dsrc.B = nil
    end)

    it("B16 (17). a mirrored move says which engaged allies draw free hits", function()
        local AV = board("player1")
        local ctx = {
            window_type = "action_resolved",
            trigger_context = { action_type = "move", actor_id = "E", destination = { 2, 1, 0 } },
            available_swifts = { "Arcane Mirroring" },
        }
        assert.are.equal("arcane_mirroring", Spells.DEFINITIONS["Arcane Mirroring"].effect, "precondition")
        local w = AV.swift_window({ pk = "player1" }, ctx)
        local want = "a move of an engaged ally draws free hits: "
            .. AV.code("B")
            .. " (free hits from "
            .. AV.code("E")
        assert.truthy(tostring(w.text):find(want, 1, true), tostring(w.text))
    end)

    it("B16 (6). two listed deploy points of different staged units whose bases overlap say so", function()
        local AV = board("player1")
        State.round = 1
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = RAIDER }, { card_name = MAULER } } } }
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local by = {}
        for _, o in ipairs(opts) do
            by[o.code] = o
        end
        local seen = 0
        for _, o in ipairs(opts) do
            if o.kind == "place" then
                for _, j in ipairs(o.excludes or {}) do
                    local other = by[j]
                    seen = seen + 1
                    assert.are_not.equal(o.staged_idx, other.staged_idx, o.label)
                    local dd = math.sqrt(
                        (o.send.position[1] - other.send.position[1]) ^ 2
                            + (o.send.position[3] - other.send.position[3]) ^ 2
                    )
                    assert.is_true(dd < 1.5, o.label .. " / " .. other.label)
                    -- S164 (amended, review12b B10): the list left the label (core.py reads `excludes`; the
                    -- prompt's INFO says once that listed points can exclude one another)
                    assert.is_nil(o.label:find("overlaps option", 1, true), o.label)
                end
            end
        end
        -- precondition and cover: the engine's deploy points for the two units share spots
        assert.is_true(seen > 0, AV.json(opts))
    end)

    it("N15. Hunter's Sense is one of the clock's deck takers", function()
        local AV = board("player1")
        State.players.player1.hand = { "Hunter's Sense" }
        local tk = table.concat(AV.draw_effects("player1", true), "|")
        assert.truthy(tk:find("Hunter's Sense", 1, true), tk)
    end)

    it("N19. the placement options add a spread before the skip; a free point is carried or refused", function()
        board("player1")
        State.husks = {}
        State.terrain_pieces = {}
        State.husk_tray = { hg1 = { home = { 0, 1, 0 } } }
        local item = { pk = "player1", kind = "placement", stage = "husks" }
        rawset(_G, "GAME_REF", Game)
        local picked = nil
        rawset(_G, "C", {
            me = "player1",
            log = {},
            pending = item,
            offered = function(_, list)
                return list
            end,
        })
        local AB = dofile("scripts/agent_bridge/bridge.lua")
        AB.seat_hooks = true
        local real_pick = rawget(_G, "pick")
        rawset(_G, "pick", function(n)
            picked = rawget(_G, "C").answers[n]
        end)
        local ok, err = pcall(function()
            local opts = AB.options(item)
            local spread = 0
            for _, o in ipairs(opts) do
                if tostring(o.label):find("(spread)", 1, true) then
                    spread = spread + 1
                end
            end
            -- catches: only the bot's own points (B16 (5))
            assert.is_true(spread >= 6, AB.json(opts))
            local decode = Game.Intent.json_decode
            local r = decode(AB.call('{"op":"answer","seat":"player1","value":{"destination":[0,0]}}'))
            assert.truthy(picked, AB.json(r))
            assert.are.equal("husk at 0,0", picked.label)
            picked = nil
            local r2 = decode(AB.call('{"op":"answer","seat":"player1","value":{"destination":[14,14]}}'))
            assert.is_nil(picked)
            assert.is_true(r2.refused)
            assert.truthy(tostring(r2.reason):find("overlaps deployment zone", 1, true), tostring(r2.reason))
            -- round 12d: the point printed as the module prints one (catches "(14.0,14.0)" under Lua 5.4)
            assert.truthy(tostring(r2.reason):find("refuses (14,14): ", 1, true), tostring(r2.reason))
        end)
        rawset(_G, "pick", real_pick)
        assert(ok, err)
    end)
end)
