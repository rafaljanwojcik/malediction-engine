-- Learned policy: the record's format 3 (scripts/bot_match/recorder.lua R.FORMAT = 3) -- the activation trail
-- an intent labeler needs (scripts/policy/study12.py): one answer row per delivered answer with its activation
-- id, every card / skill / verb on offer at an action menu with the one played and its targets, every attack
-- roll (misses too), the board's terrain once and a line-of-effect count per candidate spot, and every unit
-- entering the battlefield with where and how, and the deploy decisions' options. Public information only:
-- a row lists the deciding seat's own hand, never the other seat's.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local Rec = Game.Recorder

local SPELL_TYPES = { channel = true, swift = true }
-- Combat.resolve_attack's results: the game has no miss (a roll under DEF is a graze, a natural 1 a critical graze)
local RESULTS = { hit = true, graze = true, crit_hit = true, crit_graze = true }
local WHERE = {
    zone = true,
    ambush = true,
    reinforcement = true,
    other = true,
    spell_deploy = true,
    necromancy = true,
    call_spellbound = true,
}

---One recorded game with spies: every delivered answer, the engine's events, and at each answer row's
---emission the answering seat's hand (an answer row is written before its answer is delivered).
local function spied_game(o)
    local rows, acts, events, hands = {}, 0, {}, {}
    local real_act = Bot._act
    Bot._act = function(...)
        acts = acts + 1
        return real_act(...)
    end
    local fires = {}
    for _, f in ipairs({ "fire", "fire_ordered", "fire_async" }) do
        fires[f] = Events[f]
        Events[f] = function(name, ...)
            events[name] = (events[name] or 0) + 1
            return fires[f](name, ...)
        end
    end
    local opts = {
        seed = o.seed,
        p1 = o.p1,
        p2 = o.p2,
        max_rounds = o.max_rounds or 4,
        deadline_s = 1e9,
        record = {
            sink = function(row)
                rows[#rows + 1] = row
                if row.seat and (row.kind == "answer" or row.kind == "decision") then
                    local h = {}
                    for _, c in ipairs((State.players[row.seat] or {}).hand or {}) do
                        h[c] = true
                    end
                    hands[row] = h
                end
            end,
            run = "spec",
            game = 1,
        },
    }
    local r = Game.play_one(opts)
    -- the board as the game left it, read before the state is reset
    local post = { terrain = {}, seekers = {}, loe = {} }
    for i, e in ipairs(State.terrain_pieces or {}) do
        post.terrain[i] = { card = e.card_name, regions = #(e.regions or {}) }
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        post.seekers[pk] = State.players[pk] and State.players[pk].seeker_card
    end
    -- the line-of-effect count recomputed from each decision row's own position (the board as it stood at
    -- the menu; units never block line of effect): { want, got } per candidate of the first 12 decisions
    -- whose unit is still on the board
    for _, d in ipairs(rows) do
        local u = d.kind == "decision" and State.units[d.unit] or nil
        if u and #post.loe < 200 then
            local rr = Movement.base_radius_of(u)
            local enemies = {}
            for _, pu in ipairs(d.position.units) do
                if pu.owner ~= d.seat and pu.placed and (pu.hp == nil or pu.hp > 0) and pu.x then
                    enemies[#enemies + 1] = { pu.x, 1, pu.z }
                end
            end
            for _, c in ipairs(d.candidates) do
                if not c.feature_fault then
                    local want = 0
                    for _, ep in ipairs(enemies) do
                        local los = Movement.has_loe_to_base(ep, { c.x, 1, c.z }, rr)
                        if los and los.clear then
                            want = want + 1
                        end
                    end
                    post.loe[#post.loe + 1] = { want = want, got = c.f.loe_enemies, at = d.n .. "/" .. c.i }
                end
            end
        end
    end
    Bot._act = real_act
    for f, fn in pairs(fires) do
        Events[f] = fn
    end
    return r, rows, acts, events, hands, post
end

local function of_kind(rows, k)
    local t = {}
    for _, r in ipairs(rows) do
        if r.kind == k then
            t[#t + 1] = r
        end
    end
    return t
end

local function probe_sum(r, field)
    return (r.probe.player1[field] or 0) + (r.probe.player2[field] or 0)
end

describe("learned policy: the record's format 3 (the activation trail)", function()
    local res, rows, acts, events, hands, post
    local res2, rows2, events2
    setup(function()
        _tts_mock.snapshot()
        res, rows, acts, events, hands, post = spied_game({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "normal" },
        })
        _tts_mock.restore()
        _tts_mock.snapshot()
        -- a second game with spells on both sides (Liena / Polinore decks)
        local _
        res2, rows2, _, events2 = spied_game({
            seed = 3,
            p1 = { seeker = "liena", level = "hard" },
            p2 = { seeker = "polinore", level = "hard" },
            max_rounds = 5,
        })
        _tts_mock.restore()
    end)

    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
    end)

    it("says format 3 and has no fault", function()
        assert.are.equal(3, Rec.FORMAT)
        assert.are.equal(3, rows[1].format)
        assert.is_true(rows[1].trail)
        assert.are.equal(0, res.record.faults, tostring(res.record.last_fault))
        assert.are.equal(0, res2.record.faults, tostring(res2.record.last_fault))
    end)

    it("writes one answer row per delivered answer, numbered in order, inside its activation", function()
        local ans = of_kind(rows, "answer")
        assert.are.equal(acts, #ans)
        assert.are.equal(acts, res.record.answers)
        local last_seq = 0
        for i, a in ipairs(ans) do
            assert.are.equal(i, a.i)
            assert.is_true(a.seq > last_seq)
            last_seq = a.seq
            assert.is_string(a.seat)
            assert.is_string(a.type)
        end
        -- every activation's answers carry its id: the id of the last uact row before them, while that
        -- activation is open (the answers between activations carry none)
        local open, by_act, n_acts = nil, {}, 0
        for _, r in ipairs(rows) do
            if r.kind == "uact" then
                n_acts = n_acts + 1
                assert.are.equal(n_acts, r.act)
                open = r.act
                by_act[r.act] = r.unit
            elseif r.kind == "answer" and r.act ~= nil then
                assert.are.equal(open, r.act, "answer " .. r.i .. " in the open activation")
                assert.are.equal(by_act[r.act], r.unit)
            end
            if r.kind == "answer" and (r.a_kind == "charge" or r.a_kind == "attack") then
                assert.is_string(r.target, r.a_kind .. " answer " .. r.i .. " names its target")
            end
        end
        assert.are.equal(n_acts, res.record.activations)
        local menus, in_act = 0, 0
        for _, a in ipairs(ans) do
            if a.type == "action_choose_action" then
                menus = menus + 1
                if a.act ~= nil then
                    in_act = in_act + 1
                end
                assert.is_string(a.a_kind)
            end
        end
        assert.is_true(menus >= 20, "action menus: " .. menus)
        assert.are.equal(menus, in_act)
        -- the decision rows carry their activation's id too
        for _, d in ipairs(of_kind(rows, "decision")) do
            assert.are.equal(by_act[d.act], d.unit)
        end
    end)

    it("an action menu's answer lists every spell in the seat's own hand, every unit skill, the one played", function()
        local checked, played_spells, played_skills = 0, 0, 0
        for _, rs in ipairs({ rows, rows2 }) do
            for _, a in ipairs(of_kind(rs, "answer")) do
                if a.type == "action_choose_action" then
                    assert.is_table(a.plays, "plays at answer " .. a.i)
                    local spells, n_played = {}, 0
                    for _, e in ipairs(a.plays) do
                        if e.kind == "spell" then
                            spells[e.card] = e
                            assert.is_number(e.cost, e.card)
                            assert.is_boolean(e.legal)
                            if not e.legal then
                                assert.is_string(e.why, e.card)
                            end
                        elseif e.kind == "skill" then
                            assert.is_string(e.skill)
                            assert.is_boolean(e.legal)
                        end
                        if e.played then
                            n_played = n_played + 1
                        end
                    end
                    if hands[a] then
                        -- every spell card in the hand is an entry, and every entry is in the hand
                        for card in pairs(hands[a]) do
                            local cd = CARD_DB[card]
                            if cd and SPELL_TYPES[cd.card_type] then
                                assert.is_table(spells[card], "spell " .. card .. " at answer " .. a.i)
                            end
                        end
                        for card in pairs(spells) do
                            assert.is_true(hands[a][card] == true, card .. " is in the seat's own hand")
                        end
                    end
                    if a.a_kind == "spell" or a.a_kind == "skill" then
                        assert.are.equal(1, n_played, "the played entry at answer " .. a.i)
                        for _, e in ipairs(a.plays) do
                            if e.played then
                                if a.a_kind == "spell" then
                                    assert.are.equal(a.card, e.card)
                                    played_spells = played_spells + 1
                                else
                                    assert.are.equal(a.skill, e.skill)
                                    played_skills = played_skills + 1
                                end
                            end
                        end
                    elseif a.a_kind == "relic" or a.a_kind == "legacy" then
                        assert.are.equal(1, n_played, "the played verb at answer " .. a.i)
                    elseif a.a_kind ~= "other" then
                        assert.are.equal(0, n_played, "a " .. a.a_kind .. " plays nothing")
                    end
                    checked = checked + 1
                end
            end
        end
        assert.is_true(checked >= 40, "menus checked: " .. checked)
        assert.is_true(played_spells >= 1, "precondition: a menu cast a spell")
        assert.is_true(played_skills >= 1, "precondition: a menu used a skill")
    end)

    it("each spell played is a spell row with its targets, linked to the menu answer that cast it", function()
        local function check(rs, ev, r)
            local spells = of_kind(rs, "spell")
            assert.are.equal(ev.on_spell_played or 0, #spells)
            assert.are.equal(probe_sum(r, "spells"), #spells)
            local by_i = {}
            for _, a in ipairs(of_kind(rs, "answer")) do
                by_i[a.i] = a
            end
            local linked = 0
            for _, s in ipairs(spells) do
                assert.is_string(s.card)
                assert.is_table(s.targets)
                if s.answer then
                    local a = by_i[s.answer]
                    assert.are.equal("spell", a.a_kind)
                    assert.are.equal(s.card, a.card)
                    assert.are.equal(s.act, a.act)
                    -- the engine played it: its entry at that menu read legal
                    local entry = nil
                    for _, e in ipairs(a.plays) do
                        if e.played then
                            entry = e
                        end
                    end
                    assert.is_true(entry.legal, s.card .. " was played, so it was legal")
                    assert.is_nil(entry.why)
                    linked = linked + 1
                end
            end
            -- every menu answer that cast a spell the engine played is linked once
            local casts = 0
            for _, a in ipairs(of_kind(rs, "answer")) do
                if a.a_kind == "spell" then
                    casts = casts + 1
                end
            end
            return #spells, linked, casts
        end
        check(rows, events, res)
        local n, linked, casts = check(rows2, events2, res2)
        assert.is_true(n >= 2, "precondition: spells played: " .. n)
        assert.is_true(linked >= 1 and linked <= casts, "linked " .. linked .. " of " .. casts)
        -- the decision row holding a cast names the targets of its played entry
        local with_targets = 0
        for _, d in ipairs(of_kind(rows2, "decision")) do
            for _, e in ipairs(d.plays or {}) do
                if e.played and e.kind == "spell" and e.targets then
                    with_targets = with_targets + 1
                end
            end
        end
        assert.is_true(with_targets >= 1, "a decision row's cast with its targets")
    end)

    it("every attack roll is an attack row: attacker, target, hit / graze / miss and the damage", function()
        local types = {}
        for _, pair in ipairs({ { rows, events, res }, { rows2, events2, res2 } }) do
            local at = of_kind(pair[1], "attack")
            assert.are.equal(pair[2].on_attack_result or 0, #at)
            assert.are.equal(probe_sum(pair[3], "attacks"), #at)
            for _, a in ipairs(at) do
                assert.is_string(a.attacker)
                assert.is_string(a.target)
                assert.is_true(RESULTS[a.result] == true, tostring(a.result))
                assert.is_number(a.damage)
                assert.is_number(a.die)
                assert.is_string(a.seat)
                types[a.result] = true
            end
        end
        assert.is_true(types.hit == true, "a hit")
        assert.is_true(types.graze == true, "a graze (the roll under DEF)")
    end)

    it("the terrain once per game, and a line-of-effect count per candidate spot", function()
        local t = of_kind(rows, "terrain")
        assert.are.equal(1, #t)
        local pieces = t[1].pieces
        assert.are.equal(#post.terrain, #pieces)
        assert.is_true(#pieces >= 1)
        for i, p in ipairs(pieces) do
            assert.are.equal(i, p.i)
            assert.is_string(p.card)
            assert.is_number(p.x)
            assert.is_number(p.z)
            assert.is_table(p.skills)
            assert.is_table(p.regions)
            assert.are.equal(post.terrain[i].card, p.card)
            assert.are.equal(post.terrain[i].regions, #p.regions)
        end
        -- before the first unit enters the battlefield
        local first_deploy = of_kind(rows, "deploy")[1]
        assert.is_true(t[1].seq < first_deploy.seq)
        assert.is_true(#post.loe >= 30, "candidates checked: " .. #post.loe)
        local spread, k = {}, 0
        for _, q in ipairs(post.loe) do
            assert.are.equal(q.want, q.got, "decision / candidate " .. q.at)
            if not spread[q.got] then
                spread[q.got] = true
                k = k + 1
            end
        end
        assert.is_true(k >= 2, "the count varies")
    end)

    it("every unit entering the battlefield is a deploy row: where, the spot, the staging answer", function()
        local function check(rs, ev)
            local dep = of_kind(rs, "deploy")
            assert.are.equal(ev.on_unit_deployed or 0, #dep)
            local by_i = {}
            for _, a in ipairs(of_kind(rs, "answer")) do
                by_i[a.i] = a
            end
            local kinds = {}
            for _, d in ipairs(dep) do
                assert.is_true(WHERE[d.where] == true, tostring(d.where))
                assert.is_number(d.x)
                assert.is_number(d.z)
                assert.is_string(d.card)
                kinds[d.where] = (kinds[d.where] or 0) + 1
                if d.round == 1 and d.source == "deploy_phase" then
                    assert.is_true(d.where == "zone" or d.where == "ambush", d.card .. " " .. d.where)
                end
                if d.where == "reinforcement" then
                    assert.is_string(d.anchor)
                    assert.is_true(d.anchor_rim <= 1.05, "anchor rim " .. tostring(d.anchor_rim))
                end
                if d.source == "deploy_phase" then
                    local a = by_i[d.staged]
                    assert.is_table(a, "the staging answer of " .. d.card)
                    assert.are.equal("deploy_select", a.type)
                    assert.are.equal(d.card, a.card)
                    assert.are.equal(d.owner, a.seat)
                end
            end
            return kinds
        end
        local k1 = check(rows, events)
        local k2 = check(rows2, events2)
        assert.is_true((k1.zone or 0) + (k2.zone or 0) >= 4)
        assert.is_true((k1.reinforcement or 0) + (k2.reinforcement or 0) >= 1, "precondition: a reinforcement")
    end)

    it("each deploy decision lists the seat's options: what it can stage, what it cannot afford, the pass", function()
        local n, passes = 0, 0
        for _, a in ipairs(of_kind(rows, "answer")) do
            if a.type == "deploy_select" then
                local d = a.deploy
                assert.is_table(d)
                assert.is_number(d.echo)
                local has_pass, chosen = false, a.card == nil
                for _, op in ipairs(d.options) do
                    if op.pass then
                        has_pass = true
                    else
                        assert.is_number(op.cost, op.card)
                        assert.are.equal(op.affordable, op.cost <= d.echo, op.card)
                        local own = hands[a] and hands[a][op.card]
                        local seeker = post.seekers[a.seat] == op.card
                        assert.is_true(own or seeker, op.card .. " is the seat's own")
                    end
                    if op.card == a.card then
                        chosen = true
                        assert.is_true(op.affordable)
                    end
                end
                assert.is_true(has_pass)
                assert.is_true(chosen, "the staged card is an option")
                if a.card == nil then
                    passes = passes + 1
                end
                n = n + 1
            end
        end
        assert.is_true(n >= 4)
        assert.is_true(passes >= 1, "a pass (done staging)")
    end)

    it("names a card the other seat cannot see only on a private answer row", function()
        local private = 0
        for _, rs in ipairs({ rows, rows2 }) do
            for _, a in ipairs(of_kind(rs, "answer")) do
                local names = a.card ~= nil or (type(a.value) == "string" and CARD_DB[a.value] ~= nil)
                if names and not Rec.PUBLIC_CARD_TYPES[a.type] then
                    assert.is_true(a.private, a.type .. " " .. tostring(a.card or a.value))
                    private = private + 1
                end
                if a.private then
                    assert.is_true(names)
                end
            end
        end
        assert.is_true(private >= 1, "precondition: a bid or mulligan answer names a card")
    end)

    it("a seat without the kept record (a policy / look-ahead seat's menus) writes no trail", function()
        local got = {}
        _tts_mock.snapshot()
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "normal" },
            max_rounds = 1,
            deadline_s = 1e9,
            record = {
                sink = function(row)
                    got[row.kind] = (got[row.kind] or 0) + 1
                end,
                full_trail = false,
            },
        })
        _tts_mock.restore()
        for _, k in ipairs({ "answer", "attack", "spell", "skill", "deploy", "equip", "terrain" }) do
            assert.is_nil(got[k], k)
        end
        assert.is_true((got.decision or 0) >= 1)
    end)
end)
