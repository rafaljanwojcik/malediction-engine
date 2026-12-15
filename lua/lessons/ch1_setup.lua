-- Lesson chapter 1: Setup (S244). From Start the Game to the corner choice,
-- the scripted game of lua/lessons/drive_setup.lua:
--   roll for terrain order (the player presses R: forced 20; Blue 1);
--   the player places ONE terrain piece (drag, Confirm); Blue places one
--   (watch); the player presses Skip rest, Blue agrees (watch);
--   Blue places a husk (watch); the player places ONE (drag, Confirm); the
--   other two go down by script (watch);
--   Keep the opening hand;
--   the setup bid: the player drags Answer the Call (cost 2) onto the bid
--   spot and confirms; Blue bids Barter (cost 1): the player wins;
--   the player takes the corner choice and clicks the lower-left corner.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH1_TERRAIN_ROLL = 20
    L.CH1_OPP_TERRAIN_ROLL = 1

    ---A HUD-button test for `allow`: btn1 over decision `dtype` (any when
    ---nil) with the UI-local confirm `sub` (none when false, any when nil).
    local function btn1_on(dtype, sub)
        return function(detail)
            if detail.button ~= "btn1" then
                return false
            end
            if dtype and detail.type ~= dtype then
                return false
            end
            if sub == false then
                return detail.sub == nil
            end
            return sub == nil or detail.sub == sub
        end
    end
    L.btn1_on = btn1_on

    local function guid_is(fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == fn()
        end
    end

    local function my_terrain()
        return H.terrain_piece(L.SEAT)
    end
    local function my_husk()
        return H.free_husk()
    end
    local function bid_card()
        return H.card_guid(L.SEAT, L.CARDS.red_bid)
    end

    local PROMPT_BTN1 = { kind = "hud", id = "enginePromptBtn1" }

    L.define_chapter({
        index = 1,
        written = true,
        expects = { "setup_bid_tiebreak_roll", "mulligan", "setup_bid", "setup_bid_choice", "deployment_zone_choice" },
        steps = {
            {
                id = "terrain_roll",
                title = "Roll for terrain",
                caption = "Both players roll a 20-sided die: the higher places terrain\n"
                    .. "first. Point at your die and press R.",
                say = "Both players roll a twenty sided die, and the higher roll places terrain first. Point at your "
                    .. "die and press R.",
                input = "key:R",
                die = L.CH1_TERRAIN_ROLL,
                point = { kind = "die", seat = L.SEAT },
                allow = {
                    {
                        kind = "roll",
                        test = function(detail)
                            return detail.guid ~= nil and detail.guid == H.die_guid(L.SEAT)
                        end,
                    },
                    {
                        kind = "pickup",
                        test = function(detail)
                            return detail.guid ~= nil and detail.guid == H.die_guid(L.SEAT)
                        end,
                    },
                },
                expect = { decision = "setup_bid_tiebreak_roll", seat = L.SEAT },
                when = function()
                    return H.pending("setup_bid_tiebreak_roll", L.SEAT) ~= nil
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH1_TERRAIN_ROLL, ctx.paced)
                end,
                timeout = 60,
            },
            {
                id = "opp_roll",
                title = "Blue rolls",
                caption = "Now Blue rolls.",
                watch = {
                    {
                        caption = "You rolled 20. Now Blue rolls.",
                        say = "You rolled twenty. Now Blue rolls.",
                        claims = { "setup_bid_tiebreak_roll" },
                        ready = function()
                            return H.pending("setup_bid_tiebreak_roll", L.OPP) ~= nil
                        end,
                        act = function(ctx)
                            L.roll(L.OPP, L.CH1_OPP_TERRAIN_ROLL, ctx.paced)
                        end,
                        done = function()
                            return Placement and Placement.drops_open and Placement.drops_open() or false
                        end,
                    },
                    {
                        caption = "Blue rolled 1: you place terrain first.",
                        say = "Blue rolled a one, so you place terrain first.",
                        pace = 2.0,
                    },
                },
                expect = {
                    check = function()
                        return Placement.drops_open()
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "place_terrain",
                title = "Place terrain",
                caption = "Drag your terrain piece onto the marked spot.\n"
                    .. "Terrain gets in the way of moving and seeing.",
                say = "Drag your terrain piece onto the marked spot. Terrain gets in the way of moving and of seeing.",
                point = function()
                    local at = L.TERRAIN_SPOTS[L.SEAT]
                    return { kind = "point", at = at }
                end,
                drag = function()
                    return { piece = my_terrain(), to = L.TERRAIN_SPOTS[L.SEAT] }
                end,
                allow = { { kind = "pickup", test = guid_is(my_terrain) } },
                expect = {
                    check = function()
                        return H.placement_pending()
                    end,
                },
                when = function()
                    return Placement.drops_open() and H.placement_seat() == L.SEAT and not H.placement_pending()
                end,
                do_it = function()
                    L.place_terrain(L.SEAT, false)
                end,
                again = 2,
            },
            {
                id = "confirm_terrain",
                title = "Confirm",
                caption = "The piece is set down where it fits.\nPress Confirm.",
                say = "The piece is set down where it fits. Press Confirm.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on(nil, "placement_confirm") } },
                expect = {
                    check = function()
                        return not H.placement_pending() and H.terrain_placed(L.SEAT) >= 1
                    end,
                },
                do_it = L.confirm_placement,
            },
            {
                id = "opp_terrain",
                title = "Blue places terrain",
                caption = "Blue places a piece of its own.",
                watch = {
                    {
                        caption = "Blue places a piece of its own.",
                        say = "Blue places a piece of its own.",
                        ready = function()
                            return H.placement_seat() == L.OPP and not H.placement_pending()
                        end,
                        act = function(ctx)
                            L.place_terrain(L.OPP, ctx.paced)
                        end,
                        done = function()
                            return H.placement_pending()
                        end,
                    },
                    {
                        caption = "Blue places a piece of its own.",
                        pace = 1.0,
                        act = L.confirm_placement,
                        done = function()
                            return not H.placement_pending() and H.terrain_placed(L.OPP) >= 1
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.terrain_placed(L.OPP) >= 1 and not H.placement_pending()
                    end,
                },
                do_it = function() end,
            },
            {
                id = "skip_rest",
                title = "Skip rest",
                caption = "A real game places 4 pieces each; this lesson uses one.\nPress Skip rest.",
                say = "A real game places four pieces each, but this lesson uses one. Press Skip rest.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on(nil, false) } },
                expect = {
                    check = function()
                        local sk = State.placement and State.placement.skip_request or {}
                        return sk.p1 == true or H.stage() == "husks"
                    end,
                },
                when = function()
                    return H.placement_seat() == L.SEAT and not H.placement_pending()
                end,
                do_it = L.skip_terrain,
            },
            {
                id = "opp_skip",
                title = "Blue agrees",
                caption = "Blue agrees: terrain is done.",
                watch = {
                    {
                        caption = "Blue agrees: terrain is done.",
                        say = "Blue agrees, so terrain is done.",
                        pace = 1.5,
                        act = L.skip_terrain,
                        done = function()
                            return H.stage() == "husks"
                        end,
                    },
                    {
                        caption = "Next, the husks (relic markers). A unit beside one at a\n"
                            .. "round's end claims a relic, worth 10 mastery: the score.",
                        say = "Next come the husks, the relic markers. A unit beside a husk at the end of a round "
                            .. "claims a relic, worth ten mastery. Mastery is the score.",
                        pace = 1.0,
                        ready = function()
                            return H.placement_seat() == L.OPP and not H.placement_pending()
                        end,
                        act = function(ctx)
                            L.place_husk(ctx.paced)
                        end,
                        done = H.placement_pending,
                    },
                    {
                        -- no caption: the husk beat above still reads
                        pace = 1.0,
                        act = L.confirm_placement,
                        done = function()
                            return not H.placement_pending() and H.husks_placed() >= 1
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.husks_placed() >= 1 and not H.placement_pending()
                    end,
                },
                do_it = function() end,
            },
            {
                id = "place_husk",
                title = "Place a husk",
                caption = "Drag a husk from the side of the table\nonto the marked spot.",
                say = "Drag a husk from the side of the table onto the marked spot.",
                point = function()
                    return { kind = "point", at = L.HUSK_PLAN[2].at }
                end,
                drag = function()
                    return { piece = my_husk(), to = L.HUSK_PLAN[2].at }
                end,
                allow = { { kind = "pickup", test = guid_is(my_husk) } },
                expect = { check = H.placement_pending },
                when = function()
                    return H.stage() == "husks" and H.placement_seat() == L.SEAT and not H.placement_pending()
                end,
                do_it = function()
                    L.place_husk(false)
                end,
                again = 2,
            },
            {
                id = "confirm_husk",
                title = "Confirm",
                caption = "Press Confirm.",
                say = "Press Confirm.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on(nil, "placement_confirm") } },
                expect = {
                    check = function()
                        return not H.placement_pending() and H.husks_placed() >= 2
                    end,
                },
                do_it = L.confirm_placement,
            },
            {
                id = "husks_rest",
                title = "The last two husks",
                caption = "Blue places its second husk, then the lesson places yours.",
                claims = { "mulligan@player1" },
                watch = {
                    {
                        caption = "Blue places its second husk, then the lesson places yours.",
                        say = "Blue places its second husk, and then the lesson places yours.",
                        ready = function()
                            return H.placement_seat() == L.OPP and not H.placement_pending()
                        end,
                        act = function(ctx)
                            L.place_husk(ctx.paced)
                        end,
                        done = H.placement_pending,
                    },
                    {
                        pace = 0.8,
                        act = L.confirm_placement,
                        done = function()
                            return not H.placement_pending() and H.husks_placed() >= 3
                        end,
                    },
                    {
                        ready = function()
                            return H.placement_seat() == L.SEAT and not H.placement_pending()
                        end,
                        act = function(ctx)
                            L.place_husk(ctx.paced)
                        end,
                        done = H.placement_pending,
                    },
                    {
                        pace = 0.8,
                        act = L.confirm_placement,
                        done = function()
                            local st = H.stage()
                            return not H.placement_pending() and (st == "done" or st == nil)
                        end,
                    },
                },
                expect = {
                    check = function()
                        local st = H.stage()
                        return st == "done" or st == nil
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "keep",
                title = "Keep your hand",
                caption = "These 7 cards at the bottom are your hand. You may redraw,\n"
                    .. "one card fewer each time. This hand is good: press Keep.",
                say = "These seven cards at the bottom are your hand. You may redraw, with one card fewer each time. "
                    .. "This hand is good, so press Keep.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on("mulligan") } },
                expect = {
                    decision = "mulligan",
                    seat = L.SEAT,
                    value = function(choice)
                        return choice == "keep"
                    end,
                },
                when = function()
                    return H.pending("mulligan", L.SEAT) ~= nil
                end,
                do_it = L.btn1,
                timeout = 60,
            },
            {
                id = "bid_card",
                title = "Bid a card",
                caption = "Each player bids one card. The bigger cost wins.\n"
                    .. "Drag the glowing card onto the marked spot.",
                say = "Each player bids one card, and the bigger cost wins. Drag the glowing card onto the marked "
                    .. "spot.",
                input = "ldrag",
                highlight = bid_card,
                point = function()
                    local s = H.bid_spot(L.SEAT)
                    return s and { kind = "point", at = { s[1], s[3] } } or nil
                end,
                allow = {
                    { kind = "pickup", test = guid_is(bid_card) },
                    { kind = "zone_enter" },
                },
                expect = {
                    any = {
                        { check = H.bid_confirm_up },
                        { decision = "setup_bid", seat = L.SEAT },
                    },
                },
                when = function()
                    return H.pending("setup_bid", L.SEAT) ~= nil and not H.bid_confirm_up()
                end,
                do_it = function()
                    L.bid(L.SEAT, L.CARDS.red_bid)
                end,
                again = 2,
                timeout = 60,
            },
            {
                id = "confirm_bid",
                title = "Confirm the bid",
                caption = "Press Confirm. The bid card is used up.",
                say = "Press Confirm. The bid card is used up.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on(nil, "bid_confirm") } },
                skip_if = function()
                    return H.pending("setup_bid", L.SEAT) == nil and not H.bid_confirm_up()
                end,
                expect = { decision = "setup_bid", seat = L.SEAT },
                when = H.bid_confirm_up,
                do_it = L.btn1,
            },
            {
                id = "opp_bid",
                title = "Blue bids",
                caption = "Now Blue bids.",
                claims = { "setup_bid@player2", "setup_bid_choice@player1" },
                watch = {
                    {
                        caption = "Blue bids Barter, which costs 1.",
                        say = "Blue bids Barter, which costs one.",
                        claims = { "setup_bid" },
                        ready = function()
                            return H.pending("setup_bid", L.OPP) ~= nil
                        end,
                        act = function()
                            L.bid(L.OPP, L.CARDS.blue_bid)
                        end,
                        done = H.bid_confirm_up,
                    },
                    {
                        caption = "Blue bids Barter, which costs 1.",
                        claims = { "setup_bid" },
                        pace = 0.8,
                        act = L.btn1,
                        done = function()
                            return H.pending("setup_bid_choice", L.SEAT) ~= nil
                        end,
                    },
                    {
                        caption = "Your card costs 2: you win the bid.",
                        say = "Your card costs two, so you win the bid.",
                        claims = { "setup_bid_choice" },
                        pace = 2.0,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("setup_bid_choice", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
                timeout = 60,
            },
            {
                id = "reward",
                title = "Take the corner choice",
                caption = "The winner picks: the initiative (who goes first), or the\n"
                    .. "corner. Press Deployment zone; Blue takes the initiative.",
                say = "The winner picks either the initiative, which is who goes first, or the corner. Press "
                    .. "Deployment zone, and Blue takes the initiative.",
                point = PROMPT_BTN1,
                allow = { { kind = "hud", test = btn1_on("setup_bid_choice") } },
                expect = { decision = "setup_bid_choice", seat = L.SEAT },
                when = function()
                    return H.pending("setup_bid_choice", L.SEAT) ~= nil
                end,
                do_it = L.btn1,
            },
            {
                id = "corner",
                title = "Pick your corner",
                caption = "Click the big X in the lower left corner.\nYour units start there.",
                say = "Click the big X in the lower left corner. Your units start there.",
                point = function()
                    local c = Config.DEPLOYMENT_CORNERS[L.ZONES[L.SEAT]]
                    return { kind = "point", at = { c[1], c[3] } }
                end,
                camera = function()
                    return H.overview(36, 60)
                end,
                allow = {
                    {
                        kind = "zone_pick",
                        test = function(detail)
                            return detail.zone == L.ZONES[L.SEAT]
                        end,
                    },
                },
                expect = { decision = "deployment_zone_choice", seat = L.SEAT },
                when = function()
                    return H.pending("deployment_zone_choice", L.SEAT) ~= nil
                end,
                do_it = function()
                    local fn = rawget(_G, "onChooseDeploymentZone_" .. L.ZONES[L.SEAT])
                    if fn then
                        fn(nil, L.human_color())
                    end
                end,
            },
        },
    })
end
