-- Lesson chapter 7: Your first game (S244 round C). The closing: round 5 of
-- the scripted game has begun and Blue's initiative bid is up; this chapter
-- holds it (claims it on every step) while it shows where things are for a
-- real game:
--   1. the hint line (what the game waits for);
--   2. the Reactions switch (whether the game offers your swift cards);
--   3. the player info (echo, cards, mastery; Skills open from the prompt
--      during an activation);
-- then the chapter ends with the "final" offer (Lesson.OFFERS.final):
--   "Guided first game": Lesson.stop(), then onLandingGuided -- the Learn
--      page's second card: setupTutorial -> Tutorial.start (a new Easy
--      vs-Bot game with the tips panel);
--   "Keep playing": Lesson.stop() -- this table goes on against the Easy bot
--      (Bot.tick's hold ends; it answers Blue's pending bid).
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    ---Seconds each "look here" step stays up before it moves on.
    L.CH7_LOOK_S = 6

    local HOLD = { "initiative_bid_challenger@player2" }

    local function blue_bid_up()
        return H.pending("initiative_bid_challenger", L.OPP) ~= nil
    end

    local function look_step(id, title, caption, hud_id)
        return {
            id = id,
            title = title,
            caption = caption,
            input = "hover",
            point = { kind = "hud", id = hud_id },
            claims = HOLD,
            -- Read for CH7_LOOK_S, or Skip (its driver marks it seen).
            expect = {
                any = {
                    { dwell = L.CH7_LOOK_S },
                    {
                        check = function(ctx)
                            return ctx.seen == true
                        end,
                    },
                },
            },
            when = function()
                return true
            end,
            do_it = function(ctx)
                ctx.seen = true
            end,
            timeout = 30,
        }
    end

    L.OFFERS = L.OFFERS or {}
    L.OFFERS.final = {
        text = "You have finished the lessons. Play a guided first game against the "
            .. "Easy bot, with tips beside the table, or keep playing this one.",
        b1 = "Guided first game",
        b2 = "Keep playing",
        ---@param btn integer 1 or 2
        on = function(btn)
            local player = L.human_player and L.human_player() or nil
            L.stop({ new_game = btn == 1 })
            if btn == 1 then
                local start = rawget(_G, "onLandingGuided")
                if start then
                    start(player)
                end
            end
        end,
    }

    L.define_chapter({
        index = 7,
        written = true,
        final_offer = "final",
        end_text = "You have finished the lessons.\nChoose how to play on.",
        expects = {},
        steps = {
            {
                id = "your_game",
                title = "Your first game",
                caption = "Round 5 begins. From here on you play the whole game.",
                camera = function()
                    return H.overview(40, 65)
                end,
                claims = HOLD,
                watch = {
                    {
                        caption = "Round 5 begins. From here on you play the whole game.\n"
                            .. "Three things to find when you need them.",
                        pace = 3.5,
                    },
                },
                expect = { check = blue_bid_up },
                do_it = function() end,
                timeout = 60,
            },
            look_step(
                "hint",
                "The hint line",
                "Rest the pointer on the hint line: it always says what\nthe game waits for, and whose turn it is.",
                "engineHint"
            ),
            look_step(
                "reactions",
                "Reactions",
                "Rest the pointer on Reactions. ON: in the enemy's turn the\n"
                    .. "game offers your swift cards. OFF: it never asks.",
                "engineReactionToggleBtn"
            ),
            look_step(
                "info",
                "Echo and mastery",
                "Rest the pointer on your info: echo, cards and mastery.\n"
                    .. "Skills open from the prompt when a unit is active.",
                "enginePlayerInfo"
            ),
        },
    })

    L.PLAN = L.PLAN or {}
    L.PLAN[7] = nil
end
