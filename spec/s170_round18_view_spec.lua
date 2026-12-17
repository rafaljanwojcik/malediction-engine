-- S170 (agent bridge round 18, the Lua side of reviews 15a-15d, scripts/cache/bridge_games/): docs/dev/agent_bridge.md
-- "Round 18 -- the Lua side".
--
--   R1 (ruling 40)  the generic cast hold: every door a spell cast can begin through (CAST_STARTS below, the list the
--                   doc section gives), each resolved and cancelled, through the console's helpers.lua; the journal's
--                   twin (the mod side); the walk markers; a source scan that fails when the engine grows a new door

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"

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

-- ---------------------------------------------------------------------------------------------------------------
-- Every door through which the engine begins a spell walk (a call of Phases._walk_target_slots,
-- Phases._prompt_spell_target, Phases._prompt_recall_spell_target or Spells.play_spell, or a fire of
-- on_spell_played), and the prompts of the CASTING seat that come before its first spell prompt there. The
-- decision types and their contexts are the engine's own (read at the cited lines); `card` is the spell walked.
-- `reveal`: what the card text makes public before the choice to play (shown at once, never the choice);
-- `cancel_public`: the engine's public outcome line on a cancel; `cast = false`: a walk that is no cast.
-- ---------------------------------------------------------------------------------------------------------------
local CAST_STARTS = {
    {
        id = "menu",
        where = "phases.lua Phases._action_spell (the action menu, a dragged card)",
        card = "Twin Flames",
        lead = { { type = "action_choose_action", value = { action = "spell", card_name = "Twin Flames" } } },
    },
    {
        id = "runefold",
        where = "phases.lua Phases._action_legacy -> Phases._prompt_runefold_pick (Runefold Acquisition)",
        card = "Liastrum Discharge",
        lead = {
            {
                type = "action_choose_action",
                value = { action = "legacy", legacy_name = "Runefold Acquisition" },
                label = "runefold Liastrum Discharge",
            },
            { type = "runefold_pick", value = { card_name = "Liastrum Discharge" } },
        },
    },
    {
        id = "chaotic_impulse",
        where = "legacies.lua Chaotic Impulse (the revealed top card, played through a deck take)",
        card = "Ravenous Swarm",
        lead = { { type = "chaotic_impulse", context = { card = "Ravenous Swarm" }, value = "play" } },
        reveal = "reveals Ravenous Swarm",
        cancel_public = "[Chaotic Impulse] Ravenous Swarm was not played -- it stays on top of the deck.",
    },
    {
        id = "swift_reaction",
        where = "spells_swift.lua the reaction window (the responder's swift)",
        card = "Ward of Valcaris",
        caster_is_responder = true,
        lead = { { type = "swift_reaction", value = { card_name = "Ward of Valcaris" } } },
    },
    {
        id = "proactive",
        where = "spells_swift.lua the proactive / quiet-point window (Quicken casts come through it too)",
        card = "Ravenous Swarm",
        lead = { { type = "proactive_swift_window", value = { card_name = "Ravenous Swarm" } } },
    },
    {
        id = "echo_of_sarstan",
        where = "spells_swift.lua Echo of Sarstan (the searched spell, cast at once)",
        card = "Twin Flames",
        lead = { { type = "echo_of_sarstan", value = { card_name = "Twin Flames" } } },
        reveal = "reveals Twin Flames",
        cancel_public = "[Echo of Sarstan] Twin Flames was not cast -- it stays in hand.",
    },
    {
        id = "liastrum_transmuter",
        where = "legacies.lua Liastrum Transmuter (the extra channel)",
        card = "Twin Flames",
        lead = { { type = "liastrum_transmuter", value = { card_name = "Twin Flames" } } },
    },
    {
        id = "recall",
        where = "phases.lua Phases._prompt_recall_spell_target (a skill playing a spell from a discard)",
        card = "Twin Flames",
        lead = {
            { type = "action_choose_action", value = { action = "skill", skill_name = "Spell Recall" } },
            { type = "action_select_skill_discard_spell", value = { card_name = "Twin Flames" } },
        },
    },
    {
        id = "nested",
        where = "spells.lua Spell Plunder / Rippling Potential (a cast inside a played cast)",
        card = "Twin Flames",
        lead = {
            { type = "action_choose_action", value = { action = "spell", card_name = "Spell Plunder" } },
            {
                type = "action_select_spell_slot_card_name",
                context = { card_name = "Spell Plunder" },
                value = { card_name = "Twin Flames" },
            },
        },
        -- the outer cast is played at its last slot, before the inner walk begins: its lines are public then
        lead_played = "Spell Plunder",
    },
    {
        id = "reclaim_spell",
        where = "spells.lua Spells.cast_from_discard (Reclaim Spell: a spell from the enemy's discard, S215)",
        card = "Twin Flames",
        lead = {
            {
                type = "ability_choice",
                context = {
                    source = "Reclaim Spell",
                    options = { { key = "Twin Flames", label = "Twin Flames" }, { key = "decline", decline = true } },
                },
                value = "Twin Flames",
            },
        },
    },
    {
        id = "mystic_reverberation",
        where = "mystic_reverberation.lua the rewalk (a replay: no on_spell_played; Arcane Mirroring's mirror too)",
        card = "Twin Flames",
        lead = { { type = "mystic_reverberation", value = { card_name = "u1" } } },
        replay = true,
        resolved_public = "[Mystic Reverberation] Twin Flames repeated on M1.",
    },
}

-- the engine's walk doors, counted per file (comment lines and definitions left out): a new door fails this list
local DOORS = {
    ["lua/phases.lua"] = { walk = 4, prompt = 5, recall = 2, play = 1, fire = 0 },
    -- S215 B4: play counts `pcall(Spells.play_spell, ...)` too (legacies: Runefold; spells: cast_from_discard)
    ["lua/effects/legacies.lua"] = { walk = 2, prompt = 2, recall = 0, play = 3, fire = 0 },
    -- S261: prompt 5 -- Call to Arms' "equip <item> to which ally?" (spells.lua _resolvers.call_to_arms) is asked
    -- INSIDE the played cast, after on_spell_played, as Spells._damage_in_caster_order's pick (the caster orders
    -- the damage) is: no cast starts there, so no CAST_STARTS entry (s261 P5b: the journal shows it at once)
    ["lua/effects/spells.lua"] = { walk = 3, prompt = 5, recall = 0, play = 3, fire = 1 },
    ["lua/effects/spells_swift.lua"] = { walk = 3, prompt = 3, recall = 0, play = 2, fire = 2 },
    ["lua/effects/skills.lua"] = { walk = 0, prompt = 0, recall = 0, play = 0, fire = 1 },
    ["lua/effects/mystic_reverberation.lua"] = { walk = 1, prompt = 0, recall = 0, play = 0, fire = 0 },
}
local PATTERNS = {
    walk = "Phases%._walk_target_slots%(",
    prompt = "Phases%._prompt_spell_target%(",
    recall = "Phases%._prompt_recall_spell_target%(",
    -- S215 fix round (review B4): a door may hand play_spell to a pcall (Runefold's, Reclaim's), not only call it
    play = { "Spells%.play_spell%(", "pcall%(%s*Spells%.play_spell%s*," },
    fire = 'Events%.fire%("on_spell_played"',
}

local function line_hits(line, pat)
    if type(pat) == "table" then
        for _, p in ipairs(pat) do
            if line:find(p) then
                return true
            end
        end
        return false
    end
    return line:find(pat) ~= nil
end

describe("S170 agent bridge round 18 (Lua)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = { act = Bot._act, resolve = Bot._resolve }
    end)
    after_each(function()
        Bot._act = saved.act
        Bot._resolve = saved.resolve
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "AgentView", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
    end

    -- the console as the helpers see it (scripts/play_console/helpers.lua), both seats piloted; `script` is the
    -- engine: each answer prints its lines and raises the next prompt
    local function console()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        rawset(_G, "AgentView", AV)
        local C0 = {
            out = function() end,
            auto = {},
            log = {},
            log_seen = 0,
            log_seat = {},
            log_private = {},
            me = "player1",
            piloted_seats = { player1 = true, player2 = true },
            ser = function(v)
                return type(v) == "table" and "{..}" or tostring(v)
            end,
        }
        rawset(_G, "C", C0)
        local eng = { script = {} }
        Bot._act = function(item, ans)
            local f = table.remove(eng.script, 1)
            if f then
                f(item, ans)
            end
        end
        Bot._resolve = function() end
        assert(loadfile("scripts/play_console/helpers.lua"))("scripts/play_console")
        function eng.send(d, ans)
            Bot._act({ pk = d.player_key, decision = d }, ans)
        end
        -- what player1 reads (its own lines and the other seat's private ones left out)
        function eng.visible()
            local out = {}
            for i = 1, #C0.log do
                local priv = C0.log_private[i]
                local by = C0.log_seat[i]
                if (priv == nil or priv == "player1") and by ~= "player1" then
                    out[#out + 1] = tostring(C0.log[i])
                end
            end
            return out
        end
        return C0, eng, AV
    end

    local function joined(t)
        return table.concat(t, "\n")
    end
    -- the [OPP] lines of a door's lead prompt that are more than the card text's reveal
    local function lead_lines(text, start, l)
        local n = 0
        for s in (text .. "\n"):gmatch("([^\n]*)\n") do
            if
                s:find("[OPP] " .. l.type .. " ->", 1, true) and not (start.reveal and s:find(start.reveal, 1, true))
            then
                n = n + 1
            end
        end
        return n
    end

    ---Drive one door: its lead prompts, then the spell's target prompt with a refused answer, then either the played
    ---answer (`resolved`) or a cancel. Returns what player1 reads, and the log.
    local function drive(start, resolved)
        local C0, eng = console()
        local caster = "player2"
        local slot = { type = "action_select_spell_target", player_key = caster, context = { card_name = start.card } }
        local menu = { type = "action_choose_action", player_key = caster, context = {} }
        for i, _ in ipairs(start.lead) do
            local nxt = start.lead[i + 1]
            eng.script[#eng.script + 1] = function()
                if start.lead_played and i == #start.lead then
                    -- the outer cast was played before its inner one begins (Spell Plunder)
                    C0.log[#C0.log + 1] = "[spell] Blue casts "
                        .. start.lead_played
                        .. C0.walk_played(caster, start.lead_played)
                end
                State.pending_decision = nxt and { type = nxt.type, player_key = caster, context = nxt.context or {} }
                    or slot
            end
        end
        -- a refused target: the engine's reason, a re-prompt
        eng.script[#eng.script + 1] = function()
            C0.log[#C0.log + 1] = "Invalid target for " .. start.card .. ": out of range"
            C0.log_private[#C0.log] = caster -- (helpers.lua tag_failed tags it in the real act)
            State.pending_decision = slot
        end
        if resolved then
            eng.script[#eng.script + 1] = function()
                if start.replay then
                    C0.log[#C0.log + 1] = start.resolved_public
                else
                    C0.log[#C0.log + 1] = "[spell] Blue casts " .. start.card .. C0.walk_played(caster, start.card)
                end
                State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            end
        else
            eng.script[#eng.script + 1] = function()
                if start.cancel_public then
                    C0.log[#C0.log + 1] = start.cancel_public
                end
                C0.log[#C0.log + 1] = "[Spell] " .. start.card .. " cancelled"
                State.pending_decision = start.caster_is_responder
                        and { type = "action_choose_action", player_key = "player1", context = {} }
                    or menu
            end
        end
        local mid
        for _, l in ipairs(start.lead) do
            eng.send(
                { type = l.type, player_key = caster, context = l.context or { card_name = start.card } },
                { label = l.label or "me", value = l.value or { target_id = "B" } }
            )
        end
        eng.send(slot, { label = "me", value = { target_id = "A" } })
        mid = joined(eng.visible())
        eng.send(
            slot,
            resolved and { label = "me", value = { target_id = "B" } } or { label = "cancel", value = "cancel" }
        )
        return eng.visible(), mid, C0
    end

    for _, start in ipairs(CAST_STARTS) do
        it(
            "R1 " .. start.id .. ": nothing of the walk before it is played; its steps follow the played line",
            function()
                local vis, mid, C0 = drive(start, true)
                local v = joined(vis)
                -- mid-walk: only the card text's reveal, never the choice, the target or the refusal
                if start.reveal then
                    assert.truthy(mid:find(start.reveal, 1, true), mid)
                end
                assert.is_nil(mid:find("action_select_spell_target", 1, true), mid)
                assert.is_nil(mid:find("out of range", 1, true), mid)
                if not start.lead_played then
                    for _, l in ipairs(start.lead) do
                        assert.are.equal(0, lead_lines(mid, start, l), mid)
                    end
                end
                assert.is_nil(v:find("out of range", 1, true), v)
                if start.replay then
                    -- a replay is no cast (no played event): its walk is dropped, its public result line stays
                    assert.truthy(v:find(start.resolved_public, 1, true), v)
                    assert.is_nil(v:find("{walk=", 1, true), v)
                    return
                end
                -- the played line first, then the steps, each with the walk's marker
                local played, first_step = nil, nil
                for i, s in ipairs(vis) do
                    if s:find("casts " .. start.card, 1, true) and s:find("played}", 1, true) then
                        played = played or i
                    end
                    if s:find("action_select_spell_target", 1, true) then
                        first_step = first_step or i
                        assert.truthy(s:find("{walk=%d+}$"), s)
                    end
                end
                assert.truthy(played, v)
                assert.truthy(first_step and first_step > played, v)
                local n = v:match("{walk=(%d+) played}")
                assert.truthy(v:find("{walk=" .. n .. "}", 1, true), v)
                assert.is_nil(C0.walks.player2)
            end
        )

        it("R1 " .. start.id .. ": a cancelled walk leaves no trace but what the card text reveals", function()
            local vis = drive(start, false)
            local v = joined(vis)
            assert.is_nil(v:find("action_select_spell_target", 1, true), v)
            assert.is_nil(v:find("out of range", 1, true), v)
            assert.is_nil(v:find("cancel", 1, true), v)
            if not start.lead_played then
                -- (Spell Plunder's own walk was played: its lines carry its marker)
                assert.is_nil(v:find("{walk=", 1, true), v)
            end
            if not start.lead_played then
                for _, l in ipairs(start.lead) do
                    assert.are.equal(0, lead_lines(v, start, l), v)
                end
            end
            if start.reveal then
                assert.truthy(v:find(start.reveal, 1, true), v)
                -- the reveal is the only line of the door; the choice to play is not told
                assert.is_nil(v:find("-> play", 1, true), v)
            end
            if start.cancel_public then
                assert.truthy(v:find(start.cancel_public, 1, true), v)
            end
            if not start.reveal and not start.cancel_public and not start.lead_played then
                assert.is_nil(v:find(start.card, 1, true), v)
            end
        end)
    end

    it("R1 a skill's own slot walk is no cast: its lines reach the other seat, unmarked", function()
        local C0, eng = console()
        local skill = { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Heal" } }
        eng.script = {
            function()
                State.pending_decision = skill
            end,
            function()
                State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
            end,
        }
        assert.truthy(SKILL_DB["Heal"], "fixture: Heal is a skill")
        eng.send(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { label = "skill Heal", value = { action = "skill", skill_name = "Heal" } }
        )
        eng.send(skill, { label = "me", value = { target_id = "A" } })
        local v = joined(eng.visible())
        assert.truthy(v:find("skill Heal", 1, true), v)
        assert.is_nil(v:find("{walk=", 1, true), v)
        assert.is_nil(C0.walks.player2)
    end)

    it("R1 a walk for a card that is no spell (an item, a relic) is no cast walk", function()
        local C0 = console()
        State.pending_decision =
            { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Hunter's Bow" } }
        assert.truthy(CARD_DB["Hunter's Bow"], "fixture: a CARD_DB item")
        assert.is_false(C0.spell_walk_open("player2"))
        State.pending_decision.context.card_name = "Twin Flames"
        assert.is_true(C0.spell_walk_open("player2"))
    end)

    it("R1 a menu step that ends at once is pushed before the engine's lines, as before", function()
        local C0, eng = console()
        eng.script = {
            function()
                C0.log[#C0.log + 1] = "[moved] A"
                State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
            end,
        }
        eng.send(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { label = "move to (1,1)", value = { action = "move", destination = { 1, 1, 1 } } }
        )
        local vis = eng.visible()
        assert.truthy(vis[1]:find("^%[OPP%]"), joined(vis))
        assert.are.equal("[moved] A", vis[2])
    end)

    it("R1 walks_open names the seat's own open cast walk only", function()
        local C0, eng = console()
        local slot =
            { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } }
        eng.script = {
            function()
                State.pending_decision = slot
            end,
        }
        eng.send(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { label = "cast Twin Flames", value = { action = "spell", card_name = "Twin Flames" } }
        )
        assert.are.equal(1, #C0.walks_open("player2"))
        assert.are.same({}, C0.walks_open("player1"))
    end)

    it("R1 the reader keeps a walk's marker through the [OPP] brace strip", function()
        base()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV.C.log = { "[OPP] runefold_pick -> plays from its discard Twin Flames {card_name=Twin Flames} {walk=3}" }
        AV.C.log_seat = { "player2" }
        AV.C.log_private = {}
        local s = AV.seat_line(1)
        assert.truthy(s:find(" {walk=3}$"), s)
        assert.is_nil(s:find("card_name", 1, true), s)
    end)

    -- the mod side: the journal's walk (lua/agent_view.lua AV.journal_walk_*), through the resolve wrapper's order
    local function journal()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV.journal_reset()
        local function answer(d, choice, nxt)
            AV.journal_walk_before(d)
            AV.on_decision(d, choice)
            State.pending_decision = nxt
            AV.journal_walk_after(d, choice)
        end
        return AV, answer
    end

    it("R1 journal: a Runefold cast is held until played and dropped on a cancel", function()
        local AV, answer = journal()
        local menu = { type = "action_choose_action", player_key = "player2", context = {} }
        local pick = { type = "runefold_pick", player_key = "player2", context = {} }
        local slot = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Liastrum Discharge" },
        }
        answer(menu, { action = "legacy", legacy_name = "Runefold Acquisition" }, pick)
        answer(pick, { card_name = "Liastrum Discharge" }, slot)
        assert.are.same({}, AV.journal_events("player1"))
        answer(slot, "cancel", menu)
        assert.are.same({}, AV.journal_events("player1"))
        -- played: the played line, then the held step lines with the marker
        answer(menu, { action = "legacy", legacy_name = "Runefold Acquisition" }, pick)
        answer(pick, { card_name = "Liastrum Discharge" }, slot)
        answer(slot, { target_id = "B" }, nil)
        assert.are.same({}, AV.journal_events("player1"))
        local m = AV.journal_walk_played("player2", "Liastrum Discharge")
        assert.truthy(m:find("^ {walk=%d+ played}$"), m)
        AV.journal_note("player2", "action", "player2 casts Liastrum Discharge" .. m)
        AV.journal_walk_settle("player2")
        local ev = AV.journal_events("player1")
        assert.truthy(ev[1]:find("casts Liastrum Discharge {walk=%d+ played}$"), joined(ev))
        assert.truthy(#ev >= 2 and ev[#ev]:find("{walk=%d+}$"), joined(ev))
    end)

    it("R1 journal: Chaotic Impulse's reveal is public, the choice to play is not; a cancel says not played", function()
        local AV, answer = journal()
        local ci = { type = "chaotic_impulse", player_key = "player2", context = { card = "Ravenous Swarm" } }
        local slot = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Ravenous Swarm" },
        }
        -- the deck take raises the target prompt frames later (pending nil after the answer)
        answer(ci, "play", nil)
        local ev = joined(AV.journal_events("player1"))
        assert.truthy(ev:find("reveals Ravenous Swarm", 1, true), ev)
        assert.is_nil(ev:find(": play", 1, true), ev)
        State.pending_decision = slot
        answer(slot, "cancel", { type = "action_choose_action", player_key = "player1", context = {} })
        ev = joined(AV.journal_events("player1"))
        assert.truthy(ev:find("was not played", 1, true), ev)
        assert.is_nil(ev:find("{walk=", 1, true), ev)
    end)

    it("R1 every engine door that begins a spell walk is in CAST_STARTS / DOORS (a new one fails here)", function()
        for file, want in pairs(DOORS) do
            local f = assert(io.open(file, "r"))
            local got = { walk = 0, prompt = 0, recall = 0, play = 0, fire = 0 }
            for line in f:lines() do
                if not line:find("^%s*%-%-") and not line:find("function ", 1, true) then
                    for k, pat in pairs(PATTERNS) do
                        if line_hits(line, pat) then
                            got[k] = got[k] + 1
                        end
                    end
                end
            end
            f:close()
            assert.are.same(want, got, file .. ": a spell-walk door was added or removed: list it in CAST_STARTS")
        end
        -- no other engine file opens a walk
        local others = { "lua/main.lua", "lua/actions.lua", "lua/effects/templates.lua", "lua/effects/items.lua" }
        for _, file in ipairs(others) do
            local f = io.open(file, "r")
            if f then
                local text = f:read("*a")
                f:close()
                for k, pat in pairs(PATTERNS) do
                    if k ~= "play" or not text:find("can_play_spell", 1, true) then
                        for line in text:gmatch("[^\n]+") do
                            if not line:find("^%s*%-%-") and line_hits(line, pat) then
                                error(file .. " opens a spell walk (" .. k .. "): " .. line)
                            end
                        end
                    end
                end
            end
        end
    end)

    -- the view's own facts (lua/agent_view.lua)
    local function board(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end
    local function kinds(st)
        local k = {}
        for _, x in ipairs(st or {}) do
            if type(x) == "table" then
                k[x.kind] = x.text
            end
        end
        return k
    end

    it("T1 a skill that provokes retaliation stops on the engaged enemies' free hits (exhausted ones too)", function()
        base()
        card_unit("P", "player1", { 0, 1, 0 }, "Valcarist Priest", 1)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "P", ap_remaining = 2 }
        local AV = board("player1")
        assert.truthy(APSkills.DEFINITIONS.Pray.provokes_retaliation, "fixture: Pray provokes retaliation")
        local item = { decision = { type = "action_choose_action", player_key = "player1", context = {} } }
        local out = { { kind = "skill", skill = "Pray", label = "skill Pray" } }
        AV.menu_warnings(item, out)
        local o = out[1]
        assert.truthy(o.stops and o.stops[1], AV.json(o))
        assert.are.equal("free_hit", o.stops[1].kind)
        local t = o.stops[1].text
        assert.truthy(t:find(AV.code("E") .. " (hit ", 1, true), t)
        assert.truthy(t:find("refreshed or exhausted", 1, true), t)
        assert.truthy(t:find("LETHAL possible", 1, true), t)
        -- a skill that provokes nothing: no stop
        local out2 = { { kind = "skill", skill = "Battle Cry", label = "skill Battle Cry" } }
        AV.menu_warnings(item, out2)
        assert.is_nil(out2[1].stops)
        -- the move's own stop carries the kill chance too
        local k = kinds(AV.move_stops("P", { -4, 1.1, 0 }, { kind = "move", moved = 4 }))
        assert.truthy(k.free_hit and k.free_hit:find("leaves its engagement", 1, true), tostring(k.free_hit))
        assert.truthy(k.free_hit:find("together kill", 1, true), k.free_hit)
    end)

    it("R2 S1 a move into the enemies' summed reach stops (kind exposure); a safe landing does not", function()
        base()
        card_unit("A", "player1", { -20, 1, 0 }, MAULER, 2)
        card_unit("B", "player2", { 12, 1, 0 }, MAULER)
        card_unit("C", "player2", { 12, 1, 2 }, MAULER)
        local AV = board("player1")
        local k = kinds(AV.move_stops("A", { 10.4, 1.1, 0 }, { kind = "move", moved = 30 }))
        assert.truthy(k.exposure, "a stop")
        assert.truthy(k.exposure:find("the summed mean reaches its hp", 1, true), k.exposure)
        local far = kinds(AV.move_stops("A", { -19, 1.1, 0 }, { kind = "move", moved = 1 }))
        assert.is_nil(far.exposure)
        -- S1: the move's own Hazardous damage lowers the hp the figures are on
        local x = AV.exposure("A", 10.4, 0, 1)
        assert.truthy(x and x.text:find("hp 1 (2 - 1 as it enters Hazardous)", 1, true), x and x.text)
        -- the menu's sample move rows leave it to the step's own check
        local k2 = kinds(AV.move_stops("A", { 10.4, 1.1, 0 }, { kind = "move", moved = 30, no_exposure = true }))
        assert.is_nil(k2.exposure)
    end)

    it("R6(a) EXPOSURE: two identical parts are one", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 1.6, 1, 0 }, MAULER)
        local AV = board("player1")
        local x = AV.exposure("A")
        assert.truthy(x and x.text:find("this round and their next activations: ", 1, true), x and x.text)
        assert.is_nil(x.text:find("rest of this round", 1, true), x.text)
        -- different parts stay two (an exhausted enemy: nothing this round)
        State.units.B.exhausted = true
        AV._exp_cache = nil
        local y = AV.exposure("A")
        assert.truthy(y and y.text:find("their next activations there: ", 1, true), y and y.text)
        assert.is_nil(y.text:find("this round and", 1, true), y.text)
        -- both parts there but different (B now and next; C exhausted now, refreshed next time)
        State.units.B.exhausted = false
        card_unit("C", "player2", { 0, 1, 1.6 }, MAULER)
        State.units.C.exhausted = true
        Engagement.update()
        AV._exp_cache, AV._rc = nil, {}
        local z = AV.exposure("A")
        assert.truthy(z and z.text:find("rest of this round: ", 1, true), z and z.text)
        assert.truthy(z.text:find("their next activations there: ", 1, true), z.text)
    end)

    it("P3 the end stop needs the summed kill chance, not reach alone", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("B", "player2", { 1.6, 1, 0 }, MAULER)
        local _, worth = pcall(Combat.defeat_mastery, MAULER)
        State.players.player2.mastery = 40 - worth
        State.units.A.max_health, State.units.A.health = 60, 60
        local AV = board("player1")
        assert.is_nil(AV.end_stop("player1", "A"))
        State.units.A.health = 1
        AV._exp_cache = nil
        local s = AV.end_stop("player1", "A")
        assert.truthy(s and s:find("together kill", 1, true), tostring(s))
    end)

    it("T2 Onslaught's three attacks count in the attack plan (and so in EXPOSURE and kill plans)", function()
        base()
        card_unit("V", "player2", { 0, 1, 0 }, "Astaris Battlemaster")
        card_unit("T", "player1", { 1.6, 1, 0 }, MAULER)
        local AV = board("player1")
        local p = AV.attack_plan("V", "T")
        assert.truthy(p, "a plan")
        assert.are.equal(3, p.n)
        assert.are.equal("Onslaught", p.skill)
        local x = AV.exposure("T")
        assert.truthy(x.text:find("Onslaught x3", 1, true), x.text)
        -- out of melee contact: no Onslaught (it needs no move)
        State.units.V.position = { 6, 1, 0 }
        AV._rc, AV._exp_cache = {}, nil
        Engagement.update()
        local q = AV.attack_plan("V", "T")
        assert.is_true(q == nil or q.skill == nil, AV.json(q or {}))
    end)

    it("R3 the absorb prompt says what the protected unit ends on", function()
        base()
        card_unit("T", "player1", { 0, 1, 0 }, MAULER, 4)
        card_unit("B", "player1", { 1.6, 1, 0 }, MAULER, 1)
        card_unit("A", "player2", { 0, 1, 1.6 }, MAULER)
        local AV = board("player1")
        local st = AV.prompt_stakes({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "B", target_id = "T", damage = 4, source_label = "Protection Lv 1" },
        })
        assert.are.equal(1, st.protected_hp_after)
        local pt = st.protected_text
        assert.truthy(pt:find("3 goes past " .. AV.code("B") .. "'s 1 hp", 1, true), pt)
        assert.truthy(pt:find("survives; declined: " .. AV.code("T") .. " 4 -> 0 DEFEATED", 1, true), pt)
    end)

    it("R8 an enemy's relic claim names its husk once the reader strips the value", function()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        local AV = board("player1")
        local d = { type = "relic_claim", player_key = "player2", context = {} }
        local v = { husk_id = "husk_2", unit_id = "A", relic_name = "Boots of Celerity" }
        local w = AV.opp_answer_text(d, "claim Boots", v, "claim Boots {husk_id=husk_2}")
        local shown = w:gsub(" %b{}", "")
        assert.truthy(shown:find("at husk_2", 1, true), w)
    end)

    it("P6 a heal on a unit at full health beside one other trigger is an immaterial order", function()
        base()
        card_unit("M", "player2", { 0, 1, 0 }, MAULER)
        local AV = board("player2")
        local ctx = {
            unit_id = "M",
            options = { { label = "Necrophage" }, { label = "Regeneration" } },
        }
        assert.is_true(AV.order_immaterial(ctx))
        State.units.M.health = 3
        assert.is_nil(AV.order_immaterial(ctx))
        -- two non-heal triggers: the order may matter
        State.units.M.health = State.units.M.max_health
        ctx.options = { { label = "Necrophage" }, { label = "Death Throes" }, { label = "Regeneration" } }
        assert.is_nil(AV.order_immaterial(ctx))
    end)

    it("R6(c) no activation fact for a heal on a unit at full health", function()
        base()
        card_unit("Q", "player1", { 0, 1, 0 }, "Muq'Tovor, Bodybreaker")
        local AV = board("player1")
        assert.is_nil(AV.activation_damage("Q"))
        State.units.Q.health = State.units.Q.health - 5
        local f = AV.activation_damage("Q")
        assert.truthy(f and (f.heal or 0) > 0, AV.json(f or {}))
    end)

    it("R12 the route's first bend (via) round a unit in the way; none for a straight route", function()
        base()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("W", "player1", { 2.5, 1, 0 }, MAULER)
        local AV = board("player1")
        local v = AV.route_via("A", 5, 0)
        assert.truthy(v and v.x and v.z, AV.json(v or {}))
        assert.is_nil(AV.route_via("A", 0, 4))
    end)
end)
