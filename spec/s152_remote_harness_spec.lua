-- S152 (stage 2 S-B): the whole-game fence for the remote seat. A full
-- headless game in the match harness (scripts/bot_match/game.lua) with Blue
-- armed REMOTE and a scripted sink answering every packet (the bot's own first
-- answer, the next on a refusal), against a Hard bot Red and against a
-- scripted Red. The harness spies every way the bot could decide for Blue --
-- the engine's chooser hooks (reaction, quiet point, enforce discard, essence
-- target, trigger order, Necrophage / Convoke would-pick), Bot.answers outside
-- the option enumerator, Bot._act outside the remote delivery -- and counts
-- each call as a violation. Zero is the regression fence for the audit
-- (docs/progress/phase_4b.md): a CHOICE read left on State.is_bot shows up
-- here as a hook call naming Blue.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

describe("S152 H -- a whole headless game with Blue remote", function()
    before_each(function()
        _tts_mock.snapshot()
    end)

    after_each(function()
        if State then
            State.bot_players = {}
            State.remote_players = {}
            State.pending_decision = nil
        end
        if Bot then
            Bot.remote_sink = nil
            Bot.remote_options = nil
            Bot.REMOTE_SEATS = { player2 = true }
        end
        _tts_mock.restore()
    end)

    local function check(r, where)
        assert.is_true(
            r.outcome == "win" or r.outcome == "capped",
            where .. ": " .. tostring(r.outcome) .. " " .. tostring(r.reason)
        )
        assert.are.equal(0, r.tick_errors, where)
        local rm = r.remote
        assert.is_table(rm, where .. ": the remote seat was armed")
        assert.are.equal("player2", rm.seat)
        -- catches: any CHOICE read left on is_bot (a bot chooser fired for Blue)
        assert.are.equal(0, rm.violations, where .. ": " .. table.concat(rm.violation_log or {}, ", "))
        assert.is_true(rm.packets >= 50, where .. ": " .. tostring(rm.packets) .. " packets")
        assert.is_true(rm.answered >= 50, where)
        assert.are.equal(0, rm.finals, where .. ": no decision reached the refusal cap")
        assert.are.equal(0, rm.no_answer, where)
        -- the physical half stayed the bot's: dice were rolled for Blue
        assert.is_true(rm.physical > 0, where .. ": no physical step for Blue")
        -- owner-less prompts the policy answered (reported, not a violation)
        assert.is_number(rm.ownerless)
        -- the decisions a bot seat answers silently reached Blue as prompts
        assert.is_true((rm.by_type.action_choose_action or 0) > 0, where)
        assert.is_true((rm.by_type.placement or 0) > 0, where .. ": the terrain turns reached the agent")
    end

    it("H1. Blue remote (the bot's first answers) vs a Hard Red: zero choosers fired for Blue", function()
        local r = Game.play_one({
            seed = 3,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            remote = { player2 = "bot_first" },
            deadline_s = 600,
        })
        check(r, "H1")
        assert.is_nil(Bot._remote.cur, "the harness disarmed the seat")
        assert.is_false(State.is_remote("player2"))
    end)

    it("H2. Blue remote vs a scripted Red (a seeded pick among the bot's first three)", function()
        local r = Game.play_one({
            seed = 5,
            p1 = { seeker = "griza", level = "hard" },
            p2 = { seeker = "liena", level = "hard" },
            remote = { player2 = "bot_first" },
            scripted = { player1 = true },
            deadline_s = 600,
        })
        check(r, "H2")
        assert.is_true(r.scripted and r.scripted.player1)
    end)
end)
