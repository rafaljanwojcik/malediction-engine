-- S187 fix round (REVIEW_specs M-2, (3)): the deadline's memory (Bot._PP.s187_mem) and the agent mirror. The live
-- fault was "a field the snapshot did not ship: Bot._PP.s187_mem": a per-seat plan memory with no rule is listed
-- withheld and read-trapped in the mirror. Pinned here: its three lists (SN.MIRROR_OWNED, the "mirror" rule,
-- SN.PLAN_MEMORY -- nothing else names PLAN_MEMORY), and one decision with the S187 keys ON built against the traps
-- a capture of it installs (as SN.restore installs them in the mirror): nothing trapped. Its own file: the traps are
-- metatables on the live module tables.
local L = dofile("spec/helpers/s187_board.lua")
local PK = "player1"

if not rawget(_G, "AgentSnapshot") then
    dofile("lua/agent_snapshot.lua")
end
local SN = AgentSnapshot

local function has(list, x)
    for _, v in ipairs(list or {}) do
        if v == x then
            return true
        end
    end
    return false
end

describe("S187 the deadline's memory in the agent mirror", function()
    after_each(function()
        L.teardown()
    end)

    it("is mirror-owned, ruled 'mirror', and a plan memory the built-in bot's decision resets", function()
        assert.is_true(has(SN.MIRROR_OWNED, "Bot._PP.s187_mem"), "SN.MIRROR_OWNED")
        assert.are.equal("mirror", SN.FIELD_RULES["Bot._PP"].s187_mem, "SN.FIELD_RULES")
        assert.is_true(has(SN.PLAN_MEMORY, "Bot._PP.s187_mem"), "SN.PLAN_MEMORY")
        -- (the same class as the joint commit's memory, which it sits beside)
        assert.is_true(has(SN.PLAN_MEMORY, "Bot._PP.joint_mem"))
    end)

    it("a keys-ON decision on a board with the memory live: never shipped, never withheld, nothing trapped", function()
        local b = L.board("R6_thundersteps", {})
        for _, k in ipairs(Bot.S187_KEYS) do
            assert.is_true(Bot.tuned(PK, k), "fixture: " .. k .. " on")
        end
        Phases._prompt_activate(PK)
        State.resolve_decision({ unit_id = b.active })
        for _ = 1, 5 do
            local x = State.pending_decision
            if x.type == "action_choose_action" then
                break
            end
            local a = Bot.decision_answers(x)[1]
            State.resolve_decision(a.value ~= Bot.NIL and a.value or nil)
        end
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d.type, "fixture: the action menu")
        -- (the deadline due: the decision reads the memory -- PP.s187_deadline_due, PP.s187_note)
        Bot._PP.s187_mem[PK] = { game = Bot._PP.game_token(), formed = 5 }
        local text = SN.capture({ seat = PK })
        assert.is_nil(text:find("s187_mem", 1, true), "the memory is never in a capture")
        local g = SN.decode(text)
        local vals = SN.materialize(g)
        assert.is_false(has(vals["~withheld"], "Bot._PP.s187_mem"), "never withheld (a rule-less field is)")
        -- the traps the mirror's load installs, on this VM's tables; their metatables put back after
        local saved = {}
        local function keep(t)
            if type(t) == "table" and saved[t] == nil then
                saved[t] = getmetatable(t) or false
            end
        end
        for gname, t in pairs(_G) do
            if type(gname) == "string" and type(t) == "table" and gname ~= "_G" and gname ~= "package" then
                keep(t)
            end
        end
        for _, t in pairs(Bot) do
            keep(t)
        end
        local ok, err = pcall(function()
            SN.install_traps(g, vals)
            SN.install_nested_traps(vals)
            -- (SN.restore's own: the resolve count is this load's serial, never shipped)
            State._decision_resolve_count = 1
            local h0 = SN.trap_hits
            local answers = Bot._H.scope(function()
                return Bot.decision_answers(d)
            end)
            assert.is_true(#answers > 0)
            assert.is_true(Bot._PP.s187_deadline_due(PK), "the build read the memory")
            local names = {}
            for k in pairs(SN.trapped) do
                names[#names + 1] = k
            end
            table.sort(names)
            assert.are.equal(h0, SN.trap_hits, "trapped: " .. table.concat(names, ","))
            assert.are.same({}, names)
        end)
        SN.install_traps({ skipped = {} }, { ["~withheld"] = {} })
        SN.withheld_now = nil
        SN._traps, SN.trapped, SN.trap_hits = {}, {}, 0
        for t, mt in pairs(saved) do
            setmetatable(t, mt or nil)
        end
        assert(ok, err)
    end)
end)
