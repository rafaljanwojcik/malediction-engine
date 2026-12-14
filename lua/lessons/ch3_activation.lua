-- Lesson chapter 3: Your activation (S244). Round 2 of the fast-forwarded
-- game (lua/lessons/drive_setup.lua): the seekers stand about 10 inches apart
-- on the corner-to-corner diagonal, and Blue (Auric) activates first.
--
--   1. watch: the opponent activates Auric, walks it 5 inches toward you, and
--      ends its activation (no attack is possible yet: the seekers are too
--      far apart -- the opponent's attack in this chapter is Auric's
--      Counterattack, step 6);
--   2. click Activate on Sigrith;
--   3. drag Sigrith to the marked spot beside Auric (the engine clamps a drop
--      a little past 5 inches onto the 5-inch circle; a drop that ends out of
--      reach is undone by the lesson and asked again);
--   4. click Target on Auric;
--   5. roll the d20: forced 15 -- 15 + Accuracy 5 = 20 against Defense 13, a
--      hit for 5;
--   6. watch: Auric's Counterattack (it may strike back when hit): the
--      opponent takes the offer and rolls a forced 3 -- 3 + 4 = 7 against
--      Defense 15, a graze for 3;
--   7. press End Activation.
--
-- 🔴 One do-block: the build shares one top-level local budget.

do
    local L = Lesson
    local H = Lesson.H

    L.CH3_HIT_ROLL = 15
    L.CH3_COUNTER_ROLL = 3

    local function sig()
        return H.seeker_uid(L.SEAT)
    end
    local function auric()
        return H.seeker_uid(L.OPP)
    end

    ---The marked spot: in base contact with Auric (0.2 inch apart), on the
    ---line toward Sigrith.
    local function contact_spot()
        return H.contact_spot(sig(), auric(), 0.2)
    end

    local function is_guid(uid_fn)
        return function(detail)
            return detail.guid ~= nil and detail.guid == H.guid(uid_fn())
        end
    end

    L.define_chapter({
        index = 3,
        written = true,
        on_start = function()
            local gap = H.rim_gap(sig(), auric())
            -- After the opponent's 5-inch walk Sigrith needs to close gap - 5
            -- with a 5-inch move into 1-inch reach.
            if gap ~= math.huge and gap - 5 > 6 then
                L._say(
                    "[Lesson] The seekers stand "
                        .. string.format("%.1f", gap)
                        .. " inches apart: too far for this chapter."
                )
            end
        end,
        steps = {
            {
                id = "watch_opponent",
                title = "Watch your opponent",
                caption = "Your opponent goes first this round.",
                camera = function()
                    return H.overview(36, 60)
                end,
                watch = {
                    {
                        caption = "It clicks Activate on Auric, its seeker.",
                        claims = { "action_select_unit", "action_choose_action" },
                        ready = function()
                            return H.pending("action_select_unit", L.OPP) ~= nil
                        end,
                        act = function()
                            local o = H.obj(auric())
                            if o then
                                L.call("onUnitActivateClick", o, nil)
                            end
                        end,
                        done = function()
                            return H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "Auric walks up to its Speed: 5 inches.\nIt drags the model, like you will.",
                        claims = { "action_choose_action" },
                        pace = 2.0,
                        act = function(ctx)
                            ctx.start = H.xz(auric())
                            local to = H.toward(auric(), sig(), 4.99)
                            local o = H.obj(auric())
                            if to and o then
                                H.drop_at(o, to[1], to[2], 1.1, nil, ctx.paced)
                            end
                        end,
                        done = function(ctx)
                            return H.calm()
                                and H.dist(H.xz(auric()), ctx.start) > 4
                                and H.pending("action_choose_action", L.OPP) ~= nil
                        end,
                        after = function(ctx)
                            if ctx.paced then
                                L._ptr("pop", H.guid(auric()), '5"', { r = 1, g = 1, b = 1 })
                            end
                        end,
                    },
                    {
                        caption = "You are out of reach, so it ends its activation.\nNow it is your turn.",
                        claims = { "action_choose_action" },
                        pace = 2.0,
                        act = function()
                            L.call("onDecisionBtn1")
                        end,
                        done = function()
                            return H.pending("action_select_unit", L.SEAT) ~= nil
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("action_select_unit", L.SEAT) ~= nil
                    end,
                },
                do_it = function() end,
            },
            {
                id = "activate",
                title = "Activate Sigrith",
                caption = "Click Activate above Sigrith, your seeker.\nA unit acts once a round, with 2 action points.",
                point = function()
                    return { kind = "unit", unit = sig() }
                end,
                lock = true,
                allow = { { kind = "activate", test = is_guid(sig) } },
                expect = { decision = "action_select_unit", seat = L.SEAT },
                do_it = function()
                    local o = H.obj(sig())
                    if o then
                        L.call("onUnitActivateClick", o, nil)
                    end
                end,
            },
            {
                id = "move",
                title = "Move next to Auric",
                caption = "Drag Sigrith onto the marked spot beside Auric.\nA move costs 1 action point.",
                point = function()
                    local at = contact_spot()
                    return at and { kind = "point", at = at } or nil
                end,
                drag = function()
                    return { piece = H.guid(sig()), to = contact_spot() }
                end,
                lock = true,
                movable = function()
                    return { sig() }
                end,
                allow = { { kind = "pickup", test = is_guid(sig) } },
                claims = { "action_choose_action" },
                on_event = function(ctx, event, data)
                    -- A move that ended out of reach: undone (the HUD's Undo,
                    -- btn2) and asked again.
                    if event == "decision_set" and type(data) == "table" and data.type == "action_choose_action" then
                        L._await(H.calm, function()
                            if L._cur == nil or L._cur.ctx ~= ctx then
                                return
                            end
                            local act = State.current_activation
                            if act and (act.ap or 2) < 2 and not H.in_reach(sig(), auric()) then
                                L._say(
                                    "Not quite: Sigrith must end beside Auric. Try again.",
                                    { r = 1, g = 0.8, b = 0.4 }
                                )
                                L.call("onDecisionBtn2")
                            end
                        end, 10)
                    end
                end,
                expect = {
                    check = function()
                        return H.calm()
                            and H.in_reach(sig(), auric())
                            and H.pending("action_choose_action", L.SEAT) ~= nil
                    end,
                },
                do_it = function()
                    local at = contact_spot()
                    local o = H.obj(sig())
                    if at and o then
                        H.drop_at(o, at[1], at[2], 1.1)
                    end
                end,
            },
            {
                id = "target",
                title = "Attack Auric",
                caption = "Click Target above Auric to attack it.\nAn attack costs 1 action point.",
                point = function()
                    return { kind = "unit", unit = auric() }
                end,
                lock = true,
                allow = { { kind = "target", test = is_guid(auric) } },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return type(choice) == "table" and choice.action == "attack"
                    end,
                },
                do_it = function()
                    local o = H.obj(auric())
                    if o then
                        L.call("onUnitTargetClick", o, nil)
                    end
                end,
            },
            {
                id = "roll",
                title = "Roll to hit",
                caption = "Point at your d20 and press R.\nRoll + Accuracy 5 must reach Auric's Defense 13 to hit.",
                die = L.CH3_HIT_ROLL,
                point = { kind = "die", seat = L.SEAT },
                lock = true,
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
                expect = { decision = "die_roll", seat = L.SEAT },
                on_exit = function(ctx)
                    if ctx.mode ~= "ff" then
                        L._ptr("pop", H.guid(auric()), "-5", { r = 1, g = 0.35, b = 0.3 })
                    end
                end,
                do_it = function(ctx)
                    L.roll(L.SEAT, L.CH3_HIT_ROLL, ctx.paced)
                end,
            },
            {
                id = "counterattack",
                title = "Auric strikes back",
                caption = "Auric has Counterattack: when hit, it may strike back.",
                opp_die = L.CH3_COUNTER_ROLL,
                watch = {
                    {
                        caption = "Hit for 5. Auric has Counterattack:\nwhen it is hit, it may strike back.",
                        claims = { "retaliation_offer", "die_roll" },
                        pace = 2.5,
                        timeout = 8,
                        ready = function()
                            return H.pending("retaliation_offer", L.OPP) ~= nil
                        end,
                        act = function()
                            L.call("onDecisionBtn1") -- Retaliate
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) ~= nil
                        end,
                    },
                    {
                        caption = "It rolls 3 + Accuracy 4 = 7, short of Defense 15:\na graze, the smaller damage (3).",
                        claims = { "die_roll" },
                        pace = 1.5,
                        act = function(ctx)
                            L.roll(L.OPP, L.CH3_COUNTER_ROLL, ctx.paced)
                        end,
                        done = function()
                            return H.pending("die_roll", L.OPP) == nil and H.calm()
                        end,
                        after = function(ctx)
                            if ctx.paced then
                                L._ptr("pop", H.guid(sig()), "-3", { r = 1, g = 0.35, b = 0.3 })
                            end
                        end,
                    },
                },
                expect = {
                    check = function()
                        return H.pending("retaliation_offer") == nil and H.pending("die_roll") == nil
                    end,
                },
                do_it = function() end,
            },
            {
                id = "end",
                title = "End the activation",
                caption = "Both action points are spent.\nPress End Activation.",
                point = { kind = "hud", id = "enginePromptBtn1" },
                skip_if = function()
                    return H.pending("action_choose_action", L.SEAT) == nil
                end,
                allow = {
                    {
                        kind = "hud",
                        test = function(detail)
                            return detail.button == "btn1" and detail.type == "action_choose_action"
                        end,
                    },
                },
                expect = {
                    decision = "action_choose_action",
                    seat = L.SEAT,
                    value = function(choice)
                        return choice == "end"
                    end,
                },
                do_it = function()
                    L.call("onDecisionBtn1")
                end,
            },
        },
    })
end
