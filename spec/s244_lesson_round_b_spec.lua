-- S244 round B: chapters 4 (Charge and position) and 5 (Cards) of the Lessons.
--
--   1. The chapter data: taught, sane captions, every prompt planned.
--   2. Every card and number the captions name, read from CARD_DB and the
--      engine's definitions (Spells.DEFINITIONS, APSkills.DEFINITIONS).
--   3. THE TWO CHAPTERS PLAYED THROUGH THE REAL ENGINE, headless: the board
--      chapter 3 ends on (round 2; positions from the scripted walks), the
--      runner fast-forwarding chapter 4 and Skipping every step of chapter 5
--      (Lesson.skip: each step's own driver, the handler a click or a drop
--      reaches), the opponent's prompts answered by the script. Asserted: the
--      lesson reaches its end, no unplanned prompt, and the end state --
--      health, positions in contact, echo, hand, discard, round.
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
require("main")
require("lesson")
require("lessons.ch0_table")
require("lessons.drive_setup")
require("lessons.ch1_setup")
require("lessons.ch2_deploy")
require("lessons.ch3_activation")
require("lessons.ch4_charge")
require("lessons.ch5_cards")

local PRISTINE = Events.snapshot()

local function lines_ok(where, text)
    assert.is_string(text, where)
    local n = 0
    for line in (text .. "\n"):gmatch("(.-)\n") do
        n = n + 1
        assert.is_true(#line <= 70, where .. ": a line of " .. #line .. " characters: " .. line)
    end
    assert.is_true(n <= 2, where .. ": " .. n .. " lines")
    assert.is_nil(text:find("[\128-\255]"), where .. " is ASCII")
    assert.is_nil(text:find("[<>&]"), where .. " has no XML metacharacter")
end

describe("S244 Lesson round B", function()
    -- =====================================================================
    describe("the chapter data", function()
        it("4 and 5 are taught; 6 and 7 are planned (data)", function()
            for i = 0, 5 do
                assert.is_true(Lesson.CHAPTERS[i].written, "chapter " .. i)
            end
            for i = 6, 7 do
                assert.is_nil(Lesson.CHAPTERS[i], "chapter " .. i)
                assert.is_table(Lesson.PLAN[i], "chapter " .. i .. " is planned")
            end
            assert.is_nil(Lesson.PLAN[4])
            assert.is_nil(Lesson.PLAN[5])
            assert.are.equal(4, Lesson.next_written(4))
            assert.is_nil(Lesson.next_written(6))
        end)

        it("every step: a unique id, short ASCII captions, an expect, a driver, a pointer or a watch", function()
            for i = 4, 5 do
                local ch = Lesson.CHAPTERS[i]
                assert.is_true(#ch.steps <= 20, "chapter " .. i .. " has " .. #ch.steps .. " steps")
                local ids = {}
                for _, s in ipairs(ch.steps) do
                    local where = "chapter " .. i .. " step " .. tostring(s.id)
                    assert.is_string(s.id, where)
                    assert.is_nil(ids[s.id], where .. " repeats an id")
                    ids[s.id] = true
                    assert.is_string(s.title, where)
                    assert.is_true(#s.title <= 30, where .. " title")
                    lines_ok(where, s.caption)
                    assert.is_table(s.expect, where .. " has an expect")
                    assert.is_function(s.do_it, where .. " has a driver")
                    assert.is_true(s.watch ~= nil or s.point ~= nil, where .. " points at something or is watched")
                    if s.watch == nil then
                        assert.is_function(s.when, where .. ": a taught step waits for its moment (when)")
                    end
                    if type(s.point) == "table" then
                        assert.is_true(Lesson.POINT_KINDS[s.point.kind] == true, where .. " point kind")
                    elseif type(s.point) == "function" then
                        local ok, spec = pcall(s.point, {})
                        assert.is_true(ok, where .. " point resolver threw")
                        if spec ~= nil then
                            assert.is_true(Lesson.POINT_KINDS[spec.kind] == true, where)
                        end
                    end
                    for _, b in ipairs(s.watch or {}) do
                        if b.caption then
                            lines_ok(where .. " beat", b.caption)
                        end
                    end
                    for _, a in ipairs(s.allow or {}) do
                        assert.is_string(a.kind, where .. " allow kind")
                    end
                end
            end
        end)

        it("every roll step is a key:R step with its die beside the action", function()
            for i = 4, 5 do
                for _, s in ipairs(Lesson.CHAPTERS[i].steps) do
                    if s.expect and s.expect.decision == "die_roll" then
                        assert.are.equal("key:R", s.input, s.id)
                        assert.is_function(s.roll_at, s.id)
                        assert.is_number(s.die, s.id)
                    end
                end
            end
        end)

        it("every decision a chapter answers or claims is in its expects list (or a scripted answer)", function()
            for i = 4, 5 do
                local ch = Lesson.CHAPTERS[i]
                local listed = {}
                for _, t in ipairs(ch.expects) do
                    listed[t] = true
                end
                local function known(t, where)
                    local ty, seat = string.match(t, "^(.-)@(.+)$")
                    ty = ty or t
                    if seat == "player2" then
                        return
                    end
                    assert.is_true(listed[ty] == true or Lesson.INCIDENTAL[ty] ~= nil, where .. ": " .. ty)
                end
                for _, s in ipairs(ch.steps) do
                    local where = "chapter " .. i .. " step " .. s.id
                    if s.expect.decision and s.expect.seat ~= Lesson.OPP then
                        known(s.expect.decision, where)
                    end
                    for _, t in ipairs(s.claims or {}) do
                        known(t, where)
                    end
                    for _, b in ipairs(s.watch or {}) do
                        for _, t in ipairs(b.claims or {}) do
                            known(t, where)
                        end
                    end
                end
            end
        end)
    end)

    -- =====================================================================
    describe("the cards and numbers the captions name", function()
        local function stats(name)
            return Bridge._map_card_stats(CARD_DB[name])
        end
        local function has_skill(name, skill, level)
            for _, s in ipairs(CARD_DB[name].skills or {}) do
                if s.name == skill and (level == nil or s.level == level) then
                    return true
                end
            end
            return false
        end

        it("chapter 4: the Mauler's 12-inch charge grazes Sigrith for 2; the Knight hits Auric for 4", function()
            local m, s, k, a =
                stats("Cabra Mauler"), stats("Sigrith Andravos"), stats("Knight of Astaris"), stats("Auric Evenhand")
            assert.are.equal(6, m.spd)
            assert.are.equal(12, m.spd * Config.CHARGE_SPEED_MULTIPLIER, "the caption: 12 inches")
            assert.are.equal(2, Config.AP_COST_CHARGE, "the caption: a charge costs 2 points")
            assert.are.equal(2, Config.AP_COST_SHIFT, "the caption: a Shift costs 2 points")
            assert.are.equal(3, m.acc)
            assert.are.equal(15, s.def)
            assert.is_true(Lesson.CH4_MAULER_ROLL + m.acc < s.def, "5 + 3 = 8: a graze")
            assert.are.equal("3/2", m.pow, "a graze deals 2")
            assert.are.equal(2, k.acc)
            assert.are.equal(13, a.def)
            assert.is_true(Lesson.CH4_KNIGHT_ROLL + k.acc >= a.def, "15 + 2 = 17: a hit")
            assert.is_true(Lesson.CH4_KNIGHT_ROLL < 20, "not a critical")
            assert.are.equal("4/2", k.pow, "a hit deals 4")
            assert.is_true(has_skill("Auric Evenhand", "Counterattack"), "the caption: Auric may strike back")
            assert.are.equal(6, Config.ECHO_FORMULA(3), "the caption: round 3 gives 6 echo")
        end)

        it("chapter 5: Ward stops Auric's 5; Retribution hits for 5; Healing Light +5; Smite hits for 10", function()
            local s, a, mau = stats("Sigrith Andravos"), stats("Auric Evenhand"), stats("Cabra Mauler")
            -- Auric's hit beats Sigrith's Defense, with the Knight's Shield Wall 2 (Great Shield) too
            assert.is_true(Lesson.CH5_AURIC_ROLL + a.acc >= s.def + 2)
            assert.is_true(Lesson.CH5_AURIC_ROLL < 20)
            assert.are.equal("5/3", a.pow)
            local ward = Spells.DEFINITIONS["Ward of Valcaris"]
            assert.are.equal("swift", CARD_DB["Ward of Valcaris"].card_type)
            assert.are.equal(3, CARD_DB["Ward of Valcaris"].echo_cost, "the caption: 3 echo")
            assert.are.equal(5, ward.prevention_amount, "the caption: it stops 5 damage")
            assert.are.equal("damage_about_to_be_dealt", ward.timing.window)
            assert.is_true(ward.prevention_amount >= 5, "all of the 5: Divine Retribution")
            assert.is_true(has_skill("Andravon", "Divine Retribution"))
            assert.is_true(Lesson.CH5_RETRIBUTION_ROLL + s.acc >= a.def, "12 + 5 = 17: a hit")
            local hl = Spells.DEFINITIONS["Healing Light"]
            assert.are.equal("channel", CARD_DB["Healing Light"].card_type)
            assert.are.equal(2, CARD_DB["Healing Light"].echo_cost, "the caption: 2 echo")
            assert.are.equal(5, hl.amount, "the caption: recovers 5")
            assert.is_true(has_skill("Sigrith Andravos", "Smite"))
            assert.are.equal(2, APSkills.DEFINITIONS["Smite"].ap_cost, "the caption: 2 points")
            assert.is_truthy(SKILL_DB["Smite"].levels[1]:find("+2 ACC", 1, true))
            assert.is_truthy(SKILL_DB["Smite"].levels[1]:find("5 extra damage", 1, true))
            assert.are.equal(11, mau.def)
            assert.is_true(Lesson.CH5_SMITE_ROLL + s.acc + 2 >= mau.def)
            assert.is_true(Lesson.CH5_SMITE_ROLL < 20)
        end)

        it("Red's hand holds the chapter-5 cards by round 3 (Lesson.DECK_TOPS)", function()
            local tops = Lesson.DECK_TOPS.player1
            local function index(name)
                for i, n in ipairs(tops) do
                    if n == name then
                        return i
                    end
                end
                return nil
            end
            -- 7 in the opening hand, 2 drawn in round 2, 2 in round 3
            assert.is_true(index("Ward of Valcaris") <= 7)
            assert.is_true(index("Healing Light") <= 7)
            for _, n in ipairs(Lesson.DECK_TOPS.player2) do
                assert.are_not.equal("swift", CARD_DB[n].card_type, "Blue holds no reaction: " .. n)
            end
        end)
    end)

    -- =====================================================================
    describe("played through the engine (headless)", function()
        local queue, now, said, objects

        local function piece(guid, name, pos)
            local o = { guid = guid, type = "Figurine", tag = "Figurine", resting = true, interactable = true }
            o.pos = { x = pos[1], y = pos[2] or 1, z = pos[3] }
            o.getGUID = function()
                return guid
            end
            o.getName = function()
                return name
            end
            o.getPosition = function()
                return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
            end
            o.setPosition = function(p)
                o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
            end
            o.setPositionSmooth = o.setPosition
            o.call = function() end
            o.isSmoothMoving = function()
                return false
            end
            o.isDestroyed = function()
                return false
            end
            o.getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end
            o.getBounds = function()
                return {
                    size = { x = 1.18, y = 1, z = 1.18 },
                    center = o.getPosition(),
                    offset = { x = 0, y = 0, z = 0 },
                }
            end
            return setmetatable(o, {
                __index = function(_, k)
                    if type(k) == "string" and k:match("^[a-z]+[A-Z]") then
                        return function() end
                    end
                    return nil
                end,
            })
        end

        local function unit(id, owner, name, x, z, hp)
            local card = CARD_DB[name]
            local st = Bridge._map_card_stats(card)
            local skills = {}
            for _, sk in ipairs(card.skills or {}) do
                skills[#skills + 1] = { name = sk.name, level = sk.level }
            end
            State.add_test_unit({
                unit_id = id,
                owner = owner,
                card_name = name,
                position = { x, 1, z },
                max_health = st.hp,
                health = hp or st.hp,
                stats = st,
                skills = skills,
                base_radius = 0.591,
            })
            EffectRegistry.register_unit_skills(id)
            objects["guid_" .. id] = piece("guid_" .. id, name, { x, 1, z })
        end

        ---The fake clock: run every Wait due by `now`.
        local function run_due()
            local guard = 0
            while guard < 500 do
                guard = guard + 1
                local best = nil
                for i, w in ipairs(queue) do
                    if w.t <= now and (best == nil or w.t < queue[best].t) then
                        best = i
                    end
                end
                if not best then
                    return
                end
                local w = table.remove(queue, best)
                w.fn()
            end
        end

        before_each(function()
            _tts_mock.snapshot()
            State.init()
            Events.restore(PRISTINE)
            EffectRegistry.reset()
            Engagement.reset()
            Combat.reset()
            Actions.reset()
            Spells.reset()
            SpellsSwift.reset()
            Terrain.reset()
            Placement.reset()
            State.placement.stage = "done"
            Bridge.register_event_handlers()
            queue, now, said, objects = {}, 0, {}, {}
            _G.Wait = {
                time = function(fn, secs)
                    table.insert(queue, { t = now + (secs or 0), fn = fn })
                    return #queue
                end,
                frames = function(fn)
                    table.insert(queue, { t = now, fn = fn })
                end,
                condition = function(fn, cond)
                    local function poll()
                        if cond() then
                            fn()
                        else
                            table.insert(queue, { t = now + 0.1, fn = poll })
                        end
                    end
                    poll()
                end,
                stop = function() end,
            }
            _G.printToAll = function(m)
                said[#said + 1] = tostring(m)
            end
            _G.broadcastToAll = _G.printToAll
            _G.getObjectFromGUID = function(g)
                return objects[g]
            end
            _G.Pointer = nil
            State._on_pending_decision = function(d)
                if os.getenv("LESSON_DEBUG") then
                    local c = d and d.context or {}
                    print(
                        string.format(
                            "%7.2f RAISED %s@%s r%s %s",
                            now,
                            tostring(d and d.type),
                            tostring(d and d.player_key),
                            tostring(State.round),
                            tostring(c.window_type or c.reason or "")
                        )
                    )
                end
                pcall(UI_Decision.show, d)
                if Lesson.on then
                    pcall(Lesson.notify, "decision_set", d)
                end
            end
            Lesson._teardown()
            Lesson._reset_run()
        end)

        after_each(function()
            _G.Bot = nil
            Lesson._teardown()
            State._on_pending_decision = nil
            _tts_mock.restore()
        end)

        ---The board chapter 3 ends on.
        local function board()
            State.hot_seat = true
            State.bot_players = { player2 = true }
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            State.initiative = "player2"
            State.round = 2
            State.current_phase = "action"
            -- The board chapter 3 ends on (lua/lessons/ch3_activation.lua's
            -- spots from the round-1 walks of drive_setup.lua).
            unit("sig", "player1", "Sigrith Andravos", -5.035, -1.23, 15)
            unit("aur", "player2", "Auric Evenhand", -3.26, -1.23, 15)
            unit("kni", "player1", "Knight of Astaris", -7.48, -9.11)
            unit("mau", "player2", "Cabra Mauler", 7.48, 9.11)
            EffectRegistry.equip_attachment("kni", "Great Shield")
            Legacies.register("player1", "Andravon's Protection")
            Legacies.register("player1", "Divine Retribution")
            State.players.player1.seeker_card = "Sigrith Andravos"
            State.players.player2.seeker_card = "Auric Evenhand"
            State.units.sig.exhausted = true
            State.units.aur.exhausted = true
            -- Red's hand after chapter 3 (DECK_TOPS: the opening 7 less the
            -- Knight, the Great Shield and the bid card, plus round 2's draws).
            State.players.player1.hand = {
                "Healing Light",
                "Ward of Valcaris",
                "Citadel Crossbowman",
                "Rites of Might",
                "Healing Light",
                "Shield of Andravos",
            }
            State.players.player1.deck = { "Valcarist Priest", "Answer the Call", "Knight of Astaris" }
            State.players.player2.deck = { "Barter", "Call to Arms", "Barter" }
            for _ = 1, 8 do -- 30-card decks: no deck-out draw at the end of round 3
                table.insert(State.players.player1.deck, "Rites of Might")
                table.insert(State.players.player2.deck, "Barter")
            end
            State.players.player2.hand = { "Horned Helmet", "Rebounding Throw", "Call to Arms", "Primal Totem" }
            State.players.player1.echo = 13
            State.players.player2.echo = 10
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        end

        it("the Mauler's round-2 staging spot is found on that board (no fallback walk)", function()
            board()
            local spot = Lesson.H.ch4_mauler_spot()
            assert.is_table(spot)
            assert.is_true(Lesson.H.could_charge_from("mau", "sig", spot))
            assert.is_true(Lesson.H.dist(Lesson.H.xz("mau"), spot) <= 2 * Lesson.CH4_MAULER_WALK)
            -- out of every unit's reach there: no attack offered in round 2
            assert.is_false(Lesson.H.in_reach("mau", "sig") == true)
        end)

        it("chapter 4 fast-forwarded, chapter 5 Skipped step by step: the scripted end state", function()
            board()
            Lesson.on = true
            Lesson._run = (Lesson._run or 0) + 1
            Lesson.mode = "ff"
            Lesson.target = 5
            Lesson.unplanned_log = {}
            -- Red's Healing Light as a physical card in the hand (H.card_obj
            -- finds it through Bot.find_card_object): the spell step drops it
            -- through onObjectDrop, the handler a real drag reaches.
            local spell = piece("card_hl", "Healing Light", { -5, 1.5, -20 })
            spell.type, spell.tag = "Card", "Card"
            objects.card_hl = spell
            _G.Bot = {
                find_card_object = function(pk, name)
                    if pk == "player1" and name == "Healing Light" then
                        return spell
                    end
                    return nil
                end,
            }
            Lesson._swift_prompts_off() -- as Lesson.start does
            Phases.start_action_phase()
            Lesson._begin_chapter(4)

            local trail = {}
            local hp = {}
            local last = nil
            for _ = 1, 4000 do
                now = now + 0.25
                Lesson._tick(0.25)
                run_due()
                local cur = Lesson._cur
                if cur and cur.step.id ~= last then
                    last = cur.step.id
                    trail[#trail + 1] = tostring(Lesson.chapter) .. ":" .. last
                    local u = State.units
                    hp[trail[#trail]] = {
                        sig = u.sig.health,
                        aur = u.aur.health,
                        kni = u.kni.health,
                        mau = u.mau.health,
                    }
                end
                if Lesson.mode == "teach" and cur and not cur.held and cur ~= trail.skipped then
                    trail.skipped = cur
                    Lesson.skip()
                end
                if Lesson.mode == "end" or Lesson.mode == "failed" then
                    break
                end
            end
            local where = table.concat(trail, " ") .. " | said: " .. table.concat(said, " / ")
            if os.getenv("LESSON_DEBUG") then
                print(where)
            end
            assert.are.equal("end", Lesson.mode, where)
            assert.are.same({}, Lesson.unplanned_log, where)
            -- chapter 4: graze 2 on Sigrith (15 -> 13), the Knight's hit 4 on Auric (15 -> 11)
            -- chapter 5: Ward stops Auric's 5, Retribution 5 (11 -> 6), Healing Light +5 (13 -> 18),
            -- Smite 10 on the Mauler (12 -> 2)
            assert.are.equal(18, State.units.sig.health, where)
            assert.are.equal(6, State.units.aur.health, where)
            assert.are.equal(12, State.units.kni.health, where)
            assert.are.equal(2, State.units.mau.health, where)
            assert.is_true(Lesson.H.in_reach("kni", "aur"), "the Knight charged into contact")
            assert.is_true(Lesson.H.in_reach("mau", "sig"), "the Mauler charged into contact")
            -- echo: Red 13 + 6 - Ward 3 - Healing Light 2 = 14; Blue 10 + 6 = 16 (round 4's
            -- refresh, when the round has already turned, adds 8 each)
            local extra = (State.round or 3) >= 4 and Config.ECHO_FORMULA(4) or 0
            assert.are.equal(14 + extra, State.players.player1.echo, where)
            assert.are.equal(16 + extra, State.players.player2.echo, where)
            local function count(list, name)
                local n = 0
                for _, c in ipairs(list or {}) do
                    if c == name then
                        n = n + 1
                    end
                end
                return n
            end
            assert.are.equal(1, count(State.players.player1.hand, "Healing Light"), "one Healing Light cast")
            assert.are.equal(0, count(State.players.player1.hand, "Ward of Valcaris"), "Ward played")
            assert.are.equal(1, count(State.players.player1.hand, "Shield of Andravos"), "Shield kept")
            assert.are.equal(1, count(State.players.player1.discard, "Ward of Valcaris"))
            assert.are.equal(1, count(State.players.player1.discard, "Healing Light"))
            assert.is_true((State.round or 0) >= 3)
            -- between the chapters: the Mauler's graze (2) and the Knight's hit (4)
            assert.are.same({ sig = 13, aur = 11, kni = 12, mau = 12 }, hp["5:opp_attacks"], where)
            -- Ward stopped all 5; Divine Retribution hit Auric for 5
            assert.are.same({ sig = 13, aur = 6, kni = 12, mau = 12 }, hp["5:activate_sig"], where)
            -- Healing Light was DROPPED (onObjectDrop moved the card off the hand)
            assert.are_not.equal(-20, spell.pos.z, "the card was dragged onto the table")
            assert.is_nil(where:find("cast by name", 1, true), "Healing Light was dropped, not cast by name")
            assert.is_nil(where:find("draw:", 1, true), where)
        end)
    end)
end)
